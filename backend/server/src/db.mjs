import Database from 'better-sqlite3';
import fs from 'node:fs';
import path from 'node:path';
import { UNIVERSAL_ROUNDING_STEP_VND, V1_PAYROLL_RULE, V2_PAYROLL_RULE } from './payroll.mjs';

export const SCHEMA_VERSION = 4;

export function normalizeEquipmentCode(raw) {
  return String(raw ?? '')
    .trim()
    .replace(/\s+/g, ' ')
    .toUpperCase();
}

export function normalizeWorkerCCCD(raw) {
  if (raw === null || raw === undefined) return null;
  const trimmed = String(raw).trim();
  return trimmed.length === 0 ? null : trimmed;
}

export function isValidWorkerCCCD(value) {
  return typeof value === 'string' && /^\d{12}$/.test(value);
}

export function openDatabase(dbPath) {
  const dir = path.dirname(dbPath);
  if (dir && dir !== '.' && !fs.existsSync(dir)) {
    fs.mkdirSync(dir, { recursive: true });
  }

  const db = new Database(dbPath);
  db.pragma('journal_mode = WAL');
  db.pragma('synchronous = FULL');
  db.pragma('foreign_keys = ON');
  db.pragma('busy_timeout = 5000');
  db.pragma('temp_store = MEMORY');

  migrate(db);
  return db;
}

function migrate(db) {
  db.exec(`
    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS workers (
      id TEXT PRIMARY KEY,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS equipment (
      id TEXT PRIMARY KEY,
      normalized_code TEXT NOT NULL,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS work_sites (
      id TEXT PRIMARY KEY,
      normalized_name TEXT NOT NULL,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS payroll_rules (
      id TEXT PRIMARY KEY,
      effective_from TEXT NOT NULL,
      revision INTEGER NOT NULL,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS shift_schedules (
      id TEXT PRIMARY KEY,
      work_date TEXT NOT NULL UNIQUE,
      evening_start_minute INTEGER NOT NULL,
      evening_end_minute INTEGER NOT NULL,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS attendance_sessions (
      id TEXT PRIMARY KEY,
      worker_id TEXT NOT NULL,
      work_date TEXT NOT NULL,
      state TEXT NOT NULL,
      equipment_id TEXT,
      site_id TEXT,
      scheduled_end_minute INTEGER,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      FOREIGN KEY (worker_id) REFERENCES workers(id),
      FOREIGN KEY (equipment_id) REFERENCES equipment(id),
      FOREIGN KEY (site_id) REFERENCES work_sites(id)
    );

    CREATE TABLE IF NOT EXISTS scheduled_checkout_audit (
      id TEXT PRIMARY KEY,
      session_id TEXT NOT NULL,
      worker_id TEXT NOT NULL,
      site_id TEXT,
      work_date TEXT NOT NULL,
      action TEXT NOT NULL,
      scheduled_end_minute INTEGER,
      effective_end_minute INTEGER,
      previous_scheduled_end_minute INTEGER,
      actual_processed_at TEXT NOT NULL,
      device_id TEXT,
      notes TEXT NOT NULL DEFAULT ''
    );

    CREATE TABLE IF NOT EXISTS equipment_assignments (
      id TEXT PRIMARY KEY,
      equipment_id TEXT NOT NULL,
      worker_id TEXT NOT NULL,
      session_id TEXT,
      work_date TEXT NOT NULL,
      returned_at TEXT,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      FOREIGN KEY (equipment_id) REFERENCES equipment(id),
      FOREIGN KEY (worker_id) REFERENCES workers(id),
      FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)
    );

    CREATE TABLE IF NOT EXISTS payments (
      id TEXT PRIMARY KEY,
      worker_id TEXT NOT NULL,
      week_start TEXT NOT NULL,
      idempotency_key TEXT NOT NULL UNIQUE,
      is_voided INTEGER NOT NULL DEFAULT 0,
      revision INTEGER NOT NULL,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      FOREIGN KEY (worker_id) REFERENCES workers(id)
    );

    CREATE TABLE IF NOT EXISTS applied_operations (
      operation_id TEXT PRIMARY KEY,
      entity TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      resulting_revision INTEGER NOT NULL,
      seq INTEGER NOT NULL,
      created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS change_log (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      entity TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      revision INTEGER NOT NULL,
      payload_json TEXT NOT NULL,
      device_id TEXT,
      created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS device_tokens (
      device_id TEXT PRIMARY KEY,
      device_name TEXT NOT NULL,
      token_hash TEXT NOT NULL UNIQUE,
      created_at TEXT NOT NULL,
      last_seen_at TEXT,
      revoked_at TEXT
    );

    CREATE TABLE IF NOT EXISTS pairing_codes (
      code_hash TEXT PRIMARY KEY,
      label TEXT,
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      consumed_at TEXT,
      consumed_by_device_id TEXT
    );

    CREATE TABLE IF NOT EXISTS web_sessions (
      token_hash TEXT PRIMARY KEY,
      csrf_token TEXT NOT NULL,
      created_at TEXT NOT NULL,
      last_seen_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      revoked_at TEXT,
      ip_hint TEXT,
      ua_hash TEXT
    );

    CREATE TABLE IF NOT EXISTS web_login_failures (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      ip_hash TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
  `);

  // Additive migration: workers.cccd and workers.site_id / equipment.site_id columns
  const workerCols = db.prepare('PRAGMA table_info(workers)').all();
  if (!workerCols.some((c) => c.name === 'cccd')) {
    db.exec('ALTER TABLE workers ADD COLUMN cccd TEXT;');
    const existingWorkers = db.prepare('SELECT id, payload_json FROM workers').all();
    const updateWorkerCccd = db.prepare('UPDATE workers SET cccd = ? WHERE id = ?');
    for (const row of existingWorkers) {
      try {
        const parsed = JSON.parse(row.payload_json);
        const cccd = normalizeWorkerCCCD(parsed?.cccd);
        if (cccd) updateWorkerCccd.run(cccd, row.id);
      } catch {
        // ignore malformed legacy json
      }
    }
  }
  if (!workerCols.some((c) => c.name === 'site_id')) {
    db.exec('ALTER TABLE workers ADD COLUMN site_id TEXT;');
    const existingWorkers = db.prepare('SELECT id, payload_json FROM workers').all();
    const updateWorkerSite = db.prepare('UPDATE workers SET site_id = ? WHERE id = ?');
    for (const row of existingWorkers) {
      try {
        const parsed = JSON.parse(row.payload_json);
        const sid = typeof parsed?.siteId === 'string' && parsed.siteId.trim() ? parsed.siteId.trim() : null;
        if (sid) updateWorkerSite.run(sid, row.id);
      } catch {
        // ignore malformed legacy json
      }
    }
  }

  const equipmentCols = db.prepare('PRAGMA table_info(equipment)').all();
  if (!equipmentCols.some((c) => c.name === 'site_id')) {
    db.exec('ALTER TABLE equipment ADD COLUMN site_id TEXT;');
    const existingEq = db.prepare('SELECT id, payload_json FROM equipment').all();
    const updateEqSite = db.prepare('UPDATE equipment SET site_id = ? WHERE id = ?');
    for (const row of existingEq) {
      try {
        const parsed = JSON.parse(row.payload_json);
        const sid = typeof parsed?.siteId === 'string' && parsed.siteId.trim() ? parsed.siteId.trim() : null;
        if (sid) updateEqSite.run(sid, row.id);
      } catch {
        // ignore malformed legacy json
      }
    }
  }

  const sessionCols = db.prepare('PRAGMA table_info(attendance_sessions)').all();
  if (!sessionCols.some((c) => c.name === 'scheduled_end_minute')) {
    db.exec('ALTER TABLE attendance_sessions ADD COLUMN scheduled_end_minute INTEGER;');
    const existingSessions = db.prepare('SELECT id, state, deleted_at, payload_json FROM attendance_sessions').all();
    const updateSched = db.prepare('UPDATE attendance_sessions SET scheduled_end_minute = ? WHERE id = ?');
    for (const row of existingSessions) {
      if (row.deleted_at !== null || row.state !== 'active') continue;
      try {
        const parsed = JSON.parse(row.payload_json);
        if (typeof parsed?.scheduledEndMinute === 'number' && Number.isInteger(parsed.scheduledEndMinute)) {
          updateSched.run(parsed.scheduledEndMinute, row.id);
        }
      } catch {
        // ignore malformed legacy json
      }
    }
  }

  const webSessionCols = db.prepare('PRAGMA table_info(web_sessions)').all();
  if (!webSessionCols.some((c) => c.name === 'reconciled_repair_seq')) {
    db.exec('ALTER TABLE web_sessions ADD COLUMN reconciled_repair_seq INTEGER;');
  }

  // Schema v1 -> v2 upgrade: enforce FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)
  // on pre-existing databases while preserving valid historical records and quarantining any orphans.
  const fkList = db.prepare('PRAGMA foreign_key_list(equipment_assignments)').all();
  const hasSessionFk = fkList.some((fk) => fk.from === 'session_id' && fk.table === 'attendance_sessions');

  if (!hasSessionFk) {
    db.pragma('foreign_keys = OFF');
    const rebuildAssignmentsTx = db.transaction(() => {
      db.exec(`
        CREATE TABLE IF NOT EXISTS orphaned_equipment_assignments_backup (
          id TEXT PRIMARY KEY,
          equipment_id TEXT NOT NULL,
          worker_id TEXT NOT NULL,
          session_id TEXT,
          work_date TEXT NOT NULL,
          returned_at TEXT,
          revision INTEGER NOT NULL,
          deleted_at TEXT,
          updated_at TEXT NOT NULL,
          payload_json TEXT NOT NULL,
          quarantined_at TEXT NOT NULL
        );

        INSERT OR IGNORE INTO orphaned_equipment_assignments_backup (
          id, equipment_id, worker_id, session_id, work_date, returned_at,
          revision, deleted_at, updated_at, payload_json, quarantined_at
        )
        SELECT
          ea.id, ea.equipment_id, ea.worker_id, ea.session_id, ea.work_date, ea.returned_at,
          ea.revision, ea.deleted_at, ea.updated_at, ea.payload_json, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
        FROM equipment_assignments ea
        LEFT JOIN attendance_sessions s ON ea.session_id = s.id
        WHERE ea.session_id IS NOT NULL AND s.id IS NULL;

        CREATE TABLE equipment_assignments_v2 (
          id TEXT PRIMARY KEY,
          equipment_id TEXT NOT NULL,
          worker_id TEXT NOT NULL,
          session_id TEXT,
          work_date TEXT NOT NULL,
          returned_at TEXT,
          revision INTEGER NOT NULL,
          deleted_at TEXT,
          updated_at TEXT NOT NULL,
          payload_json TEXT NOT NULL,
          FOREIGN KEY (equipment_id) REFERENCES equipment(id),
          FOREIGN KEY (worker_id) REFERENCES workers(id),
          FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)
        );

        INSERT INTO equipment_assignments_v2 (
          id, equipment_id, worker_id, session_id, work_date, returned_at,
          revision, deleted_at, updated_at, payload_json
        )
        SELECT
          ea.id, ea.equipment_id, ea.worker_id, ea.session_id, ea.work_date, ea.returned_at,
          ea.revision, ea.deleted_at, ea.updated_at, ea.payload_json
        FROM equipment_assignments ea
        WHERE ea.session_id IS NULL
           OR EXISTS (SELECT 1 FROM attendance_sessions s WHERE s.id = ea.session_id);

        DROP TABLE equipment_assignments;
        ALTER TABLE equipment_assignments_v2 RENAME TO equipment_assignments;

        DELETE FROM change_log
        WHERE entity = 'equipmentAssignment'
          AND entity_id IN (SELECT id FROM orphaned_equipment_assignments_backup);
      `);
    });

    try {
      rebuildAssignmentsTx();
    } finally {
      db.pragma('foreign_keys = ON');
    }

    const fkViolations = db.pragma('foreign_key_check');
    if (fkViolations.length > 0) {
      throw new Error(`Foreign key check failed after v2 migration: ${JSON.stringify(fkViolations)}`);
    }
  }

  db.exec(`
    CREATE UNIQUE INDEX IF NOT EXISTS idx_active_equipment_session
      ON attendance_sessions(equipment_id)
      WHERE state = 'active' AND deleted_at IS NULL AND equipment_id IS NOT NULL;

    CREATE UNIQUE INDEX IF NOT EXISTS idx_active_worker_session
      ON attendance_sessions(worker_id)
      WHERE state = 'active' AND deleted_at IS NULL;

    CREATE UNIQUE INDEX IF NOT EXISTS idx_active_equipment_assignment
      ON equipment_assignments(equipment_id)
      WHERE returned_at IS NULL AND deleted_at IS NULL;

    CREATE INDEX IF NOT EXISTS idx_sessions_worker_date
      ON attendance_sessions(worker_id, work_date);

    CREATE INDEX IF NOT EXISTS idx_sessions_scheduled_due
      ON attendance_sessions(work_date, scheduled_end_minute)
      WHERE deleted_at IS NULL AND state = 'active' AND scheduled_end_minute IS NOT NULL;

    CREATE INDEX IF NOT EXISTS idx_scheduled_checkout_audit_session
      ON scheduled_checkout_audit(session_id, actual_processed_at);

    CREATE INDEX IF NOT EXISTS idx_assignments_equipment
      ON equipment_assignments(equipment_id, returned_at);

    CREATE INDEX IF NOT EXISTS idx_assignments_session
      ON equipment_assignments(session_id);

    CREATE INDEX IF NOT EXISTS idx_change_log_seq
      ON change_log(seq);

    CREATE INDEX IF NOT EXISTS idx_shift_schedules_date
      ON shift_schedules(work_date);
  `);

  // Normalize any legacy non-canonical equipment normalized_code entries before enforcing uniqueness.
  const eqRows = db.prepare('SELECT id, normalized_code, payload_json FROM equipment').all();
  const updateNormalized = db.prepare('UPDATE equipment SET normalized_code = ?, payload_json = ? WHERE id = ?');
  for (const row of eqRows) {
    const parsed = JSON.parse(row.payload_json);
    const canonical = normalizeEquipmentCode(parsed.code || row.normalized_code);
    if (canonical && (row.normalized_code !== canonical || parsed.code !== canonical || parsed.normalizedCode !== canonical)) {
      parsed.code = canonical;
      parsed.normalizedCode = canonical;
      updateNormalized.run(canonical, JSON.stringify(parsed), row.id);
    }
  }

  db.exec(`
    DROP INDEX IF EXISTS idx_equipment_unique_canonical_code;
    DROP INDEX IF EXISTS idx_workers_unique_cccd;

    CREATE UNIQUE INDEX IF NOT EXISTS idx_equipment_unique_site_code
      ON equipment(COALESCE(site_id, ''), UPPER(TRIM(normalized_code)));

    CREATE UNIQUE INDEX IF NOT EXISTS idx_workers_unique_site_cccd
      ON workers(COALESCE(site_id, ''), cccd)
      WHERE cccd IS NOT NULL;

    CREATE INDEX IF NOT EXISTS idx_web_login_failures_time
      ON web_login_failures(created_at);

    CREATE INDEX IF NOT EXISTS idx_workers_site_id
      ON workers(site_id);

    CREATE INDEX IF NOT EXISTS idx_equipment_site_id
      ON equipment(site_id);
  `);

  // Seed versioned default payroll rules (universal 1,000 VND rounding across all historical,
  // present, and future dates under v2.7.5) without altering any explicit custom operator rules.
  const existingRulesCount = db.prepare('SELECT COUNT(*) AS c FROM payroll_rules').get().c;
  const hasV2OrNewer = db.prepare("SELECT id FROM payroll_rules WHERE effective_from >= '2026-12-20' LIMIT 1").get();
  if (existingRulesCount === 0) {
    const insRule = db.prepare(
      'INSERT OR IGNORE INTO payroll_rules (id, effective_from, revision, updated_at, payload_json) VALUES (?, ?, ?, ?, ?)'
    );
    insRule.run(V1_PAYROLL_RULE.id, V1_PAYROLL_RULE.effectiveFrom, V1_PAYROLL_RULE.revision, V1_PAYROLL_RULE.updatedAt, JSON.stringify(V1_PAYROLL_RULE));
    insRule.run(V2_PAYROLL_RULE.id, V2_PAYROLL_RULE.effectiveFrom, V2_PAYROLL_RULE.revision, V2_PAYROLL_RULE.updatedAt, JSON.stringify(V2_PAYROLL_RULE));
  } else if (!hasV2OrNewer) {
    const onlyV1 = existingRulesCount === 1 && Boolean(db.prepare('SELECT id FROM payroll_rules WHERE id = ?').get(V1_PAYROLL_RULE.id));
    if (onlyV1) {
      db.prepare(
        'INSERT OR IGNORE INTO payroll_rules (id, effective_from, revision, updated_at, payload_json) VALUES (?, ?, ?, ?, ?)'
      ).run(V2_PAYROLL_RULE.id, V2_PAYROLL_RULE.effectiveFrom, V2_PAYROLL_RULE.revision, V2_PAYROLL_RULE.updatedAt, JSON.stringify(V2_PAYROLL_RULE));
    }
  }

  // Idempotent migration (v2.7.6): upgrade ANY payroll rule (built-in OR custom) whose
  // roundingStepVND != 1000 to universal 1,000 VND and append a change_log entry so all paired
  // clients automatically receive the authoritative 1,000 VND rule on their next incremental pull.
  const allRuleRows = db.prepare('SELECT id, revision, updated_at, payload_json FROM payroll_rules').all();
  const nonUniversalRules = [];
  for (const row of allRuleRows) {
    let parsed = null;
    try { parsed = JSON.parse(row.payload_json); } catch { parsed = null; }
    if (parsed && Number(parsed.roundingStepVND ?? parsed.roundingIncrementVND) !== UNIVERSAL_ROUNDING_STEP_VND) {
      nonUniversalRules.push({ row, parsed });
    }
  }
  if (nonUniversalRules.length > 0) {
    const nowIso = new Date().toISOString();
    const upgradeRulesTx = db.transaction(() => {
      const updateStmt = db.prepare('UPDATE payroll_rules SET revision = ?, updated_at = ?, payload_json = ? WHERE id = ?');
      const logStmt = db.prepare(
        'INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
      );
      for (const { row, parsed } of nonUniversalRules) {
        const nextRev = Number(row.revision || 0) + 1;
        const upgradedPayload = {
          ...parsed,
          roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND,
          revision: nextRev,
          updatedAt: nowIso
        };
        const payloadJson = JSON.stringify(upgradedPayload);
        const wrappedJson = JSON.stringify({ payrollRule: upgradedPayload });
        updateStmt.run(nextRev, nowIso, payloadJson, row.id);
        logStmt.run('payrollRule', row.id, nextRev, wrappedJson, 'server-migration', nowIso);
      }
    });
    upgradeRulesTx();
  }

  // Ensure immutable legacy default Site identity is anchored before serving traffic
  ensureLegacyDefaultSiteIdentity(db);

  db.prepare(`INSERT OR REPLACE INTO meta (key, value) VALUES ('schema_version', ?)`).run(String(SCHEMA_VERSION));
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

/**
 * Anchors the original legacy default Site ("Trịnh Xá") using an immutable `isLegacyDefault: true`
 * flag on `work_sites.payload_json` and `meta['legacy_default_site_id']`, so renaming or archiving
 * that Site or creating a new Site named "Trịnh Xá" never reassigns historical `site_id IS NULL` records.
 */
export function ensureLegacyDefaultSiteIdentity(db) {
  const metaRow = db.prepare("SELECT value FROM meta WHERE key = 'legacy_default_site_id'").get();
  const metaSiteId = typeof metaRow?.value === 'string' && metaRow.value.trim() ? metaRow.value.trim() : null;

  const liveSites = db
    .prepare('SELECT id, normalized_name, revision, updated_at, payload_json FROM work_sites WHERE deleted_at IS NULL ORDER BY rowid ASC')
    .all()
    .map((r) => {
      let payload = null;
      try { payload = JSON.parse(r.payload_json); } catch { payload = null; }
      return { row: r, payload };
    })
    .filter((entry) => entry.payload && !entry.payload.deletedAt);

  if (liveSites.length === 0) return null;

  const flagged = liveSites.find((e) => e.payload.isLegacyDefault === true);
  if (flagged) {
    if (metaSiteId !== flagged.row.id) {
      db.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES ('legacy_default_site_id', ?)").run(flagged.row.id);
    }
    return flagged.row.id;
  }

  let target = metaSiteId ? liveSites.find((e) => e.row.id === metaSiteId) : null;
  if (!target) {
    target = liveSites.find((e) => foldVietnameseSiteName(e.payload.name || e.row.normalized_name) === 'trinh xa') || null;
  }
  if (!target) return null;

  const nextRev = Number(target.row.revision || 0) + 1;
  const nowIso = new Date().toISOString();
  const updatedPayload = {
    ...target.payload,
    isLegacyDefault: true,
    revision: nextRev,
    updatedAt: target.payload.updatedAt || nowIso
  };
  const payloadJson = JSON.stringify(updatedPayload);
  const wrappedJson = JSON.stringify({ workSite: updatedPayload });

  const anchorTx = db.transaction(() => {
    db.prepare('UPDATE work_sites SET revision = ?, payload_json = ? WHERE id = ?')
      .run(nextRev, payloadJson, target.row.id);
    db.prepare(
      'INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, ?, ?, ?, ?)'
    ).run('workSite', target.row.id, nextRev, wrappedJson, 'server-migration', nowIso);
    db.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES ('legacy_default_site_id', ?)")
      .run(target.row.id);
  });
  anchorTx();
  return target.row.id;
}

export function getLatestSeq(db) {
  const row = db.prepare('SELECT COALESCE(MAX(seq), 0) AS latest FROM change_log').get();
  return Number(row?.latest ?? 0);
}

export function checkDatabaseReady(db) {
  const row = db.prepare('SELECT 1 AS ok').get();
  return row?.ok === 1;
}
