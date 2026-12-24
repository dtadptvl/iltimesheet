import Database from 'better-sqlite3';
import fs from 'node:fs';
import path from 'node:path';

export const SCHEMA_VERSION = 1;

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

    CREATE TABLE IF NOT EXISTS attendance_sessions (
      id TEXT PRIMARY KEY,
      worker_id TEXT NOT NULL,
      work_date TEXT NOT NULL,
      state TEXT NOT NULL,
      equipment_id TEXT,
      site_id TEXT,
      revision INTEGER NOT NULL,
      deleted_at TEXT,
      updated_at TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      FOREIGN KEY (worker_id) REFERENCES workers(id),
      FOREIGN KEY (equipment_id) REFERENCES equipment(id),
      FOREIGN KEY (site_id) REFERENCES work_sites(id)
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
      FOREIGN KEY (worker_id) REFERENCES workers(id)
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

    CREATE UNIQUE INDEX IF NOT EXISTS idx_active_equipment_session
      ON attendance_sessions(equipment_id)
      WHERE state = 'active' AND deleted_at IS NULL AND equipment_id IS NOT NULL;

    CREATE UNIQUE INDEX IF NOT EXISTS idx_active_worker_session
      ON attendance_sessions(worker_id)
      WHERE state = 'active' AND deleted_at IS NULL;

    CREATE INDEX IF NOT EXISTS idx_sessions_worker_date
      ON attendance_sessions(worker_id, work_date);

    CREATE INDEX IF NOT EXISTS idx_assignments_equipment
      ON equipment_assignments(equipment_id, returned_at);

    CREATE INDEX IF NOT EXISTS idx_change_log_seq
      ON change_log(seq);
  `);

  db.prepare(`INSERT OR REPLACE INTO meta (key, value) VALUES ('schema_version', ?)`).run(String(SCHEMA_VERSION));
}

export function getLatestSeq(db) {
  const row = db.prepare('SELECT COALESCE(MAX(seq), 0) AS latest FROM change_log').get();
  return Number(row?.latest ?? 0);
}

export function checkDatabaseReady(db) {
  const row = db.prepare('SELECT 1 AS ok').get();
  return row?.ok === 1;
}
