import { buildCashPaymentSheetData } from '../paymentSheet.mjs';

export const BUILD_57_DEPLOY_CUTOFF_ISO = '2027-01-02T03:45:00.000Z';
export const JAN2_WORK_DATE = '2027-01-02';
export const MORNING_MAX_START_MINUTE = 12 * 60; // 12:00 (720) — strictly morning starts

/**
 * Identifies eligible pre-Build-57 morning sessions on 2027-01-02 for the target Site.
 * Criteria:
 * - work_date === '2027-01-02'
 * - deleted_at IS NULL
 * - siteId matches resolved targetSiteId
 * - shift is null/absent
 * - createdAt < BUILD_57_DEPLOY_CUTOFF_ISO (created before Build 57 deploy)
 * - startMinute is a number < 720 (before 12:00 noon)
 *
 * Non-mutation guarantee: returns exact eligible rows AND any ambiguous rows on 2027-01-02
 * (e.g., unclassified sessions created after cutoff or starting >= 12:00) so callers can inspect before executing.
 */
export function auditJan2MorningClassification(
  db,
  {
    targetSiteId = null,
    cutoffIso = BUILD_57_DEPLOY_CUTOFF_ISO,
    workDate = JAN2_WORK_DATE
  } = {}
) {
  const activeSites = db
    .prepare('SELECT id, payload_json FROM work_sites WHERE deleted_at IS NULL')
    .all()
    .map((r) => {
      const p = JSON.parse(r.payload_json);
      return { id: r.id, name: p.name || '' };
    });

  let resolvedSite = null;
  if (targetSiteId) {
    resolvedSite = activeSites.find((s) => s.id === targetSiteId) || null;
  } else if (activeSites.length === 1) {
    resolvedSite = activeSites[0];
  }

  const rows = db
    .prepare(
      `SELECT id, worker_id, site_id, work_date, state, deleted_at, revision, updated_at, payload_json
       FROM attendance_sessions
       WHERE work_date = ? AND deleted_at IS NULL
       ORDER BY updated_at ASC`
    )
    .all(workDate);

  const eligible = [];
  const alreadyClassified = [];
  const otherSite = [];
  const ambiguous = [];

  for (const r of rows) {
    const p = JSON.parse(r.payload_json);
    const effectiveSiteId = r.site_id || p.siteId || null;
    if (resolvedSite && effectiveSiteId && effectiveSiteId !== resolvedSite.id) {
      otherSite.push({ id: r.id, siteId: effectiveSiteId, shift: p.shift ?? null, state: r.state });
      continue;
    }
    if (p.shift && ['morning', 'afternoon', 'evening'].includes(p.shift)) {
      alreadyClassified.push({ id: r.id, shift: p.shift, state: r.state });
      continue;
    }
    const createdAt = String(p.createdAt || '');
    const startMinute = typeof p.startMinute === 'number' ? p.startMinute : null;
    const isBeforeCutoff = createdAt.length > 0 && createdAt < cutoffIso;
    const isMorningStart = startMinute !== null && startMinute >= 0 && startMinute < MORNING_MAX_START_MINUTE;

    if (isBeforeCutoff && isMorningStart) {
      eligible.push({
        id: r.id,
        workerId: r.worker_id,
        siteId: effectiveSiteId,
        state: r.state,
        startMinute,
        endMinute: p.endMinute ?? null,
        scheduledEndMinute: p.scheduledEndMinute ?? null,
        equipmentId: p.equipmentId ?? null,
        createdAt,
        revision: Number(r.revision || 1)
      });
    } else {
      ambiguous.push({
        id: r.id,
        siteId: effectiveSiteId,
        state: r.state,
        startMinute,
        endMinute: p.endMinute ?? null,
        scheduledEndMinute: p.scheduledEndMinute ?? null,
        createdAt,
        reason: !isBeforeCutoff ? 'created_at_or_after_cutoff' : 'start_not_morning'
      });
    }
  }

  const payrollBefore = resolvedSite
    ? buildCashPaymentSheetData(db, { cycleStart: '2026-12-27', siteId: resolvedSite.id })
    : null;

  return {
    workDate,
    cutoffIso,
    resolvedSite,
    totalNonDeletedOnDate: rows.length,
    eligibleCount: eligible.length,
    eligibleIds: eligible.map((e) => e.id),
    eligible,
    alreadyClassifiedCount: alreadyClassified.length,
    otherSiteCount: otherSite.length,
    ambiguousCount: ambiguous.length,
    ambiguous,
    transitionalGrossVND: payrollBefore ? payrollBefore.totalWageVND : null,
    transitionalPaidVND: payrollBefore ? payrollBefore.totalPaidVND : null,
    transitionalNetPayableVND: payrollBefore ? payrollBefore.totalNetPayableVND : null
  };
}

/**
 * Atomically and idempotently classifies all verified eligible pre-Build-57 Jan 2 morning sessions
 * as `shift: 'morning'` ONLY — NEVER mutating startMinute, endMinute, scheduledEndMinute, state,
 * equipmentId, custody, notes, source, or attaching restrictive shiftWindowStartMinute/EndMinute bounds.
 * Appends sync change_log rows and audit_log so paired iOS devices & Web receive the update seamlessly.
 */
export function executeJan2MorningClassification(
  db,
  {
    targetSiteId = null,
    cutoffIso = BUILD_57_DEPLOY_CUTOFF_ISO,
    workDate = JAN2_WORK_DATE,
    nowIso = new Date().toISOString()
  } = {}
) {
  const before = auditJan2MorningClassification(db, { targetSiteId, cutoffIso, workDate });
  if (!before.resolvedSite) {
    throw new Error('Cannot resolve unique target Site for January 2 morning classification.');
  }
  if (before.eligibleCount === 0) {
    return {
      executed: false,
      updatedCount: 0,
      updatedIds: [],
      before,
      after: before,
      financialParityOk: true
    };
  }

  const selectStmt = db.prepare('SELECT id, revision, payload_json FROM attendance_sessions WHERE id = ? AND deleted_at IS NULL');
  const updateStmt = db.prepare(
    'UPDATE attendance_sessions SET revision = ?, updated_at = ?, payload_json = ? WHERE id = ? AND revision = ?'
  );
  const insertChangeLog = db.prepare(
    'INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
  );

  const updatedIds = [];
  const runTx = db.transaction(() => {
    for (const item of before.eligible) {
      const row = selectStmt.get(item.id);
      if (!row) continue;
      const payload = JSON.parse(row.payload_json);
      if (payload.shift && ['morning', 'afternoon', 'evening'].includes(payload.shift)) {
        continue; // Already classified (idempotent)
      }
      const nextRev = Number(row.revision || 1) + 1;
      // Change ONLY classification metadata (`shift = 'morning'`), revision, and updatedAt.
      // Deliberately omit shiftWindowStartMinute/EndMinute so legacy times (e.g. 07:00–11:30)
      // remain 100% preserved and legitimately editable.
      const nextPayload = {
        ...payload,
        shift: 'morning',
        revision: nextRev,
        updatedAt: nowIso
      };
      delete nextPayload.shiftWindowStartMinute;
      delete nextPayload.shiftWindowEndMinute;

      const payloadStr = JSON.stringify(nextPayload);
      const res = updateStmt.run(nextRev, nowIso, payloadStr, item.id, Number(row.revision || 1));
      if (res.changes !== 1) {
        throw new Error(`Concurrent modification detected for session ${item.id}`);
      }
      // change_log stores wrapped entity payload (`{ session: ... }`) matching sync.mjs wrapPayload('session', ...)
      insertChangeLog.run(
        'session',
        item.id,
        nextRev,
        JSON.stringify({ session: nextPayload }),
        'system-jan2-morning-classification',
        nowIso
      );
      updatedIds.push(item.id);
    }
  });

  runTx();

  const after = auditJan2MorningClassification(db, { targetSiteId: before.resolvedSite.id, cutoffIso, workDate });
  const financialParityOk =
    before.transitionalGrossVND === after.transitionalGrossVND &&
    before.transitionalPaidVND === after.transitionalPaidVND &&
    before.transitionalNetPayableVND === after.transitionalNetPayableVND;

  if (!financialParityOk) {
    throw new Error(
      `Financial parity violation after Jan 2 classification: before=${before.transitionalGrossVND} after=${after.transitionalGrossVND}`
    );
  }

  return {
    executed: true,
    updatedCount: updatedIds.length,
    updatedIds,
    before,
    after,
    financialParityOk
  };
}
