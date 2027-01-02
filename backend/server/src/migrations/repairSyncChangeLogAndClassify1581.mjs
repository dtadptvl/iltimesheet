import { dailyWageVND, ruleForDate } from '../payroll.mjs';
import { CANONICAL_SYNC_ENTITIES, appendCanonicalChangeLog } from '../sync.mjs';
import { VALID_SHIFTS } from './classifyHistoricalShifts.mjs';

export const WEB_SYNC_RECONCILE_WINDOW_META_KEY = 'web_sync_reconcile_window';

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

function loadFinancialAndCustodySnapshot(db) {
  const sites = db.prepare('SELECT id, deleted_at, payload_json FROM work_sites').all().map((r) => ({
    id: r.id,
    deletedAt: r.deleted_at,
    payload: JSON.parse(r.payload_json)
  }));
  const liveSites = sites.filter((s) => !s.deletedAt);
  const flaggedLegacy = liveSites.find((s) => s.payload?.isLegacyDefault === true);
  const fallbackLegacy = liveSites.find(
    (s) => foldVietnamese(s.payload?.name || s.payload?.normalizedName) === foldVietnamese('Trịnh Xá')
  );
  const legacyDefaultSiteId = flaggedLegacy?.id || fallbackLegacy?.id || null;

  const rules = db.prepare('SELECT payload_json FROM payroll_rules').all().map((r) => JSON.parse(r.payload_json));
  const sessions = db
    .prepare('SELECT id, worker_id, work_date, state, deleted_at, payload_json FROM attendance_sessions WHERE deleted_at IS NULL')
    .all();

  const grouped = new Map();
  let totalCompletedMinutes = 0;
  let activeSessionCount = 0;
  let scheduledSessionCount = 0;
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
    totalWageVND += dailyWageVND(mins, ruleForDate(workDate, rules));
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

  const openCustodyCount = db
    .prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE deleted_at IS NULL AND returned_at IS NULL')
    .get().c;
  const totalCustodyCount = db
    .prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE deleted_at IS NULL')
    .get().c;

  return {
    totalNonDeletedSessions: sessions.length,
    totalCompletedMinutes,
    totalWageVND,
    activeSessionCount,
    scheduledSessionCount,
    activePaymentCount,
    activePaymentTotalVND,
    openCustodyCount,
    totalCustodyCount
  };
}

/**
 * Reads the persisted Web sync reconciliation window recorded when malformed
 * `attendance_session` change_log rows were repaired in place.
 */
export function getWebSyncReconcileWindow(db) {
  const row = db.prepare('SELECT value FROM meta WHERE key = ?').get(WEB_SYNC_RECONCILE_WINDOW_META_KEY);
  if (!row?.value) return null;
  try {
    const parsed = JSON.parse(row.value);
    if (
      Number.isInteger(parsed?.minRepairedSeq) &&
      Number.isInteger(parsed?.maxRepairedSeq) &&
      Number.isInteger(parsed?.reconcileThroughSeq) &&
      parsed.minRepairedSeq > 0 &&
      parsed.reconcileThroughSeq >= parsed.minRepairedSeq
    ) {
      return parsed;
    }
  } catch {
    // ignore malformed meta entry
  }
  return null;
}

/**
 * Deterministic reconciliation epoch identifier derived from the persisted
 * `web_sync_reconcile_window` metadata. Web clients echo this epoch after
 * successfully applying an authoritative snapshot (or clean post-repair sync)
 * so recovery stays stateless, retryable, and independent per browser tab.
 */
export function buildWebSyncEpoch(reconcileWin) {
  if (!reconcileWin) return null;
  return `repair:${reconcileWin.minRepairedSeq}:${reconcileWin.maxRepairedSeq}:${reconcileWin.reconcileThroughSeq}:${reconcileWin.repairedCount || 0}`;
}

/**
 * Read-only audit of malformed `change_log` entity values.
 */
export function auditMalformedChangeLogEntities(db) {
  const distinctEntities = db
    .prepare('SELECT entity, COUNT(*) AS cnt, MIN(seq) AS minSeq, MAX(seq) AS maxSeq FROM change_log GROUP BY entity ORDER BY entity')
    .all();

  const nonCanonicalEntities = distinctEntities.filter((r) => !CANONICAL_SYNC_ENTITIES.has(r.entity));
  const malformedRows = db
    .prepare("SELECT seq, entity, entity_id, revision, payload_json, device_id, created_at FROM change_log WHERE entity = 'attendance_session' ORDER BY seq ASC")
    .all();

  let validWrappedPayloadCount = 0;
  let invalidWrappedPayloadCount = 0;
  const affectedSessionIds = new Set();
  const deviceIds = new Set();

  for (const row of malformedRows) {
    affectedSessionIds.add(row.entity_id);
    if (row.device_id) deviceIds.add(row.device_id);
    try {
      const parsed = JSON.parse(row.payload_json);
      if (
        parsed &&
        typeof parsed === 'object' &&
        parsed.session &&
        typeof parsed.session === 'object' &&
        parsed.session.id === row.entity_id &&
        typeof parsed.session.workDate === 'string' &&
        Number.isInteger(parsed.session.revision)
      ) {
        validWrappedPayloadCount++;
      } else {
        invalidWrappedPayloadCount++;
      }
    } catch {
      invalidWrappedPayloadCount++;
    }
  }

  const latestSeqRow = db.prepare('SELECT COALESCE(MAX(seq), 0) AS latestSeq FROM change_log').get();

  return {
    malformedCount: malformedRows.length,
    minSeq: malformedRows.length > 0 ? Number(malformedRows[0].seq) : null,
    maxSeq: malformedRows.length > 0 ? Number(malformedRows[malformedRows.length - 1].seq) : null,
    affectedUniqueSessionCount: affectedSessionIds.size,
    deviceIds: [...deviceIds],
    validWrappedPayloadCount,
    invalidWrappedPayloadCount,
    otherNonCanonicalEntities: nonCanonicalEntities.filter((r) => r.entity !== 'attendance_session'),
    distinctEntities,
    latestSeq: Number(latestSeqRow?.latestSeq || 0)
  };
}

/**
 * Narrowly scoped, transactional, idempotent in-place repair of malformed
 * `change_log.entity = 'attendance_session'` entries to canonical `'session'`.
 *
 * Preserves exact sequence numbers, entity UUIDs, revisions, wrapped payloads,
 * migration provenance (`device_id`), and timestamps. Never deletes or renumbers rows.
 */
export function repairMalformedChangeLogEntities(db, { now = new Date() } = {}) {
  const nowIso = now.toISOString();

  const runTx = db.transaction(() => {
    const beforeAudit = auditMalformedChangeLogEntities(db);
    const financialBefore = loadFinancialAndCustodySnapshot(db);

    if (beforeAudit.invalidWrappedPayloadCount > 0) {
      throw new Error(
        `Refusing change_log entity repair: ${beforeAudit.invalidWrappedPayloadCount} row(s) have invalid wrapped session payloads`
      );
    }

    if (beforeAudit.malformedCount === 0) {
      return {
        repairedCount: 0,
        minSeq: null,
        maxSeq: null,
        reconcileThroughSeq: beforeAudit.latestSeq,
        alreadyClean: true,
        webReconcileWindow: getWebSyncReconcileWindow(db),
        financialDeltaVND: 0,
        minutesDelta: 0
      };
    }

    const updateRes = db
      .prepare("UPDATE change_log SET entity = 'session' WHERE entity = 'attendance_session'")
      .run();

    if (updateRes.changes !== beforeAudit.malformedCount) {
      throw new Error(
        `Expected to repair ${beforeAudit.malformedCount} change_log rows, updated ${updateRes.changes}`
      );
    }

    // Record the repaired sequence window so already-open Web tabs whose cursor
    // silently skipped `attendance_session` rows reconcile once via authoritative snapshot
    // without forcing full snapshots on native iOS clients.
    const existingWindow = getWebSyncReconcileWindow(db);
    const nextWindow = {
      minRepairedSeq: existingWindow
        ? Math.min(existingWindow.minRepairedSeq, beforeAudit.minSeq)
        : beforeAudit.minSeq,
      maxRepairedSeq: existingWindow
        ? Math.max(existingWindow.maxRepairedSeq, beforeAudit.maxSeq)
        : beforeAudit.maxSeq,
      reconcileThroughSeq: existingWindow
        ? Math.max(existingWindow.reconcileThroughSeq, beforeAudit.latestSeq)
        : beforeAudit.latestSeq,
      repairedCount: (existingWindow?.repairedCount || 0) + updateRes.changes,
      repairedAt: nowIso
    };

    db.prepare(
      'INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value'
    ).run(WEB_SYNC_RECONCILE_WINDOW_META_KEY, JSON.stringify(nextWindow));

    const afterAudit = auditMalformedChangeLogEntities(db);
    if (afterAudit.malformedCount !== 0) {
      throw new Error(`Post-repair verification failed: ${afterAudit.malformedCount} malformed rows remain`);
    }

    const financialAfter = loadFinancialAndCustodySnapshot(db);
    if (
      financialAfter.totalCompletedMinutes !== financialBefore.totalCompletedMinutes ||
      financialAfter.totalWageVND !== financialBefore.totalWageVND ||
      financialAfter.activePaymentTotalVND !== financialBefore.activePaymentTotalVND ||
      financialAfter.openCustodyCount !== financialBefore.openCustodyCount
    ) {
      throw new Error('Change-log entity repair violated financial or custody parity invariant');
    }

    return {
      repairedCount: updateRes.changes,
      minSeq: beforeAudit.minSeq,
      maxSeq: beforeAudit.maxSeq,
      reconcileThroughSeq: nextWindow.reconcileThroughSeq,
      alreadyClean: false,
      webReconcileWindow: nextWindow,
      financialDeltaVND: financialAfter.totalWageVND - financialBefore.totalWageVND,
      minutesDelta: financialAfter.totalCompletedMinutes - financialBefore.totalCompletedMinutes
    };
  });

  return runTx();
}

/**
 * Owner-authorized one-time descriptive shift classification for a single explicitly
 * identified historical session (e.g., `1581B9B3`, 2026-12-28 17:15–18:15 -> `afternoon`).
 *
 * Preserves UUID, workDate, startMinute, endMinute, completed state, worker, Site,
 * equipment identity & custody, notes, source, payable minutes, and wages.
 * Deliberately does NOT attach restrictive shiftWindowStartMinute / shiftWindowEndMinute bounds.
 */
export function classifyAuthorizedHistoricalSession(
  db,
  {
    sessionIdPrefix = '1581B9B3',
    expectedWorkDate = '2026-12-28',
    expectedStartMinute = 1035,
    expectedEndMinute = 1095,
    targetShift = 'afternoon',
    deviceId = 'system-authorized-historical-classification',
    now = new Date()
  } = {}
) {
  if (!VALID_SHIFTS.has(targetShift)) {
    throw new Error(`Invalid targetShift: ${String(targetShift)}`);
  }
  const nowIso = now.toISOString();

  const runTx = db.transaction(() => {
    const financialBefore = loadFinancialAndCustodySnapshot(db);

    const matches = db
      .prepare('SELECT id, revision, work_date, state, deleted_at, payload_json FROM attendance_sessions WHERE id LIKE ? AND deleted_at IS NULL')
      .all(`${sessionIdPrefix}%`);

    if (matches.length !== 1) {
      throw new Error(`Expected exactly 1 non-deleted session matching prefix ${sessionIdPrefix}, found ${matches.length}`);
    }

    const row = matches[0];
    const payload = JSON.parse(row.payload_json);

    if (payload.workDate !== expectedWorkDate) {
      throw new Error(`Session ${row.id} workDate mismatch: expected ${expectedWorkDate}, got ${payload.workDate}`);
    }
    if (payload.startMinute !== expectedStartMinute || payload.endMinute !== expectedEndMinute) {
      throw new Error(
        `Session ${row.id} interval mismatch: expected ${expectedStartMinute}..${expectedEndMinute}, got ${payload.startMinute}..${payload.endMinute}`
      );
    }
    if (payload.state !== 'completed') {
      throw new Error(`Session ${row.id} state mismatch: expected completed, got ${payload.state}`);
    }

    if (payload.shift === targetShift) {
      return {
        updated: false,
        alreadyClassified: true,
        sessionId: row.id,
        revision: Number(row.revision),
        shift: targetShift,
        workDate: payload.workDate,
        startMinute: payload.startMinute,
        endMinute: payload.endMinute,
        durationMinutes: payload.endMinute - payload.startMinute,
        shiftWindowStartMinute: payload.shiftWindowStartMinute ?? null,
        shiftWindowEndMinute: payload.shiftWindowEndMinute ?? null,
        changeLogSeq: null,
        financialDeltaVND: 0,
        minutesDelta: 0
      };
    }

    if (payload.shift != null && payload.shift !== '') {
      throw new Error(`Session ${row.id} already has differing shift '${payload.shift}'`);
    }

    const currentRev = Number(row.revision);
    const nextRev = currentRev + 1;
    const updatedPayload = {
      ...payload,
      shift: targetShift,
      revision: nextRev,
      updatedAt: nowIso
    };
    // Explicitly omit restrictive shift-window bounds so 17:15-18:15 remains valid & unmodified.
    delete updatedPayload.shiftWindowStartMinute;
    delete updatedPayload.shiftWindowEndMinute;

    const updateRes = db
      .prepare('UPDATE attendance_sessions SET revision = ?, updated_at = ?, payload_json = ? WHERE id = ? AND revision = ?')
      .run(nextRev, nowIso, JSON.stringify(updatedPayload), row.id, currentRev);

    if (updateRes.changes !== 1) {
      throw new Error(`Concurrent modification detected while classifying session ${row.id}`);
    }

    const logInfo = appendCanonicalChangeLog(db, {
      entity: 'session',
      entityId: row.id,
      revision: nextRev,
      payload: { session: updatedPayload },
      deviceId,
      createdAt: nowIso
    });

    const financialAfter = loadFinancialAndCustodySnapshot(db);
    if (
      financialAfter.totalCompletedMinutes !== financialBefore.totalCompletedMinutes ||
      financialAfter.totalWageVND !== financialBefore.totalWageVND ||
      financialAfter.activePaymentTotalVND !== financialBefore.activePaymentTotalVND ||
      financialAfter.openCustodyCount !== financialBefore.openCustodyCount ||
      financialAfter.scheduledSessionCount !== financialBefore.scheduledSessionCount
    ) {
      throw new Error('Authorized historical shift classification violated financial or custody parity invariant');
    }

    return {
      updated: true,
      alreadyClassified: false,
      sessionId: row.id,
      revision: nextRev,
      shift: targetShift,
      workDate: updatedPayload.workDate,
      startMinute: updatedPayload.startMinute,
      endMinute: updatedPayload.endMinute,
      durationMinutes: updatedPayload.endMinute - updatedPayload.startMinute,
      shiftWindowStartMinute: null,
      shiftWindowEndMinute: null,
      changeLogSeq: Number(logInfo.lastInsertRowid),
      financialDeltaVND: financialAfter.totalWageVND - financialBefore.totalWageVND,
      minutesDelta: financialAfter.totalCompletedMinutes - financialBefore.totalCompletedMinutes
    };
  });

  return runTx();
}
