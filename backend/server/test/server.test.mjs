import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import Database from 'better-sqlite3';

import { buildApp } from '../src/app.mjs';
import { generatePairingCode } from '../src/auth.mjs';
import { dailyWageVND, hourlyRateVND, weeklyWageVND } from '../src/payroll.mjs';

function makeTempDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'il-timesheet-test-'));
}

test('Payroll parity with shared Swift/Node fixtures', () => {
  const fixturePath = path.resolve(import.meta.dirname, '../../shared/payroll_fixtures.json');
  const fixtures = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
  assert.equal(fixtures.dailyCases.length, 11);

  for (const c of fixtures.dailyCases) {
    assert.equal(dailyWageVND(c.minutes, fixtures.rule), c.expectedWageVND, `Daily wage mismatch for ${c.label}`);
    assert.equal(hourlyRateVND(c.minutes, fixtures.rule), c.expectedRateVND, `Rate mismatch for ${c.label}`);
  }

  for (const w of fixtures.weeklyCases) {
    const res = weeklyWageVND(w.dailyMinutes, fixtures.rule);
    assert.equal(res.totalMinutes, w.expectedTotalMinutes, `Weekly minutes mismatch for ${w.label}`);
    assert.equal(res.totalWageVND, w.expectedWeeklyWageVND, `Weekly wage mismatch for ${w.label}`);
  }
});

test('Auth pairing, single-use code, unauthorized 401, revocation, and health checks', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'test.db');
  const app = buildApp({ dbPath, pairingMaxAttempts: 5 });

  try {
    // Health checks
    const live = await app.inject({ method: 'GET', url: '/health/live' });
    assert.equal(live.statusCode, 200);
    assert.equal(live.json().ok, true);

    const ready = await app.inject({ method: 'GET', url: '/health/ready' });
    assert.equal(ready.statusCode, 200);
    assert.equal(ready.json().db, 'ok');

    // No web admin UI
    const rootRes = await app.inject({ method: 'GET', url: '/' });
    assert.equal(rootRes.statusCode, 404);

    // Unauthorized rejection without token
    const unauth = await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0' });
    assert.equal(unauth.statusCode, 401);

    // Generate pairing code & pair device
    const codeInfo = generatePairingCode(app.db, { ttlMinutes: 15, label: 'Test iPhone' });
    const pairRes = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: codeInfo.pairingCode, deviceName: 'iPhone 16 Pro Max' }
    });
    assert.equal(pairRes.statusCode, 200);
    const paired = pairRes.json();
    assert.ok(paired.token.startsWith('ilt_'));
    assert.ok(paired.deviceId);

    // Reusing the same single-use pairing code must fail with 401
    const reuseRes = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: codeInfo.pairingCode, deviceName: 'Rogue Device' }
    });
    assert.equal(reuseRes.statusCode, 401);

    // Verify /api/v1/auth/me works with bearer token
    const meRes = await app.inject({
      method: 'GET',
      url: '/api/v1/auth/me',
      headers: { authorization: `Bearer ${paired.token}` }
    });
    assert.equal(meRes.statusCode, 200);
    assert.equal(meRes.json().deviceId, paired.deviceId);

    // Revoke token -> subsequent API calls MUST return 401
    const revokeRes = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/revoke',
      headers: { authorization: `Bearer ${paired.token}` },
      payload: {}
    });
    assert.equal(revokeRes.statusCode, 200);
    assert.equal(revokeRes.json().revoked, true);

    const afterRevoke = await app.inject({
      method: 'GET',
      url: '/api/v1/auth/me',
      headers: { authorization: `Bearer ${paired.token}` }
    });
    assert.equal(afterRevoke.statusCode, 401);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Transactional push, idempotent retry, conflict detection, equipment handover enforcement, reinstall recovery, and online backup', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'test.db');
  const app = buildApp({ dbPath });

  try {
    const code = generatePairingCode(app.db, { ttlMinutes: 15 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone Owner' }
    })).json();
    const authHeaders = { authorization: `Bearer ${pair.token}` };

    const now = new Date().toISOString();
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const sA1 = crypto.randomUUID().toUpperCase();
    const sB1 = crypto.randomUUID().toUpperCase();
    const pay1 = crypto.randomUUID().toUpperCase();

    const opWorkerA = crypto.randomUUID().toUpperCase();
    const opWorkerB = crypto.randomUUID().toUpperCase();
    const opEq1 = crypto.randomUUID().toUpperCase();
    const opSessionA = crypto.randomUUID().toUpperCase();

    // 1. Push workers, equipment, and Worker A active session with IL-001
    const push1Payload = {
      deviceId: pair.deviceId,
      operations: [
        {
          operationId: opWorkerA,
          entity: 'worker',
          entityId: wA,
          baseRevision: 0,
          payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1982, notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } }
        },
        {
          operationId: opWorkerB,
          entity: 'worker',
          entityId: wB,
          baseRevision: 0,
          payload: { worker: { id: wB, fullName: 'Trần Văn B', birthYear: 1988, notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } }
        },
        {
          operationId: opEq1,
          entity: 'equipment',
          entityId: eq1,
          baseRevision: 0,
          payload: { equipment: { id: eq1, code: 'IL-001', normalizedCode: 'IL-001', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } }
        },
        {
          operationId: opSessionA,
          entity: 'session',
          entityId: sA1,
          baseRevision: 0,
          payload: {
            session: {
              id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: null,
              state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
            }
          }
        }
      ]
    };

    const push1 = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: push1Payload })).json();
    assert.equal(push1.results.length, 4);
    assert.ok(push1.results.every((r) => r.status === 'applied' && r.serverRevision === 1));

    // 2. Lost-response retry: exact same operationIds return `duplicate` with zero extra rows!
    const retry1 = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: push1Payload })).json();
    assert.ok(retry1.results.every((r) => r.status === 'duplicate' && r.serverRevision === 1));
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c, 1);

    // 3. Double active equipment assignment MUST be rejected as cross-record conflict with distinct conflictingEntityId and serverRevision == 0
    const doubleEqPush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: sB1,
            baseRevision: 0,
            payload: {
              session: {
                id: sB1, workerId: wB, workDate: '2026-12-21', startMinute: 420, endMinute: null,
                state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(doubleEqPush.results[0].status, 'conflict');
    assert.equal(doubleEqPush.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(doubleEqPush.results[0].conflictingEntityId, sA1);
    assert.equal(doubleEqPush.results[0].serverRevision, 0);
    assert.equal(doubleEqPush.results[0].conflictingServerRevision, 1);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c, 1);

    // 3b. Rejected local creation without server counterpart (FK violation)
    const ghostSessionId = crypto.randomUUID().toUpperCase();
    const fkReject = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: ghostSessionId,
            baseRevision: 0,
            payload: {
              session: {
                id: ghostSessionId, workerId: crypto.randomUUID().toUpperCase(), workDate: '2026-12-21',
                startMinute: 480, endMinute: 540, state: 'completed', equipmentId: eq1, source: 'ios_app', notes: '',
                createdAt: now, updatedAt: now, revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(fkReject.results[0].status, 'conflict');
    assert.equal(fkReject.results[0].conflictKind, 'rejected_local_creation');
    assert.equal(fkReject.results[0].conflictingEntityId, null);
    assert.equal(fkReject.results[0].serverPayload, null);

    // 4. End Worker A session (returns IL-001) -> Worker B immediately reuses IL-001!
    const handoverPush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: sA1,
            baseRevision: 1,
            payload: {
              session: {
                id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: 570,
                state: 'completed', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 2
              }
            }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: sB1,
            baseRevision: 0,
            payload: {
              session: {
                id: sB1, workerId: wB, workDate: '2026-12-21', startMinute: 575, endMinute: null,
                state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
              }
            }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'payment',
            entityId: pay1,
            baseRevision: 0,
            payload: {
              payment: {
                id: pay1, workerId: wA, weekStart: '2026-12-21', amountVND: 90000, paidAt: now,
                note: 'Trả lương', idempotencyKey: 'pay-key-1', isVoided: false, createdAt: now, updatedAt: now, revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.ok(handoverPush.results.every((r) => r.status === 'applied'));
    assert.equal(handoverPush.results[0].serverRevision, 2);

    // 5. Optimistic concurrency conflict (same-record): stale baseRevision=1 on sA1 (now rev 2)
    const stalePush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: sA1,
            baseRevision: 1,
            payload: {
              session: {
                id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: 600,
                state: 'completed', equipmentId: eq1, source: 'ios_app', notes: 'Stale', createdAt: now, updatedAt: now, revision: 2
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(stalePush.results[0].status, 'conflict');
    assert.equal(stalePush.results[0].conflictKind, 'same_record_revision');
    assert.equal(stalePush.results[0].conflictingEntityId, sA1);
    assert.equal(stalePush.results[0].serverRevision, 2);
    assert.equal(stalePush.results[0].serverPayload.session.endMinute, 570);

    // 5b. Duplicate payment cross-record conflict (different payment ID sharing idempotencyKey 'pay-key-1')
    const dupPayId = crypto.randomUUID().toUpperCase();
    const dupPayPush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'payment',
            entityId: dupPayId,
            baseRevision: 0,
            payload: {
              payment: {
                id: dupPayId, workerId: wA, weekStart: '2026-12-21', amountVND: 90000, paidAt: now,
                note: 'Duplicate', idempotencyKey: 'pay-key-1', isVoided: false, createdAt: now, updatedAt: now, revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(dupPayPush.results[0].status, 'conflict');
    assert.equal(dupPayPush.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(dupPayPush.results[0].conflictingEntityId, pay1);
    assert.equal(dupPayPush.results[0].serverRevision, 0);
    assert.equal(dupPayPush.results[0].conflictingServerRevision, 1);

    // 6. Full reinstall recovery pull (since=0) + incremental pull (since=4)
    const fullPull = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: authHeaders })).json();
    assert.equal(fullPull.fullSnapshot, true);
    assert.equal(fullPull.snapshot.workers.length, 2);
    assert.equal(fullPull.snapshot.sessions.length, 2);
    assert.equal(fullPull.snapshot.payments.length, 1);

    const deltaPull = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=4', headers: authHeaders })).json();
    assert.equal(deltaPull.fullSnapshot, false);
    assert.equal(deltaPull.changes.length, 3);

    // 7. WAL-consistent online backup & isolated restore verification
    const backupFile = path.join(dir, 'backup.db');
    await app.db.backup(backupFile);
    const restoredDb = new Database(backupFile, { readonly: true });
    try {
      assert.equal(restoredDb.pragma('integrity_check', { simple: true }), 'ok');
      assert.equal(restoredDb.prepare('SELECT COUNT(*) AS c FROM workers').get().c, 2);
      assert.equal(restoredDb.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c, 2);
      assert.equal(restoredDb.prepare('SELECT COUNT(*) AS c FROM payments').get().c, 1);
    } finally {
      restoredDb.close();
    }
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
