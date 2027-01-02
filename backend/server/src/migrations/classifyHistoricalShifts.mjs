import { dailyWageVND, ruleForDate } from '../payroll.mjs';

export const VALID_SHIFTS = new Set(['morning', 'afternoon', 'evening']);

export const DEFAULT_HISTORICAL_FALLBACK_SHIFT_CONFIG = Object.freeze({
  morning: { startMinute: 420, endMinute: 660 },
  afternoon: { startMinute: 780, endMinute: 1020 },
  evening: { startMinute: 1080, endMinute: 1320 }
});

function foldVietnamese(input) {
  return String(input || '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'd')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .trim()
    .replace(/\s+/g, ' ');
}

function normalizeShiftConfig(raw) {
  const src = raw && typeof raw === 'object' ? raw : {};
  const result = {};
  for (const key of ['morning', 'afternoon', 'evening']) {
    const r = src[key];
    const fb = DEFAULT_HISTORICAL_FALLBACK_SHIFT_CONFIG[key];
    const s = Number.isInteger(r?.startMinute) ? r.startMinute : fb.startMinute;
    const e = Number.isInteger(r?.endMinute) ? r.endMinute : fb.endMinute;
    result[key] = e > s ? { startMinute: s, endMinute: e } : { ...fb };
  }
  return result;
}

function overlapMinutes(aStart, aEnd, bStart, bEnd) {
  return Math.max(0, Math.min(aEnd, bEnd) - Math.max(aStart, bStart));
}

/**
 * Conservatively classify a historical attendance session into morning / afternoon / evening.
 * Pure descriptive classification — never mutates timestamps or attaches restrictive shift bounds.
 */
export function classifyHistoricalSessionInterval(session, shiftConfig) {
  if (session && VALID_SHIFTS.has(session.shift)) {
    return { decision: 'already_classified', shift: session.shift, reason: 'existing_shift' };
  }
  const cfg = normalizeShiftConfig(shiftConfig);
  const start = Number.isInteger(session?.startMinute) ? session.startMinute : null;
  const end = Number.isInteger(session?.endMinute) ? session.endMinute : null;

  if (start === null) {
    return { decision: 'ambiguous', shift: null, reason: 'missing_start_minute' };
  }

  if (end !== null && end > start) {
    const overlaps = {
      morning: overlapMinutes(start, end, cfg.morning.startMinute, cfg.morning.endMinute),
      afternoon: overlapMinutes(start, end, cfg.afternoon.startMinute, cfg.afternoon.endMinute),
      evening: overlapMinutes(start, end, cfg.evening.startMinute, cfg.evening.endMinute)
    };
    const positive = Object.entries(overlaps)
      .filter(([, mins]) => mins > 0)
      .sort((a, b) => b[1] - a[1]);

    if (positive.length === 0) {
      return { decision: 'ambiguous', shift: null, reason: 'outside_configured_shift_windows', overlaps };
    }
    if (positive.length === 1) {
      return { decision: 'classified', shift: positive[0][0], reason: 'single_window_overlap', overlaps };
    }
    const [topShift, topMins] = positive[0];
    const [, secondMins] = positive[1];
    // Cross-shift interval: classify only when one shift clearly dominates (>= 30 min and >= 1.5x runner-up)
    if (topMins >= 30 && topMins >= secondMins * 1.5) {
      return { decision: 'classified', shift: topShift, reason: 'dominant_window_overlap', overlaps };
    }
    return { decision: 'ambiguous', shift: null, reason: 'ambiguous_cross_shift_overlap', overlaps };
  }

  // Start-only (incomplete or active) session without endMinute: classify only if start lies strictly inside one window
  const inside = [];
  for (const key of ['morning', 'afternoon', 'evening']) {
    if (start >= cfg[key].startMinute && start < cfg[key].endMinute) {
      inside.push(key);
    }
  }
  if (inside.length === 1) {
    return { decision: 'classified', shift: inside[0], reason: 'start_within_window' };
  }
  return { decision: 'ambiguous', shift: null, reason: 'incomplete_outside_windows' };
}

function loadFinancialSnapshot(db) {
  const sites = db.prepare('SELECT id, deleted_at, payload_json FROM work_sites').all().map((r) => ({
    id: r.id,
    deletedAt: r.deleted_at,
    payload: JSON.parse(r.payload_json)
  }));
  const liveSites = sites.filter((s) => !s.deletedAt);
  const flaggedLegacy = liveSites.find((s) => s.payload?.isLegacyDefault === true);
  const fallbackLegacy = liveSites.find((s) => foldVietnamese(s.payload?.name || s.payload?.normalizedName) === foldVietnamese('Trịnh Xá'));
  const legacyDefaultSiteId = flaggedLegacy?.id || fallbackLegacy?.id || null;

  const rules = db.prepare('SELECT payload_json FROM payroll_rules').all().map((r) => JSON.parse(r.payload_json));
  const sessions = db.prepare('SELECT id, worker_id, work_date, state, deleted_at, payload_json FROM attendance_sessions WHERE deleted_at IS NULL').all();

  const grouped = new Map();
  let totalCompletedMinutes = 0;
  let scheduledSessionCount = 0;
  let activeSessionCount = 0;
  for (const row of sessions) {
    const p = JSON.parse(row.payload_json);
    if (p.state === 'active') activeSessionCount++;
    if (p.scheduledEndMinute != null) scheduledSessionCount++;
    if (p.state !== 'completed' || !Number.isInteger(p.startMinute) || !Number.isInteger(p.endMinute)) continue;
    const mins = Math.max(0, p.endMinute - p.startMinute);
    totalCompletedMinutes += mins;
    const siteKey = p.siteId || legacyDefaultSiteId || '__none__';
    const key = `${p.workerId}|${p.workDate}|${siteKey}`;
    grouped.set(key, (grouped.get(key) || 0) + mins);
  }

  let totalWageVND = 0;
  for (const [key, mins] of grouped.entries()) {
    const [, workDate] = key.split('|');
    const rule = ruleForDate(workDate, rules);
    totalWageVND += dailyWageVND(mins, rule);
  }

  const payments = db.prepare('SELECT payload_json FROM payments').all().map((r) => JSON.parse(r.payload_json));
  let activePaymentCount = 0;
  let activePaymentTotalVND = 0;
  for (const p of payments) {
    if (!p.isVoided && !p.voidedAt && !p.deletedAt) {
      activePaymentCount++;
      activePaymentTotalVND += Number(p.amountVND || 0);
    }
  }

  const openCustodyCount = db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE deleted_at IS NULL AND returned_at IS NULL').get().c;
  const totalCustodyCount = db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE deleted_at IS NULL').get().c;

  return {
    totalNonDeletedSessions: sessions.length,
    totalCompletedMinutes,
    totalWageVND,
    activeSessionCount,
    scheduledSessionCount,
    activePaymentCount,
    activePaymentTotalVND,
    openCustodyCount,
    totalCustodyCount,
    legacyDefaultSiteId
  };
}

export function auditHistoricalShiftClassification(db) {
  const siteMap = new Map();
  for (const row of db.prepare('SELECT id, payload_json FROM work_sites').all()) {
    siteMap.set(row.id, JSON.parse(row.payload_json));
  }

  const baseline = loadFinancialSnapshot(db);
  const rows = db.prepare('SELECT id, revision, work_date, state, payload_json FROM attendance_sessions WHERE deleted_at IS NULL ORDER BY work_date ASC, id ASC').all();

  let alreadyClassifiedCount = 0;
  let jan2MorningPreClassifiedCount = 0;
  let eligibleUnclassifiedCount = 0;
  const classifiedCounts = { morning: 0, afternoon: 0, evening: 0 };
  const ambiguousRecords = [];
  const candidates = [];
  const bySite = {};

  for (const row of rows) {
    const p = JSON.parse(row.payload_json);
    const resolvedSiteId = p.siteId || baseline.legacyDefaultSiteId || '__unscoped__';
    const siteObj = siteMap.get(resolvedSiteId);
    const siteLabel = siteObj?.name || resolvedSiteId;
    if (!bySite[resolvedSiteId]) {
      bySite[resolvedSiteId] = {
        siteId: resolvedSiteId,
        siteName: siteLabel,
        usedSiteShiftConfig: Boolean(siteObj?.shiftConfig),
        alreadyClassified: 0,
        eligibleUnclassified: 0,
        classified: { morning: 0, afternoon: 0, evening: 0 },
        ambiguous: 0
      };
    }

    if (VALID_SHIFTS.has(p.shift)) {
      alreadyClassifiedCount++;
      bySite[resolvedSiteId].alreadyClassified++;
      if (p.workDate === '2027-01-02' && p.shift === 'morning' && p.shiftWindowStartMinute == null) {
        jan2MorningPreClassifiedCount++;
      }
      continue;
    }

    eligibleUnclassifiedCount++;
    bySite[resolvedSiteId].eligibleUnclassified++;
    const res = classifyHistoricalSessionInterval(p, siteObj?.shiftConfig);
    if (res.decision === 'classified') {
      classifiedCounts[res.shift]++;
      bySite[resolvedSiteId].classified[res.shift]++;
      candidates.push({
        id: row.id,
        revision: Number(row.revision),
        payload: p,
        targetShift: res.shift,
        reason: res.reason
      });
    } else {
      bySite[resolvedSiteId].ambiguous++;
      ambiguousRecords.push({
        sessionIdPrefix: row.id.slice(0, 8),
        workDate: p.workDate,
        siteId: resolvedSiteId,
        state: p.state,
        startMinute: p.startMinute ?? null,
        endMinute: p.endMinute ?? null,
        reason: res.reason
      });
    }
  }

  return {
    totalNonDeletedSessions: rows.length,
    alreadyClassifiedCount,
    jan2MorningPreClassifiedCount,
    eligibleUnclassifiedCount,
    willClassifyCount: candidates.length,
    classifiedCounts,
    ambiguousCount: ambiguousRecords.length,
    ambiguousRecords,
    bySite: Object.values(bySite),
    financialBaseline: baseline,
    candidates
  };
}

export function executeHistoricalShiftClassification(db, {
  deviceId = 'system-historical-shift-migration',
  now = new Date()
} = {}) {
  const nowIso = now.toISOString();

  const runTx = db.transaction(() => {
    const auditBefore = auditHistoricalShiftClassification(db);
    const updateStmt = db.prepare(`
      UPDATE attendance_sessions
      SET revision = ?, updated_at = ?, payload_json = ?
      WHERE id = ? AND revision = ?
    `);
    const logStmt = db.prepare(`
      INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
      VALUES ('attendance_session', ?, ?, ?, ?, ?)
    `);

    let updatedCount = 0;
    const appliedCounts = { morning: 0, afternoon: 0, evening: 0 };

    for (const item of auditBefore.candidates) {
      // Pure descriptive classification only: preserve all original timing, UUID, state, equipment, notes, source,
      // and NEVER attach restrictive shiftWindowStartMinute / shiftWindowEndMinute bounds to historical sessions.
      const nextRev = item.revision + 1;
      const updatedPayload = {
        ...item.payload,
        shift: item.targetShift,
        revision: nextRev,
        updatedAt: nowIso
      };
      const changes = updateStmt.run(nextRev, nowIso, JSON.stringify(updatedPayload), item.id, item.revision).changes;
      if (changes !== 1) {
        throw new Error(`Historical shift classification conflict on session ${item.id.slice(0, 8)}`);
      }
      logStmt.run(item.id, nextRev, JSON.stringify({ session: updatedPayload }), deviceId, nowIso);
      updatedCount++;
      appliedCounts[item.targetShift]++;
    }

    const afterFinancial = loadFinancialSnapshot(db);
    if (
      afterFinancial.totalCompletedMinutes !== auditBefore.financialBaseline.totalCompletedMinutes ||
      afterFinancial.totalWageVND !== auditBefore.financialBaseline.totalWageVND ||
      afterFinancial.activePaymentTotalVND !== auditBefore.financialBaseline.activePaymentTotalVND ||
      afterFinancial.openCustodyCount !== auditBefore.financialBaseline.openCustodyCount ||
      afterFinancial.scheduledSessionCount !== auditBefore.financialBaseline.scheduledSessionCount
    ) {
      throw new Error('Historical shift classification violated financial or custody parity invariant');
    }

    return {
      updatedCount,
      appliedCounts,
      eligibleUnclassifiedBefore: auditBefore.eligibleUnclassifiedCount,
      alreadyClassifiedBefore: auditBefore.alreadyClassifiedCount,
      jan2MorningPreClassifiedCount: auditBefore.jan2MorningPreClassifiedCount,
      ambiguousCount: auditBefore.ambiguousCount,
      ambiguousRecords: auditBefore.ambiguousRecords,
      bySite: auditBefore.bySite,
      financialBefore: auditBefore.financialBaseline,
      financialAfter: afterFinancial,
      financialDeltaVND: afterFinancial.totalWageVND - auditBefore.financialBaseline.totalWageVND,
      minutesDelta: afterFinancial.totalCompletedMinutes - auditBefore.financialBaseline.totalCompletedMinutes
    };
  });

  return runTx();
}
