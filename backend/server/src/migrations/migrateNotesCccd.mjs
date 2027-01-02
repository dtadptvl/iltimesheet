import { normalizeWorkerCCCD, isValidWorkerCCCD } from '../db.mjs';
import { dailyWageVND, ruleForDate } from '../payroll.mjs';

const NON_CCCD_CONTEXT_RE = /(?:^|[\s,;|/•\-–—(\[])(?:stk|số\s*tk|tài\s*khoản|ngân\s*hàng|bank|vcb|vietcombank|bidv|techcombank|vietinbank|agribank|mbbank|mb|acb|vpbank|tpbank|sacombank|sđt|sdt|đt|dt|điện\s*thoại|zalo|tel|phone|mã\s*đơn|hóa\s*đơn|mst|mã\s*số\s*thuế)\s*[:#\-–—]?\s*$/iu;

const LABELED_CCCD_RE = /(?:(?:số\s*)?cccd|cmnd|căn\s*cước(?:\s*công\s*dân)?)\s*[:#\-–—]?\s*(\d{12})(?!\d)/giu;
const STANDALONE_12_RE = /(?<![\dA-Za-zÀ-ỹ])(\d{12})(?![\dA-Za-zÀ-ỹ])/gu;

function cleanRemainingNotes(rawNotes, spansToRemove) {
  if (!spansToRemove.length) return rawNotes.trim();
  const sorted = [...spansToRemove].sort((a, b) => a.start - b.start);
  const merged = [];
  for (const s of sorted) {
    if (!merged.length || s.start > merged[merged.length - 1].end) {
      merged.push({ ...s });
    } else {
      merged[merged.length - 1].end = Math.max(merged[merged.length - 1].end, s.end);
    }
  }

  let out = '';
  let cursor = 0;
  for (const sp of merged) {
    out += rawNotes.slice(cursor, sp.start);
    out += ' ';
    cursor = sp.end;
  }
  out += rawNotes.slice(cursor);

  const lines = out
    .split(/\r?\n/)
    .map((line) =>
      line
        .replace(/\(\s*\)|\[\s*\]/g, ' ')
        .replace(/\s*[,;|/•\-–—]+\s*(?=[,;|/•\-–—]|$)/g, ' ')
        .replace(/^\s*[,;|/•\-–—:]+\s*/g, '')
        .replace(/\s*[,;|/•\-–—:]+\s*$/g, '')
        .replace(/\s{2,}/g, ' ')
        .trim()
    )
    .filter((line) => line.length > 0);

  return lines.join('\n').trim();
}

/**
 * Conservatively extract CCCD candidate(s) from worker notes without exposing raw numbers in reports.
 */
export function extractCccdCandidatesFromNotes(rawNotes) {
  const notes = typeof rawNotes === 'string' ? rawNotes : '';
  const trimmed = notes.trim();
  if (!trimmed) {
    return { candidates: [], spans: [], reason: 'empty_notes' };
  }

  if (/^\d{12}$/.test(trimmed)) {
    const idx = notes.indexOf(trimmed);
    return {
      candidates: [trimmed],
      spans: [{ start: idx, end: idx + 12 }],
      reason: 'plain_12_digits'
    };
  }

  const candidateSet = new Set();
  const spans = [];

  // 1. Explicit CCCD / CMND label matches
  for (const match of notes.matchAll(LABELED_CCCD_RE)) {
    const digits = match[1];
    if (isValidWorkerCCCD(digits)) {
      candidateSet.add(digits);
      spans.push({ start: match.index, end: match.index + match[0].length });
    }
  }

  // 2. Standalone 12-digit tokens not preceded by bank/phone/tax labels
  for (const match of notes.matchAll(STANDALONE_12_RE)) {
    const digits = match[1];
    const start = match.index;
    const end = start + match[0].length;
    const alreadyCovered = spans.some((sp) => start >= sp.start && end <= sp.end);
    if (alreadyCovered) continue;

    const prefix = notes.slice(Math.max(0, start - 36), start);
    if (NON_CCCD_CONTEXT_RE.test(prefix)) {
      continue;
    }
    if (isValidWorkerCCCD(digits)) {
      candidateSet.add(digits);
      spans.push({ start, end });
    }
  }

  if (candidateSet.size === 0) {
    return { candidates: [], spans: [], reason: 'no_valid_cccd' };
  }
  return {
    candidates: [...candidateSet],
    spans,
    reason: spans.length > 0 ? 'extracted_from_notes' : 'no_valid_cccd'
  };
}

function loadFinancialParityBaseline(db) {
  const rules = db.prepare('SELECT payload_json FROM payroll_rules').all().map((r) => JSON.parse(r.payload_json));
  const sessions = db.prepare('SELECT payload_json FROM attendance_sessions WHERE deleted_at IS NULL').all();
  const grouped = new Map();
  let totalCompletedMinutes = 0;
  for (const r of sessions) {
    const p = JSON.parse(r.payload_json);
    if (p.state !== 'completed' || !Number.isInteger(p.startMinute) || !Number.isInteger(p.endMinute)) continue;
    const mins = Math.max(0, p.endMinute - p.startMinute);
    totalCompletedMinutes += mins;
    const key = `${p.workerId}|${p.workDate}|${p.siteId || '__none__'}`;
    grouped.set(key, (grouped.get(key) || 0) + mins);
  }
  let totalWageVND = 0;
  for (const [key, mins] of grouped.entries()) {
    const [, workDate] = key.split('|');
    totalWageVND += dailyWageVND(mins, ruleForDate(workDate, rules));
  }
  const payments = db.prepare('SELECT payload_json FROM payments').all().map((r) => JSON.parse(r.payload_json));
  let activePaymentTotalVND = 0;
  for (const p of payments) {
    if (!p.isVoided && !p.voidedAt && !p.deletedAt) activePaymentTotalVND += Number(p.amountVND || 0);
  }
  return { totalCompletedMinutes, totalWageVND, activePaymentTotalVND };
}

/**
 * Read-only audit of worker notes for CCCD migration.
 * Privacy invariant: NEVER emits raw CCCD digits or worker names in returned summaries.
 */
export function auditNotesCccdMigration(db) {
  const rows = db.prepare('SELECT id, revision, site_id, deleted_at, payload_json FROM workers ORDER BY id ASC').all();

  // Map existing CCCD ownership per Site across ALL rows (matching SQLite unique index idx_workers_unique_site_cccd)
  const existingOwnersBySiteCccd = new Map();
  const parsedWorkers = rows.map((row) => {
    const payload = JSON.parse(row.payload_json);
    const siteKey = row.site_id ?? payload.siteId ?? '';
    const existingCccd = normalizeWorkerCCCD(payload.cccd);
    if (existingCccd) {
      const k = `${siteKey}|${existingCccd}`;
      if (!existingOwnersBySiteCccd.has(k)) existingOwnersBySiteCccd.set(k, new Set());
      existingOwnersBySiteCccd.get(k).add(row.id);
    }
    return { row, payload, siteKey, existingCccd };
  });

  // First pass: extract candidates per worker and count duplicate candidates within the same Site
  const candidateWorkersBySiteCccd = new Map();
  const preAnalyzed = parsedWorkers.map((entry) => {
    const extraction = extractCccdCandidatesFromNotes(entry.payload.notes);
    if (extraction.candidates.length === 1) {
      const cand = extraction.candidates[0];
      const k = `${entry.siteKey}|${cand}`;
      if (!candidateWorkersBySiteCccd.has(k)) candidateWorkersBySiteCccd.set(k, new Set());
      candidateWorkersBySiteCccd.get(k).add(entry.row.id);
    }
    return { ...entry, extraction };
  });

  const summary = {
    totalWorkers: rows.length,
    workersWithNotes: 0,
    eligibleMigrateCount: 0,
    eligibleCleanRedundantCount: 0,
    preservedUnrelatedNotesCount: 0,
    clearedNotesOnlyCount: 0,
    skippedNoValidCccdCount: 0,
    ambiguousMultipleCount: 0,
    conflictExistingDifferingCount: 0,
    conflictDuplicateInSiteCount: 0,
    exceptions: []
  };
  const plan = [];

  for (const item of preAnalyzed) {
    const notesStr = typeof item.payload.notes === 'string' ? item.payload.notes : '';
    if (!notesStr.trim()) continue;
    summary.workersWithNotes++;

    const { candidates, spans } = item.extraction;
    if (candidates.length === 0) {
      summary.skippedNoValidCccdCount++;
      continue;
    }

    if (candidates.length > 1) {
      summary.ambiguousMultipleCount++;
      summary.exceptions.push({
        workerIdPrefix: item.row.id.slice(0, 8),
        siteId: item.siteKey || null,
        kind: 'ambiguous_multiple_candidates',
        candidateCount: candidates.length
      });
      continue;
    }

    const cand = candidates[0];
    if (item.existingCccd && item.existingCccd !== cand) {
      summary.conflictExistingDifferingCount++;
      summary.exceptions.push({
        workerIdPrefix: item.row.id.slice(0, 8),
        siteId: item.siteKey || null,
        kind: 'conflict_existing_cccd_differs'
      });
      continue;
    }

    const siteCccdKey = `${item.siteKey}|${cand}`;
    const existingOwners = existingOwnersBySiteCccd.get(siteCccdKey) || new Set();
    const otherExistingOwner = [...existingOwners].some((id) => id !== item.row.id);
    if (otherExistingOwner) {
      summary.conflictDuplicateInSiteCount++;
      summary.exceptions.push({
        workerIdPrefix: item.row.id.slice(0, 8),
        siteId: item.siteKey || null,
        kind: 'conflict_duplicate_existing_cccd_in_site'
      });
      continue;
    }

    const candidateOwners = candidateWorkersBySiteCccd.get(siteCccdKey) || new Set();
    const otherCandidateOwner = [...candidateOwners].some((id) => id !== item.row.id);
    if (otherCandidateOwner && !item.existingCccd) {
      summary.conflictDuplicateInSiteCount++;
      summary.exceptions.push({
        workerIdPrefix: item.row.id.slice(0, 8),
        siteId: item.siteKey || null,
        kind: 'conflict_duplicate_candidate_in_site'
      });
      continue;
    }

    const nextNotes = cleanRemainingNotes(notesStr, spans);
    const mode = item.existingCccd === cand ? 'clean_redundant_note' : 'migrate';
    if (mode === 'migrate') summary.eligibleMigrateCount++;
    else summary.eligibleCleanRedundantCount++;
    if (nextNotes.length > 0) summary.preservedUnrelatedNotesCount++;
    else summary.clearedNotesOnlyCount++;

    plan.push({
      id: item.row.id,
      revision: Number(item.row.revision),
      payload: item.payload,
      mode,
      targetCccd: cand,
      nextNotes,
      preservedUnrelatedNotes: nextNotes.length > 0
    });
  }

  return { summary, plan, financialBaseline: loadFinancialParityBaseline(db) };
}

/**
 * Atomically & idempotently migrate valid CCCDs from worker notes into `workers.cccd`.
 * Returns privacy-safe aggregate counts and redacted exception identifiers ONLY.
 */
export function executeNotesCccdMigration(db, {
  deviceId = 'system-notes-cccd-migration',
  now = new Date()
} = {}) {
  const nowIso = now.toISOString();

  const runTx = db.transaction(() => {
    const audit = auditNotesCccdMigration(db);
    const updateStmt = db.prepare(`
      UPDATE workers
      SET cccd = ?, revision = ?, updated_at = ?, payload_json = ?
      WHERE id = ? AND revision = ?
    `);
    const logStmt = db.prepare(`
      INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
      VALUES ('worker', ?, ?, ?, ?, ?)
    `);

    let migratedCount = 0;
    let cleanedRedundantCount = 0;
    let preservedNotesCount = 0;
    let clearedNotesCount = 0;

    for (const item of audit.plan) {
      const nextRev = item.revision + 1;
      const updatedPayload = {
        ...item.payload,
        cccd: item.targetCccd,
        notes: item.nextNotes,
        revision: nextRev,
        updatedAt: nowIso
      };
      const changes = updateStmt.run(
        item.targetCccd,
        nextRev,
        nowIso,
        JSON.stringify(updatedPayload),
        item.id,
        item.revision
      ).changes;
      if (changes !== 1) {
        throw new Error(`Notes CCCD migration conflict on worker ${item.id.slice(0, 8)}`);
      }
      logStmt.run(item.id, nextRev, JSON.stringify({ worker: updatedPayload }), deviceId, nowIso);
      if (item.mode === 'migrate') migratedCount++;
      else cleanedRedundantCount++;
      if (item.preservedUnrelatedNotes) preservedNotesCount++;
      else clearedNotesCount++;
    }

    const afterFinancial = loadFinancialParityBaseline(db);
    if (
      afterFinancial.totalCompletedMinutes !== audit.financialBaseline.totalCompletedMinutes ||
      afterFinancial.totalWageVND !== audit.financialBaseline.totalWageVND ||
      afterFinancial.activePaymentTotalVND !== audit.financialBaseline.activePaymentTotalVND
    ) {
      throw new Error('Notes CCCD migration violated financial parity invariant');
    }

    return {
      updatedCount: migratedCount + cleanedRedundantCount,
      migratedCount,
      cleanedRedundantCount,
      preservedNotesCount,
      clearedNotesCount,
      skippedNoValidCccdCount: audit.summary.skippedNoValidCccdCount,
      ambiguousMultipleCount: audit.summary.ambiguousMultipleCount,
      conflictExistingDifferingCount: audit.summary.conflictExistingDifferingCount,
      conflictDuplicateInSiteCount: audit.summary.conflictDuplicateInSiteCount,
      exceptions: audit.summary.exceptions,
      financialDeltaVND: afterFinancial.totalWageVND - audit.financialBaseline.totalWageVND,
      minutesDelta: afterFinancial.totalCompletedMinutes - audit.financialBaseline.totalCompletedMinutes
    };
  });

  return runTx();
}
