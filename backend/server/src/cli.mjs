import fs from 'node:fs';
import Database from 'better-sqlite3';
import { openDatabase, getLatestSeq } from './db.mjs';
import { generatePairingCode, listDeviceTokens, revokeDeviceToken } from './auth.mjs';
import { hashWebPasscode } from './webAuth.mjs';

const dbPath = process.env.DB_PATH || '/app/data/il_timesheet.db';
const args = process.argv.slice(2);

function parseFlag(name, fallback = undefined) {
  const idx = args.indexOf(name);
  if (idx >= 0 && idx + 1 < args.length) return args[idx + 1];
  return fallback;
}

async function main() {
  const [group, action, target] = args;

  if (!group || group === '--help' || group === '-h') {
    console.log(`IL Timesheet Server CLI
Usage:
  node src/cli.mjs pair-code create [--ttl-minutes 30] [--label "iPhone 16 Pro Max"]
  node src/cli.mjs tokens list
  node src/cli.mjs tokens revoke <deviceId|all>
  node src/cli.mjs hash-passcode              (reads passcode from stdin)
  node src/cli.mjs backup <destPath>
  node src/cli.mjs stats
`);
    process.exit(0);
  }

  if (group === 'hash-passcode') {
    const raw = fs.readFileSync(0, 'utf8').trim();
    if (!raw) {
      console.error('Provide the passcode on stdin, e.g.: printf "%s" "<passcode>" | node src/cli.mjs hash-passcode');
      process.exit(1);
    }
    console.log(hashWebPasscode(raw));
    return;
  }

  const db = openDatabase(dbPath);
  try {
    if (group === 'pair-code' && action === 'create') {
      const ttl = Number(parseFlag('--ttl-minutes', '30'));
      const label = parseFlag('--label', 'iPhone');
      const created = generatePairingCode(db, {
        ttlMinutes: Number.isFinite(ttl) && ttl > 0 ? ttl : 30,
        label
      });
      console.log(JSON.stringify(created, null, 2));
      return;
    }

    if (group === 'tokens' && action === 'list') {
      console.log(JSON.stringify(listDeviceTokens(db), null, 2));
      return;
    }

    if (group === 'tokens' && action === 'revoke') {
      if (!target) {
        console.error('Missing <deviceId|all>');
        process.exit(1);
      }
      const revokedCount = revokeDeviceToken(db, target);
      console.log(JSON.stringify({ target, revokedCount }, null, 2));
      return;
    }

    if (group === 'backup') {
      const destPath = action;
      if (!destPath) {
        console.error('Missing <destPath>');
        process.exit(1);
      }
      // Consistent online SQLite backup (WAL-safe!)
      await db.backup(destPath);
      const verifyDb = new Database(destPath, { readonly: true });
      try {
        const integrity = verifyDb.pragma('integrity_check', { simple: true });
        if (integrity !== 'ok') {
          throw new Error(`Backup integrity check failed: ${integrity}`);
        }
        const workers = verifyDb.prepare('SELECT COUNT(*) AS c FROM workers').get().c;
        const sessions = verifyDb.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c;
        const payments = verifyDb.prepare('SELECT COUNT(*) AS c FROM payments').get().c;
        const latestSeq = getLatestSeq(verifyDb);
        console.log(JSON.stringify({
          ok: true,
          destPath,
          integrity,
          counts: { workers, sessions, payments, latestSeq }
        }));
      } finally {
        verifyDb.close();
      }
      return;
    }

    if (group === 'stats') {
      const count = (t) => db.prepare(`SELECT COUNT(*) AS c FROM ${t}`).get().c;
      console.log(JSON.stringify({
        dbPath,
        latestSeq: getLatestSeq(db),
        workers: count('workers'),
        equipment: count('equipment'),
        workSites: count('work_sites'),
        sessions: count('attendance_sessions'),
        equipmentAssignments: count('equipment_assignments'),
        payments: count('payments'),
        payrollRules: count('payroll_rules'),
        activeDevices: db.prepare('SELECT COUNT(*) AS c FROM device_tokens WHERE revoked_at IS NULL').get().c
      }, null, 2));
      return;
    }

    console.error(`Unknown command: ${args.join(' ')}`);
    process.exit(1);
  } finally {
    db.close();
  }
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
