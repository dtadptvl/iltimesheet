import crypto from 'node:crypto';
import { getLatestSeq, normalizeEquipmentCode, normalizeWorkerCCCD, isValidWorkerCCCD } from './db.mjs';
import {
  addDaysISO,
  computeOldestDayFirstAllocations,
  cycleEndISO,
  UNIVERSAL_ROUNDING_STEP_VND,
  V1_PAYROLL_RULE,
  V2_PAYROLL_RULE
} from './payroll.mjs';

export const DEFAULT_SITE_SHIFT_CONFIG = Object.freeze({
  morning: Object.freeze({ startMinute: 420, endMinute: 660 }),    // 07:00–11:00
  afternoon: Object.freeze({ startMinute: 780, endMinute: 1020 }), // 13:00–17:00
  evening: Object.freeze({ startMinute: 1080, endMinute: 1320 })   // 18:00–22:00
});

const SHIFT_DISPLAY_VN = Object.freeze({
  morning: 'Ca sáng',
  afternoon: 'Ca chiều',
  evening: 'Ca tối'
});

const VALID_WORK_SHIFTS = new Set(['morning', 'afternoon', 'evening']);

/**
 * Authoritative synchronization entity names matching Swift `SyncMutationEntity`
 * (`DomainModels.swift`) and Web `applyPullToDataset` (`web/src/core/api.ts`).
 */
export const CANONICAL_SYNC_ENTITIES = Object.freeze(
  new Set([
    'worker',
    'equipment',
    'equipmentAssignment',
    'workSite',
    'session',
    'payment',
    'payrollRule',
    'shiftSchedule'
  ])
);

/**
 * Appends a canonical `change_log` entry, rejecting any non-canonical entity name
 * (e.g. `'attendance_session'`) so migrations and sync handlers cannot violate the
 * Swift/Web wire contract.
 */
export function appendCanonicalChangeLog(db, { entity, entityId, revision, payload, deviceId, createdAt }) {
  if (!CANONICAL_SYNC_ENTITIES.has(entity)) {
    throw new Error(`Invalid canonical sync entity: ${String(entity)}`);
  }
  const payloadStr = typeof payload === 'string' ? payload : JSON.stringify(payload);
  return db
    .prepare(
      'INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
    )
    .run(entity, entityId, revision, payloadStr, deviceId, createdAt);
}

export function validateAndNormalizeShiftConfig(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, error: 'Cấu hình giờ làm việc theo ca không hợp lệ' };
  }
  const normalized = {};
  for (const key of ['morning', 'afternoon', 'evening']) {
    const entry = raw[key];
    if (!entry || typeof entry !== 'object') {
      return { ok: false, error: `Thiếu khung giờ cho ${SHIFT_DISPLAY_VN[key]}` };
    }
    const s = entry.startMinute;
    const e = entry.endMinute;
    if (
      typeof s !== 'number' || !Number.isInteger(s) || s < 0 || s > 1430 || s % 5 !== 0 ||
      typeof e !== 'number' || !Number.isInteger(e) || e < 5 || e > 1435 || e % 5 !== 0
    ) {
      return { ok: false, error: `Giờ ${SHIFT_DISPLAY_VN[key]} phải là bội số 5 phút trong cùng ngày (00:00–23:55)` };
    }
    if (e <= s) {
      return { ok: false, error: `Giờ kết thúc ${SHIFT_DISPLAY_VN[key]} phải lớn hơn giờ bắt đầu` };
    }
    normalized[key] = { startMinute: s, endMinute: e };
  }
  if (normalized.morning.endMinute > normalized.afternoon.startMinute) {
    return { ok: false, error: 'Khung giờ Ca sáng và Ca chiều không được chồng lấn nhau' };
  }
  if (normalized.afternoon.endMinute > normalized.evening.startMinute) {
    return { ok: false, error: 'Khung giờ Ca chiều và Ca tối không được chồng lấn nhau' };
  }
  return { ok: true, value: normalized };
}

export function resolveSiteShiftConfig(db, siteId) {
  if (siteId) {
    const row = db.prepare('SELECT payload_json FROM work_sites WHERE id = ?').get(siteId);
    if (row) {
      try {
        const parsed = JSON.parse(row.payload_json);
        if (parsed?.shiftConfig) {
          const check = validateAndNormalizeShiftConfig(parsed.shiftConfig);
          if (check.ok) return check.value;
        }
      } catch {
        // fall back to default shift config
      }
    }
  }
  return {
    morning: { ...DEFAULT_SITE_SHIFT_CONFIG.morning },
    afternoon: { ...DEFAULT_SITE_SHIFT_CONFIG.afternoon },
    evening: { ...DEFAULT_SITE_SHIFT_CONFIG.evening }
  };
}

/**
 * Verifies whether `(startMin, endMin)` was a genuinely configured historical shift window for `siteId`
 * based strictly on authoritative server-side `work_sites` / `change_log` history (or the built-in default
 * when the Site predated its first custom shiftConfig edit). Untrusted client-invented windows return false.
 */
function wasHistoricalSiteShiftWindow(db, siteId, shiftKey, startMin, endMin) {
  if (!VALID_WORK_SHIFTS.has(shiftKey) || !Number.isInteger(startMin) || !Number.isInteger(endMin)) {
    return false;
  }
  const matchesDefault =
    DEFAULT_SITE_SHIFT_CONFIG[shiftKey].startMinute === startMin &&
    DEFAULT_SITE_SHIFT_CONFIG[shiftKey].endMinute === endMin;

  if (!siteId) return matchesDefault;

  const historyRows = db
    .prepare("SELECT payload_json FROM change_log WHERE entity = 'workSite' AND entity_id = ? ORDER BY seq ASC")
    .all(siteId);

  let sawAnyExplicitConfig = false;
  for (const row of historyRows) {
    try {
      const wrapped = JSON.parse(row.payload_json);
      const sitePayload = wrapped?.workSite ?? wrapped;
      if (sitePayload?.shiftConfig) {
        sawAnyExplicitConfig = true;
        const check = validateAndNormalizeShiftConfig(sitePayload.shiftConfig);
        if (check.ok) {
          const r = check.value[shiftKey];
          if (r.startMinute === startMin && r.endMinute === endMin) return true;
        }
      } else if (matchesDefault) {
        // Site existed in change_log prior to custom shiftConfig -> default shiftConfig was active!
        return true;
      }
    } catch {
      // ignore malformed log entry
    }
  }

  // If the Site row was seeded directly (e.g., default Trịnh Xá) before any explicit shiftConfig was saved in change_log,
  // or if no custom shiftConfig ever appeared in change_log, DEFAULT_SITE_SHIFT_CONFIG was legitimately active initially.
  if (matchesDefault && (!sawAnyExplicitConfig || historyRows.length === 0)) {
    return true;
  }

  // Also check current site row (covers case where Site was mutated directly in tests/admin without change_log)
  const current = resolveSiteShiftConfig(db, siteId)[shiftKey];
  if (current.startMinute === startMin && current.endMinute === endMin) return true;

  // If Site existed before its first shiftConfig change_log entry (e.g., site created at rev 1 with default config,
  // then edited at rev 2 to custom shiftConfig where only rev 2 is in change_log): check work_sites.revision > historyRows.length
  if (matchesDefault) {
    const siteRow = db.prepare('SELECT revision FROM work_sites WHERE id = ?').get(siteId);
    if (siteRow && Number(siteRow.revision || 1) > historyRows.length) {
      return true;
    }
  }

  return false;
}

const SUPPORTED_RECORD_SOURCES = new Set(['ios_app', 'server', 'xlsx_import', 'google_sheets']);

export function normalizeSessionSource(raw) {
  const s = typeof raw === 'string' ? raw.trim() : '';
  return SUPPORTED_RECORD_SOURCES.has(s) ? s : 'server';
}

function parseStrictWorkDate(raw) {
  if (typeof raw !== 'string') return null;
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(raw);
  if (!m) return null;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const d = Number(m[3]);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  const dt = new Date(Date.UTC(y, mo - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() + 1 !== mo || dt.getUTCDate() !== d) return null;
  return raw;
}

function parseStrictOptionalInteger(raw, min, max) {
  if (raw === null || raw === undefined) return { ok: true, value: null };
  if (typeof raw !== 'number' || !Number.isInteger(raw) || raw < min || raw > max) {
    return { ok: false, value: null };
  }
  return { ok: true, value: raw };
}

function getVietnamNowParts(now = new Date()) {
  const todayISO = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Ho_Chi_Minh' }).format(now);
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Ho_Chi_Minh',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false
  }).formatToParts(now);
  const h = Number(parts.find((p) => p.type === 'hour')?.value ?? '0') % 24;
  const min = Number(parts.find((p) => p.type === 'minute')?.value ?? '0');
  return { todayISO, minuteOfDay: h * 60 + min };
}

/**
 * Maximum authorized payable checkout minute matching iOS & Web:
 * rounds upward to the next 15-minute boundary, with exact HH:45 authorizing up to (HH+1):00.
 * Kept separate from automatic 30-minute UI suggestions so manual checkouts up to ceiling remain valid.
 */
export function maxAuthorizedEndMinute(minuteOfDay) {
  const clamped = Math.max(0, Math.min(1440, Math.floor(minuteOfDay)));
  if (clamped >= 1440) return 1440;
  const rem = clamped % 15;
  let rounded = rem === 0 ? clamped : clamped + (15 - rem);
  if (rem === 0 && clamped % 60 === 45) {
    rounded = clamped + 15;
  }
  return Math.min(1440, rounded);
}

export function suggestedRoundedEndMinute(minuteOfDay) {
  return maxAuthorizedEndMinute(minuteOfDay);
}

/**
 * Universal v2.11.6 automatic attendance-time suggestion using 15-minute intervals with 4-minute
 * forward tolerance (shared across check-in and checkout):
 * :00–:10 -> :00, :11–:25 -> :15, :26–:40 -> :30, :41–:55 -> :45, :56–:59 -> next :00.
 */
export function suggestedAttendanceMinute(minuteOfDay) {
  const clamped = Math.max(0, Math.min(1440, Math.floor(minuteOfDay)));
  if (clamped >= 1440) return 1440;
  return Math.min(Math.floor((clamped + 4) / 15) * 15, 1440);
}

export function suggestedRoundedStartMinute(minuteOfDay) {
  const clamped = Math.max(0, Math.min(1439, Math.floor(minuteOfDay)));
  return Math.min(suggestedAttendanceMinute(clamped), 23 * 60 + 55);
}

export function suggestedCheckoutMinute(minuteOfDay) {
  return suggestedAttendanceMinute(minuteOfDay);
}

function formatClockColon(minute) {
  const m = Math.max(0, Math.min(1440, Math.round(minute)));
  return `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
}

class AtomicRollbackError extends Error {
  constructor(results) {
    super('ATOMIC_ROLLBACK');
    this.results = results;
  }
}

const ENTITY_CONFIG = Object.freeze({
  worker: { table: 'workers', payloadField: 'worker' },
  equipment: { table: 'equipment', payloadField: 'equipment' },
  equipmentAssignment: { table: 'equipment_assignments', payloadField: 'equipmentAssignment' },
  workSite: { table: 'work_sites', payloadField: 'workSite' },
  session: { table: 'attendance_sessions', payloadField: 'session' },
  payment: { table: 'payments', payloadField: 'payment' },
  payrollRule: { table: 'payroll_rules', payloadField: 'payrollRule' },
  shiftSchedule: { table: 'shift_schedules', payloadField: 'shiftSchedule' }
});

function wrapPayload(entity, record) {
  const cfg = ENTITY_CONFIG[entity];
  if (!cfg || !record) return null;
  return { [cfg.payloadField]: record };
}

function unwrapPayload(entity, payload) {
  const cfg = ENTITY_CONFIG[entity];
  if (!cfg || !payload || typeof payload !== 'object') return null;
  return payload[cfg.payloadField] ?? null;
}

function getExistingRow(db, entity, entityId) {
  const cfg = ENTITY_CONFIG[entity];
  return db.prepare(`SELECT revision, payload_json FROM ${cfg.table} WHERE id = ?`).get(entityId);
}

function normalizeOptionalSiteId(raw) {
  if (raw === null || raw === undefined) return null;
  if (typeof raw !== 'string') return '__INVALID__';
  const trimmed = raw.trim();
  return trimmed.length === 0 ? null : trimmed;
}

function getSiteNameById(db, siteId) {
  if (!siteId) return null;
  const row = db.prepare('SELECT payload_json FROM work_sites WHERE id = ?').get(siteId);
  if (!row) return null;
  try {
    return JSON.parse(row.payload_json)?.name || null;
  } catch {
    return null;
  }
}

function foldVietnameseSiteName(raw) {
  return String(raw || '')
    .trim()
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'd')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/\s+/g, ' ');
}

function getSiteState(db, siteId) {
  if (!siteId) return { exists: false, deleted: false, isActive: false, name: null, row: null, payload: null };
  const row = db.prepare('SELECT id, revision, deleted_at, payload_json FROM work_sites WHERE id = ?').get(siteId);
  if (!row) return { exists: false, deleted: false, isActive: false, name: null, row: null, payload: null };
  let payload = null;
  try {
    payload = JSON.parse(row.payload_json);
  } catch {
    payload = null;
  }
  const deleted = Boolean(row.deleted_at || payload?.deletedAt);
  const isActive = !deleted && payload?.isActive !== false;
  return {
    exists: true,
    deleted,
    isActive,
    name: payload?.name || null,
    row,
    payload
  };
}

export function getCanonicalLegacyDefaultSiteId(db) {
  const rows = db.prepare('SELECT id, normalized_name, payload_json FROM work_sites WHERE deleted_at IS NULL ORDER BY rowid ASC').all();
  const liveEntries = [];
  for (const r of rows) {
    let payload = null;
    try { payload = JSON.parse(r.payload_json); } catch { payload = null; }
    if (payload && !payload.deletedAt) {
      liveEntries.push({ row: r, payload });
    }
  }
  // 1. Prefer explicit immutable `isLegacyDefault === true` marker on a non-deleted Site
  const flagged = liveEntries.find((e) => e.payload.isLegacyDefault === true);
  if (flagged) return flagged.row.id;

  // 2. Next check durable `meta['legacy_default_site_id']` (survives rename/archive/restore)
  const metaRow = db.prepare("SELECT value FROM meta WHERE key = 'legacy_default_site_id'").get();
  const metaId = typeof metaRow?.value === 'string' && metaRow.value.trim() ? metaRow.value.trim() : null;
  if (metaId && liveEntries.some((e) => e.row.id === metaId)) {
    return metaId;
  }

  // 3. Fallback to legacy name ONLY when no legacy default Site has been anchored yet
  if (!metaId) {
    const byName = liveEntries.find((e) => foldVietnameseSiteName(e.payload.name || e.row.normalized_name) === 'trinh xa');
    if (byName) return byName.row.id;
  }
  return null;
}

function getSiteUsageStats(db, siteId) {
  const isLegacy = getCanonicalLegacyDefaultSiteId(db) === siteId ? 1 : 0;
  const workersCount = Number(
    db.prepare('SELECT COUNT(*) AS c FROM workers WHERE site_id = ? OR (? = 1 AND site_id IS NULL)').get(siteId, isLegacy)?.c || 0
  );
  const equipmentCount = Number(
    db.prepare('SELECT COUNT(*) AS c FROM equipment WHERE site_id = ? OR (? = 1 AND site_id IS NULL)').get(siteId, isLegacy)?.c || 0
  );
  const sessionsCount = Number(
    db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE site_id = ? OR (? = 1 AND site_id IS NULL)').get(siteId, isLegacy)?.c || 0
  );
  const assignmentsCount = Number(
    db.prepare(`
      SELECT COUNT(*) AS c
      FROM equipment_assignments ea
      LEFT JOIN attendance_sessions s ON s.id = ea.session_id
      LEFT JOIN equipment e ON e.id = ea.equipment_id
      WHERE s.site_id = ? OR e.site_id = ? OR (? = 1 AND s.site_id IS NULL AND e.site_id IS NULL)
    `).get(siteId, siteId, isLegacy)?.c || 0
  );
  const paymentsCount = Number(
    db.prepare(`
      SELECT COUNT(*) AS c
      FROM payments p
      LEFT JOIN workers w ON w.id = p.worker_id
      WHERE w.site_id = ? OR (? = 1 AND w.site_id IS NULL)
    `).get(siteId, isLegacy)?.c || 0
  );
  const activeSessionsCount = Number(
    db.prepare(`
      SELECT COUNT(*) AS c
      FROM attendance_sessions
      WHERE deleted_at IS NULL AND state = 'active' AND (site_id = ? OR (? = 1 AND site_id IS NULL))
    `).get(siteId, isLegacy)?.c || 0
  );
  const activeCustodyCount = Number(
    db.prepare(`
      SELECT COUNT(*) AS c
      FROM equipment_assignments ea
      LEFT JOIN attendance_sessions s ON s.id = ea.session_id
      LEFT JOIN equipment e ON e.id = ea.equipment_id
      WHERE ea.deleted_at IS NULL AND ea.returned_at IS NULL
        AND (s.site_id = ? OR e.site_id = ? OR (? = 1 AND s.site_id IS NULL AND e.site_id IS NULL))
    `).get(siteId, siteId, isLegacy)?.c || 0
  );
  return {
    workersCount,
    equipmentCount,
    sessionsCount,
    assignmentsCount,
    paymentsCount,
    activeSessionsCount,
    activeCustodyCount,
    totalHistoricalRefs: workersCount + equipmentCount + sessionsCount + assignmentsCount + paymentsCount
  };
}

function countOtherActiveOperationalSites(db, excludingSiteId) {
  const rows = db.prepare('SELECT id, payload_json FROM work_sites WHERE deleted_at IS NULL AND id != ?').all(excludingSiteId);
  let count = 0;
  for (const r of rows) {
    try {
      const p = JSON.parse(r.payload_json);
      if (!p.deletedAt && p.isActive !== false) count += 1;
    } catch {
      // ignore malformed
    }
  }
  return count;
}

function upsertEntityRow(db, entity, record, serverRevision) {
  const updated = { ...record, revision: serverRevision };
  const payloadJson = JSON.stringify(updated);
  const nowIso = new Date().toISOString();

  switch (entity) {
    case 'worker': {
      const normalizedCccd = normalizeWorkerCCCD(updated.cccd);
      const normalizedSiteId = normalizeOptionalSiteId(updated.siteId);
      const canonicalSiteId = normalizedSiteId === '__INVALID__' ? null : normalizedSiteId;
      const canonicalWorker = { ...updated, cccd: normalizedCccd, siteId: canonicalSiteId };
      const workerJson = JSON.stringify(canonicalWorker);
      db.prepare(`
        INSERT INTO workers (id, cccd, site_id, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          cccd = excluded.cccd,
          site_id = excluded.site_id,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        canonicalWorker.id,
        normalizedCccd,
        canonicalSiteId,
        serverRevision,
        canonicalWorker.deletedAt ?? null,
        canonicalWorker.updatedAt ?? nowIso,
        workerJson
      );
      return canonicalWorker;
    }

    case 'equipment': {
      const canonicalCode = normalizeEquipmentCode(updated.code || updated.normalizedCode);
      const normalizedSiteId = normalizeOptionalSiteId(updated.siteId);
      const canonicalSiteId = normalizedSiteId === '__INVALID__' ? null : normalizedSiteId;
      const canonicalRecord = { ...updated, code: canonicalCode, normalizedCode: canonicalCode, siteId: canonicalSiteId };
      const canonicalJson = JSON.stringify(canonicalRecord);
      db.prepare(`
        INSERT INTO equipment (id, normalized_code, site_id, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          normalized_code = excluded.normalized_code,
          site_id = excluded.site_id,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        canonicalRecord.id,
        canonicalCode,
        canonicalSiteId,
        serverRevision,
        canonicalRecord.deletedAt ?? null,
        canonicalRecord.updatedAt ?? nowIso,
        canonicalJson
      );
      return canonicalRecord;
    }

    case 'workSite': {
      const canonicalName = String(updated.name || '').trim();
      const canonicalNormalized = foldVietnameseSiteName(canonicalName || updated.normalizedName);
      const { explicitRestore: _stripRestore, ...cleanSiteBase } = updated;
      const canonicalSite = {
        ...cleanSiteBase,
        name: canonicalName,
        normalizedName: canonicalNormalized,
        isActive: updated.deletedAt ? false : updated.isActive !== false,
        ...(updated.isLegacyDefault === true ? { isLegacyDefault: true } : {})
      };
      if (canonicalSite.isLegacyDefault !== true) {
        delete canonicalSite.isLegacyDefault;
      }
      const siteJson = JSON.stringify(canonicalSite);
      db.prepare(`
        INSERT INTO work_sites (id, normalized_name, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          normalized_name = excluded.normalized_name,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        canonicalSite.id,
        canonicalNormalized,
        serverRevision,
        canonicalSite.deletedAt ?? null,
        canonicalSite.updatedAt ?? nowIso,
        siteJson
      );
      if (canonicalSite.isLegacyDefault === true && !canonicalSite.deletedAt) {
        db.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES ('legacy_default_site_id', ?)").run(canonicalSite.id);
      }
      return canonicalSite;
    }

    case 'payrollRule':
      db.prepare(`
        INSERT INTO payroll_rules (id, effective_from, revision, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          effective_from = excluded.effective_from,
          revision = excluded.revision,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        updated.id,
        String(updated.effectiveFrom || '2020-01-01'),
        serverRevision,
        updated.updatedAt ?? nowIso,
        payloadJson
      );
      break;

    case 'shiftSchedule':
      db.prepare(`
        INSERT INTO shift_schedules (id, work_date, evening_start_minute, evening_end_minute, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          work_date = excluded.work_date,
          evening_start_minute = excluded.evening_start_minute,
          evening_end_minute = excluded.evening_end_minute,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        updated.id,
        String(updated.workDate),
        Number(updated.eveningStartMinute),
        Number(updated.eveningEndMinute),
        serverRevision,
        updated.deletedAt ?? null,
        updated.updatedAt ?? nowIso,
        payloadJson
      );
      break;

    case 'session': {
      const canonicalSession = { ...updated, source: normalizeSessionSource(updated.source) };
      const scheduledEndCol =
        canonicalSession.state === 'active' &&
        !canonicalSession.deletedAt &&
        typeof canonicalSession.scheduledEndMinute === 'number' &&
        Number.isInteger(canonicalSession.scheduledEndMinute)
          ? canonicalSession.scheduledEndMinute
          : null;
      const sessionJson = JSON.stringify(canonicalSession);
      db.prepare(`
        INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, scheduled_end_minute, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          worker_id = excluded.worker_id,
          work_date = excluded.work_date,
          state = excluded.state,
          equipment_id = excluded.equipment_id,
          site_id = excluded.site_id,
          scheduled_end_minute = excluded.scheduled_end_minute,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        canonicalSession.id,
        canonicalSession.workerId,
        canonicalSession.workDate,
        canonicalSession.state,
        canonicalSession.equipmentId ?? null,
        canonicalSession.siteId ?? null,
        scheduledEndCol,
        serverRevision,
        canonicalSession.deletedAt ?? null,
        canonicalSession.updatedAt ?? nowIso,
        sessionJson
      );
      return canonicalSession;
    }

    case 'equipmentAssignment':
      db.prepare(`
        INSERT INTO equipment_assignments (id, equipment_id, worker_id, session_id, work_date, returned_at, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          equipment_id = excluded.equipment_id,
          worker_id = excluded.worker_id,
          session_id = excluded.session_id,
          work_date = excluded.work_date,
          returned_at = excluded.returned_at,
          revision = excluded.revision,
          deleted_at = excluded.deleted_at,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        updated.id,
        updated.equipmentId,
        updated.workerId,
        updated.sessionId ?? null,
        updated.workDate,
        updated.returnedAt ?? null,
        serverRevision,
        updated.deletedAt ?? null,
        updated.updatedAt ?? nowIso,
        payloadJson
      );
      break;

    case 'payment':
      db.prepare(`
        INSERT INTO payments (id, worker_id, week_start, idempotency_key, is_voided, revision, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          worker_id = excluded.worker_id,
          week_start = excluded.week_start,
          idempotency_key = excluded.idempotency_key,
          is_voided = excluded.is_voided,
          revision = excluded.revision,
          updated_at = excluded.updated_at,
          payload_json = excluded.payload_json
      `).run(
        updated.id,
        updated.workerId,
        updated.weekStart,
        updated.idempotencyKey || updated.id,
        updated.isVoided ? 1 : 0,
        serverRevision,
        updated.updatedAt ?? nowIso,
        payloadJson
      );
      break;
  }

  return updated;
}

function recordScheduledCheckoutAudit(
  db,
  {
    sessionId,
    workerId,
    siteId = null,
    workDate,
    action,
    scheduledEndMinute = null,
    effectiveEndMinute = null,
    previousScheduledEndMinute = null,
    actualProcessedAt,
    deviceId = null,
    notes = ''
  }
) {
  db.prepare(`
    INSERT INTO scheduled_checkout_audit (
      id, session_id, worker_id, site_id, work_date, action,
      scheduled_end_minute, effective_end_minute, previous_scheduled_end_minute,
      actual_processed_at, device_id, notes
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `).run(
    crypto.randomUUID(),
    sessionId,
    workerId,
    siteId ?? null,
    workDate,
    action,
    scheduledEndMinute ?? null,
    effectiveEndMinute ?? null,
    previousScheduledEndMinute ?? null,
    actualProcessedAt,
    deviceId ?? null,
    notes || ''
  );
}

/**
 * Autonomously executes all due or overdue authorized scheduled checkouts transactionally & idempotently.
 * - Executes valid overdue prior-day schedules using their EXACT original `scheduledEndMinute`
 *   (NEVER substituting actual processing time and NEVER misclassifying them as incomplete).
 * - Releases ONLY open equipment assignments linked strictly to `session_id = session.id` with
 *   explicit administrative provenance (`releaseReason = 'auto_scheduled_checkout'`).
 * - Appends authoritative `session` and `equipmentAssignment` entries to `change_log` and records
 *   an audit row in `scheduled_checkout_audit` distinguishing authorized endMinute from processing time.
 */
export function executeDueScheduledCheckouts(
  db,
  { now = new Date(), deviceId = 'system-scheduled-checkout' } = {}
) {
  const vnNow = getVietnamNowParts(now);
  const todayISO = vnNow.todayISO;
  const nowMinute = vnNow.minuteOfDay;
  const nowIso = now.toISOString();

  const tx = db.transaction(() => {
    const executedSessions = [];
    const releasedAssignments = [];

    const dueRows = db.prepare(`
      SELECT id, worker_id, work_date, equipment_id, site_id, scheduled_end_minute, revision, payload_json
      FROM attendance_sessions
      WHERE deleted_at IS NULL
        AND state = 'active'
        AND scheduled_end_minute IS NOT NULL
        AND (
          work_date < ?
          OR (work_date = ? AND scheduled_end_minute <= ?)
        )
      ORDER BY work_date ASC, scheduled_end_minute ASC, id ASC
    `).all(todayISO, todayISO, nowMinute);

    for (const row of dueRows) {
      const prev = JSON.parse(row.payload_json);
      const scheduledEnd = Number(row.scheduled_end_minute);
      const startMin = typeof prev.startMinute === 'number' && Number.isInteger(prev.startMinute) ? prev.startMinute : null;

      // Safety guard: never fabricate completion for malformed start/end
      if (startMin === null || !Number.isInteger(scheduledEnd) || scheduledEnd <= startMin || scheduledEnd > 1435) {
        const nextRev = Number(row.revision) + 1;
        const cleared = {
          ...prev,
          scheduledEndMinute: null,
          scheduledCheckoutAt: null,
          updatedAt: nowIso,
          revision: nextRev
        };
        const saved = upsertEntityRow(db, 'session', cleared, nextRev);
        db.prepare(`
          INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
        `).run('session', saved.id, nextRev, JSON.stringify(wrapPayload('session', saved)), deviceId, nowIso);
        continue;
      }

      const isOverdue = String(row.work_date) < todayISO || (String(row.work_date) === todayISO && nowMinute > scheduledEnd);
      const nextRev = Number(row.revision) + 1;
      const updatedSession = {
        ...prev,
        id: prev.id ?? row.id,
        workerId: prev.workerId ?? row.worker_id,
        workDate: prev.workDate ?? row.work_date,
        equipmentId: prev.equipmentId !== undefined ? prev.equipmentId : (row.equipment_id ?? null),
        siteId: prev.siteId !== undefined ? prev.siteId : (row.site_id ?? null),
        startMinute: startMin,
        endMinute: scheduledEnd,
        state: 'completed',
        scheduledEndMinute: null,
        scheduledCheckoutAt: prev.scheduledCheckoutAt ?? null,
        scheduledCheckoutExecutedAt: nowIso,
        updatedAt: nowIso,
        revision: nextRev
      };
      const saved = upsertEntityRow(db, 'session', updatedSession, nextRev);
      db.prepare(`
        INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
      `).run('session', saved.id, nextRev, JSON.stringify(wrapPayload('session', saved)), deviceId, nowIso);

      recordScheduledCheckoutAudit(db, {
        sessionId: saved.id,
        workerId: saved.workerId,
        siteId: saved.siteId ?? null,
        workDate: saved.workDate,
        action: isOverdue ? 'executed_overdue' : 'executed',
        scheduledEndMinute: scheduledEnd,
        effectiveEndMinute: scheduledEnd,
        previousScheduledEndMinute: scheduledEnd,
        actualProcessedAt: nowIso,
        deviceId,
        notes: isOverdue
          ? `Tự động chốt giờ ra quá hạn theo lịch ${formatClockColon(scheduledEnd)} (xử lý lúc ${formatClockColon(nowMinute)} ngày ${todayISO})`
          : `Tự động chốt giờ ra theo lịch ${formatClockColon(scheduledEnd)}`
      });

      executedSessions.push({
        id: saved.id,
        workerId: saved.workerId,
        workDate: saved.workDate,
        startMinute: startMin,
        endMinute: scheduledEnd,
        equipmentId: saved.equipmentId ?? null,
        siteId: saved.siteId ?? null,
        previousRevision: Number(row.revision),
        newRevision: nextRev,
        isOverdue
      });

      // Release ONLY open equipment custody strictly belonging to this exact sessionId
      const openLinked = db.prepare(`
        SELECT id, equipment_id, worker_id, session_id, work_date, revision, payload_json
        FROM equipment_assignments
        WHERE deleted_at IS NULL AND returned_at IS NULL AND session_id = ?
      `).all(saved.id);

      for (const aRow of openLinked) {
        const aPrev = JSON.parse(aRow.payload_json);
        const aNextRev = Number(aRow.revision) + 1;
        const adminNote = `Tự động giải phóng máy theo lịch ra ca lúc ${formatClockColon(scheduledEnd)} (xử lý lúc ${formatClockColon(nowMinute)})`;
        const updatedAssign = {
          ...aPrev,
          id: aPrev.id ?? aRow.id,
          equipmentId: aPrev.equipmentId ?? aRow.equipment_id,
          workerId: aPrev.workerId ?? aRow.worker_id,
          sessionId: aPrev.sessionId !== undefined ? aPrev.sessionId : (aRow.session_id ?? null),
          workDate: aPrev.workDate ?? aRow.work_date,
          returnedAt: nowIso,
          releaseReason: 'auto_scheduled_checkout',
          notes: aPrev.notes && String(aPrev.notes).trim() ? `${aPrev.notes} · ${adminNote}` : adminNote,
          updatedAt: nowIso,
          revision: aNextRev
        };
        const savedAssign = upsertEntityRow(db, 'equipmentAssignment', updatedAssign, aNextRev);
        db.prepare(`
          INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
        `).run('equipmentAssignment', savedAssign.id, aNextRev, JSON.stringify(wrapPayload('equipmentAssignment', savedAssign)), deviceId, nowIso);

        releasedAssignments.push({
          id: savedAssign.id,
          equipmentId: savedAssign.equipmentId,
          sessionId: savedAssign.sessionId ?? null,
          workDate: savedAssign.workDate,
          releaseReason: 'auto_scheduled_checkout'
        });
      }
    }

    return {
      todayISO,
      nowMinute,
      executedSessions,
      releasedAssignments,
      didMutate: executedSessions.length > 0 || releasedAssignments.length > 0,
      latestSeq: getLatestSeq(db)
    };
  });

  return tx();
}

const AUTO_DAY_ROLLOVER_VALIDATION_ISSUE = 'Chưa chốt giờ ra (tự động chuyển khi qua ngày)';
const AUTO_DAY_ROLLOVER_ACTOR_IDS = new Set([
  'system-day-rollover',
  'system-scheduled-checkout',
  'system-startup-reconcile'
]);

function parseChangeLogEntityPayload(payloadJson, entityKey) {
  if (typeof payloadJson !== 'string' || !payloadJson) return null;
  try {
    const parsed = JSON.parse(payloadJson);
    return parsed && typeof parsed === 'object' ? (parsed[entityKey] ?? null) : null;
  } catch {
    return null;
  }
}

function isAutomaticDayRolloverSessionProvenance(db, entityId, expectedBase, currentRev) {
  if (!(expectedBase > 0 && currentRev === expectedBase + 1)) {
    return { ok: false, rolloverDeviceId: null };
  }
  const postBaseRows = db.prepare(`
    SELECT seq, revision, device_id, payload_json
    FROM change_log
    WHERE entity = 'session' AND entity_id = ? AND revision > ?
    ORDER BY seq ASC
  `).all(entityId, expectedBase);
  if (postBaseRows.length !== 1) {
    return { ok: false, rolloverDeviceId: null };
  }
  const row = postBaseRows[0];
  if (Number(row.revision) !== currentRev || !AUTO_DAY_ROLLOVER_ACTOR_IDS.has(row.device_id)) {
    return { ok: false, rolloverDeviceId: null };
  }
  const logSession = parseChangeLogEntityPayload(row.payload_json, 'session');
  if (
    !logSession ||
    logSession.deletedAt != null ||
    logSession.state !== 'incomplete' ||
    logSession.endMinute !== null ||
    logSession.validationIssue !== AUTO_DAY_ROLLOVER_VALIDATION_ISSUE ||
    logSession.scheduledEndMinute != null ||
    logSession.scheduledCheckoutExecutedAt != null
  ) {
    return { ok: false, rolloverDeviceId: null };
  }
  const baseRow = db.prepare(`
    SELECT payload_json
    FROM change_log
    WHERE entity = 'session' AND entity_id = ? AND revision = ?
    ORDER BY seq DESC
    LIMIT 1
  `).get(entityId, expectedBase);
  if (baseRow) {
    const baseSession = parseChangeLogEntityPayload(baseRow.payload_json, 'session');
    if (
      !baseSession ||
      baseSession.deletedAt != null ||
      baseSession.state !== 'active' ||
      baseSession.endMinute !== null
    ) {
      return { ok: false, rolloverDeviceId: null };
    }
  }
  return { ok: true, rolloverDeviceId: row.device_id };
}

function isAutomaticDayRolloverAssignmentProvenance(db, entityId, expectedBase, currentRev) {
  if (!(expectedBase > 0 && currentRev === expectedBase + 1)) {
    return { ok: false, rolloverDeviceId: null };
  }
  const postBaseRows = db.prepare(`
    SELECT seq, revision, device_id, payload_json
    FROM change_log
    WHERE entity = 'equipmentAssignment' AND entity_id = ? AND revision > ?
    ORDER BY seq ASC
  `).all(entityId, expectedBase);
  if (postBaseRows.length !== 1) {
    return { ok: false, rolloverDeviceId: null };
  }
  const row = postBaseRows[0];
  if (Number(row.revision) !== currentRev || !AUTO_DAY_ROLLOVER_ACTOR_IDS.has(row.device_id)) {
    return { ok: false, rolloverDeviceId: null };
  }
  const logAssign = parseChangeLogEntityPayload(row.payload_json, 'equipmentAssignment');
  if (
    !logAssign ||
    logAssign.deletedAt != null ||
    logAssign.returnedAt == null ||
    logAssign.releaseReason !== 'auto_day_rollover'
  ) {
    return { ok: false, rolloverDeviceId: null };
  }
  const baseRow = db.prepare(`
    SELECT payload_json
    FROM change_log
    WHERE entity = 'equipmentAssignment' AND entity_id = ? AND revision = ?
    ORDER BY seq DESC
    LIMIT 1
  `).get(entityId, expectedBase);
  if (baseRow) {
    const baseAssign = parseChangeLogEntityPayload(baseRow.payload_json, 'equipmentAssignment');
    if (!baseAssign || baseAssign.deletedAt != null || baseAssign.returnedAt != null) {
      return { ok: false, rolloverDeviceId: null };
    }
  }
  return { ok: true, rolloverDeviceId: row.device_id };
}

export function reconcileStalePreviousDayActiveSessions(
  db,
  { now = new Date(), deviceId = 'system-day-rollover' } = {}
) {
  // STEP 0 (MANDATORY DAY-ROLLOVER ORDERING): Execute valid due/overdue scheduled checkouts FIRST
  // using their exact authorized scheduledEndMinute BEFORE rolling over unscheduled prior-day sessions!
  const scheduledResult = executeDueScheduledCheckouts(db, {
    now,
    deviceId: 'system-scheduled-checkout'
  });

  const vnNow = getVietnamNowParts(now);
  const todayISO = vnNow.todayISO;
  const nowIso = now.toISOString();

  const tx = db.transaction(() => {
    const transitionedSessions = [];
    const releasedAssignments = [];
    const orphanedAssignments = [];

    // 1. Find all remaining non-deleted unscheduled .active sessions from any calendar date strictly before todayVN
    const staleSessions = db.prepare(`
      SELECT id, worker_id, work_date, equipment_id, site_id, revision, payload_json
      FROM attendance_sessions
      WHERE deleted_at IS NULL AND state = 'active' AND work_date < ?
      ORDER BY work_date ASC, id ASC
    `).all(todayISO);

    for (const row of staleSessions) {
      const prev = JSON.parse(row.payload_json);
      const nextRev = Number(row.revision) + 1;
      const updatedSession = {
        ...prev,
        id: prev.id ?? row.id,
        workerId: prev.workerId ?? row.worker_id,
        workDate: prev.workDate ?? row.work_date,
        equipmentId: prev.equipmentId !== undefined ? prev.equipmentId : (row.equipment_id ?? null),
        siteId: prev.siteId !== undefined ? prev.siteId : (row.site_id ?? null),
        state: 'incomplete',
        endMinute: null,
        validationIssue: AUTO_DAY_ROLLOVER_VALIDATION_ISSUE,
        updatedAt: nowIso,
        revision: nextRev
      };
      const saved = upsertEntityRow(db, 'session', updatedSession, nextRev);
      const wrapped = wrapPayload('session', saved);
      db.prepare(`
        INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
      `).run('session', saved.id, nextRev, JSON.stringify(wrapped), deviceId, nowIso);

      transitionedSessions.push({
        id: saved.id,
        workerId: saved.workerId,
        workDate: saved.workDate,
        startMinute: saved.startMinute,
        equipmentId: saved.equipmentId ?? null,
        siteId: saved.siteId ?? null,
        previousRevision: Number(row.revision),
        newRevision: nextRev
      });

      // Release open custody locks attached to this stale session with explicit administrative provenance
      const openLinked = db.prepare(`
        SELECT id, equipment_id, worker_id, session_id, work_date, revision, payload_json
        FROM equipment_assignments
        WHERE deleted_at IS NULL AND returned_at IS NULL AND session_id = ?
      `).all(saved.id);

      for (const aRow of openLinked) {
        const aPrev = JSON.parse(aRow.payload_json);
        const aNextRev = Number(aRow.revision) + 1;
        const adminNote = 'Tự động giải phóng khóa máy qua ngày (chưa chốt giờ ra)';
        const updatedAssign = {
          ...aPrev,
          id: aPrev.id ?? aRow.id,
          equipmentId: aPrev.equipmentId ?? aRow.equipment_id,
          workerId: aPrev.workerId ?? aRow.worker_id,
          sessionId: aPrev.sessionId !== undefined ? aPrev.sessionId : (aRow.session_id ?? null),
          workDate: aPrev.workDate ?? aRow.work_date,
          returnedAt: nowIso,
          releaseReason: 'auto_day_rollover',
          notes: aPrev.notes && String(aPrev.notes).trim() ? `${aPrev.notes} · ${adminNote}` : adminNote,
          updatedAt: nowIso,
          revision: aNextRev
        };
        const savedAssign = upsertEntityRow(db, 'equipmentAssignment', updatedAssign, aNextRev);
        const wrappedAssign = wrapPayload('equipmentAssignment', savedAssign);
        db.prepare(`
          INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
        `).run('equipmentAssignment', savedAssign.id, aNextRev, JSON.stringify(wrappedAssign), deviceId, nowIso);

        releasedAssignments.push({
          id: savedAssign.id,
          equipmentId: savedAssign.equipmentId,
          sessionId: savedAssign.sessionId ?? null,
          workDate: savedAssign.workDate,
          releaseReason: 'auto_day_rollover'
        });
      }
    }

    // 2. Release any remaining open custody assignments that belong to prior dates OR whose parent session is missing/deleted/non-active
    const remainingOpen = db.prepare(`
      SELECT a.id, a.equipment_id, a.worker_id, a.session_id, a.work_date, a.revision, a.payload_json,
             s.state AS session_state, s.deleted_at AS session_deleted_at, s.work_date AS session_work_date
      FROM equipment_assignments a
      LEFT JOIN attendance_sessions s ON s.id = a.session_id
      WHERE a.deleted_at IS NULL AND a.returned_at IS NULL
    `).all();

    for (const aRow of remainingOpen) {
      const isPriorDate = String(aRow.work_date || '') < todayISO || (aRow.session_work_date && String(aRow.session_work_date) < todayISO);
      const isOrphan = !aRow.session_id || aRow.session_deleted_at !== null || aRow.session_state !== 'active';
      if (!isPriorDate && !isOrphan) continue;

      const aPrev = JSON.parse(aRow.payload_json);
      const aNextRev = Number(aRow.revision) + 1;
      const reasonCode = isPriorDate ? 'auto_day_rollover' : 'auto_orphan_release';
      const adminNote = isPriorDate
        ? 'Tự động giải phóng khóa máy qua ngày (chưa chốt giờ ra)'
        : 'Tự động giải phóng khóa máy không còn phiên đang làm tương ứng';
      const updatedAssign = {
        ...aPrev,
        id: aPrev.id ?? aRow.id,
        equipmentId: aPrev.equipmentId ?? aRow.equipment_id,
        workerId: aPrev.workerId ?? aRow.worker_id,
        sessionId: aPrev.sessionId !== undefined ? aPrev.sessionId : (aRow.session_id ?? null),
        workDate: aPrev.workDate ?? aRow.work_date,
        returnedAt: nowIso,
        releaseReason: reasonCode,
        notes: aPrev.notes && String(aPrev.notes).trim() ? `${aPrev.notes} · ${adminNote}` : adminNote,
        updatedAt: nowIso,
        revision: aNextRev
      };
      const savedAssign = upsertEntityRow(db, 'equipmentAssignment', updatedAssign, aNextRev);
      const wrappedAssign = wrapPayload('equipmentAssignment', savedAssign);
      db.prepare(`
        INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
      `).run('equipmentAssignment', savedAssign.id, aNextRev, JSON.stringify(wrappedAssign), deviceId, nowIso);

      const entry = {
        id: savedAssign.id,
        equipmentId: savedAssign.equipmentId,
        sessionId: savedAssign.sessionId ?? null,
        workDate: savedAssign.workDate,
        releaseReason: reasonCode
      };
      releasedAssignments.push(entry);
      if (isOrphan) orphanedAssignments.push(entry);
    }

    return {
      todayISO,
      executedScheduledSessions: scheduledResult.executedSessions,
      transitionedSessions,
      releasedAssignments: [...scheduledResult.releasedAssignments, ...releasedAssignments],
      orphanedAssignments,
      didMutate: scheduledResult.didMutate || transitionedSessions.length > 0 || releasedAssignments.length > 0,
      latestSeq: getLatestSeq(db)
    };
  });

  return tx();
}

/**
 * Applies a batch of client outbox operations with strict per-operation SQLite transactions,
 * idempotency (`applied_operations`), optimistic revision checks, and explicit conflict classification:
 * - `same_record_revision`: same entityId has a newer authoritative revision on server.
 * - `business_rule_cross_record`: a DIFFERENT authoritative record on server violates an invariant
 *   (active equipment occupied, active worker session exists, duplicate payment idempotencyKey).
 *   Never returns the other record's revision as the rejected record's `serverRevision`!
 * - `rejected_local_creation`: local creation failed validation/constraint without an authoritative server counterpart.
 */
export function applyPushOperations(
  db,
  deviceId,
  operations,
  { atomic = false, workerDayBaseline = null, now = new Date(), supportsScheduledCheckout = false, trustedImport = false } = {}
) {
  // Always execute due scheduled checkouts + reconcile stale previous-day active sessions BEFORE validating incoming ops
  reconcileStalePreviousDayActiveSessions(db, { now });

  const vnNow = getVietnamNowParts(now);
  const maxAuthorizedEndToday = suggestedRoundedEndMinute(vnNow.minuteOfDay);

  function executeOneOperation(op) {
    const { operationId, entity, entityId, baseRevision, payload } = op;
    if (!operationId || !entity || !ENTITY_CONFIG[entity] || !entityId) {
      throw new Error(`Invalid sync operation payload for ${entity || 'unknown'}`);
    }

    // 1. Idempotency check: safe retry on lost HTTP response
    const alreadyApplied = db.prepare(`
      SELECT resulting_revision, seq
      FROM applied_operations
      WHERE operation_id = ?
    `).get(operationId);

    if (alreadyApplied) {
      return {
        operationId,
        entity,
        entityId,
        status: 'duplicate',
        conflictKind: null,
        conflictingEntityId: null,
        serverRevision: Number(alreadyApplied.resulting_revision),
        conflictingServerRevision: null,
        seq: Number(alreadyApplied.seq),
        reason: null,
        serverPayload: null
      };
    }

    const existing = getExistingRow(db, entity, entityId);
    const currentRev = existing ? Number(existing.revision) : 0;

    const record = unwrapPayload(entity, payload);
    if (!record || record.id !== entityId) {
      return {
        operationId,
        entity,
        entityId,
        status: 'conflict',
        conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
        conflictingEntityId: existing ? entityId : null,
        serverRevision: currentRev,
        conflictingServerRevision: existing ? currentRev : null,
        seq: null,
        reason: 'Dữ liệu bản ghi không khớp mã định danh',
        serverPayload: existing ? wrapPayload(entity, JSON.parse(existing.payload_json)) : null
      };
    }

    // 2. Optimistic concurrency check (same record) — with safe convergence for:
    //    (a) simultaneous local-offline + autonomous-server execution of the EXACT same scheduled checkout, AND
    //    (b) locally authorized offline scheduled checkout reconciling after automatic server midnight rollover
    //        (ONLY when change_log proves an eligible automatic day rollover — via request, autonomous timer,
    //        or startup reconciliation — was the sole mutation since baseRevision AND strict offline
    //        authorization evidence matches the exact session & workDate).
    const expectedBase = Number(baseRevision ?? 0);
    let reconciledFromAutoRollover = false;
    let verifiedOfflineRolloverAuth = null;
    let verifiedRolloverDeviceId = null;
    if (existing && currentRev !== expectedBase) {
      const existingPayload = JSON.parse(existing.payload_json);
      if (
        entity === 'session' &&
        !existingPayload.deletedAt &&
        !record.deletedAt &&
        existingPayload.state === 'completed' &&
        existingPayload.scheduledCheckoutExecutedAt != null &&
        record.state === 'completed' &&
        record.scheduledCheckoutExecutedAt != null &&
        existingPayload.endMinute === record.endMinute &&
        existingPayload.startMinute === record.startMinute
      ) {
        return {
          operationId,
          entity,
          entityId,
          status: 'duplicate',
          conflictKind: null,
          conflictingEntityId: null,
          serverRevision: currentRev,
          conflictingServerRevision: null,
          seq: getLatestSeq(db),
          reason: null,
          serverPayload: wrapPayload(entity, existingPayload)
        };
      }

      // Check strict automatic-rollover-only reconciliation for a locally authorized offline scheduled checkout:
      if (
        entity === 'session' &&
        supportsScheduledCheckout &&
        expectedBase > 0 &&
        currentRev === expectedBase + 1 &&
        !existingPayload.deletedAt &&
        !record.deletedAt &&
        existingPayload.state === 'incomplete' &&
        existingPayload.endMinute === null &&
        existingPayload.validationIssue === AUTO_DAY_ROLLOVER_VALIDATION_ISSUE &&
        typeof existingPayload.workDate === 'string' &&
        existingPayload.workDate < vnNow.todayISO &&
        record.state === 'completed' &&
        record.workerId === existingPayload.workerId &&
        record.workDate === existingPayload.workDate &&
        record.startMinute === existingPayload.startMinute &&
        (record.equipmentId ?? null) === (existingPayload.equipmentId ?? null) &&
        Number.isInteger(record.endMinute) &&
        typeof existingPayload.startMinute === 'number' &&
        record.endMinute > existingPayload.startMinute &&
        record.endMinute <= 1435 &&
        typeof record.scheduledCheckoutAt === 'string' &&
        record.scheduledCheckoutAt.trim().length > 0 &&
        typeof record.scheduledCheckoutExecutedAt === 'string' &&
        record.scheduledCheckoutExecutedAt.trim().length > 0 &&
        record.offlineScheduledCheckoutAuthorization &&
        typeof record.offlineScheduledCheckoutAuthorization === 'object'
      ) {
        const auth = record.offlineScheduledCheckoutAuthorization;
        const authId = typeof auth.authorizationId === 'string' ? auth.authorizationId.trim() : '';
        const authDate = typeof auth.authorizedAt === 'string' ? new Date(auth.authorizedAt) : null;
        const execDate = new Date(record.scheduledCheckoutExecutedAt);
        const authTimeValid =
          Boolean(authId) &&
          auth.workDate === existingPayload.workDate &&
          auth.scheduledEndMinute === record.endMinute &&
          auth.authorizedAt === record.scheduledCheckoutAt &&
          authDate instanceof Date &&
          !Number.isNaN(authDate.getTime()) &&
          !Number.isNaN(execDate.getTime()) &&
          execDate.getTime() >= authDate.getTime();
        if (authTimeValid) {
          const authVN = getVietnamNowParts(authDate);
          const temporalProofValid =
            authVN.todayISO === existingPayload.workDate &&
            authVN.minuteOfDay >= 0 &&
            authVN.minuteOfDay < record.endMinute;
          if (temporalProofValid) {
            const rolloverCheck = isAutomaticDayRolloverSessionProvenance(db, entityId, expectedBase, currentRev);
            if (rolloverCheck.ok) {
              reconciledFromAutoRollover = true;
              verifiedOfflineRolloverAuth = auth;
              verifiedRolloverDeviceId = rolloverCheck.rolloverDeviceId;
            }
          }
        }
      }

      if (
        !reconciledFromAutoRollover &&
        entity === 'equipmentAssignment' &&
        !existingPayload.deletedAt &&
        !record.deletedAt &&
        existingPayload.returnedAt != null &&
        existingPayload.releaseReason === 'auto_scheduled_checkout' &&
        record.returnedAt != null &&
        record.releaseReason === 'auto_scheduled_checkout'
      ) {
        return {
          operationId,
          entity,
          entityId,
          status: 'duplicate',
          conflictKind: null,
          conflictingEntityId: null,
          serverRevision: currentRev,
          conflictingServerRevision: null,
          seq: getLatestSeq(db),
          reason: null,
          serverPayload: wrapPayload(entity, existingPayload)
        };
      }

      // Companion equipmentAssignment convergence when server already released custody via `auto_day_rollover`
      // and the linked session was reconciled from an authorized offline scheduled checkout:
      // NEVER release twice or reopen custody — preserve server's administrative rollover release record!
      if (
        !reconciledFromAutoRollover &&
        entity === 'equipmentAssignment' &&
        supportsScheduledCheckout &&
        expectedBase > 0 &&
        currentRev === expectedBase + 1 &&
        !existingPayload.deletedAt &&
        !record.deletedAt &&
        existingPayload.returnedAt != null &&
        existingPayload.releaseReason === 'auto_day_rollover' &&
        record.returnedAt != null &&
        record.releaseReason === 'auto_scheduled_checkout' &&
        existingPayload.sessionId === record.sessionId &&
        existingPayload.equipmentId === record.equipmentId &&
        existingPayload.workerId === record.workerId
      ) {
        const assignRolloverCheck = isAutomaticDayRolloverAssignmentProvenance(db, entityId, expectedBase, currentRev);
        const linkedParent = existingPayload.sessionId
          ? db.prepare('SELECT state, deleted_at, payload_json FROM attendance_sessions WHERE id = ?').get(existingPayload.sessionId)
          : null;
        const linkedParentPayload = linkedParent ? JSON.parse(linkedParent.payload_json) : null;
        if (
          assignRolloverCheck.ok &&
          linkedParent &&
          linkedParent.deleted_at === null &&
          linkedParent.state === 'completed' &&
          linkedParentPayload?.scheduledCheckoutExecutedAt != null &&
          (linkedParentPayload?.equipmentId ?? null) === existingPayload.equipmentId
        ) {
          return {
            operationId,
            entity,
            entityId,
            status: 'duplicate',
            conflictKind: null,
            conflictingEntityId: null,
            serverRevision: currentRev,
            conflictingServerRevision: null,
            seq: getLatestSeq(db),
            reason: null,
            serverPayload: wrapPayload(entity, existingPayload)
          };
        }
      }

      if (!reconciledFromAutoRollover) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'same_record_revision',
          conflictingEntityId: entityId,
          serverRevision: currentRev,
          conflictingServerRevision: currentRev,
          seq: null,
          reason: 'Bản ghi trên máy chủ đã thay đổi (lệch phiên bản)',
          serverPayload: wrapPayload(entity, existingPayload)
        };
      }
    }

    // 3. Domain invariant checks before commit (cross-record conflicts & backward compatibility!)
    let effectiveRecord = record;

    if (entity === 'workSite') {
      const existingPayload = existing ? JSON.parse(existing.payload_json) : null;
      const rejectSite = (reason, conflictKind = null, conflictingId = null, conflictingRev = null, conflictingPayload = null) => ({
        operationId,
        entity,
        entityId,
        status: 'conflict',
        conflictKind: conflictKind || (existing ? 'same_record_revision' : 'rejected_local_creation'),
        conflictingEntityId: conflictingId ?? (existing ? entityId : null),
        serverRevision: currentRev,
        conflictingServerRevision: conflictingRev ?? (existing ? currentRev : null),
        seq: null,
        reason,
        serverPayload: conflictingPayload
          ? wrapPayload('workSite', conflictingPayload)
          : (existingPayload ? wrapPayload('workSite', existingPayload) : null)
      });

      const trimmedName = typeof record.name === 'string' ? record.name.trim() : '';
      if (!trimmedName || trimmedName.includes(',') || trimmedName.includes(';')) {
        return rejectSite('Tên Site không hợp lệ (không được trống hoặc chứa dấu phẩy/chấm phẩy)');
      }
      const normalizedName = foldVietnameseSiteName(trimmedName);
      if (!normalizedName) {
        return rejectSite('Tên Site không được để trống');
      }

      const incomingDeleted = Boolean(record.deletedAt);
      const incomingActive = incomingDeleted ? false : record.isActive !== false;
      const explicitRestore = record.explicitRestore === true;

      // Never allow stale offline mutations to resurrect a deleted Site tombstone
      if (existingPayload && existingPayload.deletedAt && !incomingDeleted) {
        return rejectSite(
          'Site này đã bị xóa trên máy chủ và không thể khôi phục từ dữ liệu cũ',
          'business_rule_cross_record',
          entityId,
          currentRev,
          existingPayload
        );
      }

      // Prevent stale updates or conflict retries from implicitly reactivating an archived Site:
      // restoration MUST be an intentional operator action carrying `explicitRestore: true`.
      if (existingPayload && !existingPayload.deletedAt && existingPayload.isActive === false && incomingActive && !explicitRestore) {
        return rejectSite(
          `Site "${existingPayload.name || trimmedName}" đã được lưu trữ trên máy chủ. Không thể tự kích hoạt lại từ bản chỉnh sửa cũ — hãy dùng chức năng Khôi phục Site.`,
          'business_rule_cross_record',
          entityId,
          currentRev,
          existingPayload
        );
      }

      // Enforce unique Site name among non-deleted Sites (including archived Sites)
      if (!incomingDeleted) {
        const otherSites = db.prepare('SELECT id, revision, normalized_name, payload_json FROM work_sites WHERE deleted_at IS NULL AND id != ?').all(entityId);
        for (const other of otherSites) {
          let otherPayload = null;
          try { otherPayload = JSON.parse(other.payload_json); } catch { otherPayload = null; }
          const otherFolded = foldVietnameseSiteName(otherPayload?.name || other.normalized_name);
          if (otherFolded === normalizedName) {
            return rejectSite(
              `Tên Site "${trimmedName}" đã tồn tại trên máy chủ`,
              'business_rule_cross_record',
              other.id,
              Number(other.revision),
              otherPayload
            );
          }
        }
      }

      // Authoritative deletion rules (strictly empty only; never cascade-delete; never delete last active Site)
      if (incomingDeleted) {
        const usage = getSiteUsageStats(db, entityId);
        if (usage.activeSessionsCount > 0 || usage.activeCustodyCount > 0) {
          return rejectSite(
            'Không thể xóa Site khi còn nhân công đang làm hoặc mã máy đang được giao',
            'business_rule_cross_record',
            entityId,
            currentRev,
            existingPayload
          );
        }
        if (usage.totalHistoricalRefs > 0) {
          return rejectSite(
            'Site đã có dữ liệu lịch sử (nhân công, mã máy, chấm công hoặc trả lương) nên không thể xóa. Hãy lưu trữ Site để bảo toàn dữ liệu.',
            'business_rule_cross_record',
            entityId,
            currentRev,
            existingPayload
          );
        }
        const wasActive = !existingPayload || (!existingPayload.deletedAt && existingPayload.isActive !== false);
        if (wasActive && countOtherActiveOperationalSites(db, entityId) === 0) {
          return rejectSite(
            'Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.',
            'business_rule_cross_record',
            entityId,
            currentRev,
            existingPayload
          );
        }
      } else if (!incomingActive) {
        // Authoritative archival rules (block while active sessions/custody exist; keep >= 1 active operational Site)
        const usage = getSiteUsageStats(db, entityId);
        if (usage.activeSessionsCount > 0 || usage.activeCustodyCount > 0) {
          return rejectSite(
            'Không thể lưu trữ Site khi còn phiên đang làm hoặc mã máy đang được giao. Vui lòng chốt ca và thu hồi máy trước.',
            'business_rule_cross_record',
            entityId,
            currentRev,
            existingPayload
          );
        }
        if (countOtherActiveOperationalSites(db, entityId) === 0) {
          return rejectSite(
            'Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.',
            'business_rule_cross_record',
            entityId,
            currentRev,
            existingPayload
          );
        }
      }

      const anchoredLegacyId = getCanonicalLegacyDefaultSiteId(db);
      const resolvedIsLegacyDefault = existing
        ? (existingPayload?.isLegacyDefault === true || anchoredLegacyId === entityId)
        : (!anchoredLegacyId && normalizedName === 'trinh xa');

      const { explicitRestore: _stripSiteRestore, ...cleanSiteRecord } = record;
      let resolvedShiftConfig = existingPayload?.shiftConfig ?? null;
      if (Object.prototype.hasOwnProperty.call(record, 'shiftConfig')) {
        if (record.shiftConfig === null || record.shiftConfig === undefined) {
          resolvedShiftConfig = existingPayload?.shiftConfig ?? null;
        } else {
          const shiftCheck = validateAndNormalizeShiftConfig(record.shiftConfig);
          if (!shiftCheck.ok) {
            return rejectSite(shiftCheck.error);
          }
          resolvedShiftConfig = shiftCheck.value;
        }
      }

      effectiveRecord = {
        ...cleanSiteRecord,
        name: trimmedName,
        normalizedName,
        isActive: incomingActive,
        ...(resolvedShiftConfig ? { shiftConfig: resolvedShiftConfig } : {}),
        ...(resolvedIsLegacyDefault ? { isLegacyDefault: true } : {})
      };
      if (!resolvedShiftConfig) {
        delete effectiveRecord.shiftConfig;
      }
      if (!resolvedIsLegacyDefault) {
        delete effectiveRecord.isLegacyDefault;
      }
    }

    if (entity === 'worker') {
      const existingPayload = existing ? JSON.parse(existing.payload_json) : null;
      const hasExplicitCccdKey = Object.prototype.hasOwnProperty.call(record, 'cccd');
      if (hasExplicitCccdKey && record.cccd !== null && record.cccd !== undefined && typeof record.cccd !== 'string') {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Số CCCD phải là chuỗi đúng 12 chữ số',
          serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
        };
      }
      // Protect against older clients that omit the `cccd` key silently wiping stored CCCD,
      // while allowing explicit `cccd: null` or `cccd: ""` to intentionally clear CCCD.
      const resolvedCccd = hasExplicitCccdKey
        ? normalizeWorkerCCCD(record.cccd)
        : normalizeWorkerCCCD(existingPayload?.cccd);

      if (resolvedCccd !== null && !isValidWorkerCCCD(resolvedCccd)) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Số CCCD phải gồm đúng 12 chữ số',
          serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
        };
      }

      const hasExplicitBirthYearKey = Object.prototype.hasOwnProperty.call(record, 'birthYear');
      let resolvedBirthYear = existingPayload?.birthYear ?? null;
      if (hasExplicitBirthYearKey) {
        if (record.birthYear === null || record.birthYear === undefined || record.birthYear === '') {
          resolvedBirthYear = null;
        } else {
          if (typeof record.birthYear === 'boolean') {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? entityId : null,
              serverRevision: currentRev,
              conflictingServerRevision: existing ? currentRev : null,
              seq: null,
              reason: 'Năm sinh không hợp lệ',
              serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
            };
          }
          const y = Number(record.birthYear);
          if (!Number.isInteger(y) || y < 1920 || y > 2026) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? entityId : null,
              serverRevision: currentRev,
              conflictingServerRevision: existing ? currentRev : null,
              seq: null,
              reason: 'Năm sinh không hợp lệ',
              serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
            };
          }
          resolvedBirthYear = y;
        }
      }

      // Enforce Site-ownership invariants (D032):
      // 1. Existing assigned workers NEVER lose their authoritative Site due to stale `siteId: null` or omitted key.
      // 2. Existing assigned workers CANNOT be moved to a different Site (independent Site-local identities).
      // 3. Genuinely unassigned legacy workers (`existingSiteId === null`) may receive a valid initial Site assignment.
      const hasExplicitSiteKey = Object.prototype.hasOwnProperty.call(record, 'siteId');
      const rawExistingSiteId = normalizeOptionalSiteId(existingPayload?.siteId);
      const existingSiteId = rawExistingSiteId === '__INVALID__' ? null : rawExistingSiteId;
      const incomingSiteId = hasExplicitSiteKey ? normalizeOptionalSiteId(record.siteId) : null;

      if (hasExplicitSiteKey && incomingSiteId === '__INVALID__') {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Mã Site không hợp lệ',
          serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
        };
      }

      if (existing && existingSiteId !== null && incomingSiteId !== null && incomingSiteId !== existingSiteId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'business_rule_cross_record',
          conflictingEntityId: entityId,
          serverRevision: currentRev,
          conflictingServerRevision: currentRev,
          seq: null,
          reason: 'Không thể thay đổi Site của nhân công đã thuộc một Site cố định',
          serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
        };
      }

      const resolvedSiteId =
        existing && existingSiteId !== null
          ? existingSiteId
          : (hasExplicitSiteKey ? incomingSiteId : null);

      const isRestoringDeletedWorker = Boolean(existingPayload?.deletedAt) && !record.deletedAt;
      const effectiveWorkerSiteId = resolvedSiteId ?? getCanonicalLegacyDefaultSiteId(db);

      if (resolvedSiteId !== null) {
        const siteState = getSiteState(db, resolvedSiteId);
        if (!siteState.exists || siteState.deleted) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Site đích không tồn tại hoặc đã bị xóa trên máy chủ',
            serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
          };
        }
      }

      if ((!existing || isRestoringDeletedWorker) && !record.deletedAt && effectiveWorkerSiteId !== null) {
        const siteState = getSiteState(db, effectiveWorkerSiteId);
        if (!siteState.exists || siteState.deleted) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Site đích không tồn tại hoặc đã bị xóa trên máy chủ',
            serverPayload: existingPayload ? wrapPayload('worker', existingPayload) : null
          };
        }
        if (!siteState.isActive) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: siteState.row.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(siteState.row.revision),
            seq: null,
            reason: `Site "${siteState.name || ''}" đã được lưu trữ trên máy chủ. Hãy khôi phục Site trước khi thêm hoặc khôi phục nhân công.`,
            serverPayload: siteState.payload ? wrapPayload('workSite', siteState.payload) : null
          };
        }
      }

      if (resolvedCccd !== null) {
        const dupByCccd = db.prepare(`
          SELECT id, revision, site_id, payload_json
          FROM workers
          WHERE COALESCE(site_id, '') = COALESCE(?, '') AND cccd = ? AND id != ?
        `).get(resolvedSiteId ?? '', resolvedCccd, entityId);
        if (dupByCccd) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: dupByCccd.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(dupByCccd.revision),
            seq: null,
            reason: `Số CCCD ••••••••${resolvedCccd.slice(-4)} đã thuộc về nhân công khác trong Site này trên máy chủ`,
            serverPayload: wrapPayload('worker', JSON.parse(dupByCccd.payload_json))
          };
        }
      }

      effectiveRecord = { ...record, birthYear: resolvedBirthYear, cccd: resolvedCccd, siteId: resolvedSiteId };
    }

    if (entity === 'equipment') {
      const existingPayload = existing ? JSON.parse(existing.payload_json) : null;
      const canonicalCode = normalizeEquipmentCode(record.code || record.normalizedCode);
      if (!canonicalCode) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Mã máy không được để trống',
          serverPayload: existingPayload ? wrapPayload('equipment', existingPayload) : null
        };
      }

      // Enforce Site-ownership invariants (D032):
      // 1. Existing assigned equipment NEVER loses its authoritative Site due to stale `siteId: null` or omitted key.
      // 2. Existing assigned equipment CANNOT be moved to a different Site (independent Site-local identities).
      // 3. Genuinely unassigned legacy equipment (`existingSiteId === null`) may receive a valid initial Site assignment.
      const hasExplicitSiteKey = Object.prototype.hasOwnProperty.call(record, 'siteId');
      const rawExistingSiteId = normalizeOptionalSiteId(existingPayload?.siteId);
      const existingSiteId = rawExistingSiteId === '__INVALID__' ? null : rawExistingSiteId;
      const incomingSiteId = hasExplicitSiteKey ? normalizeOptionalSiteId(record.siteId) : null;

      if (hasExplicitSiteKey && incomingSiteId === '__INVALID__') {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Mã Site của thiết bị không hợp lệ',
          serverPayload: existingPayload ? wrapPayload('equipment', existingPayload) : null
        };
      }

      if (existing && existingSiteId !== null && incomingSiteId !== null && incomingSiteId !== existingSiteId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'business_rule_cross_record',
          conflictingEntityId: entityId,
          serverRevision: currentRev,
          conflictingServerRevision: currentRev,
          seq: null,
          reason: 'Không thể thay đổi Site của thiết bị đã thuộc một Site cố định',
          serverPayload: existingPayload ? wrapPayload('equipment', existingPayload) : null
        };
      }

      const resolvedSiteId =
        existing && existingSiteId !== null
          ? existingSiteId
          : (hasExplicitSiteKey ? incomingSiteId : null);

      const isRestoringDeletedEquipment = Boolean(existingPayload?.deletedAt) && !record.deletedAt;
      const effectiveEqSiteId = resolvedSiteId ?? getCanonicalLegacyDefaultSiteId(db);

      if (resolvedSiteId !== null) {
        const siteState = getSiteState(db, resolvedSiteId);
        if (!siteState.exists || siteState.deleted) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Site đích không tồn tại hoặc đã bị xóa trên máy chủ',
            serverPayload: existingPayload ? wrapPayload('equipment', existingPayload) : null
          };
        }
      }

      if ((!existing || isRestoringDeletedEquipment) && !record.deletedAt && effectiveEqSiteId !== null) {
        const siteState = getSiteState(db, effectiveEqSiteId);
        if (!siteState.exists || siteState.deleted) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Site đích không tồn tại hoặc đã bị xóa trên máy chủ',
            serverPayload: existingPayload ? wrapPayload('equipment', existingPayload) : null
          };
        }
        if (!siteState.isActive) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: siteState.row.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(siteState.row.revision),
            seq: null,
            reason: `Site "${siteState.name || ''}" đã được lưu trữ trên máy chủ. Hãy khôi phục Site trước khi thêm hoặc khôi phục mã máy.`,
            serverPayload: siteState.payload ? wrapPayload('workSite', siteState.payload) : null
          };
        }
      }

      const existingByCode = db.prepare(`
        SELECT id, revision, site_id, payload_json
        FROM equipment
        WHERE COALESCE(site_id, '') = COALESCE(?, '') AND UPPER(TRIM(normalized_code)) = ? AND id != ?
      `).get(resolvedSiteId ?? '', canonicalCode, entityId);
      if (existingByCode) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'business_rule_cross_record',
          conflictingEntityId: existingByCode.id,
          serverRevision: currentRev,
          conflictingServerRevision: Number(existingByCode.revision),
          seq: null,
          reason: `Mã máy ${canonicalCode} đã tồn tại trong Site này trên máy chủ`,
          serverPayload: wrapPayload('equipment', JSON.parse(existingByCode.payload_json))
        };
      }

      effectiveRecord = { ...record, code: canonicalCode, normalizedCode: canonicalCode, siteId: resolvedSiteId };
    }

    if (entity === 'session') {
      const existingPayload = existing ? JSON.parse(existing.payload_json) : null;
      const rejectSession = (reason) => ({
        operationId,
        entity,
        entityId,
        status: 'conflict',
        conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
        conflictingEntityId: existing ? entityId : null,
        serverRevision: currentRev,
        conflictingServerRevision: existing ? currentRev : null,
        seq: null,
        reason,
        serverPayload: existingPayload ? wrapPayload('session', existingPayload) : null
      });

      // Enforce strict wire-format types unconditionally (including soft-deletes) so stored
      // JSON, change_log entries, and sync responses remain strictly Swift-decodable.
      const workDate = parseStrictWorkDate(record.workDate);
      if (!workDate) {
        return rejectSession('Ngày chấm công không hợp lệ');
      }

      // Older client compatibility protection (v2.11.0):
      // Legacy clients lacking `scheduled_checkout` capability MUST NOT silently erase scheduling metadata,
      // prematurely complete, or undo an active session that currently has an authorized scheduled checkout.
      if (
        existingPayload &&
        !existingPayload.deletedAt &&
        existingPayload.state === 'active' &&
        typeof existingPayload.scheduledEndMinute === 'number' &&
        !supportsScheduledCheckout
      ) {
        return rejectSession(
          `Phiên này đang có lịch tự ra ca lúc ${formatClockColon(existingPayload.scheduledEndMinute)}. Vui lòng cập nhật IL Timesheet lên bản mới nhất để chỉnh sửa, hủy lịch hoặc ra ca.`
        );
      }

      const startParsed = parseStrictOptionalInteger(record.startMinute, 0, 1439);
      if (!startParsed.ok) {
        return rejectSession('Giờ vào không hợp lệ');
      }
      const endParsed = parseStrictOptionalInteger(record.endMinute, 1, 1440);
      if (!endParsed.ok) {
        return rejectSession('Giờ ra không hợp lệ');
      }
      const scheduledEndParsed = parseStrictOptionalInteger(record.scheduledEndMinute, 1, 1435);
      if (!scheduledEndParsed.ok) {
        return rejectSession('Giờ hẹn tự ra ca không hợp lệ (tối đa 23:55 trong ngày)');
      }
      const hasExplicitShiftKey = Object.prototype.hasOwnProperty.call(record, 'shift') && record.shift !== undefined;
      let rawShift = null;
      if (hasExplicitShiftKey) {
        if (record.shift === null) {
          rawShift = null;
        } else if (typeof record.shift === 'string') {
          const trimmedShift = record.shift.trim();
          rawShift = trimmedShift.length === 0 ? null : trimmedShift;
        } else {
          return rejectSession('Ca làm việc không hợp lệ (chỉ hỗ trợ Sáng, Chiều, Tối)');
        }
      }
      if (rawShift !== null && !VALID_WORK_SHIFTS.has(rawShift)) {
        return rejectSession('Ca làm việc không hợp lệ (chỉ hỗ trợ Sáng, Chiều, Tối)');
      }
      const shiftWinStartParsed = parseStrictOptionalInteger(record.shiftWindowStartMinute, 0, 1430);
      const shiftWinEndParsed = parseStrictOptionalInteger(record.shiftWindowEndMinute, 5, 1435);
      if (!shiftWinStartParsed.ok || !shiftWinEndParsed.ok) {
        return rejectSession('Khung giờ ca đính kèm phiên chấm công không hợp lệ');
      }

      const startMin = startParsed.value;
      const endMin = endParsed.value;
      const incomingScheduledEnd =
        !record.deletedAt && record.state === 'active' ? scheduledEndParsed.value : null;
      const incomingScheduledAt =
        incomingScheduledEnd !== null
          ? (typeof record.scheduledCheckoutAt === 'string' && record.scheduledCheckoutAt.trim()
              ? record.scheduledCheckoutAt
              : now.toISOString())
          : (record.state === 'completed' ? (existingPayload?.scheduledCheckoutAt ?? record.scheduledCheckoutAt ?? null) : null);
      const incomingExecutedAt =
        !record.deletedAt && record.state === 'completed' && typeof record.scheduledCheckoutExecutedAt === 'string' && record.scheduledCheckoutExecutedAt.trim()
          ? record.scheduledCheckoutExecutedAt
          : (record.state === 'completed' ? (existingPayload?.scheduledCheckoutExecutedAt ?? null) : null);

      const rawExplicitSite = normalizeOptionalSiteId(record.siteId);
      if (rawExplicitSite === '__INVALID__') {
        return rejectSession('Mã Site của phiên chấm công không hợp lệ');
      }
      const rawExistingSite = normalizeOptionalSiteId(existingPayload?.siteId);
      const existingSessionSiteId = rawExistingSite === '__INVALID__' ? null : rawExistingSite;

      // Transient operator authorizations (v2.6.3 future-start & v2.11.1 offline scheduled rollover):
      // strip unconditionally before persisting to SQLite & change_log.
      const allowFutureStartToday = record.allowFutureStartToday === true;
      const {
        allowFutureStartToday: _stripFutureStart,
        offlineScheduledCheckoutAuthorization: _stripOfflineSchedAuth,
        ...cleanSessionRecord
      } = record;

      effectiveRecord = {
        ...cleanSessionRecord,
        workDate,
        startMinute: startMin,
        endMinute: endMin,
        validationIssue: reconciledFromAutoRollover ? null : cleanSessionRecord.validationIssue,
        scheduledEndMinute: incomingScheduledEnd,
        scheduledCheckoutAt: incomingScheduledAt,
        scheduledCheckoutExecutedAt: incomingExecutedAt,
        // Preserve existing immutable Site ownership even on soft-delete if update omitted/nulled siteId
        siteId: existingPayload && existingSessionSiteId !== null ? existingSessionSiteId : rawExplicitSite,
        source: normalizeSessionSource(record.source)
      };

      if (!record.deletedAt) {
        // Authoritative Site resolution & lifecycle enforcement (unconditional — independent of optional `record.siteId`!):
        // Resolves effective Site from explicit `record.siteId`, existing session ownership, linked worker & equipment
        // ownership, and immutable legacy Site identity; rejects inconsistent cross-Site references, blocks any
        // new, restored, or active attendance targeting an archived or deleted Site even when `siteId` is omitted or null,
        // AND persists the resolved authoritative `siteId` into `effectiveRecord` for new operational records while
        // preserving existing immutable Site ownership (and leaving genuine legacy unscoped records untouched).
        const workerRow = db.prepare('SELECT id, revision, site_id, deleted_at, payload_json FROM workers WHERE id = ?').get(record.workerId);
        if (!workerRow) {
          return rejectSession('Nhân công của phiên chấm công không tồn tại trên máy chủ');
        }
        const eqRow = record.equipmentId
          ? db.prepare('SELECT id, revision, site_id, deleted_at, payload_json FROM equipment WHERE id = ?').get(record.equipmentId)
          : null;
        if (record.equipmentId && !eqRow) {
          return rejectSession('Mã máy của phiên chấm công không tồn tại trên máy chủ');
        }

        const workerSiteId = workerRow.site_id || null;
        const eqSiteId = eqRow?.site_id || null;

        if (existingPayload && existingSessionSiteId && rawExplicitSite && rawExplicitSite !== existingSessionSiteId) {
          return rejectSession('Không thể thay đổi Site của phiên chấm công đã thuộc một Site cố định');
        }
        if (rawExplicitSite && workerSiteId && rawExplicitSite !== workerSiteId) {
          const curSiteName = getSiteNameById(db, workerSiteId) || 'Site khác';
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: workerRow.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(workerRow.revision),
            seq: null,
            reason: `Nhân công thuộc Site ${curSiteName}, không khớp với Site của phiên chấm công`,
            serverPayload: wrapPayload('worker', JSON.parse(workerRow.payload_json))
          };
        }
        if (rawExplicitSite && eqSiteId && rawExplicitSite !== eqSiteId) {
          const curSiteName = getSiteNameById(db, eqSiteId) || 'Site khác';
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: eqRow.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(eqRow.revision),
            seq: null,
            reason: `Mã máy thuộc Site ${curSiteName}, không khớp với Site của phiên chấm công`,
            serverPayload: wrapPayload('equipment', JSON.parse(eqRow.payload_json))
          };
        }
        if (workerSiteId && eqSiteId && workerSiteId !== eqSiteId) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: eqRow.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(eqRow.revision),
            seq: null,
            reason: 'Nhân công và mã máy không thuộc cùng một Site',
            serverPayload: wrapPayload('equipment', JSON.parse(eqRow.payload_json))
          };
        }

        const effectiveSessionSiteId =
          rawExplicitSite ||
          existingSessionSiteId ||
          workerSiteId ||
          eqSiteId ||
          getCanonicalLegacyDefaultSiteId(db);

        if (effectiveSessionSiteId) {
          const siteState = getSiteState(db, effectiveSessionSiteId);
          if (!siteState.exists || siteState.deleted) {
            return rejectSession('Site của phiên chấm công không tồn tại hoặc đã bị xóa trên máy chủ');
          }
          const isRestoringDeletedSession = Boolean(existingPayload?.deletedAt);
          if (!siteState.isActive && (!existingPayload || isRestoringDeletedSession || record.state === 'active')) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: 'business_rule_cross_record',
              conflictingEntityId: siteState.row.id,
              serverRevision: currentRev,
              conflictingServerRevision: Number(siteState.row.revision),
              seq: null,
              reason: `Site "${siteState.name || ''}" đã được lưu trữ trên máy chủ. Hãy khôi phục Site trước khi chấm công mới.`,
              serverPayload: siteState.payload ? wrapPayload('workSite', siteState.payload) : null
            };
          }
        }

        // Persist authoritative resolved Site ownership:
        // - Brand-new operational sessions ALWAYS persist `effectiveSessionSiteId` (never silently `null` for Site B!).
        // - Existing explicitly scoped sessions ALWAYS preserve their immutable `existingSessionSiteId`.
        // - Genuine legacy unscoped historical sessions (`existingSessionSiteId === null`) keep `rawExplicitSite ?? null`
        //   without forcing an unnecessary historical backfill.
        const persistedSessionSiteId = !existingPayload
          ? (effectiveSessionSiteId ?? null)
          : (existingSessionSiteId !== null ? existingSessionSiteId : rawExplicitSite);
        effectiveRecord.siteId = persistedSessionSiteId;

        // Authoritative fixed-shift boundary validation (v2.12.0 / v2.12.1 / v2.12.2):
        // - Brand-new ordinary sessions (`!existingPayload || existingPayload.deletedAt`) in ANY non-deleted state
        //   (`active`, `completed`, OR `incomplete`) MUST belong to one of the three fixed shifts (`morning`,
        //   `afternoon`, `evening`). Client-supplied `source: 'xlsx_import'`, historical `createdAt`, or `incomplete`
        //   state NEVER independently grant an exemption; only explicit server-internal `trustedImport: true` does.
        // - Existing classified sessions (`existingShiftValid !== null`, including BOTH shift-bound sessions AND
        //   the 37 authorized Jan 2 morning sessions without restrictive bounds) can NEVER strip `shift` to `null`.
        // - Existing shift-bound sessions (`existingHasBounds`) preserve immutable `shiftWindowStartMinute..EndMinute`
        //   and cannot cancel `scheduledEndMinute` while remaining `active`.
        // - Brand-new offline sessions carrying an explicit prior shift-window snapshot (`clientStaleWindow`):
        //   NEVER silently replace the client's original snapshot with the new Site config! If the prior window is
        //   verified in server Site history AND the submitted interval fits both the prior window and current config
        //   (e.g. expanded window), accept while preserving the original immutable snapshot; if it conflicts with a
        //   narrowed window or uses an unverified window, reject with an explicit reconciliation conflict.
        const isBrandNewSession = !existingPayload || Boolean(existingPayload.deletedAt);
        const existingShiftValid =
          existingPayload && !existingPayload.deletedAt && VALID_WORK_SHIFTS.has(existingPayload.shift)
            ? existingPayload.shift
            : null;
        const existingHasBounds =
          Boolean(existingShiftValid) &&
          typeof existingPayload.shiftWindowStartMinute === 'number' &&
          typeof existingPayload.shiftWindowEndMinute === 'number';

        if (!isBrandNewSession && existingShiftValid !== null && hasExplicitShiftKey && rawShift === null && !record.deletedAt) {
          return rejectSession('Không thể bỏ ca làm việc của phiên đã phân ca');
        }

        const effectiveShift = rawShift !== null
          ? rawShift
          : (existingShiftValid && !hasExplicitShiftKey ? existingShiftValid : null);
        effectiveRecord.shift = effectiveShift;

        if (isBrandNewSession && !record.deletedAt && effectiveShift === null && !trustedImport) {
          const looksLikePreUpgradeOffline =
            typeof record.createdAt === 'string' &&
            record.createdAt < '2027-01-02T03:45:00.000Z' &&
            workDate <= '2027-01-02';
          return rejectSession(
            looksLikePreUpgradeOffline
              ? 'Phiên chưa phân ca (ngoại tuyến từ trước bản cập nhật ca cố định) cần được chọn ca (Ca sáng, Ca chiều hoặc Ca tối) để đối chiếu trước khi đồng bộ'
              : 'Chấm công mới phải thuộc một trong ba ca cố định (Ca sáng, Ca chiều, Ca tối)'
          );
        }

        if (effectiveShift !== null) {
          const siteShiftCfg = resolveSiteShiftConfig(db, effectiveSessionSiteId);
          const currentRange = siteShiftCfg[effectiveShift];
          const isNewShiftBound = isBrandNewSession || existingShiftValid !== effectiveShift;
          const enforceBounds = isNewShiftBound || existingHasBounds;

          if (enforceBounds) {
            const shiftLabel = SHIFT_DISPLAY_VN[effectiveShift];
            const currentRangeText = `${formatClockColon(currentRange.startMinute)}–${formatClockColon(currentRange.endMinute)}`;
            const clientHasExplicitWindow =
              shiftWinStartParsed.value !== null && shiftWinEndParsed.value !== null;
            const clientStaleWindow =
              isNewShiftBound &&
              clientHasExplicitWindow &&
              (shiftWinStartParsed.value !== currentRange.startMinute ||
                shiftWinEndParsed.value !== currentRange.endMinute);

            let boundStart;
            let boundEnd;
            if (existingHasBounds && !isNewShiftBound) {
              boundStart = existingPayload.shiftWindowStartMinute;
              boundEnd = existingPayload.shiftWindowEndMinute;
            } else if (clientStaleWindow) {
              const clientStart = shiftWinStartParsed.value;
              const clientEnd = shiftWinEndParsed.value;
              const clientRangeText = `${formatClockColon(clientStart)}–${formatClockColon(clientEnd)}`;
              if (clientEnd <= clientStart) {
                return rejectSession('Khung giờ ca đính kèm phiên chấm công không hợp lệ');
              }
              const trustedPriorWindow = wasHistoricalSiteShiftWindow(
                db,
                effectiveSessionSiteId,
                effectiveShift,
                clientStart,
                clientEnd
              );
              if (!trustedPriorWindow) {
                return rejectSession(
                  `Khung giờ ${shiftLabel} đính kèm (${clientRangeText}) không khớp với cấu hình máy chủ (hiện tại ${currentRangeText}). Vui lòng kiểm tra và đối chiếu lại.`
                );
              }
              // Validate against the client's original historical window first
              if (!record.deletedAt && (record.state === 'active' || record.state === 'completed')) {
                const plannedEnd = record.state === 'completed' ? endMin : incomingScheduledEnd;
                if (record.state === 'active' && plannedEnd === null) {
                  return rejectSession(`Phiên ${shiftLabel} đang làm phải có giờ kết thúc dự kiến trong khung ${clientRangeText}`);
                }
                if (startMin === null || startMin < clientStart || startMin >= clientEnd) {
                  return rejectSession(`Giờ vào ${shiftLabel} phải nằm trong khung ${clientRangeText}`);
                }
                if (plannedEnd !== null && (plannedEnd > clientEnd || plannedEnd <= startMin)) {
                  return rejectSession(`Giờ ra ${shiftLabel} phải nằm trong khung ${clientRangeText} và lớn hơn giờ vào`);
                }
                // If the Site config narrowed so this offline interval no longer fits currentRange, require reconciliation!
                if (
                  startMin < currentRange.startMinute ||
                  startMin >= currentRange.endMinute ||
                  (plannedEnd !== null && plannedEnd > currentRange.endMinute)
                ) {
                  return rejectSession(
                    `Khung giờ ${shiftLabel} trên máy chủ đã đổi sang ${currentRangeText} (bản ghi ngoại tuyến dùng khung cũ ${clientRangeText}). Vui lòng kiểm tra và đối chiếu lại.`
                  );
                }
              }
              // Trusted prior window AND fits inside current (expanded) config -> preserve ORIGINAL immutable snapshot!
              boundStart = clientStart;
              boundEnd = clientEnd;
            } else {
              boundStart = currentRange.startMinute;
              boundEnd = currentRange.endMinute;
            }

            const rangeText = `${formatClockColon(boundStart)}–${formatClockColon(boundEnd)}`;
            const timingOrShiftChanged =
              isNewShiftBound ||
              existingPayload.startMinute !== startMin ||
              existingPayload.endMinute !== endMin ||
              (existingPayload.scheduledEndMinute ?? null) !== incomingScheduledEnd ||
              existingPayload.state !== record.state;

            if (!record.deletedAt && (record.state === 'active' || record.state === 'completed')) {
              const plannedEnd = record.state === 'completed' ? endMin : incomingScheduledEnd;
              if (record.state === 'active' && plannedEnd === null) {
                return rejectSession(`Phiên ${shiftLabel} đang làm phải có giờ kết thúc dự kiến trong khung ${rangeText}`);
              }
              if (timingOrShiftChanged) {
                if (startMin === null || startMin < boundStart || startMin >= boundEnd) {
                  return rejectSession(`Giờ vào ${shiftLabel} phải nằm trong khung ${rangeText}`);
                }
                if (plannedEnd !== null && (plannedEnd > boundEnd || plannedEnd <= startMin)) {
                  return rejectSession(`Giờ ra ${shiftLabel} phải nằm trong khung ${rangeText} và lớn hơn giờ vào`);
                }
              }
            }

            effectiveRecord.shiftWindowStartMinute = boundStart;
            effectiveRecord.shiftWindowEndMinute = boundEnd;
          } else {
            // Existing legacy classified session without restrictive shift-window bounds:
            // preserve legacy timing semantics without attaching restrictive shiftWindowStartMinute/EndMinute.
            delete effectiveRecord.shiftWindowStartMinute;
            delete effectiveRecord.shiftWindowEndMinute;
          }
        } else {
          delete effectiveRecord.shiftWindowStartMinute;
          delete effectiveRecord.shiftWindowEndMinute;
        }

        if (record.state === 'completed') {
          if (startMin === null || endMin === null || endMin <= startMin) {
            return rejectSession('Phiên hoàn tất phải có giờ ra lớn hơn giờ vào');
          }
        } else if (record.state === 'active') {
          if (startMin === null || endMin !== null) {
            return rejectSession('Phiên đang làm phải có giờ vào và chưa có giờ ra');
          }
          // Authoritative no-overnight-work policy: previous-day sessions MUST NEVER be created or resurrected as `.active`
          if (workDate < vnNow.todayISO) {
            return rejectSession('Không thể giữ trạng thái Đang làm cho ngày trước hôm nay. Phiên cũ đã được chuyển sang Chưa chốt giờ và giải phóng mã máy.');
          }
        } else if (record.state === 'incomplete') {
          if (startMin !== null && endMin !== null && endMin <= startMin) {
            return rejectSession('Khoảng giờ chấm công không hợp lệ');
          }
        } else {
          return rejectSession('Trạng thái phiên chấm công không hợp lệ');
        }

        // Validate scheduled checkout on active sessions (v2.11.0 / v2.11.7):
        // - Must be on todayVN (no overnight, no future/past date scheduling)
        // - Scheduled end must be strictly after startMinute and <= 23:55 (1435)
        // - Supports complete same-day future attendance ranges (startMinute > now with explicit allowFutureStartToday)
        //   while actual completion before startMinute remains strictly rejected below.
        if (record.state === 'active' && incomingScheduledEnd !== null) {
          if (workDate !== vnNow.todayISO) {
            return rejectSession('Chỉ có thể đặt lịch tự ra ca trong cùng ngày hôm nay (không qua đêm)');
          }
          if (startMin === null) {
            return rejectSession('Phiên đang làm phải có giờ vào');
          }
          if (incomingScheduledEnd <= startMin) {
            return rejectSession('Giờ hẹn tự ra ca phải lớn hơn giờ vào');
          }
          if (incomingScheduledEnd > 1435) {
            return rejectSession('Giờ hẹn tự ra ca muộn nhất là 23:55 trong ngày');
          }
        }

        // Enforce no arbitrary future attendance while preserving worker-friendly rounding,
        // explicit operator-approved same-day future-start active sessions (v2.6.3),
        // scheduled future checkouts (v2.11.0), and never retroactively rejecting unchanged historical fields.
        const timingChanged =
          !existingPayload ||
          existingPayload.workDate !== workDate ||
          existingPayload.startMinute !== startMin ||
          existingPayload.endMinute !== endMin ||
          existingPayload.state !== record.state;

        if (timingChanged && (record.state === 'active' || record.state === 'completed')) {
          if (workDate > vnNow.todayISO) {
            return rejectSession('Không thể chấm công cho ngày trong tương lai');
          }
          if (workDate === vnNow.todayISO) {
            if (record.state === 'completed') {
              // An active or newly submitted session MUST NEVER become completed while actual current time
              // is earlier than its recorded start time, regardless of checkout rounding ceiling, unchanged startMinute, or clock tolerance.
              if (startMin !== null && startMin > vnNow.minuteOfDay) {
                return rejectSession(`Chưa đến giờ vào ca (${formatClockColon(startMin)}). Không thể ra ca trước giờ vào.`);
              }
            } else {
              const startChanged = !existingPayload || existingPayload.workDate !== workDate || existingPayload.startMinute !== startMin;
              if (startChanged && startMin !== null && startMin > vnNow.minuteOfDay + 1 && !allowFutureStartToday) {
                return rejectSession(`Giờ vào không được lớn hơn giờ hiện tại (${formatClockColon(vnNow.minuteOfDay)})`);
              }
            }
            const endChanged =
              !existingPayload ||
              existingPayload.workDate !== workDate ||
              existingPayload.endMinute !== endMin ||
              existingPayload.state !== 'completed';
            const completedEndCeiling = supportsScheduledCheckout ? vnNow.minuteOfDay : maxAuthorizedEndToday;
            if (record.state === 'completed' && endChanged && endMin !== null && endMin > completedEndCeiling) {
              return rejectSession(
                supportsScheduledCheckout
                  ? `Không thể ghi nhận hoàn tất cho giờ tương lai (${formatClockColon(endMin)}). Hãy đặt lịch tự ra ca.`
                  : `Giờ ra vượt quá mức làm tròn cho phép hiện tại (${formatClockColon(maxAuthorizedEndToday)})`
              );
            }
          }
        }

        // Enforce no overlapping attendance intervals for the SAME worker on the same date.
        // Adjacent/contiguous intervals (e.g. 07:30-11:30 & 11:30-13:00) remain valid;
        // different workers using the same equipment on overlapping payable times remain valid.
        if (startMin !== null && (record.state === 'completed' || record.state === 'active')) {
          const newEnd = record.state === 'active' ? (incomingScheduledEnd ?? 1440) : endMin;
          const sameWorkerDayRows = db.prepare(`
            SELECT id, revision, state, payload_json
            FROM attendance_sessions
            WHERE worker_id = ? AND work_date = ? AND deleted_at IS NULL AND id != ?
          `).all(record.workerId, workDate, entityId);

          for (const otherRow of sameWorkerDayRows) {
            const other = JSON.parse(otherRow.payload_json);
            if (other.startMinute === null || other.startMinute === undefined) continue;
            if (other.state !== 'completed' && other.state !== 'active') continue;
            const otherStart = Number(other.startMinute);
            const otherEnd = other.state === 'active' ? 1440 : Number(other.endMinute);
            if (!Number.isFinite(otherEnd) || otherEnd <= otherStart) continue;
            if (startMin < otherEnd && newEnd > otherStart) {
              return {
                operationId,
                entity,
                entityId,
                status: 'conflict',
                conflictKind: 'business_rule_cross_record',
                conflictingEntityId: otherRow.id,
                serverRevision: currentRev,
                conflictingServerRevision: Number(otherRow.revision),
                seq: null,
                reason: `Phiên làm việc bị trùng giờ với phiên ${formatClockColon(otherStart)}–${other.state === 'active' ? 'Đang làm' : formatClockColon(otherEnd)} trên máy chủ`,
                serverPayload: wrapPayload('session', other)
              };
            }
          }
        }
      }
    }

    if (entity === 'session' && record.state === 'active' && !record.deletedAt) {
      const existingSessionPayload = existing ? JSON.parse(existing.payload_json) : null;
      const isStartingActive = !existingSessionPayload || existingSessionPayload.state !== 'active';

      // Prevent concurrent transfer + check-in races from creating inconsistent ownership:
      // when starting a new active session at a specific Site, confirm both worker & equipment
      // (if assigned to a Site on the server) still belong to that Site.
      if (isStartingActive && effectiveRecord.siteId) {
        const workerRow = db.prepare('SELECT id, revision, site_id, payload_json FROM workers WHERE id = ?').get(record.workerId);
        if (workerRow && workerRow.site_id && workerRow.site_id !== effectiveRecord.siteId) {
          const curSiteName = getSiteNameById(db, workerRow.site_id) || 'Site khác';
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: workerRow.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(workerRow.revision),
            seq: null,
            reason: `Nhân công đã được chuyển sang Site ${curSiteName} trên máy chủ. Vui lòng đồng bộ lại.`,
            serverPayload: wrapPayload('worker', JSON.parse(workerRow.payload_json))
          };
        }
        if (record.equipmentId) {
          const eqRow = db.prepare('SELECT id, revision, site_id, payload_json FROM equipment WHERE id = ?').get(record.equipmentId);
          if (eqRow && eqRow.site_id && eqRow.site_id !== effectiveRecord.siteId) {
            const curSiteName = getSiteNameById(db, eqRow.site_id) || 'Site khác';
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: 'business_rule_cross_record',
              conflictingEntityId: eqRow.id,
              serverRevision: currentRev,
              conflictingServerRevision: Number(eqRow.revision),
              seq: null,
              reason: `Mã máy đã được chuyển sang Site ${curSiteName} trên máy chủ. Vui lòng đồng bộ lại.`,
              serverPayload: wrapPayload('equipment', JSON.parse(eqRow.payload_json))
            };
          }
        }
      }

      if (record.equipmentId) {
        const eqHolder = db.prepare(`
          SELECT id, revision, payload_json
          FROM attendance_sessions
          WHERE equipment_id = ? AND state = 'active' AND deleted_at IS NULL AND id != ?
        `).get(record.equipmentId, entityId);
        if (eqHolder) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: eqHolder.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(eqHolder.revision),
            seq: null,
            reason: 'Mã máy đang được nhân công khác sử dụng trong một phiên đang hoạt động trên máy chủ',
            serverPayload: wrapPayload('session', JSON.parse(eqHolder.payload_json))
          };
        }
      }

      const activeWorkerSession = db.prepare(`
        SELECT id, revision, payload_json
        FROM attendance_sessions
        WHERE worker_id = ? AND state = 'active' AND deleted_at IS NULL AND id != ?
      `).get(record.workerId, entityId);
      if (activeWorkerSession) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'business_rule_cross_record',
          conflictingEntityId: activeWorkerSession.id,
          serverRevision: currentRev,
          conflictingServerRevision: Number(activeWorkerSession.revision),
          seq: null,
          reason: 'Nhân công đang có phiên làm việc khác chưa kết thúc trên máy chủ',
          serverPayload: wrapPayload('session', JSON.parse(activeWorkerSession.payload_json))
        };
      }
    }

    if (entity === 'equipmentAssignment') {
      const assignWorkDate = parseStrictWorkDate(record.workDate);
      if (!assignWorkDate) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Ngày giao/trả máy không hợp lệ',
          serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
        };
      }
      effectiveRecord = { ...record, workDate: assignWorkDate };

      if (!record.sessionId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Bản ghi giao/trả máy thiếu mã phiên chấm công liên kết',
          serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
        };
      }

      const parentSession = db.prepare(`
        SELECT id, worker_id, work_date, equipment_id, site_id, state, deleted_at, revision, payload_json
        FROM attendance_sessions
        WHERE id = ?
      `).get(record.sessionId);

      if (!parentSession) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Phiên chấm công liên kết chưa được máy chủ chấp nhận nên không thể lưu bản ghi giao/trả máy',
          serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
        };
      }

      if (parentSession.worker_id !== record.workerId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Nhân công trong bản ghi giao/trả máy không khớp phiên chấm công liên kết',
          serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
        };
      }

      const existingAssignPayload = existing ? JSON.parse(existing.payload_json) : null;
      const parentSessionPayload = JSON.parse(parentSession.payload_json);

      // Protect immutable session binding on existing equipment assignments:
      if (existingAssignPayload && existingAssignPayload.sessionId && record.sessionId !== existingAssignPayload.sessionId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'same_record_revision',
          conflictingEntityId: entityId,
          serverRevision: currentRev,
          conflictingServerRevision: currentRev,
          seq: null,
          reason: 'Không thể thay đổi phiên chấm công liên kết của phiếu giao/trả máy',
          serverPayload: wrapPayload('equipmentAssignment', existingAssignPayload)
        };
      }

      // P1-1 (v2.11.1): Coherent parent-session custody protection across legacy clients,
      // stale modern clients, partial batches, retries, returns, AND soft-deletions!
      if (parentSession.deleted_at === null && parentSession.state === 'active') {
        const parentHasScheduledCheckout = typeof parentSessionPayload?.scheduledEndMinute === 'number';
        if (parentHasScheduledCheckout && !supportsScheduledCheckout) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: 'business_rule_cross_record',
            conflictingEntityId: parentSession.id,
            serverRevision: currentRev,
            conflictingServerRevision: Number(parentSession.revision),
            seq: null,
            reason: `Phiên chấm công liên kết đang có lịch tự ra ca lúc ${formatClockColon(parentSessionPayload.scheduledEndMinute)}. Vui lòng cập nhật IL Timesheet lên bản mới nhất trước khi trả máy hoặc thay đổi phiếu giao máy.`,
            serverPayload: existingAssignPayload ? wrapPayload('equipmentAssignment', existingAssignPayload) : null
          };
        }

        const isClosingOrDeleting = Boolean(record.returnedAt) || Boolean(record.deletedAt);
        const existingIsCurrentlyOpen = Boolean(
          existingAssignPayload && !existingAssignPayload.deletedAt && existingAssignPayload.returnedAt == null
        );
        const affectsActiveCustody = !existingAssignPayload || existingIsCurrentlyOpen;
        const custodyEqId = existingAssignPayload?.equipmentId ?? record.equipmentId;
        if (isClosingOrDeleting && affectsActiveCustody && parentSession.equipment_id === custodyEqId) {
          const otherOpenRow = db.prepare(`
            SELECT COUNT(*) AS c
            FROM equipment_assignments
            WHERE session_id = ? AND equipment_id = ? AND returned_at IS NULL AND deleted_at IS NULL AND id != ?
          `).get(parentSession.id, custodyEqId, entityId);
          if (Number(otherOpenRow?.c || 0) === 0) {
            const schedLabel = parentHasScheduledCheckout
              ? ` và đang có lịch tự ra ca lúc ${formatClockColon(parentSessionPayload.scheduledEndMinute)}`
              : '';
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: 'business_rule_cross_record',
              conflictingEntityId: parentSession.id,
              serverRevision: currentRev,
              conflictingServerRevision: Number(parentSession.revision),
              seq: null,
              reason: `Không thể trả hoặc xóa phiếu giao máy vì phiên chấm công liên kết vẫn đang làm việc${schedLabel} trên máy chủ`,
              serverPayload: existingAssignPayload ? wrapPayload('equipmentAssignment', existingAssignPayload) : null
            };
          }
        }
      }
      const rawExistingAssignSite = normalizeOptionalSiteId(existingAssignPayload?.siteId);
      const existingAssignSiteId = rawExistingAssignSite === '__INVALID__' ? null : rawExistingAssignSite;
      const rawAssignSite = normalizeOptionalSiteId(record.siteId);
      if (rawAssignSite === '__INVALID__') {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Mã Site trong bản ghi giao/trả máy không hợp lệ',
          serverPayload: existingAssignPayload ? wrapPayload('equipmentAssignment', existingAssignPayload) : null
        };
      }
      if (existingAssignPayload && existingAssignSiteId && rawAssignSite && rawAssignSite !== existingAssignSiteId) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'same_record_revision',
          conflictingEntityId: entityId,
          serverRevision: currentRev,
          conflictingServerRevision: currentRev,
          seq: null,
          reason: 'Không thể thay đổi Site của bản ghi giao/trả máy đã thuộc một Site cố định',
          serverPayload: wrapPayload('equipmentAssignment', existingAssignPayload)
        };
      }
      if (record.deletedAt && existingAssignPayload && existingAssignSiteId !== null) {
        effectiveRecord.siteId = existingAssignSiteId;
      }

      if (!record.deletedAt) {
        const assignWorkerRow = db.prepare('SELECT id, site_id FROM workers WHERE id = ?').get(record.workerId);
        const assignEqRow = db.prepare('SELECT id, site_id FROM equipment WHERE id = ?').get(record.equipmentId);
        const linkedSites = [
          rawAssignSite,
          existingAssignSiteId,
          parentSession.site_id || null,
          assignWorkerRow?.site_id || null,
          assignEqRow?.site_id || null
        ].filter(Boolean);
        if (new Set(linkedSites).size > 1) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Bản ghi giao/trả máy không khớp Site với phiên chấm công, nhân công hoặc mã máy',
            serverPayload: existingAssignPayload ? wrapPayload('equipmentAssignment', existingAssignPayload) : null
          };
        }
        const effectiveAssignSiteId = linkedSites[0] || getCanonicalLegacyDefaultSiteId(db);
        const isRestoringAssign = Boolean(existingAssignPayload?.deletedAt);
        if (effectiveAssignSiteId && (!record.returnedAt || !existing || isRestoringAssign)) {
          const siteState = getSiteState(db, effectiveAssignSiteId);
          if (!siteState.exists || siteState.deleted) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? entityId : null,
              serverRevision: currentRev,
              conflictingServerRevision: existing ? currentRev : null,
              seq: null,
              reason: 'Site của bản ghi giao/trả máy không tồn tại hoặc đã bị xóa trên máy chủ',
              serverPayload: existingAssignPayload ? wrapPayload('equipmentAssignment', existingAssignPayload) : null
            };
          }
          if (!siteState.isActive && (!record.returnedAt || !existing || isRestoringAssign)) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: 'business_rule_cross_record',
              conflictingEntityId: siteState.row.id,
              serverRevision: currentRev,
              conflictingServerRevision: Number(siteState.row.revision),
              seq: null,
              reason: `Site "${siteState.name || ''}" đã được lưu trữ trên máy chủ. Không thể giao máy trong Site đã lưu trữ.`,
              serverPayload: siteState.payload ? wrapPayload('workSite', siteState.payload) : null
            };
          }
        }

        // Persist authoritative Site ownership on equipment assignments matching parent session / worker / equipment:
        const persistedAssignSiteId = !existingAssignPayload
          ? (parentSession.site_id === null && !rawAssignSite && !assignWorkerRow?.site_id && !assignEqRow?.site_id
              ? null
              : (effectiveAssignSiteId ?? null))
          : (existingAssignSiteId !== null ? existingAssignSiteId : (rawAssignSite ?? parentSession.site_id ?? null));
        effectiveRecord.siteId = persistedAssignSiteId;

        if (parentSession.deleted_at !== null) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Không thể lưu bản ghi giao/trả máy hoạt động cho phiên chấm công đã bị xóa',
            serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
          };
        }

        const allowedReturnedDetached = Boolean(record.returnedAt) && parentSession.equipment_id === null;
        if (parentSession.equipment_id !== record.equipmentId && !allowedReturnedDetached) {
          return {
            operationId,
            entity,
            entityId,
            status: 'conflict',
            conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
            conflictingEntityId: existing ? entityId : null,
            serverRevision: currentRev,
            conflictingServerRevision: existing ? currentRev : null,
            seq: null,
            reason: 'Mã máy trong bản ghi giao/trả máy không khớp mã máy của phiên chấm công',
            serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
          };
        }

        if (!record.returnedAt) {
          if (assignWorkDate < vnNow.todayISO || String(parentSession.work_date || '') < vnNow.todayISO) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? entityId : null,
              serverRevision: currentRev,
              conflictingServerRevision: existing ? currentRev : null,
              seq: null,
              reason: 'Không thể giữ khóa mã máy cho phiên thuộc ngày trước hôm nay',
              serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
            };
          }
          if (parentSession.state !== 'active') {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? entityId : null,
              serverRevision: currentRev,
              conflictingServerRevision: existing ? currentRev : null,
              seq: null,
              reason: 'Bản ghi đang giữ máy yêu cầu phiên chấm công liên kết đang hoạt động',
              serverPayload: existing ? wrapPayload('equipmentAssignment', JSON.parse(existing.payload_json)) : null
            };
          }

          const activeEqAssign = db.prepare(`
            SELECT id, revision, payload_json
            FROM equipment_assignments
            WHERE equipment_id = ? AND returned_at IS NULL AND deleted_at IS NULL AND id != ?
          `).get(record.equipmentId, entityId);
          if (activeEqAssign) {
            return {
              operationId,
              entity,
              entityId,
              status: 'conflict',
              conflictKind: 'business_rule_cross_record',
              conflictingEntityId: activeEqAssign.id,
              serverRevision: currentRev,
              conflictingServerRevision: Number(activeEqAssign.revision),
              seq: null,
              reason: 'Mã máy đang có bản ghi giao máy hoạt động khác trên máy chủ',
              serverPayload: wrapPayload('equipmentAssignment', JSON.parse(activeEqAssign.payload_json))
            };
          }
        }
      }
    }

    if (entity === 'shiftSchedule') {
      const workDate = parseStrictWorkDate(record.workDate);
      const startMin = record.eveningStartMinute;
      const endMin = record.eveningEndMinute;
      const validRange =
        typeof startMin === 'number' &&
        typeof endMin === 'number' &&
        Number.isInteger(startMin) &&
        Number.isInteger(endMin) &&
        startMin >= 12 * 60 &&
        startMin <= 23 * 60 + 45 &&
        endMin > startMin &&
        endMin <= startMin + 12 * 60;

      if (!workDate || !validRange) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Cấu hình giờ Ca tối không hợp lệ',
          serverPayload: existing ? wrapPayload('shiftSchedule', JSON.parse(existing.payload_json)) : null
        };
      }
      effectiveRecord = { ...record, workDate, eveningStartMinute: startMin, eveningEndMinute: endMin };

      const existingByDate = db.prepare(`
        SELECT id, revision, payload_json
        FROM shift_schedules
        WHERE work_date = ? AND id != ?
      `).get(workDate, entityId);
      if (existingByDate) {
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: 'business_rule_cross_record',
          conflictingEntityId: existingByDate.id,
          serverRevision: currentRev,
          conflictingServerRevision: Number(existingByDate.revision),
          seq: null,
          reason: `Ngày ${workDate} đã có cấu hình Ca tối khác trên máy chủ`,
          serverPayload: wrapPayload('shiftSchedule', JSON.parse(existingByDate.payload_json))
        };
      }
    }

    if (entity === 'payment') {
      const existingPayload = existing ? JSON.parse(existing.payload_json) : null;
      const rejectPayment = (reason, kind = existing ? 'same_record_revision' : 'rejected_local_creation', conflictingRow = null) => ({
        operationId,
        entity,
        entityId,
        status: 'conflict',
        conflictKind: kind,
        conflictingEntityId: conflictingRow ? conflictingRow.id : (existing ? entityId : null),
        serverRevision: currentRev,
        conflictingServerRevision: conflictingRow ? Number(conflictingRow.revision) : (existing ? currentRev : null),
        seq: null,
        reason,
        serverPayload: conflictingRow
          ? wrapPayload('payment', JSON.parse(conflictingRow.payload_json))
          : (existingPayload ? wrapPayload('payment', existingPayload) : null)
      });

      const canonicalizeAllocations = (list) => {
        if (!Array.isArray(list)) return null;
        return list
          .map((a) => ({ workDate: String(a?.workDate || ''), amountVND: Number(a?.amountVND) }))
          .sort((a, b) => a.workDate.localeCompare(b.workDate));
      };
      const allocationsEqual = (a, b) => {
        const ca = canonicalizeAllocations(a);
        const cb = canonicalizeAllocations(b);
        if (ca == null && cb == null) return true;
        if (ca == null || cb == null || ca.length !== cb.length) return false;
        for (let i = 0; i < ca.length; i++) {
          if (ca[i].workDate !== cb[i].workDate || ca[i].amountVND !== cb[i].amountVND) return false;
        }
        return true;
      };

      const cycleStart = parseStrictWorkDate(record.weekStart);
      if (!cycleStart) {
        return rejectPayment('Ngày bắt đầu kỳ lương không hợp lệ');
      }
      const expectedCycleEnd = cycleEndISO(cycleStart);
      const existingLegacyCycleEnd =
        existing && existingPayload
          ? (existingPayload.cycleEnd || addDaysISO(existingPayload.weekStart, 6))
          : null;
      const rawCycleEnd =
        record.cycleEnd != null
          ? parseStrictWorkDate(record.cycleEnd)
          : (existingLegacyCycleEnd || expectedCycleEnd);
      if (!rawCycleEnd || (!existing && rawCycleEnd !== expectedCycleEnd)) {
        return rejectPayment(
          cycleStart === '2026-12-27'
            ? 'Kỳ lương chuyển tiếp 27/12/2026 phải kết thúc đúng ngày 03/01/2027 (8 ngày liên tiếp)'
            : 'Kỳ lương phải gồm đúng 7 ngày liên tiếp'
        );
      }
      const amountVND = typeof record.amountVND === 'number' && Number.isInteger(record.amountVND) ? record.amountVND : NaN;
      if (!Number.isInteger(amountVND) || amountVND <= 0) {
        return rejectPayment('Số tiền thanh toán phải là số nguyên dương');
      }

      if (record.idempotencyKey) {
        const dupPayment = db.prepare(`
          SELECT id, revision, payload_json
          FROM payments
          WHERE idempotency_key = ? AND id != ?
        `).get(record.idempotencyKey, entityId);
        if (dupPayment) {
          return rejectPayment(
            'Khoản thanh toán trùng khóa chống lặp đã được ghi nhận trên máy chủ',
            'business_rule_cross_record',
            dupPayment
          );
        }
      }

      let validatedAllocations = null;

      if (existing && existingPayload) {
        // Protect immutable accounting fields on existing payments while preserving legitimate void / note workflows.
        // Legacy payments lacking explicit `cycleEnd` retain their original 7-day period (`weekStart + 6`).
        const existingCycleEnd = existingPayload.cycleEnd || addDaysISO(existingPayload.weekStart, 6);
        if (record.workerId !== existingPayload.workerId) {
          return rejectPayment('Không được thay đổi nhân công của khoản thanh toán đã ghi nhận', 'same_record_revision');
        }
        if (cycleStart !== existingPayload.weekStart || rawCycleEnd !== existingCycleEnd) {
          return rejectPayment('Không được thay đổi kỳ lương của khoản thanh toán đã ghi nhận', 'same_record_revision');
        }
        if (amountVND !== Number(existingPayload.amountVND)) {
          return rejectPayment('Không được thay đổi số tiền của khoản thanh toán đã ghi nhận (hãy hủy khoản và ghi nhận lại)', 'same_record_revision');
        }
        if (existingPayload.idempotencyKey && record.idempotencyKey && record.idempotencyKey !== existingPayload.idempotencyKey) {
          return rejectPayment('Không được thay đổi khóa chống lặp của khoản thanh toán đã ghi nhận', 'same_record_revision');
        }
        if (existingPayload.isVoided && !record.isVoided) {
          return rejectPayment('Không thể khôi phục khoản thanh toán đã hủy', 'same_record_revision');
        }
        if (record.allocations != null && !allocationsEqual(record.allocations, existingPayload.allocations ?? null)) {
          return rejectPayment('Không được thay đổi phân bổ theo ngày của khoản thanh toán đã ghi nhận', 'same_record_revision');
        }
        validatedAllocations = Array.isArray(existingPayload.allocations) && existingPayload.allocations.length > 0
          ? existingPayload.allocations
          : null;
      } else {
        // Brand-new payment creation must be active (never created already voided)
        if (record.isVoided) {
          return rejectPayment('Không thể tạo mới khoản thanh toán ở trạng thái đã hủy', 'rejected_local_creation');
        }

        const workerRow = db.prepare('SELECT id, site_id, payload_json FROM workers WHERE id = ?').get(record.workerId);
        if (!workerRow) {
          return rejectPayment('Nhân công không tồn tại trên máy chủ', 'rejected_local_creation');
        }

        const workerSessions = db
          .prepare('SELECT payload_json FROM attendance_sessions WHERE worker_id = ? AND deleted_at IS NULL')
          .all(record.workerId)
          .map((r) => JSON.parse(r.payload_json));
        const workerPayments = db
          .prepare('SELECT payload_json FROM payments WHERE worker_id = ?')
          .all(record.workerId)
          .map((r) => JSON.parse(r.payload_json));
        const rules = db.prepare('SELECT payload_json FROM payroll_rules').all().map((r) => JSON.parse(r.payload_json));
        const legacyDefaultSite = getCanonicalLegacyDefaultSiteId(db);

        const computed = computeOldestDayFirstAllocations({
          workerId: record.workerId,
          cycleStart,
          amountVND,
          sessions: workerSessions,
          payments: workerPayments,
          payrollRules: rules,
          siteId: workerRow.site_id || null,
          legacyDefaultSiteId: legacyDefaultSite
        });

        const latestActivePaymentRow = db
          .prepare('SELECT id, revision, payload_json FROM payments WHERE worker_id = ? AND is_voided = 0 ORDER BY updated_at DESC LIMIT 1')
          .get(record.workerId);

        // Enforce mandatory expectedOutstandingVND confirmation guard (smallest safe contract blocking stale/older payment bypasses without blocking unrelated attendance)
        if (record.expectedOutstandingVND == null) {
          return rejectPayment(
            'Thiếu thông tin xác nhận số dư kỳ lương. Vui lòng cập nhật IL Timesheet (v2.6.1+) và kiểm tra lại số tiền trước khi trả lương.',
            'rejected_local_creation',
            latestActivePaymentRow || null
          );
        }
        const expected = typeof record.expectedOutstandingVND === 'number' && Number.isInteger(record.expectedOutstandingVND)
          ? record.expectedOutstandingVND
          : NaN;
        if (!Number.isInteger(expected) || expected < 0) {
          return rejectPayment('Giá trị xác nhận số dư kỳ lương không hợp lệ', 'rejected_local_creation');
        }
        if (expected !== computed.currentOutstandingVND) {
          return rejectPayment(
            `Số tiền còn phải trả trên máy chủ đã thay đổi (${computed.currentOutstandingVND.toLocaleString('vi-VN')}đ thay vì ${expected.toLocaleString('vi-VN')}đ). Vui lòng tải lại bảng lương và đối soát trước khi xác nhận.`,
            'business_rule_cross_record',
            latestActivePaymentRow || null
          );
        }

        // Unconditional server outstanding validation (NEVER bypassed when totalWageVND === 0 or via allowOverpayment!)
        if (computed.totalWageVND <= 0 || computed.currentOutstandingVND <= 0) {
          return rejectPayment(
            `Nhân công không có số dư cần thanh toán cho kỳ ${cycleStart}–${rawCycleEnd} trên máy chủ`,
            'business_rule_cross_record',
            latestActivePaymentRow || null
          );
        }
        if (amountVND > computed.currentOutstandingVND) {
          return rejectPayment(
            `Số tiền thanh toán (${amountVND.toLocaleString('vi-VN')}đ) vượt quá số dư còn nợ trên máy chủ (${computed.currentOutstandingVND.toLocaleString('vi-VN')}đ)`,
            'business_rule_cross_record',
            latestActivePaymentRow || null
          );
        }

        // Authoritative daily allocation validation:
        // Must be a non-empty array strictly within [cycleStart, rawCycleEnd], no duplicate dates,
        // positive integer amounts summing exactly to amountVND, never exceeding each day's unpaid obligation,
        // and strictly matching deterministic oldest-outstanding-day-first allocation (never silently reinterpreting stale allocations!).
        if (!Array.isArray(record.allocations) || record.allocations.length === 0) {
          return rejectPayment(
            'Thiếu phân bổ thanh toán theo từng ngày cho kỳ lương',
            'rejected_local_creation',
            latestActivePaymentRow || null
          );
        }
        const seenDates = new Set();
        let allocSum = 0;
        const parsedAllocs = [];
        for (const a of record.allocations) {
          const wd = parseStrictWorkDate(a?.workDate);
          const amt = typeof a?.amountVND === 'number' && Number.isInteger(a.amountVND) ? a.amountVND : NaN;
          if (!wd || !Number.isInteger(amt) || amt <= 0) {
            return rejectPayment('Chi tiết phân bổ ngày thanh toán không hợp lệ', 'rejected_local_creation');
          }
          if (wd < cycleStart || wd > rawCycleEnd) {
            return rejectPayment(`Ngày phân bổ ${wd} nằm ngoài kỳ lương ${cycleStart}–${rawCycleEnd}`, 'rejected_local_creation');
          }
          if (seenDates.has(wd)) {
            return rejectPayment(`Ngày phân bổ ${wd} bị trùng lặp trong cùng khoản thanh toán`, 'rejected_local_creation');
          }
          seenDates.add(wd);
          const dayRemaining = Number(computed.remainingByDay[wd] || 0);
          if (amt > dayRemaining) {
            return rejectPayment(
              `Số tiền phân bổ ngày ${wd} (${amt.toLocaleString('vi-VN')}đ) vượt quá số dư còn nợ của ngày đó trên máy chủ (${dayRemaining.toLocaleString('vi-VN')}đ). Vui lòng tải lại bảng lương để tránh trả trùng.`,
              'business_rule_cross_record',
              latestActivePaymentRow || null
            );
          }
          allocSum += amt;
          parsedAllocs.push({ workDate: wd, amountVND: amt });
        }
        if (allocSum !== amountVND) {
          return rejectPayment(
            `Tổng phân bổ theo ngày (${allocSum.toLocaleString('vi-VN')}đ) phải bằng đúng số tiền thanh toán (${amountVND.toLocaleString('vi-VN')}đ)`,
            'rejected_local_creation'
          );
        }
        if (!allocationsEqual(parsedAllocs, computed.allocations)) {
          return rejectPayment(
            'Phân bổ thanh toán theo ngày không khớp thứ tự ưu tiên ngày cũ nhất còn nợ trên máy chủ. Vui lòng tải lại bảng lương trước khi xác nhận.',
            'business_rule_cross_record',
            latestActivePaymentRow || null
          );
        }

        validatedAllocations = computed.allocations;
      }

      // Strip transient client-only guard fields before storing so wire JSON stays strictly Swift-compatible
      const { expectedOutstandingVND: _exp, allowOverpayment: _allow, ...cleanPayment } = record;
      effectiveRecord = {
        ...cleanPayment,
        weekStart: cycleStart,
        cycleEnd: rawCycleEnd,
        amountVND,
        allocations: validatedAllocations
      };
    }

    if (entity === 'payrollRule') {
      const incomingStep = Number(effectiveRecord.roundingStepVND ?? effectiveRecord.roundingIncrementVND ?? NaN);
      if (!Number.isInteger(incomingStep) || incomingStep !== UNIVERSAL_ROUNDING_STEP_VND) {
        const serverRule = existing ? JSON.parse(existing.payload_json) : null;
        return {
          operationId,
          entity,
          entityId,
          status: 'conflict',
          conflictKind: existing ? 'business_rule_cross_record' : 'rejected_local_creation',
          conflictingEntityId: existing ? entityId : null,
          serverRevision: currentRev,
          conflictingServerRevision: existing ? currentRev : null,
          seq: null,
          reason: 'Hệ thống áp dụng cố định làm tròn lên 1.000đ cho mọi quy tắc lương và mọi ngày. Không thể dùng bước làm tròn khác.',
          serverPayload: serverRule ? wrapPayload('payrollRule', serverRule) : null
        };
      }
      effectiveRecord = {
        ...effectiveRecord,
        roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND
      };
    }

    // 4. Atomic commit: upsert entity + append change_log + record applied_operations + schedule audit
    const prevPayloadForAudit = entity === 'session' && existing ? JSON.parse(existing.payload_json) : null;
    const nextRevision = currentRev + 1;
    const nowIso = now.toISOString();
    const savedRecord = upsertEntityRow(db, entity, effectiveRecord, nextRevision);
    const wrapped = wrapPayload(entity, savedRecord);

    if (entity === 'session') {
      const prevSched = typeof prevPayloadForAudit?.scheduledEndMinute === 'number' ? prevPayloadForAudit.scheduledEndMinute : null;
      const nextSched = typeof savedRecord.scheduledEndMinute === 'number' ? savedRecord.scheduledEndMinute : null;
      if (!savedRecord.deletedAt) {
        if (prevSched === null && nextSched !== null) {
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'scheduled',
            scheduledEndMinute: nextSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Đặt lịch tự ra ca lúc ${formatClockColon(nextSched)}`
          });
        } else if (prevSched !== null && nextSched !== null && prevSched !== nextSched) {
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'modified',
            scheduledEndMinute: nextSched,
            previousScheduledEndMinute: prevSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Đổi lịch tự ra ca từ ${formatClockColon(prevSched)} sang ${formatClockColon(nextSched)}`
          });
        } else if (prevSched !== null && nextSched === null && savedRecord.state === 'active') {
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'cancelled',
            previousScheduledEndMinute: prevSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Hủy lịch tự ra ca lúc ${formatClockColon(prevSched)}`
          });
        } else if (prevSched !== null && savedRecord.state === 'completed' && !savedRecord.scheduledCheckoutExecutedAt) {
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'early_checkout',
            effectiveEndMinute: savedRecord.endMinute ?? null,
            previousScheduledEndMinute: prevSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Ra ca sớm lúc ${formatClockColon(savedRecord.endMinute ?? 0)} (thay lịch ${formatClockColon(prevSched)})`
          });
        } else if (reconciledFromAutoRollover && savedRecord.state === 'completed') {
          const authVN = verifiedOfflineRolloverAuth?.authorizedAt
            ? getVietnamNowParts(new Date(verifiedOfflineRolloverAuth.authorizedAt))
            : null;
          const rolloverTag = verifiedRolloverDeviceId ? ` [${verifiedRolloverDeviceId}]` : '';
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'reconciled_offline_after_rollover',
            scheduledEndMinute: savedRecord.endMinute ?? null,
            effectiveEndMinute: savedRecord.endMinute ?? null,
            previousScheduledEndMinute: prevSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Đối chiếu lịch tự ra ca ngoại tuyến lúc ${formatClockColon(savedRecord.endMinute ?? 0)} sau khi máy chủ đã tự chuyển qua ngày${rolloverTag}${authVN ? ` (ủy quyền ngoại tuyến lúc ${formatClockColon(authVN.minuteOfDay)})` : ''}`
          });
        } else if (savedRecord.state === 'completed' && savedRecord.scheduledCheckoutExecutedAt) {
          recordScheduledCheckoutAudit(db, {
            sessionId: savedRecord.id,
            workerId: savedRecord.workerId,
            siteId: savedRecord.siteId ?? null,
            workDate: savedRecord.workDate,
            action: 'executed',
            scheduledEndMinute: savedRecord.endMinute ?? null,
            effectiveEndMinute: savedRecord.endMinute ?? null,
            previousScheduledEndMinute: prevSched,
            actualProcessedAt: nowIso,
            deviceId,
            notes: `Đồng bộ kết quả tự ra ca lúc ${formatClockColon(savedRecord.endMinute ?? 0)}`
          });
        }
      }
    }

    const logInfo = db.prepare(`
      INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at)
      VALUES (?, ?, ?, ?, ?, ?)
    `).run(entity, entityId, nextRevision, JSON.stringify(wrapped), deviceId || null, nowIso);

    const seq = Number(logInfo.lastInsertRowid);

    db.prepare(`
      INSERT INTO applied_operations (operation_id, entity, entity_id, resulting_revision, seq, created_at)
      VALUES (?, ?, ?, ?, ?, ?)
    `).run(operationId, entity, entityId, nextRevision, seq, nowIso);

    return {
      operationId,
      entity,
      entityId,
      status: 'applied',
      conflictKind: null,
      conflictingEntityId: null,
      serverRevision: nextRevision,
      conflictingServerRevision: null,
      seq,
      reason: null,
      serverPayload: null
    };
  }

  function validateWorkerDayBaseline(baseline) {
    if (!baseline || !baseline.workerId || !baseline.workDate || !baseline.expectedRevisions) {
      return null;
    }
    const liveRows = db.prepare(`
      SELECT id, revision
      FROM attendance_sessions
      WHERE worker_id = ? AND work_date = ? AND deleted_at IS NULL
    `).all(baseline.workerId, baseline.workDate);

    const liveMap = Object.create(null);
    for (const r of liveRows) liveMap[r.id] = Number(r.revision);

    const expected = baseline.expectedRevisions;
    const expectedKeys = Object.keys(expected).sort();
    const liveKeys = Object.keys(liveMap).sort();
    const matches =
      expectedKeys.length === liveKeys.length &&
      expectedKeys.every((k, i) => k === liveKeys[i] && Number(expected[k]) === liveMap[k]);

    if (!matches) {
      return {
        operationId: operations[0]?.operationId || null,
        entity: 'session',
        entityId: operations[0]?.entityId || baseline.workerId,
        status: 'conflict',
        conflictKind: 'stale_quick_text_baseline',
        conflictingEntityId: null,
        serverRevision: 0,
        conflictingServerRevision: null,
        seq: null,
        reason: 'Dữ liệu chấm công ngày này trên máy chủ đã thay đổi sau khi mở Nhập nhanh. Nội dung bạn đang nhập vẫn được giữ lại — vui lòng tải lại giờ mới nhất trước khi lưu.',
        serverPayload: null
      };
    }
    return null;
  }

  if (atomic) {
    const applyBatchAtomicTx = db.transaction(() => {
      const baselineConflict = validateWorkerDayBaseline(workerDayBaseline);
      if (baselineConflict) {
        throw new AtomicRollbackError([baselineConflict]);
      }

      const batchResults = [];
      for (const op of operations) {
        let res;
        try {
          res = executeOneOperation(op);
        } catch (err) {
          const code = err?.code || '';
          if (code.startsWith('SQLITE_CONSTRAINT')) {
            const existing = op?.entity && ENTITY_CONFIG[op.entity] ? getExistingRow(db, op.entity, op.entityId) : null;
            res = {
              operationId: op.operationId,
              entity: op.entity,
              entityId: op.entityId,
              status: 'conflict',
              conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
              conflictingEntityId: existing ? op.entityId : null,
              serverRevision: existing ? Number(existing.revision) : 0,
              conflictingServerRevision: existing ? Number(existing.revision) : null,
              seq: null,
              reason: `Ràng buộc dữ liệu máy chủ (${code})`,
              serverPayload: existing ? wrapPayload(op.entity, JSON.parse(existing.payload_json)) : null
            };
          } else {
            throw err;
          }
        }
        batchResults.push(res);
        if (res.status === 'conflict') {
          throw new AtomicRollbackError(batchResults);
        }
      }
      return batchResults;
    });

    try {
      const committedResults = applyBatchAtomicTx();
      // If a pushed schedule already reached its boundary minute during transit, execute it immediately!
      executeDueScheduledCheckouts(db, { now });
      return {
        results: committedResults,
        rolledBack: false,
        latestSeq: getLatestSeq(db),
        serverTime: now.toISOString()
      };
    } catch (err) {
      if (err instanceof AtomicRollbackError) {
        return {
          results: err.results,
          rolledBack: true,
          latestSeq: getLatestSeq(db),
          serverTime: now.toISOString()
        };
      }
      throw err;
    }
  }

  const results = [];
  const applyOneTx = db.transaction((op) => executeOneOperation(op));

  for (const op of operations) {
    try {
      results.push(applyOneTx(op));
    } catch (err) {
      const code = err?.code || '';
      if (code.startsWith('SQLITE_CONSTRAINT')) {
        const existing = op?.entity && ENTITY_CONFIG[op.entity] ? getExistingRow(db, op.entity, op.entityId) : null;
        results.push({
          operationId: op.operationId,
          entity: op.entity,
          entityId: op.entityId,
          status: 'conflict',
          conflictKind: existing ? 'same_record_revision' : 'rejected_local_creation',
          conflictingEntityId: existing ? op.entityId : null,
          serverRevision: existing ? Number(existing.revision) : 0,
          conflictingServerRevision: existing ? Number(existing.revision) : null,
          seq: null,
          reason: `Ràng buộc dữ liệu máy chủ (${code})`,
          serverPayload: existing ? wrapPayload(op.entity, JSON.parse(existing.payload_json)) : null
        });
      } else {
        throw err;
      }
    }
  }

  executeDueScheduledCheckouts(db, { now });

  return {
    results,
    rolledBack: false,
    latestSeq: getLatestSeq(db),
    serverTime: now.toISOString()
  };
}

/**
 * Executes multiple independent logical groups (e.g. per-worker bulk actions),
 * where each group commits or rolls back atomically in its own SQLite transaction.
 */
export function applyPushOperationGroups(
  db,
  deviceId,
  groups,
  { now = new Date(), supportsScheduledCheckout = false, trustedImport = false } = {}
) {
  reconcileStalePreviousDayActiveSessions(db, { now });
  const allResults = [];
  const groupResults = [];

  for (const grp of groups) {
    const ops = Array.isArray(grp?.operations) ? grp.operations : [];
    const res = applyPushOperations(db, deviceId, ops, {
      atomic: true,
      workerDayBaseline: grp?.workerDayBaseline || null,
      now,
      supportsScheduledCheckout,
      trustedImport
    });
    const conflicts = res.results.filter((r) => r.status === 'conflict');
    allResults.push(...res.results);
    groupResults.push({
      workerId: grp?.workerId ?? null,
      label: grp?.label ?? null,
      ok: !res.rolledBack && conflicts.length === 0,
      rolledBack: res.rolledBack,
      reason: conflicts.map((c) => c.reason).filter(Boolean).join('; ') || null,
      results: res.results
    });
  }

  return {
    results: allResults,
    groupResults,
    latestSeq: getLatestSeq(db),
    serverTime: now.toISOString()
  };
}

/**
 * Returns either a full authoritative snapshot (when `sinceSeq <= 0`, used for fresh installs / reinstall recovery)
 * or incremental committed changes after `sinceSeq`.
 *
 * Backward compatibility: Build 8 clients decode `changes[].entity` against a closed 7-case enum
 * without `shiftSchedule`. When `includeShiftSchedules` is false (default for un-upgraded Build 8 HTTP pulls),
 * `shiftSchedule` entries are omitted from incremental `changes[]` so Build 8 never fails JSON decoding,
 * while `snapshot.shiftSchedules` is always included on full snapshot pulls (safely ignored by Build 8).
 */
export function pullSince(
  db,
  sinceSeq,
  { includeShiftSchedules = true, backfillShiftSchedules = false, backfillSiteOwnership = false, now = new Date() } = {}
) {
  reconcileStalePreviousDayActiveSessions(db, { now });
  const parsedSince = Number.isFinite(Number(sinceSeq)) ? Math.max(0, Math.floor(Number(sinceSeq))) : 0;
  const latestSeq = getLatestSeq(db);
  const serverTime = now.toISOString();

  if (parsedSince === 0) {
    const readTable = (table) =>
      db.prepare(`SELECT payload_json FROM ${table}`).all().map((row) => JSON.parse(row.payload_json));
    const sessions = readTable('attendance_sessions').map((s) => ({ ...s, source: normalizeSessionSource(s.source) }));

    return {
      fullSnapshot: true,
      snapshot: {
        workers: readTable('workers'),
        equipment: readTable('equipment'),
        equipmentAssignments: readTable('equipment_assignments'),
        sites: readTable('work_sites'),
        sessions,
        payments: readTable('payments'),
        payrollRules: readTable('payroll_rules'),
        shiftSchedules: readTable('shift_schedules')
      },
      changes: [],
      latestSeq,
      serverTime
    };
  }

  const rows = includeShiftSchedules
    ? db.prepare(`
        SELECT seq, entity, entity_id, revision, payload_json
        FROM change_log
        WHERE seq > ?
        ORDER BY seq ASC
      `).all(parsedSince)
    : db.prepare(`
        SELECT seq, entity, entity_id, revision, payload_json
        FROM change_log
        WHERE seq > ? AND entity != 'shiftSchedule'
        ORDER BY seq ASC
      `).all(parsedSince);

  const changes = rows.map((row) => {
    const parsedPayload = JSON.parse(row.payload_json);
    if (row.entity === 'session' && parsedPayload?.session) {
      parsedPayload.session.source = normalizeSessionSource(parsedPayload.session.source);
    }
    return {
      seq: Number(row.seq),
      entity: row.entity,
      entityId: row.entity_id,
      revision: Number(row.revision),
      payload: parsedPayload
    };
  });

  const response = {
    fullSnapshot: false,
    snapshot: null,
    changes,
    latestSeq,
    serverTime
  };

  if (includeShiftSchedules && backfillShiftSchedules) {
    response.shiftSchedules = db
      .prepare('SELECT payload_json FROM shift_schedules')
      .all()
      .map((row) => JSON.parse(row.payload_json));
  }

  if (backfillSiteOwnership) {
    const readTable = (table) =>
      db.prepare(`SELECT payload_json FROM ${table}`).all().map((row) => JSON.parse(row.payload_json));
    response.siteOwnershipBackfill = {
      sites: readTable('work_sites'),
      workers: readTable('workers'),
      equipment: readTable('equipment')
    };
  }

  return response;
}
