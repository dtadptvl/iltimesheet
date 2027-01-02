import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import Database from 'better-sqlite3';

import { buildApp } from '../src/app.mjs';
import { generatePairingCode } from '../src/auth.mjs';
import { openDatabase, SCHEMA_VERSION } from '../src/db.mjs';
import { hashWebPasscode } from '../src/webAuth.mjs';
import { applyPushOperations, maxAuthorizedEndMinute, pullSince, suggestedCheckoutMinute, suggestedRoundedStartMinute } from '../src/sync.mjs';
import { dailyWageVND, hourlyRateVND, ruleForDate, weeklyWageVND } from '../src/payroll.mjs';
import { auditJan2MorningClassification, executeJan2MorningClassification } from '../src/migrations/classifyJan2Morning.mjs';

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
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, pairingMaxAttempts: 5 });

  try {
    // Health checks
    const live = await app.inject({ method: 'GET', url: '/health/live' });
    assert.equal(live.statusCode, 200);
    assert.equal(live.json().ok, true);

    const ready = await app.inject({ method: 'GET', url: '/health/ready' });
    assert.equal(ready.statusCode, 200);
    assert.equal(ready.json().db, 'ok');

    // Unknown API routes return 404
    const unknownApiRes = await app.inject({ method: 'GET', url: '/api/v1/does-not-exist' });
    assert.equal(unknownApiRes.statusCode, 404);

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
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, nowProvider: () => new Date('2026-12-21T10:35:00+07:00') });

  try {
    const code = generatePairingCode(app.db, { ttlMinutes: 15 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone Owner' }
    })).json();
    const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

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
              id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 420, endMinute: null, scheduledEndMinute: 660,
              state: 'active', shift: 'morning', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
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
                id: sB1, workerId: wB, workDate: '2026-12-21', startMinute: 420, endMinute: null, scheduledEndMinute: 660,
                state: 'active', shift: 'morning', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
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
                id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 420, endMinute: 630,
                state: 'completed', shift: 'morning', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 2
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
                id: sB1, workerId: wB, workDate: '2026-12-21', startMinute: 635, endMinute: null, scheduledEndMinute: 660,
                state: 'active', shift: 'morning', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1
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
                id: pay1, workerId: wA, weekStart: '2026-12-21', cycleEnd: '2026-12-27', amountVND: 88000, expectedOutstandingVND: 88000, paidAt: now,
                note: 'Trả lương', idempotencyKey: 'pay-key-1', allocations: [{ workDate: '2026-12-21', amountVND: 88000 }], isVoided: false, createdAt: now, updatedAt: now, revision: 1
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
    assert.equal(stalePush.results[0].serverPayload.session.endMinute, 630);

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

test('P1 Equipment Assignment Integrity (Tests A, B, C, D & SQLite FK enforcement)', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'integrity.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, nowProvider: () => new Date('2026-12-21T13:00:00+07:00') });

  try {
    // Verify SQLite schema version and actual FOREIGN KEY (session_id) constraint on equipment_assignments
    assert.equal(app.db.prepare("SELECT value FROM meta WHERE key = 'schema_version'").get().value, String(SCHEMA_VERSION));
    const fkList = app.db.pragma('foreign_key_list(equipment_assignments)');
    assert.ok(fkList.some((fk) => fk.from === 'session_id' && fk.table === 'attendance_sessions'), 'Missing FK equipment_assignments.session_id -> attendance_sessions(id)');

    const code = generatePairingCode(app.db, { ttlMinutes: 15 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone Owner' }
    })).json();
    const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const now = '2026-12-21T06:00:00.000Z';
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const wC = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq2 = crypto.randomUUID().toUpperCase();
    const eq15 = crypto.randomUUID().toUpperCase();
    const eq08 = crypto.randomUUID().toUpperCase();
    const eq20 = crypto.randomUUID().toUpperCase();

    const sA1 = crypto.randomUUID().toUpperCase();
    const aA1 = crypto.randomUUID().toUpperCase();
    const sB1 = crypto.randomUUID().toUpperCase();
    const aB1 = crypto.randomUUID().toUpperCase();

    // Seed workers, equipment, and Worker A's accepted active session + assignment on IL-001
    const seedRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1982, notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Văn B', birthYear: 1988, notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wC, baseRevision: 0, payload: { worker: { id: wC, fullName: 'Lê Văn C', birthYear: 1991, notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL-001', normalizedCode: 'IL-001', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq2, baseRevision: 0, payload: { equipment: { id: eq2, code: 'IL-002', normalizedCode: 'IL-002', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq15, baseRevision: 0, payload: { equipment: { id: eq15, code: 'IL-015', normalizedCode: 'IL-015', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq08, baseRevision: 0, payload: { equipment: { id: eq08, code: 'IL-008', normalizedCode: 'IL-008', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq20, baseRevision: 0, payload: { equipment: { id: eq20, code: 'IL-020', normalizedCode: 'IL-020', notes: '', isActive: true, createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 0, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 0, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-21', sessionId: sA1, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'), 'Seed batch must apply cleanly');

    // Direct SQLite FK test: inserting an assignment referencing a non-existent session MUST fail at SQLite level
    assert.throws(() => {
      app.db.prepare(`
        INSERT INTO equipment_assignments (id, equipment_id, worker_id, session_id, work_date, returned_at, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, ?, ?, ?, NULL, 1, NULL, ?, '{}')
      `).run(crypto.randomUUID().toUpperCase(), eq2, wB, crypto.randomUUID().toUpperCase(), '2026-12-21', now);
    }, (err) => err?.code === 'SQLITE_CONSTRAINT_FOREIGNKEY');

    // === TEST A: Submit Worker B's conflicting session (IL-001) AND its assignment in ONE batch ===
    const seqBeforeTestA = seedRes.latestSeq;
    const opSB1 = crypto.randomUUID().toUpperCase();
    const opAB1 = crypto.randomUUID().toUpperCase();
    const testABatch = {
      deviceId: pair.deviceId,
      operations: [
        {
          operationId: opSB1,
          entity: 'session',
          entityId: sB1,
          baseRevision: 0,
          payload: { session: { id: sB1, workerId: wB, workDate: '2026-12-21', startMinute: 390, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1 } }
        },
        {
          operationId: opAB1,
          entity: 'equipmentAssignment',
          entityId: aB1,
          baseRevision: 0,
          payload: { equipmentAssignment: { id: aB1, equipmentId: eq1, workerId: wB, workDate: '2026-12-21', sessionId: sB1, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } }
        }
      ]
    };
    const testARes = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: testABatch })).json();
    assert.equal(testARes.results.length, 2);
    assert.equal(testARes.results[0].status, 'conflict');
    assert.equal(testARes.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(testARes.results[0].conflictingEntityId, sA1);
    assert.equal(testARes.results[0].serverRevision, 0);

    assert.equal(testARes.results[1].status, 'conflict');
    assert.equal(testARes.results[1].conflictKind, 'rejected_local_creation');
    assert.equal(testARes.results[1].serverRevision, 0);
    assert.equal(testARes.results[1].serverPayload, null);

    // Server-side SQLite integrity assertions immediately after Test A
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c, 1);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments').get().c, 1);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE id = ?').get(aB1).c, 0);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM change_log WHERE entity_id IN (?, ?)').get(sB1, aB1).c, 0);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM applied_operations WHERE operation_id IN (?, ?)').get(opSB1, opAB1).c, 0);
    assert.deepEqual(app.db.pragma('foreign_key_check'), []);

    // Retrying the rejected batch without resolving must still commit zero rows
    const testARetry = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: testABatch })).json();
    assert.ok(testARetry.results.every((r) => r.status === 'conflict'));
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments').get().c, 1);

    // Semantic mismatch rejections (wrong workerId, wrong equipmentId, missing sessionId)
    const badAssignRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { equipmentAssignment: { id: crypto.randomUUID().toUpperCase(), equipmentId: eq1, workerId: wB, workDate: '2026-12-21', sessionId: sA1, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { equipmentAssignment: { id: crypto.randomUUID().toUpperCase(), equipmentId: eq2, workerId: wA, workDate: '2026-12-21', sessionId: sA1, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { equipmentAssignment: { id: crypto.randomUUID().toUpperCase(), equipmentId: eq1, workerId: wA, workDate: '2026-12-21', sessionId: null, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(badAssignRes.results.every((r) => r.status === 'conflict'));
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments').get().c, 1);

    // === TEST B: Fresh-install recovery (since=0) & delta pull explicitly assert equipmentAssignments ===
    const fullSnap = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: authHeaders })).json();
    assert.equal(fullSnap.fullSnapshot, true);
    assert.deepEqual(fullSnap.snapshot.sessions.map((s) => s.id), [sA1]);
    assert.deepEqual(fullSnap.snapshot.equipmentAssignments.map((a) => a.id), [aA1]);
    assert.equal(fullSnap.snapshot.equipmentAssignments[0].workerId, wA);
    assert.equal(fullSnap.snapshot.equipmentAssignments[0].equipmentId, eq1);
    assert.equal(fullSnap.snapshot.equipmentAssignments[0].sessionId, sA1);
    assert.equal(fullSnap.snapshot.equipmentAssignments[0].returnedAt, null);

    const deltaSinceSeed = (await app.inject({ method: 'GET', url: `/api/v1/sync/pull?since=${seqBeforeTestA}`, headers: authHeaders })).json();
    assert.equal(deltaSinceSeed.changes.length, 0);

    // === TEST C: Session accepted while assignment write interrupted, then retried + lost HTTP response ===
    const sC1 = crypto.randomUUID().toUpperCase();
    const aC1 = crypto.randomUUID().toUpperCase();
    const opSC1 = crypto.randomUUID().toUpperCase();
    const opAC1 = crypto.randomUUID().toUpperCase();

    // Step C1: Session sC1 commits, assignment aC1 interrupted before reaching server
    const c1Res = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: opSC1, entity: 'session', entityId: sC1, baseRevision: 0, payload: { session: { id: sC1, workerId: wC, workDate: '2026-12-21', startMinute: 400, endMinute: null, state: 'active', equipmentId: eq2, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(c1Res.results[0].status, 'applied');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE session_id = ?').get(sC1).c, 0);

    // Step C2: Client retries full related batch [sC1, aC1] -> sC1 is duplicate, aC1 commits cleanly
    const c2Payload = {
      deviceId: pair.deviceId,
      operations: [
        { operationId: opSC1, entity: 'session', entityId: sC1, baseRevision: 0, payload: { session: { id: sC1, workerId: wC, workDate: '2026-12-21', startMinute: 400, endMinute: null, state: 'active', equipmentId: eq2, source: 'ios_app', notes: '', createdAt: now, updatedAt: now, revision: 1 } } },
        { operationId: opAC1, entity: 'equipmentAssignment', entityId: aC1, baseRevision: 0, payload: { equipmentAssignment: { id: aC1, equipmentId: eq2, workerId: wC, workDate: '2026-12-21', sessionId: sC1, assignedAt: now, returnedAt: null, notes: '', updatedAt: now, revision: 1 } } }
      ]
    };
    const c2Res = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: c2Payload })).json();
    assert.equal(c2Res.results[0].status, 'duplicate');
    assert.equal(c2Res.results[1].status, 'applied');

    // Step C3: Lost HTTP response after commit -> retrying exact batch returns duplicate for both, zero extra rows
    const c3Res = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: c2Payload })).json();
    assert.equal(c3Res.results[0].status, 'duplicate');
    assert.equal(c3Res.results[1].status, 'duplicate');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE id = ?').get(sC1).c, 1);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment_assignments WHERE id = ?').get(aC1).c, 1);

    // === TEST D: Normal handover, multi-equipment sessions, historical edit & delete preserving Worker B's active custody ===
    const tEndA = '2026-12-21T09:30:00.000Z';
    const tStartB = '2026-12-21T09:35:00.000Z';
    const sB2 = crypto.randomUUID().toUpperCase();
    const aB2 = crypto.randomUUID().toUpperCase();
    const sA2 = crypto.randomUUID().toUpperCase();
    const aA2 = crypto.randomUUID().toUpperCase();
    const sA3 = crypto.randomUUID().toUpperCase();
    const aA3 = crypto.randomUUID().toUpperCase();

    // Worker A returns IL-001, Worker B immediately takes IL-001; Worker A works IL-015 & IL-008
    const d1Res = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 1, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: 570, state: 'completed', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: now, updatedAt: tEndA, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sB2, baseRevision: 0, payload: { session: { id: sB2, workerId: wB, workDate: '2026-12-21', startMinute: 575, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: tStartB, updatedAt: tStartB, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA2, baseRevision: 0, payload: { session: { id: sA2, workerId: wA, workDate: '2026-12-21', startMinute: 600, endMinute: 660, state: 'completed', equipmentId: eq15, source: 'ios_app', notes: '', createdAt: tStartB, updatedAt: tStartB, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA3, baseRevision: 0, payload: { session: { id: sA3, workerId: wA, workDate: '2026-12-21', startMinute: 690, endMinute: 735, state: 'completed', equipmentId: eq08, source: 'ios_app', notes: '', createdAt: tStartB, updatedAt: tStartB, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 1, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-21', sessionId: sA1, assignedAt: now, returnedAt: tEndA, notes: '', updatedAt: tEndA, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aB2, baseRevision: 0, payload: { equipmentAssignment: { id: aB2, equipmentId: eq1, workerId: wB, workDate: '2026-12-21', sessionId: sB2, assignedAt: tStartB, returnedAt: null, notes: '', updatedAt: tStartB, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA2, baseRevision: 0, payload: { equipmentAssignment: { id: aA2, equipmentId: eq15, workerId: wA, workDate: '2026-12-21', sessionId: sA2, assignedAt: '2026-12-21T10:00:00.000Z', returnedAt: '2026-12-21T11:00:00.000Z', notes: '', updatedAt: tStartB, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA3, baseRevision: 0, payload: { equipmentAssignment: { id: aA3, equipmentId: eq08, workerId: wA, workDate: '2026-12-21', sessionId: sA3, assignedAt: '2026-12-21T11:30:00.000Z', returnedAt: '2026-12-21T12:15:00.000Z', notes: '', updatedAt: tStartB, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(d1Res.results.every((r) => r.status === 'applied'), `Handover batch failed: ${JSON.stringify(d1Res.results)}`);

    // Historical equipment correction on sA1 (IL-001 -> IL-020) and soft-delete of sA3 must NOT disturb Worker B's active IL-001 custody
    const tEdit = '2026-12-21T13:00:00.000Z';
    const d2Res = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 2, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-21', startMinute: 360, endMinute: 575, state: 'completed', equipmentId: eq20, source: 'ios_app', notes: '', createdAt: now, updatedAt: tEdit, revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA3, baseRevision: 1, payload: { session: { id: sA3, workerId: wA, workDate: '2026-12-21', startMinute: 690, endMinute: 735, state: 'completed', equipmentId: eq08, source: 'ios_app', notes: '', createdAt: tStartB, updatedAt: tEdit, deletedAt: tEdit, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 2, payload: { equipmentAssignment: { id: aA1, equipmentId: eq20, workerId: wA, workDate: '2026-12-21', sessionId: sA1, assignedAt: now, returnedAt: '2026-12-21T09:35:00.000Z', notes: '', updatedAt: tEdit, revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA3, baseRevision: 1, payload: { equipmentAssignment: { id: aA3, equipmentId: eq08, workerId: wA, workDate: '2026-12-21', sessionId: sA3, assignedAt: '2026-12-21T11:30:00.000Z', returnedAt: '2026-12-21T12:15:00.000Z', notes: '', deletedAt: tEdit, updatedAt: tEdit, revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(d2Res.results.every((r) => r.status === 'applied'), `Historical edit/delete failed: ${JSON.stringify(d2Res.results)}`);

    // Verify Worker B still actively holds IL-001 and zero FK violations exist
    const activeEq1 = app.db.prepare('SELECT worker_id, returned_at, deleted_at FROM equipment_assignments WHERE id = ?').get(aB2);
    assert.equal(activeEq1.worker_id, wB);
    assert.equal(activeEq1.returned_at, null);
    assert.equal(activeEq1.deleted_at, null);
    assert.deepEqual(app.db.pragma('foreign_key_check'), []);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Schema v1 -> v2 migration preserves valid assignments and safely quarantines legacy orphans', () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'v1-legacy.db');

  try {
    // Build a genuine schema v1 database (without session_id FK) containing 1 valid and 1 orphaned assignment
    const raw = new Database(dbPath);
    raw.pragma('foreign_keys = ON');
    raw.exec(`
      CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE workers (id TEXT PRIMARY KEY, revision INTEGER NOT NULL, deleted_at TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
      CREATE TABLE equipment (id TEXT PRIMARY KEY, normalized_code TEXT NOT NULL, revision INTEGER NOT NULL, deleted_at TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
      CREATE TABLE work_sites (id TEXT PRIMARY KEY, normalized_name TEXT NOT NULL, revision INTEGER NOT NULL, deleted_at TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
      CREATE TABLE payroll_rules (id TEXT PRIMARY KEY, effective_from TEXT NOT NULL, revision INTEGER NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
      CREATE TABLE attendance_sessions (id TEXT PRIMARY KEY, worker_id TEXT NOT NULL, work_date TEXT NOT NULL, state TEXT NOT NULL, equipment_id TEXT, site_id TEXT, revision INTEGER NOT NULL, deleted_at TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL, FOREIGN KEY (worker_id) REFERENCES workers(id), FOREIGN KEY (equipment_id) REFERENCES equipment(id), FOREIGN KEY (site_id) REFERENCES work_sites(id));
      CREATE TABLE equipment_assignments (id TEXT PRIMARY KEY, equipment_id TEXT NOT NULL, worker_id TEXT NOT NULL, session_id TEXT, work_date TEXT NOT NULL, returned_at TEXT, revision INTEGER NOT NULL, deleted_at TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL, FOREIGN KEY (equipment_id) REFERENCES equipment(id), FOREIGN KEY (worker_id) REFERENCES workers(id));
      CREATE TABLE payments (id TEXT PRIMARY KEY, worker_id TEXT NOT NULL, week_start TEXT NOT NULL, idempotency_key TEXT NOT NULL UNIQUE, is_voided INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL, FOREIGN KEY (worker_id) REFERENCES workers(id));
      CREATE TABLE applied_operations (operation_id TEXT PRIMARY KEY, entity TEXT NOT NULL, entity_id TEXT NOT NULL, resulting_revision INTEGER NOT NULL, seq INTEGER NOT NULL, created_at TEXT NOT NULL);
      CREATE TABLE change_log (seq INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL, entity_id TEXT NOT NULL, revision INTEGER NOT NULL, payload_json TEXT NOT NULL, device_id TEXT, created_at TEXT NOT NULL);
      CREATE TABLE device_tokens (device_id TEXT PRIMARY KEY, device_name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL, last_seen_at TEXT, revoked_at TEXT);
      CREATE TABLE pairing_codes (code_hash TEXT PRIMARY KEY, label TEXT, created_at TEXT NOT NULL, expires_at TEXT NOT NULL, consumed_at TEXT, consumed_by_device_id TEXT);
      INSERT INTO meta (key, value) VALUES ('schema_version', '1');
    `);

    const now = '2026-12-21T06:00:00.000Z';
    raw.prepare('INSERT INTO workers VALUES (?, 1, NULL, ?, ?)').run('W1', now, JSON.stringify({ id: 'W1' }));
    raw.prepare('INSERT INTO equipment VALUES (?, ?, 1, NULL, ?, ?)').run('E1', 'IL-001', now, JSON.stringify({ id: 'E1' }));
    raw.prepare('INSERT INTO attendance_sessions VALUES (?, ?, ?, ?, ?, NULL, 1, NULL, ?, ?)').run('S1', 'W1', '2026-12-21', 'active', 'E1', now, JSON.stringify({ id: 'S1' }));
    raw.prepare('INSERT INTO equipment_assignments VALUES (?, ?, ?, ?, ?, NULL, 1, NULL, ?, ?)').run('A_VALID', 'E1', 'W1', 'S1', '2026-12-21', now, JSON.stringify({ id: 'A_VALID', sessionId: 'S1' }));
    raw.prepare('INSERT INTO equipment_assignments VALUES (?, ?, ?, ?, ?, ?, 1, NULL, ?, ?)').run('A_ORPHAN', 'E1', 'W1', 'S_MISSING', '2026-12-21', now, now, JSON.stringify({ id: 'A_ORPHAN', sessionId: 'S_MISSING' }));
    raw.prepare('INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, 1, ?, NULL, ?)').run('equipmentAssignment', 'A_VALID', JSON.stringify({ equipmentAssignment: { id: 'A_VALID' } }), now);
    raw.prepare('INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, 1, ?, NULL, ?)').run('equipmentAssignment', 'A_ORPHAN', JSON.stringify({ equipmentAssignment: { id: 'A_ORPHAN' } }), now);
    raw.close();

    // Open with openDatabase -> triggers v1 -> v2 migration
    const migrated = openDatabase(dbPath);
    try {
      assert.equal(migrated.prepare("SELECT value FROM meta WHERE key = 'schema_version'").get().value, String(SCHEMA_VERSION));
      assert.deepEqual(migrated.pragma('foreign_key_check'), []);
      assert.deepEqual(migrated.prepare('SELECT id FROM equipment_assignments').all().map((r) => r.id), ['A_VALID']);
      assert.deepEqual(migrated.prepare('SELECT id FROM orphaned_equipment_assignments_backup').all().map((r) => r.id), ['A_ORPHAN']);
      assert.equal(migrated.prepare("SELECT COUNT(*) AS c FROM change_log WHERE entity_id = 'A_ORPHAN'").get().c, 0);

      const snap = pullSince(migrated, 0);
      assert.deepEqual(snap.snapshot.equipmentAssignments.map((a) => a.id), ['A_VALID']);
    } finally {
      migrated.close();
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 6 P1-2: correcting active session equipment updates assignment in-place and immediately frees old equipment', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'active-equip-edit.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, nowProvider: () => new Date('2026-12-24T13:00:00+07:00') });

  try {
    const code = generatePairingCode(app.db, { label: 'test-b6', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B6 Test' }
    })).json();
    const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq20 = crypto.randomUUID().toUpperCase();
    const sA = crypto.randomUUID().toUpperCase();
    const aA = crypto.randomUUID().toUpperCase();
    const sB = crypto.randomUUID().toUpperCase();
    const aB = crypto.randomUUID().toUpperCase();
    const t0 = '2026-12-24T06:00:00.000Z';
    const t1 = '2026-12-24T06:15:00.000Z';

    // 1. Seed workers, IL-001, IL-020, and Worker A active on IL-001
    const seedRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1984, isActive: true, notes: '', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Văn B', birthYear: 1989, isActive: true, notes: '', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL-001', normalizedCode: 'IL-001', isActive: true, notes: '', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq20, baseRevision: 0, payload: { equipment: { id: eq20, code: 'IL-020', normalizedCode: 'IL-020', isActive: true, notes: '', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, baseRevision: 0, payload: { session: { id: sA, workerId: wA, workDate: '2026-12-24', startMinute: 360, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA, baseRevision: 0, payload: { equipmentAssignment: { id: aA, equipmentId: eq1, workerId: wA, workDate: '2026-12-24', sessionId: sA, assignedAt: t0, returnedAt: null, notes: '', updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));

    // 2. Correct sA's equipment IL-001 -> IL-020 in-place (sA rev 1->2, aA rev 1->2)
    //    AND immediately assign now-free IL-001 to Worker B (sB, aB) in the same batch!
    const editRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: '2026-12-24', startMinute: 360, endMinute: null, state: 'active', equipmentId: eq20, source: 'ios_app', notes: 'Sửa mã máy', createdAt: t0, updatedAt: t1, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sB, baseRevision: 0, payload: { session: { id: sB, workerId: wB, workDate: '2026-12-24', startMinute: 375, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: t1, updatedAt: t1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA, baseRevision: 1, payload: { equipmentAssignment: { id: aA, equipmentId: eq20, workerId: wA, workDate: '2026-12-24', sessionId: sA, assignedAt: t0, returnedAt: null, notes: '', updatedAt: t1, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aB, baseRevision: 0, payload: { equipmentAssignment: { id: aB, equipmentId: eq1, workerId: wB, workDate: '2026-12-24', sessionId: sB, assignedAt: t1, returnedAt: null, notes: '', updatedAt: t1, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(editRes.results.every((r) => r.status === 'applied'), `Active equipment correction failed: ${JSON.stringify(editRes.results)}`);

    // Verify exact SQLite state: zero orphans, zero mismatches, zero FK violations
    const rows = app.db.prepare('SELECT id, equipment_id, worker_id, session_id, returned_at, deleted_at FROM equipment_assignments ORDER BY id').all();
    assert.equal(rows.length, 2);
    const rowA = rows.find((r) => r.id === aA);
    const rowB = rows.find((r) => r.id === aB);
    assert.equal(rowA.equipment_id, eq20);
    assert.equal(rowA.returned_at, null);
    assert.equal(rowB.equipment_id, eq1);
    assert.equal(rowB.returned_at, null);
    assert.deepEqual(app.db.pragma('foreign_key_check'), []);

    // Verify full snapshot recovery (since=0)
    const snap = pullSince(app.db, 0);
    assert.equal(snap.snapshot.equipmentAssignments.length, 2);
    assert.equal(snap.snapshot.sessions.find((s) => s.id === sA).equipmentId, eq20);
    assert.equal(snap.snapshot.sessions.find((s) => s.id === sB).equipmentId, eq1);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 9 P1-1 & P1-3: shift_schedules persistence, overnight schedules, conflicts, Build 8 pull compatibility, v2->v3 migration, and backup/restore', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'shift-schedules.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });

  try {
    assert.equal(app.db.prepare("SELECT value FROM meta WHERE key = 'schema_version'").get().value, String(SCHEMA_VERSION));

    const code = generatePairingCode(app.db, { label: 'test-b9', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B9 Test' }
    })).json();
    const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const now = '2026-12-24T09:00:00.000Z';
    const sched24 = crypto.randomUUID().toUpperCase();
    const sched25Overnight = crypto.randomUUID().toUpperCase();
    const op24 = crypto.randomUUID().toUpperCase();
    const op25 = crypto.randomUUID().toUpperCase();

    // 1. Push Dec 24 (18:30-22:30) and Dec 25 overnight (20:30-00:30 next day -> 1230..1470)
    const pushPayload = {
      deviceId: pair.deviceId,
      operations: [
        {
          operationId: op24,
          entity: 'shiftSchedule',
          entityId: sched24,
          baseRevision: 0,
          payload: {
            shiftSchedule: {
              id: sched24,
              workDate: '2026-12-24',
              eveningStartMinute: 1110,
              eveningEndMinute: 1350,
              updatedAt: now,
              revision: 1
            }
          }
        },
        {
          operationId: op25,
          entity: 'shiftSchedule',
          entityId: sched25Overnight,
          baseRevision: 0,
          payload: {
            shiftSchedule: {
              id: sched25Overnight,
              workDate: '2026-12-25',
              eveningStartMinute: 1230,
              eveningEndMinute: 1470,
              updatedAt: now,
              revision: 1
            }
          }
        }
      ]
    };

    const push1 = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: pushPayload })).json();
    assert.equal(push1.results.length, 2);
    assert.ok(push1.results.every((r) => r.status === 'applied' && r.serverRevision === 1));

    // 2. Idempotent retry returns duplicate with zero extra rows
    const retry1 = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: authHeaders, payload: pushPayload })).json();
    assert.ok(retry1.results.every((r) => r.status === 'duplicate' && r.serverRevision === 1));
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM shift_schedules').get().c, 2);

    // 3. Same-record revision update (rev 1 -> 2) and stale revision conflict (baseRevision 1 when server is 2)
    const updRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'shiftSchedule',
            entityId: sched24,
            baseRevision: 1,
            payload: {
              shiftSchedule: {
                id: sched24,
                workDate: '2026-12-24',
                eveningStartMinute: 1140,
                eveningEndMinute: 1380,
                updatedAt: '2026-12-24T09:10:00.000Z',
                revision: 2
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(updRes.results[0].status, 'applied');
    assert.equal(updRes.results[0].serverRevision, 2);

    const staleRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'shiftSchedule',
            entityId: sched24,
            baseRevision: 1,
            payload: {
              shiftSchedule: {
                id: sched24,
                workDate: '2026-12-24',
                eveningStartMinute: 1200,
                eveningEndMinute: 1440,
                updatedAt: '2026-12-24T09:15:00.000Z',
                revision: 2
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(staleRes.results[0].status, 'conflict');
    assert.equal(staleRes.results[0].conflictKind, 'same_record_revision');
    assert.equal(staleRes.results[0].serverRevision, 2);
    assert.equal(staleRes.results[0].serverPayload.shiftSchedule.eveningStartMinute, 1140);

    // 4. Cross-record work_date conflict (different UUID targeting 2026-12-24)
    const dupDateId = crypto.randomUUID().toUpperCase();
    const dupDateRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'shiftSchedule',
            entityId: dupDateId,
            baseRevision: 0,
            payload: {
              shiftSchedule: {
                id: dupDateId,
                workDate: '2026-12-24',
                eveningStartMinute: 1230,
                eveningEndMinute: 1470,
                updatedAt: now,
                revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(dupDateRes.results[0].status, 'conflict');
    assert.equal(dupDateRes.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(dupDateRes.results[0].conflictingEntityId, sched24);
    assert.equal(dupDateRes.results[0].serverRevision, 0);
    assert.equal(dupDateRes.results[0].conflictingServerRevision, 2);

    // 5. Pull with independent_sites+flexible_payroll capability only (no shift_schedules): delta omits shiftSchedule!
    const build8Delta = (await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=1&capabilities=independent_sites,flexible_payroll,fixed_shifts',
      headers: { authorization: authHeaders.authorization }
    })).json();
    assert.equal(build8Delta.fullSnapshot, false);
    assert.equal(build8Delta.changes.length, 0);

    // 6. Full capability pull includes all shiftSchedule delta changes
    const build9Delta = (await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=1&capabilities=shift_schedules,independent_sites,flexible_payroll,fixed_shifts',
      headers: { authorization: authHeaders.authorization }
    })).json();
    assert.equal(build9Delta.fullSnapshot, false);
    assert.equal(build9Delta.changes.length, 2);
    assert.ok(build9Delta.changes.every((c) => c.entity === 'shiftSchedule'));

    // 7. Fresh-install recovery pull (since=0) restores exact schedules including overnight 1230..1470
    const fullPull = (await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=0&capabilities=shift_schedules',
      headers: authHeaders
    })).json();
    assert.equal(fullPull.fullSnapshot, true);
    assert.equal(fullPull.snapshot.shiftSchedules.length, 2);
    const recovered24 = fullPull.snapshot.shiftSchedules.find((s) => s.workDate === '2026-12-24');
    const recovered25 = fullPull.snapshot.shiftSchedules.find((s) => s.workDate === '2026-12-25');
    assert.equal(recovered24.eveningStartMinute, 1140);
    assert.equal(recovered24.eveningEndMinute, 1380);
    assert.equal(recovered25.eveningStartMinute, 1230);
    assert.equal(recovered25.eveningEndMinute, 1470);

    // 8. Online backup + isolated restore preserves shift_schedules intact
    const backupFile = path.join(dir, 'backup-v3.db');
    await app.db.backup(backupFile);
    const restored = new Database(backupFile, { readonly: true });
    try {
      assert.equal(restored.pragma('integrity_check', { simple: true }), 'ok');
      assert.deepEqual(restored.pragma('foreign_key_check'), []);
      const rows = restored.prepare('SELECT work_date, evening_start_minute, evening_end_minute, revision FROM shift_schedules ORDER BY work_date').all();
      assert.equal(rows.length, 2);
      assert.deepEqual(rows[1], { work_date: '2026-12-25', evening_start_minute: 1230, evening_end_minute: 1470, revision: 1 });
    } finally {
      restored.close();
    }
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 10: Build 8->10 shiftSchedule backfill, stale previous-day transition, explicit equipment transfer, and historical overlap', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'build10.db');
  let simNow = new Date('2026-12-24T19:00:00+07:00');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, nowProvider: () => simNow });

  try {
    const code = generatePairingCode(app.db, { label: 'test-b10', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B10 Test' }
    })).json();
    const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const tDay1 = '2026-12-24T11:00:00.000Z';
    const tDay2 = '2026-12-25T00:30:00.000Z';
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const sched24 = crypto.randomUUID().toUpperCase();
    const sAStale = crypto.randomUUID().toUpperCase();
    const aAStale = crypto.randomUUID().toUpperCase();

    // 1. Commit workers, equipment, a shiftSchedule on Dec 24, AND a subsequent worker session
    const seedRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1984, isActive: true, notes: '', createdAt: tDay1, updatedAt: tDay1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Văn B', birthYear: 1989, isActive: true, notes: '', createdAt: tDay1, updatedAt: tDay1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL43', normalizedCode: 'IL43', isActive: true, notes: '', createdAt: tDay1, updatedAt: tDay1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'shiftSchedule', entityId: sched24, baseRevision: 0, payload: { shiftSchedule: { id: sched24, workDate: '2026-12-24', eveningStartMinute: 1110, eveningEndMinute: 1350, updatedAt: tDay1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAStale, baseRevision: 0, payload: { session: { id: sAStale, workerId: wA, workDate: '2026-12-24', startMinute: 1080, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: tDay1, updatedAt: tDay1, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aAStale, baseRevision: 0, payload: { equipmentAssignment: { id: aAStale, equipmentId: eq1, workerId: wA, workDate: '2026-12-24', sessionId: sAStale, assignedAt: tDay1, returnedAt: null, notes: '', updatedAt: tDay1, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));
    const latestSeqAfterSeed = seedRes.latestSeq;

    // Pull without shift_schedules capability -> advances to latestSeqAfterSeed WITHOUT seeing sched24!
    const b8Pull = (await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=1&capabilities=independent_sites,flexible_payroll,fixed_shifts',
      headers: { authorization: authHeaders.authorization }
    })).json();
    assert.equal(b8Pull.latestSeq, latestSeqAfterSeed);
    assert.ok(!b8Pull.changes.some((c) => c.entity === 'shiftSchedule'));
    assert.equal(b8Pull.shiftSchedules, undefined);

    // Upgraded Build 10 client pulls with since=latestSeqAfterSeed & backfillShiftSchedules=1 -> recovers sched24 without resetting since!
    const b10Backfill = (await app.inject({
      method: 'GET',
      url: `/api/v1/sync/pull?since=${latestSeqAfterSeed}&capabilities=shift_schedules&backfillShiftSchedules=1`,
      headers: authHeaders
    })).json();
    assert.equal(b10Backfill.fullSnapshot, false);
    assert.equal(b10Backfill.changes.length, 0);
    assert.equal(b10Backfill.shiftSchedules.length, 1);
    assert.equal(b10Backfill.shiftSchedules[0].id, sched24);
    assert.equal(b10Backfill.shiftSchedules[0].eveningStartMinute, 1110);

    // 2. Stale previous-day transition: on Dec 25, server auto-reconciles Dec 24 active session to .incomplete & releases IL43,
    //    allowing Worker A to immediately start a new Dec 25 active session sAToday on IL43!
    simNow = new Date('2026-12-25T08:00:00+07:00');
    const sAToday = crypto.randomUUID().toUpperCase();
    const aAToday = crypto.randomUUID().toUpperCase();
    const staleTransitionRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAToday, baseRevision: 0, payload: { session: { id: sAToday, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: tDay2, updatedAt: tDay2, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aAToday, baseRevision: 0, payload: { equipmentAssignment: { id: aAToday, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sAToday, assignedAt: tDay2, returnedAt: null, notes: '', updatedAt: tDay2, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(staleTransitionRes.results.every((r) => r.status === 'applied'), `Stale transition failed: ${JSON.stringify(staleTransitionRes.results)}`);

    // 3. Explicit active equipment transfer: Worker A stays active (equipmentId -> null, NO fabricated checkout),
    //    aAToday marks returnedAt, and Worker B takes IL43 immediately in the same batch!
    const tTransfer = '2026-12-25T01:00:00.000Z';
    const sBToday = crypto.randomUUID().toUpperCase();
    const aBToday = crypto.randomUUID().toUpperCase();
    const transferRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAToday, baseRevision: 1, payload: { session: { id: sAToday, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: null, source: 'ios_app', notes: 'Đã chuyển máy IL43', createdAt: tDay2, updatedAt: tTransfer, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aAToday, baseRevision: 1, payload: { equipmentAssignment: { id: aAToday, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sAToday, assignedAt: tDay2, returnedAt: tTransfer, notes: 'Chuyển máy sang nhân công khác', updatedAt: tTransfer, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sBToday, baseRevision: 0, payload: { session: { id: sBToday, workerId: wB, workDate: '2026-12-25', startMinute: 480, endMinute: null, state: 'active', equipmentId: eq1, source: 'ios_app', notes: '', createdAt: tTransfer, updatedAt: tTransfer, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aBToday, baseRevision: 0, payload: { equipmentAssignment: { id: aBToday, equipmentId: eq1, workerId: wB, workDate: '2026-12-25', sessionId: sBToday, assignedAt: tTransfer, returnedAt: null, notes: '', updatedAt: tTransfer, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(transferRes.results.every((r) => r.status === 'applied'), `Equipment transfer failed: ${JSON.stringify(transferRes.results)}`);
    assert.deepEqual(app.db.pragma('foreign_key_check'), []);

    // Verify Worker A is STILL active with no fabricated endMinute, and Worker B now exclusively holds IL43
    const rowSA = app.db.prepare('SELECT state, equipment_id FROM attendance_sessions WHERE id = ?').get(sAToday);
    assert.equal(rowSA.state, 'active');
    assert.equal(rowSA.equipment_id, null);
    const activeAssigns = app.db.prepare('SELECT worker_id, equipment_id FROM equipment_assignments WHERE returned_at IS NULL AND deleted_at IS NULL').all();
    assert.equal(activeAssigns.length, 1);
    assert.equal(activeAssigns[0].worker_id, wB);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 17: canonical equipment uniqueness across case/whitespace, leading zeros, soft-delete restoration, and SQLite index', async () => {
  const dir = makeTempDir();
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath: path.join(dir, 'test.db') });
  const { pairingCode } = generatePairingCode(app.db, { label: 'Build17Test', ttlMinutes: 10 });
  const pair = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B17' } })).json();
  const authHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };
  try {
    const t0 = '2026-12-25T02:00:00.000Z';
    const eq43Id = crypto.randomUUID().toUpperCase();
    const eq04Id = crypto.randomUUID().toUpperCase();
    const eq43DupLowerId = crypto.randomUUID().toUpperCase();
    const eq43DupSpaceId = crypto.randomUUID().toUpperCase();

    // 1. Create " il43 " and " il04 " -> canonicalized to "IL43" and "IL04" (preserving leading zero)
    const createRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq43Id, baseRevision: 0, payload: { equipment: { id: eq43Id, code: ' il43 ', normalizedCode: 'il43', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq04Id, baseRevision: 0, payload: { equipment: { id: eq04Id, code: ' il04 ', normalizedCode: 'il04', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(createRes.results.every((r) => r.status === 'applied'));

    const stored43 = JSON.parse(app.db.prepare('SELECT payload_json FROM equipment WHERE id = ?').get(eq43Id).payload_json);
    const stored04 = JSON.parse(app.db.prepare('SELECT payload_json FROM equipment WHERE id = ?').get(eq04Id).payload_json);
    assert.equal(stored43.code, 'IL43');
    assert.equal(stored04.code, 'IL04');

    // 2. Concurrent/offline duplicate UUIDs ("il43" and "  IL43  ") MUST be rejected with business_rule_cross_record carrying eq43Id
    const dupRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq43DupLowerId, baseRevision: 0, payload: { equipment: { id: eq43DupLowerId, code: 'il43', normalizedCode: 'IL43', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq43DupSpaceId, baseRevision: 0, payload: { equipment: { id: eq43DupSpaceId, code: '  IL43  ', normalizedCode: 'IL43', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    for (const r of dupRes.results) {
      assert.equal(r.status, 'conflict');
      assert.equal(r.conflictKind, 'business_rule_cross_record');
      assert.equal(r.conflictingEntityId, eq43Id);
      assert.equal(r.serverPayload.equipment.id, eq43Id);
      assert.equal(r.serverPayload.equipment.code, 'IL43');
    }

    // 3. Soft-delete eq43Id -> new UUID with "IL43" is STILL rejected with eq43Id; restoring eq43Id succeeds!
    const tDel = '2026-12-25T03:00:00.000Z';
    const delRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq43Id, baseRevision: 1, payload: { equipment: { id: eq43Id, code: 'IL43', normalizedCode: 'IL43', notes: '', isActive: false, createdAt: t0, updatedAt: tDel, deletedAt: tDel, revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(delRes.results[0].status, 'applied');

    const dupDeletedId = crypto.randomUUID().toUpperCase();
    const dupAfterDel = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: dupDeletedId, baseRevision: 0, payload: { equipment: { id: dupDeletedId, code: 'il43', normalizedCode: 'IL43', notes: '', isActive: true, createdAt: tDel, updatedAt: tDel, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(dupAfterDel.results[0].status, 'conflict');
    assert.equal(dupAfterDel.results[0].conflictingEntityId, eq43Id);
    assert.equal(dupAfterDel.results[0].serverPayload.equipment.deletedAt, tDel);

    const tRestore = '2026-12-25T04:00:00.000Z';
    const restoreRes = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: authHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq43Id, baseRevision: 2, payload: { equipment: { id: eq43Id, code: 'IL43', normalizedCode: 'IL43', notes: '', isActive: true, createdAt: t0, updatedAt: tRestore, deletedAt: null, revision: 3 } } }
        ]
      }
    })).json();
    assert.equal(restoreRes.results[0].status, 'applied');
    assert.equal(restoreRes.results[0].serverRevision, 3);

    // 4. Direct SQLite UNIQUE INDEX enforcement rejects raw duplicate inserts
    assert.throws(() => {
      app.db.prepare(`
        INSERT INTO equipment (id, normalized_code, revision, deleted_at, updated_at, payload_json)
        VALUES (?, ?, 1, NULL, ?, '{}')
      `).run(crypto.randomUUID().toUpperCase(), ' il43 ', tRestore);
    }, /UNIQUE constraint failed/);

    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM equipment').get().c, 2);
    assert.deepEqual(app.db.pragma('foreign_key_check'), []);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 18: Web auth, cookies, CSRF, per-IP + global rate limit, CCCD backward-compat & bidirectional iOS<->Web sync + exports', async () => {
  const dir = makeTempDir();
  const testPasscode = '246810';
  const webPasscodeHash = hashWebPasscode(testPasscode);
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'build18.db'),
    webPasscodeHash,
    webPasscodeHashFile: '',
    webLoginPerIpMax: 3,
    webLoginGlobalMax: 5,
    webLoginFailureDelayMs: 0,
    forceSecureCookie: true,
    nowProvider: () => new Date('2026-12-25T16:00:00+07:00')
  });

  try {
    // 1. Unauthenticated access to private web endpoints MUST be rejected (401)
    const unauthPull = await app.inject({ method: 'GET', url: '/api/web/sync/pull?since=0' });
    assert.equal(unauthPull.statusCode, 401);
    const unauthExport = await app.inject({ method: 'GET', url: '/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25' });
    assert.equal(unauthExport.statusCode, 401);
    const unauthSession = (await app.inject({ method: 'GET', url: '/api/web/auth/session' })).json();
    assert.equal(unauthSession.authenticated, false);

    // 2. Per-IP AND global rate limiting across multiple IPs
    for (let i = 0; i < 3; i++) {
      const bad = await app.inject({
        method: 'POST',
        url: '/api/web/auth/login',
        headers: { 'cf-connecting-ip': '198.51.100.1' },
        payload: { passcode: '000000' }
      });
      assert.equal(bad.statusCode, 401);
    }
    const ipLocked = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      headers: { 'cf-connecting-ip': '198.51.100.1' },
      payload: { passcode: testPasscode }
    });
    assert.equal(ipLocked.statusCode, 429);

    // Distributed second IP hits global limit (3 + 2 = 5 failures)
    for (let i = 0; i < 2; i++) {
      const bad2 = await app.inject({
        method: 'POST',
        url: '/api/web/auth/login',
        headers: { 'cf-connecting-ip': '198.51.100.2' },
        payload: { passcode: '111111' }
      });
      assert.equal(bad2.statusCode, 401);
    }
    const globalLocked = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      headers: { 'cf-connecting-ip': '198.51.100.3' },
      payload: { passcode: testPasscode }
    });
    assert.equal(globalLocked.statusCode, 429);

    // Clear test failure table and log in cleanly
    app.db.prepare('DELETE FROM web_login_failures').run();
    const loginRes = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      headers: { 'cf-connecting-ip': '203.0.113.10' },
      payload: { passcode: testPasscode }
    });
    assert.equal(loginRes.statusCode, 200);
    const setCookie = String(loginRes.headers['set-cookie'] || '');
    assert.ok(setCookie.includes('il_session='), 'Expected session cookie');
    assert.ok(setCookie.includes('HttpOnly'), 'Expected HttpOnly cookie');
    assert.ok(setCookie.includes('SameSite=Strict'), 'Expected SameSite=Strict cookie');
    assert.ok(setCookie.includes('Secure'), 'Expected Secure cookie');
    const cookiePair = setCookie.split(';')[0];
    const { csrfToken } = loginRes.json();
    assert.ok(csrfToken && csrfToken.length >= 20);

    // 3. CSRF protection rejects missing/bad CSRF token and cross-site Origin
    const noCsrf = await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: { cookie: cookiePair },
      payload: { operations: [] }
    });
    assert.equal(noCsrf.statusCode, 403);

    const badOrigin = await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: { cookie: cookiePair, 'x-csrf-token': csrfToken, origin: 'https://evil.example.com', host: 'il.esma.eu.org' },
      payload: { operations: [] }
    });
    assert.equal(badOrigin.statusCode, 403);

    // 4. Pair an iOS device; check-in worker with CCCD (leading zeros) on iPhone -> visible on Web -> checkout on Web -> iPhone receives update!
    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone B18', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode, deviceName: 'iPhone B18' }
    })).json();
    const iosHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };
    const webPostHeaders = { cookie: cookiePair, 'x-csrf-token': csrfToken };

    const t0 = '2026-12-25T01:00:00.000Z';
    const w1 = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const s1 = crypto.randomUUID().toUpperCase();
    const a1 = crypto.randomUUID().toUpperCase();

    const iosPush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 0, payload: { worker: { id: w1, fullName: 'Nguyễn Văn Thử', birthYear: null, cccd: '001092012345', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL04', normalizedCode: 'IL04', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s1, baseRevision: 0, payload: { session: { id: s1, workerId: w1, workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: eq1, siteId: null, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 0, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: '2026-12-25', sessionId: s1, assignedAt: t0, returnedAt: null, siteId: null, notes: '', updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(iosPush.results.every((r) => r.status === 'applied'));
    const seqAfterIos = iosPush.latestSeq;

    // Duplicate CCCD under another worker UUID MUST be rejected
    const wDup = crypto.randomUUID().toUpperCase();
    const dupCccdPush = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webPostHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wDup, baseRevision: 0, payload: { worker: { id: wDup, fullName: 'Người Khác', birthYear: null, cccd: '001092012345', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(dupCccdPush.results[0].status, 'conflict');
    assert.equal(dupCccdPush.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(dupCccdPush.results[0].conflictingEntityId, w1);

    // Older iOS client (Build <=17) updates worker notes WITHOUT sending `cccd` key -> stored CCCD MUST be preserved!
    const legacyIosEdit = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 1, payload: { worker: { id: w1, fullName: 'Nguyễn Văn Thử', birthYear: null, notes: 'Sửa từ Build 17', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(legacyIosEdit.results[0].status, 'applied');
    const storedWorker = JSON.parse(app.db.prepare('SELECT payload_json FROM workers WHERE id = ?').get(w1).payload_json);
    assert.equal(storedWorker.cccd, '001092012345', 'Older iOS client omitting cccd MUST NOT wipe stored CCCD');

    // Web sees active session from iPhone and checks out worker
    const webPull = (await app.inject({ method: 'GET', url: '/api/web/sync/pull?since=0', headers: { cookie: cookiePair } })).json();
    assert.equal(webPull.snapshot.sessions.length, 1);
    assert.equal(webPull.snapshot.sessions[0].state, 'active');

    const tEnd = '2026-12-25T04:30:00.000Z';
    const webCheckout = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webPostHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s1, baseRevision: 1, payload: { session: { id: s1, workerId: w1, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'web_app', createdAt: t0, updatedAt: tEnd, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 1, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: '2026-12-25', sessionId: s1, assignedAt: t0, returnedAt: tEnd, siteId: null, notes: '', updatedAt: tEnd, revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(webCheckout.results.every((r) => r.status === 'applied'));

    // iPhone pulls delta and receives completed session + returned equipment!
    const iosDelta = (await app.inject({
      method: 'GET',
      url: `/api/v1/sync/pull?since=${seqAfterIos}&capabilities=shift_schedules`,
      headers: iosHeaders
    })).json();
    assert.ok(iosDelta.changes.some((c) => c.entity === 'session' && c.entityId === s1 && c.payload.session.state === 'completed'));
    assert.ok(iosDelta.changes.some((c) => c.entity === 'equipmentAssignment' && c.entityId === a1 && c.payload.equipmentAssignment.returnedAt === tEnd));

    // 5. CSV & XLSX exports: routine export masks CCCD, explicit opt-in includes full CCCD
    const csvMasked = await app.inject({
      method: 'GET',
      url: '/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25',
      headers: { cookie: cookiePair }
    });
    assert.equal(csvMasked.statusCode, 200);
    assert.ok(csvMasked.body.includes('••••••••2345'));
    assert.ok(!csvMasked.body.includes('001092012345'), 'Routine export MUST NOT leak full CCCD');

    const csvFull = await app.inject({
      method: 'GET',
      url: '/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25&includeFullCccd=1',
      headers: { cookie: cookiePair }
    });
    assert.equal(csvFull.statusCode, 200);
    assert.ok(csvFull.body.includes('001092012345'));

    const xlsxRes = await app.inject({
      method: 'GET',
      url: '/api/web/export/xlsx?startDate=2026-12-25&endDate=2026-12-25',
      headers: { cookie: cookiePair }
    });
    assert.equal(xlsxRes.statusCode, 200);
    assert.equal(xlsxRes.rawPayload.slice(0, 2).toString('utf8'), 'PK'); // valid ZIP/XLSX signature

    // 6. Logout revokes session and rejects subsequent requests
    const logoutRes = await app.inject({
      method: 'POST',
      url: '/api/web/auth/logout',
      headers: webPostHeaders
    });
    assert.equal(logoutRes.statusCode, 200);
    const afterLogout = await app.inject({ method: 'GET', url: '/api/web/sync/pull?since=0', headers: { cookie: cookiePair } });
    assert.equal(afterLogout.statusCode, 401);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 19: RecordSource wire compatibility, atomic web rollback, bulk per-worker atomicity, backend attendance invariants & server quick-text baseline', async () => {
  const dir = makeTempDir();
  const fixedNow = new Date('2026-12-25T09:45:00.000Z'); // 16:45 Asia/Ho_Chi_Minh (exact HH:45 -> max rounded end = 17:00 = 1020)
  const webPasscodeHash = hashWebPasscode('135790');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'build19.db'),
    webPasscodeHash,
    webPasscodeHashFile: '',
    webLoginFailureDelayMs: 0,
    forceSecureCookie: false,
    nowProvider: () => fixedNow
  });

  try {
    const loginRes = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      payload: { passcode: '135790' }
    });
    assert.equal(loginRes.statusCode, 200);
    const cookiePair = String(loginRes.headers['set-cookie']).split(';')[0];
    const { csrfToken } = loginRes.json();
    const webHeaders = { cookie: cookiePair, 'x-csrf-token': csrfToken };

    const t0 = '2026-12-25T00:30:00.000Z';
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq2 = crypto.randomUUID().toUpperCase();

    // Seed workers & equipment atomically
    const seedRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Bùi Văn An', birthYear: 1988, cccd: null, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Thị Bình', birthYear: 1990, cccd: null, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL04', normalizedCode: 'IL04', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq2, baseRevision: 0, payload: { equipment: { id: eq2, code: 'IL09', normalizedCode: 'IL09', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(seedRes.rolledBack, false);
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));
    const seqBeforeWebSession = seedRes.latestSeq;

    // 1. P0: Web check-in (even if a stale client sends source: 'web_app') MUST normalize to 'server' in DB, snapshot & change_log!
    const sA1 = crypto.randomUUID().toUpperCase();
    const aA1 = crypto.randomUUID().toUpperCase();
    const opSA1 = crypto.randomUUID().toUpperCase();
    const opAA1 = crypto.randomUUID().toUpperCase();
    const checkinRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: opSA1, entity: 'session', entityId: sA1, baseRevision: 0, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: eq1, siteId: null, notes: '', source: 'web_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: opAA1, entity: 'equipmentAssignment', entityId: aA1, baseRevision: 0, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sA1, assignedAt: t0, returnedAt: null, siteId: null, notes: '', updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(checkinRes.rolledBack, false);
    assert.ok(checkinRes.results.every((r) => r.status === 'applied'));

    // Idempotent retry of the committed atomic group returns duplicate cleanly
    const retryRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: opSA1, entity: 'session', entityId: sA1, baseRevision: 0, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: eq1, siteId: null, notes: '', source: 'web_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: opAA1, entity: 'equipmentAssignment', entityId: aA1, baseRevision: 0, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sA1, assignedAt: t0, returnedAt: null, siteId: null, notes: '', updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(retryRes.rolledBack, false);
    assert.ok(retryRes.results.every((r) => r.status === 'duplicate'));

    const fullSnap = pullSince(app.db, 0, { now: fixedNow });
    const incChanges = pullSince(app.db, seqBeforeWebSession, { now: fixedNow });
    assert.equal(fullSnap.snapshot.sessions[0].source, 'server');
    assert.equal(incChanges.changes.find((c) => c.entity === 'session').payload.session.source, 'server');
    assert.ok(!JSON.stringify(fullSnap).includes('web_app'));
    assert.ok(!JSON.stringify(incChanges).includes('web_app'));

    // 2. P1: Atomic rollback on partial failure — checkout session succeeds, assignment fails due to stale baseRevision=99 -> ENTIRE checkout rolls back!
    const seqBeforeRollback = retryRes.latestSeq;
    const tOut = '2026-12-25T04:30:00.000Z';
    const partialCheckout = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 1, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: tOut, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 99, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sA1, assignedAt: t0, returnedAt: tOut, siteId: null, notes: '', updatedAt: tOut, revision: 100 } } }
        ]
      }
    })).json();
    assert.equal(partialCheckout.rolledBack, true);
    assert.equal(partialCheckout.latestSeq, seqBeforeRollback);
    const sA1AfterRollback = app.db.prepare('SELECT state, revision FROM attendance_sessions WHERE id = ?').get(sA1);
    const aA1AfterRollback = app.db.prepare('SELECT returned_at, revision FROM equipment_assignments WHERE id = ?').get(aA1);
    assert.equal(sA1AfterRollback.state, 'active');
    assert.equal(sA1AfterRollback.revision, 1);
    assert.equal(aA1AfterRollback.returned_at, null);
    assert.equal(aA1AfterRollback.revision, 1);

    // 3. P1: Approved rounded checkout (at 16:45 VN, endMinute=1020 = 17:00) succeeds atomically; arbitrary future (17:05 = 1025) rejected!
    const futureCheckout = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 1, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: 1025, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: tOut, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 1, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sA1, assignedAt: t0, returnedAt: tOut, siteId: null, notes: '', updatedAt: tOut, revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(futureCheckout.rolledBack, true);
    assert.equal(futureCheckout.results[0].status, 'conflict');

    // Valid checkout at 11:30 (690) frees IL04 immediately
    const validCheckout = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 1, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: tOut, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA1, baseRevision: 1, payload: { equipmentAssignment: { id: aA1, equipmentId: eq1, workerId: wA, workDate: '2026-12-25', sessionId: sA1, assignedAt: t0, returnedAt: tOut, siteId: null, notes: '', updatedAt: tOut, revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(validCheckout.rolledBack, false);
    assert.ok(validCheckout.results.every((r) => r.status === 'applied'));

    // 4. P1: Backend attendance invariants:
    // 4a. Concurrent overlapping completed session for SAME worker (10:00–12:00 overlaps 07:30–11:30) MUST be rejected!
    const sOverlap = crypto.randomUUID().toUpperCase();
    const overlapRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sOverlap, baseRevision: 0, payload: { session: { id: sOverlap, workerId: wA, workDate: '2026-12-25', startMinute: 600, endMinute: 720, state: 'completed', equipmentId: eq2, siteId: null, notes: '', source: 'server', createdAt: tOut, updatedAt: tOut, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(overlapRes.rolledBack, true);
    assert.equal(overlapRes.results[0].conflictKind, 'business_rule_cross_record');

    // 4b. Adjacent/contiguous session for SAME worker (11:30–16:45 = 690..1005 at 16:45 VN) MUST be ACCEPTED!
    const sAdj = crypto.randomUUID().toUpperCase();
    const aAdj = crypto.randomUUID().toUpperCase();
    const adjRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAdj, baseRevision: 0, payload: { session: { id: sAdj, workerId: wA, workDate: '2026-12-25', startMinute: 690, endMinute: 1005, state: 'completed', equipmentId: eq2, siteId: null, notes: '', source: 'server', createdAt: tOut, updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aAdj, baseRevision: 0, payload: { equipmentAssignment: { id: aAdj, equipmentId: eq2, workerId: wA, workDate: '2026-12-25', sessionId: sAdj, assignedAt: tOut, returnedAt: tOut, siteId: null, notes: '', updatedAt: tOut, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(adjRes.rolledBack, false);
    assert.ok(adjRes.results.every((r) => r.status === 'applied'));

    // 4c. Different worker (wB) using same equipment IL04 on overlapping payable time (11:25–15:00) MUST be ACCEPTED!
    const sBOverlapEq = crypto.randomUUID().toUpperCase();
    const aBOverlapEq = crypto.randomUUID().toUpperCase();
    const eqReuseRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sBOverlapEq, baseRevision: 0, payload: { session: { id: sBOverlapEq, workerId: wB, workDate: '2026-12-25', startMinute: 685, endMinute: 900, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: tOut, updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aBOverlapEq, baseRevision: 0, payload: { equipmentAssignment: { id: aBOverlapEq, equipmentId: eq1, workerId: wB, workDate: '2026-12-25', sessionId: sBOverlapEq, assignedAt: tOut, returnedAt: tOut, siteId: null, notes: '', updatedAt: tOut, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(eqReuseRes.rolledBack, false);

    // 4d. Future date (2026-12-26) & invalid date (2026-02-30) MUST be rejected!
    const futureDateRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: wB, workDate: '2026-12-26', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: tOut, updatedAt: tOut, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(futureDateRes.rolledBack, true);

    // 5. P1: Bulk per-worker atomic groups: Worker A group fails (forced bad assignment FK), Worker B group succeeds -> zero partial state for Worker A!
    const sFailA = crypto.randomUUID().toUpperCase();
    const sOkB = crypto.randomUUID().toUpperCase();
    const aOkB = crypto.randomUUID().toUpperCase();
    const bulkRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        groups: [
          {
            workerId: wA,
            label: 'Bùi Văn An',
            operations: [
              { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sFailA, baseRevision: 0, payload: { session: { id: sFailA, workerId: wA, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: t0, revision: 1 } } },
              { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { equipmentAssignment: { id: crypto.randomUUID().toUpperCase(), equipmentId: eq2, workerId: wA, workDate: '2026-12-24', sessionId: sFailA, assignedAt: t0, returnedAt: t0, siteId: null, notes: '', updatedAt: t0, revision: 1 } } } // mismatched equipmentId -> fails!
            ]
          },
          {
            workerId: wB,
            label: 'Trần Thị Bình',
            operations: [
              { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sOkB, baseRevision: 0, payload: { session: { id: sOkB, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: t0, revision: 1 } } },
              { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aOkB, baseRevision: 0, payload: { equipmentAssignment: { id: aOkB, equipmentId: eq1, workerId: wB, workDate: '2026-12-24', sessionId: sOkB, assignedAt: t0, returnedAt: t0, siteId: null, notes: '', updatedAt: t0, revision: 1 } } }
            ]
          }
        ]
      }
    })).json();
    assert.equal(bulkRes.groupResults.length, 2);
    assert.equal(bulkRes.groupResults[0].ok, false);
    assert.equal(bulkRes.groupResults[0].rolledBack, true);
    assert.equal(bulkRes.groupResults[1].ok, true);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE id = ?').get(sFailA).c, 0);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE id = ?').get(sOkB).c, 1);

    // 6. P1: Server-side workerDayBaseline rejects stale web quick-text edit without overwriting newer session!
    const staleQuickRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        workerDayBaseline: {
          workerId: wA,
          workDate: '2026-12-25',
          expectedRevisions: { [sA1]: 2 } // missing sAdj added concurrently!
        },
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA1, baseRevision: 2, payload: { session: { id: sA1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: 660, state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: tOut, revision: 3 } } }
        ]
      }
    })).json();
    assert.equal(staleQuickRes.rolledBack, true);
    assert.equal(staleQuickRes.results[0].conflictKind, 'stale_quick_text_baseline');
    // Verify sA1 stayed at revision 2 (endMinute 690) and sAdj stayed untouched!
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sA1).payload_json).endMinute, 690);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE worker_id = ? AND work_date = ? AND deleted_at IS NULL').get(wA, '2026-12-25').c, 2);

    // 7. Backend Hotfix — Enforce strict wire-format data types (reject strings, booleans, empty strings, fractions, malformed dates)
    const invalidCases = [
      { label: 'string minutes', session: { workDate: '2026-12-23', startMinute: '450', endMinute: '690', state: 'completed' } },
      { label: 'string startMinute only', session: { workDate: '2026-12-23', startMinute: '450', endMinute: 690, state: 'completed' } },
      { label: 'boolean minutes', session: { workDate: '2026-12-23', startMinute: false, endMinute: true, state: 'completed' } },
      { label: 'empty string startMinute', session: { workDate: '2026-12-23', startMinute: '', endMinute: 690, state: 'completed' } },
      { label: 'whitespace string endMinute', session: { workDate: '2026-12-23', startMinute: 450, endMinute: '   ', state: 'completed' } },
      { label: 'fractional startMinute', session: { workDate: '2026-12-23', startMinute: 450.5, endMinute: 690, state: 'completed' } },
      { label: 'fractional endMinute', session: { workDate: '2026-12-23', startMinute: 450, endMinute: 690.25, state: 'completed' } },
      { label: 'padded workDate', session: { workDate: ' 2026-12-23 ', startMinute: 450, endMinute: 690, state: 'completed' } },
      { label: 'unpadded workDate', session: { workDate: '2026-12-3', startMinute: 450, endMinute: 690, state: 'completed' } },
      { label: 'impossible calendar date', session: { workDate: '2026-02-29', startMinute: 450, endMinute: 690, state: 'completed' } },
      { label: 'timestamp workDate', session: { workDate: '2026-12-23T00:00:00Z', startMinute: 450, endMinute: 690, state: 'completed' } },
      { label: 'numeric workDate', session: { workDate: 20261223, startMinute: 450, endMinute: 690, state: 'completed' } },
      { label: 'soft-delete with string minute', session: { workDate: '2026-12-23', startMinute: '450', endMinute: null, state: 'active', deletedAt: tOut } }
    ];
    const seqBeforeInvalidTypes = staleQuickRes.latestSeq;
    for (const tc of invalidCases) {
      const badId = crypto.randomUUID().toUpperCase();
      const badRes = (await app.inject({
        method: 'POST',
        url: '/api/web/sync/push',
        headers: webHeaders,
        payload: {
          operations: [
            {
              operationId: crypto.randomUUID().toUpperCase(),
              entity: 'session',
              entityId: badId,
              baseRevision: 0,
              payload: {
                session: {
                  id: badId,
                  workerId: wA,
                  equipmentId: eq1,
                  siteId: null,
                  notes: tc.label,
                  source: 'server',
                  createdAt: t0,
                  updatedAt: t0,
                  revision: 1,
                  ...tc.session
                }
              }
            }
          ]
        }
      })).json();
      assert.equal(badRes.rolledBack, true, `Expected rejection for ${tc.label}`);
      assert.equal(badRes.results[0].status, 'conflict', `Expected conflict for ${tc.label}`);
      assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE id = ?').get(badId).c, 0, `Must not persist ${tc.label}`);
    }
    assert.equal(app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s, seqBeforeInvalidTypes);

    // 8. Backend Hotfix — Sending atomic: false from web client CANNOT bypass mandatory transaction protection!
    const sBypass = crypto.randomUUID().toUpperCase();
    const bypassRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        atomic: false,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'session',
            entityId: sBypass,
            baseRevision: 0,
            payload: {
              session: {
                id: sBypass,
                workerId: wA,
                workDate: '2026-12-23',
                startMinute: 450,
                endMinute: 690,
                state: 'completed',
                equipmentId: eq1,
                siteId: null,
                notes: '',
                source: 'server',
                createdAt: t0,
                updatedAt: t0,
                revision: 1
              }
            }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'equipmentAssignment',
            entityId: crypto.randomUUID().toUpperCase(),
            baseRevision: 0,
            payload: {
              equipmentAssignment: {
                id: crypto.randomUUID().toUpperCase(),
                equipmentId: eq2, // mismatches session's eq1 -> forced failure!
                workerId: wA,
                workDate: '2026-12-23',
                sessionId: sBypass,
                assignedAt: t0,
                returnedAt: t0,
                siteId: null,
                notes: '',
                updatedAt: t0,
                revision: 1
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(bypassRes.rolledBack, true, 'Web atomic: false MUST be ignored and roll back completely');
    assert.equal(bypassRes.latestSeq, seqBeforeInvalidTypes);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions WHERE id = ?').get(sBypass).c, 0);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Build 21 (v2.5.0): Independent Sites, Site-local SQLite uniqueness, legacy Build <=19 siteId preservation, upgrade backfillSiteOwnership & independent Site payroll exports', async () => {
  const dir = makeTempDir();
  const fixedNow = new Date('2026-12-25T10:30:00.000Z'); // 17:30 Asia/Ho_Chi_Minh
  const webPasscodeHash = hashWebPasscode('246810');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'build21.db'),
    webPasscodeHash,
    webPasscodeHashFile: '',
    webLoginFailureDelayMs: 0,
    forceSecureCookie: false,
    nowProvider: () => fixedNow
  });

  try {
    const pairCode = generatePairingCode(app.db, { label: 'b21-ios', ttlMinutes: 10 });
    const paired = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: pairCode.pairingCode, deviceName: 'iPhone B21' }
    })).json();
    const iosHeaders = {
      authorization: `Bearer ${paired.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const loginRes = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      payload: { passcode: '246810' }
    });
    const cookiePair = String(loginRes.headers['set-cookie']).split(';')[0];
    const { csrfToken } = loginRes.json();
    const webHeaders = { cookie: cookiePair, 'x-csrf-token': csrfToken };

    const t0 = '2026-12-25T00:30:00.000Z';
    const tOut = '2026-12-25T04:30:00.000Z';
    const siteA = crypto.randomUUID().toUpperCase();
    const siteB = crypto.randomUUID().toUpperCase();
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eqA = crypto.randomUUID().toUpperCase();
    const eqB = crypto.randomUUID().toUpperCase();

    // 1. Identical worker CCCD & equipment code ("IL04") MUST succeed independently across Site A and Site B!
    const seed = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Đông Anh', normalizedName: 'dong anh', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: '001090000123', siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: '001090000123', siteId: siteB, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqA, baseRevision: 0, payload: { equipment: { id: eqA, code: 'IL04', normalizedCode: 'IL04', siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqB, baseRevision: 0, payload: { equipment: { id: eqB, code: 'il04', normalizedCode: 'il04', siteId: siteB, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(seed.rolledBack, false);
    assert.equal(app.db.prepare('SELECT site_id FROM workers WHERE id = ?').get(wA).site_id, siteA);
    assert.equal(app.db.prepare('SELECT site_id FROM workers WHERE id = ?').get(wB).site_id, siteB);
    assert.equal(app.db.prepare('SELECT site_id, normalized_code FROM equipment WHERE id = ?').get(eqA).site_id, siteA);
    assert.equal(app.db.prepare('SELECT site_id, normalized_code FROM equipment WHERE id = ?').get(eqB).normalized_code, 'IL04');

    // 2. Duplicate CCCD or duplicate equipment code WITHIN THE SAME Site MUST still be rejected!
    const dupWId = crypto.randomUUID().toUpperCase();
    const sameSiteDupW = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: dupWId, baseRevision: 0, payload: { worker: { id: dupWId, fullName: 'Trùng Site A', birthYear: 1990, cccd: '001090000123', siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(sameSiteDupW.rolledBack, true);
    assert.equal(sameSiteDupW.results[0].conflictKind, 'business_rule_cross_record');

    const dupEqId = crypto.randomUUID().toUpperCase();
    const sameSiteDupEq = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: dupEqId, baseRevision: 0, payload: { equipment: { id: dupEqId, code: 'il04', normalizedCode: 'il04', siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(sameSiteDupEq.rolledBack, true);
    assert.equal(sameSiteDupEq.results[0].conflictKind, 'business_rule_cross_record');

    // 3. Older Build <=19 iOS client edits Worker & Equipment OMITTING `siteId` -> server MUST preserve `siteA` & `cccd`!
    const legacyEdit = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: iosHeaders,
      payload: {
        deviceId: paired.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 1, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, notes: 'Sửa từ Build 19', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqA, baseRevision: 1, payload: { equipment: { id: eqA, code: 'IL04', normalizedCode: 'IL04', notes: 'Sửa máy Build 19', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(legacyEdit.results.every((r) => r.status === 'applied'));
    assert.equal(app.db.prepare('SELECT site_id, cccd FROM workers WHERE id = ?').get(wA).site_id, siteA);
    assert.equal(app.db.prepare('SELECT site_id, cccd FROM workers WHERE id = ?').get(wA).cccd, '001090000123');
    assert.equal(app.db.prepare('SELECT site_id FROM equipment WHERE id = ?').get(eqA).site_id, siteA);

    // 4. Build <=20 Upgrade Backfill: incremental pull at latestSeq with `backfillSiteOwnership=1` returns authoritative Site ownership!
    const latestSeq = legacyEdit.latestSeq;
    const backfillPull = (await app.inject({
      method: 'GET',
      url: `/api/v1/sync/pull?since=${latestSeq}&capabilities=shift_schedules&backfillSiteOwnership=1`,
      headers: iosHeaders
    })).json();
    assert.equal(backfillPull.fullSnapshot, false);
    assert.equal(backfillPull.changes.length, 0);
    assert.ok(backfillPull.siteOwnershipBackfill);
    assert.equal(backfillPull.siteOwnershipBackfill.sites.length, 2);
    assert.equal(backfillPull.siteOwnershipBackfill.workers.find((w) => w.id === wA)?.siteId, siteA);
    assert.equal(backfillPull.siteOwnershipBackfill.equipment.find((e) => e.id === eqA)?.siteId, siteA);

    // 5. Independent Site Payroll: 4h at Site A (100,000) + 4h at Site B (100,000) -> All-Sites CSV = 200,000 VND (NOT 240,000!)
    const s1 = crypto.randomUUID().toUpperCase();
    const a1 = crypto.randomUUID().toUpperCase();
    const s2 = crypto.randomUUID().toUpperCase();
    const a2 = crypto.randomUUID().toUpperCase();
    const p1 = crypto.randomUUID().toUpperCase();
    const workRes = (await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s1, baseRevision: 0, payload: { session: { id: s1, workerId: wA, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqA, siteId: siteA, notes: '', source: 'server', createdAt: t0, updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 0, payload: { equipmentAssignment: { id: a1, equipmentId: eqA, workerId: wA, workDate: '2026-12-25', sessionId: s1, assignedAt: t0, returnedAt: tOut, siteId: siteA, notes: '', updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s2, baseRevision: 0, payload: { session: { id: s2, workerId: wB, workDate: '2026-12-25', startMinute: 780, endMinute: 1020, state: 'completed', equipmentId: eqB, siteId: siteB, notes: '', source: 'server', createdAt: tOut, updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a2, baseRevision: 0, payload: { equipmentAssignment: { id: a2, equipmentId: eqB, workerId: wB, workDate: '2026-12-25', sessionId: s2, assignedAt: tOut, returnedAt: tOut, siteId: siteB, notes: '', updatedAt: tOut, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: p1, baseRevision: 0, payload: { payment: { id: p1, workerId: wA, weekStart: '2026-12-21', cycleEnd: '2026-12-27', amountVND: 60000, expectedOutstandingVND: 100000, paidAt: tOut, note: 'Ứng Site A', idempotencyKey: p1, allocations: [{ workDate: '2026-12-25', amountVND: 60000 }], isVoided: false, updatedAt: tOut, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(workRes.rolledBack, false);

    const csvA = (await app.inject({ method: 'GET', url: `/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25&siteId=${siteA}`, headers: { cookie: cookiePair } })).body;
    const csvB = (await app.inject({ method: 'GET', url: `/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25&siteId=${siteB}`, headers: { cookie: cookiePair } })).body;
    const csvAll = (await app.inject({ method: 'GET', url: '/api/web/export/csv?startDate=2026-12-25&endDate=2026-12-25', headers: { cookie: cookiePair } })).body;
    assert.ok(csvA.includes('100000') && csvA.includes('60000') && csvA.includes('40000'));
    assert.ok(csvB.includes('100000') && !csvB.includes('60000'));
    assert.ok(csvAll.includes('200000') && !csvAll.includes('240000'));
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.5.1 Build 22: Legacy client 426 capability gate & server-side Site-ownership protection', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'build22.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });

  try {
    const code = generatePairingCode(app.db, { label: 'test-b22', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B22 Test' }
    })).json();

    const legacyHeaders = { authorization: `Bearer ${pair.token}` };
    const b20Headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules'
    };
    const modernHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const t0 = '2026-12-26T00:00:00.000Z';
    const siteA = crypto.randomUUID().toUpperCase();
    const siteB = crypto.randomUUID().toUpperCase();
    const wAssigned = crypto.randomUUID().toUpperCase();
    const eqAssigned = crypto.randomUUID().toUpperCase();
    const eqOtherSite = crypto.randomUUID().toUpperCase();
    const wUnassigned = crypto.randomUUID().toUpperCase();
    const eqUnassigned = crypto.randomUUID().toUpperCase();

    // 1. Legacy client WITHOUT independent_sites is blocked on BOTH push & pull with HTTP 426 (NEVER 401/403!)
    const legacyPullNoCap = await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=0',
      headers: legacyHeaders
    });
    assert.equal(legacyPullNoCap.statusCode, 426);
    assert.equal(legacyPullNoCap.json().error, 'upgrade_required');
    assert.ok(legacyPullNoCap.json().message.includes('cập nhật'));

    const b20Pull = await app.inject({
      method: 'GET',
      url: '/api/v1/sync/pull?since=0&capabilities=shift_schedules',
      headers: b20Headers
    });
    assert.equal(b20Pull.statusCode, 426);
    assert.equal(b20Pull.json().error, 'upgrade_required');

    const b20Push = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: b20Headers,
      payload: { deviceId: pair.deviceId, operations: [] }
    });
    assert.equal(b20Push.statusCode, 426);
    assert.equal(b20Push.json().error, 'upgrade_required');

    // Device token remains valid & NOT revoked after 426!
    const meRes = await app.inject({
      method: 'GET',
      url: '/api/v1/auth/me',
      headers: legacyHeaders
    });
    assert.equal(meRes.statusCode, 200);
    assert.equal(meRes.json().deviceId, pair.deviceId);

    // 2. Modern client seeds Site A, Site B, identical equipment code IL04 in both Sites, plus genuinely unassigned legacy records
    const seedRes = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Đông Anh', normalizedName: 'dong anh', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wAssigned, baseRevision: 0, payload: { worker: { id: wAssigned, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqAssigned, baseRevision: 0, payload: { equipment: { id: eqAssigned, code: 'IL04', normalizedCode: 'IL04', siteId: siteA, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqOtherSite, baseRevision: 0, payload: { equipment: { id: eqOtherSite, code: 'IL04', normalizedCode: 'IL04', siteId: siteB, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wUnassigned, baseRevision: 0, payload: { worker: { id: wUnassigned, fullName: 'Lê Thị Cũ', birthYear: 1985, cccd: null, siteId: null, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqUnassigned, baseRevision: 0, payload: { equipment: { id: eqUnassigned, code: 'IL99', normalizedCode: 'IL99', siteId: null, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    });
    assert.equal(seedRes.statusCode, 200);
    assert.ok(seedRes.json().results.every((r) => r.status === 'applied'));

    // 3. Stale payload sending explicit `siteId: null` on an already-assigned Worker or Equipment MUST NEVER clear its authoritative Site!
    const nullSitePush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wAssigned, baseRevision: 1, payload: { worker: { id: wAssigned, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: null, notes: 'Sửa ghi chú offline', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqAssigned, baseRevision: 1, payload: { equipment: { id: eqAssigned, code: 'IL04', normalizedCode: 'IL04', siteId: null, notes: 'Sửa máy offline', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(nullSitePush.results.every((r) => r.status === 'applied'));
    const wRowAfterNull = app.db.prepare('SELECT site_id, payload_json FROM workers WHERE id = ?').get(wAssigned);
    assert.equal(wRowAfterNull.site_id, siteA);
    assert.equal(JSON.parse(wRowAfterNull.payload_json).siteId, siteA);
    assert.equal(JSON.parse(wRowAfterNull.payload_json).notes, 'Sửa ghi chú offline');
    const eqRowAfterNull = app.db.prepare('SELECT site_id, payload_json FROM equipment WHERE id = ?').get(eqAssigned);
    assert.equal(eqRowAfterNull.site_id, siteA);
    assert.equal(JSON.parse(eqRowAfterNull.payload_json).siteId, siteA);
    assert.equal(JSON.parse(eqRowAfterNull.payload_json).notes, 'Sửa máy offline');

    // 4. Attempting to move an established Site-local Worker or Equipment to a DIFFERENT Site MUST be rejected as conflict!
    const moveSitePush = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wAssigned, baseRevision: 2, payload: { worker: { id: wAssigned, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: siteB, notes: 'Đổi Site trái phép', isActive: true, createdAt: t0, updatedAt: t0, revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqAssigned, baseRevision: 2, payload: { equipment: { id: eqAssigned, code: 'IL04', normalizedCode: 'IL04', siteId: siteB, notes: 'Đổi Site trái phép', isActive: true, createdAt: t0, updatedAt: t0, revision: 3 } } }
        ]
      }
    })).json();
    assert.equal(moveSitePush.results[0].status, 'conflict');
    assert.equal(moveSitePush.results[0].conflictKind, 'business_rule_cross_record');
    assert.equal(moveSitePush.results[1].status, 'conflict');
    assert.equal(moveSitePush.results[1].conflictKind, 'business_rule_cross_record');
    assert.equal(app.db.prepare('SELECT site_id FROM workers WHERE id = ?').get(wAssigned).site_id, siteA);
    assert.equal(app.db.prepare('SELECT site_id FROM equipment WHERE id = ?').get(eqAssigned).site_id, siteA);

    // 5. Genuinely unassigned legacy records (`site_id IS NULL`) CAN receive a valid initial Site assignment!
    const initialAssign = (await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wUnassigned, baseRevision: 1, payload: { worker: { id: wUnassigned, fullName: 'Lê Thị Cũ', birthYear: 1985, cccd: null, siteId: siteB, notes: 'Gán Site đầu tiên', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqUnassigned, baseRevision: 1, payload: { equipment: { id: eqUnassigned, code: 'IL99', normalizedCode: 'IL99', siteId: siteB, notes: 'Gán Site đầu tiên', isActive: true, createdAt: t0, updatedAt: t0, revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(initialAssign.results.every((r) => r.status === 'applied'));
    assert.equal(app.db.prepare('SELECT site_id FROM workers WHERE id = ?').get(wUnassigned).site_id, siteB);
    assert.equal(app.db.prepare('SELECT site_id FROM equipment WHERE id = ?').get(eqUnassigned).site_id, siteB);

    // Confirm both Sites' IL04 equipment remain completely independent
    const il04Rows = app.db.prepare("SELECT id, site_id FROM equipment WHERE normalized_code = 'IL04'").all();
    assert.equal(il04Rows.length, 2);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.6.0 Build 24: 1,000 VND parity, flexible_payroll 426 gate, server overlap payment guard, stale-amount guard & PDF/XLSX cash payment sheets', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'build24.db');
  const passcode = '246810';
  const passcodeHash = hashWebPasscode(passcode);
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, webPasscodeHash: passcodeHash });

  try {
    // 1. Verify v2DailyCases (1,000 VND rounding) parity against shared fixtures
    const fixtures = JSON.parse(fs.readFileSync(path.resolve(import.meta.dirname, '../../shared/payroll_fixtures.json'), 'utf8'));
    for (const c of fixtures.v2DailyCases) {
      assert.equal(dailyWageVND(c.minutes, fixtures.v2Rule), c.expectedWageVND, `v2 ${c.label}`);
      assert.equal(hourlyRateVND(c.minutes, fixtures.v2Rule), c.expectedRateVND, `v2 ${c.label}`);
    }

    // 2. Verify payroll_rules seeded with universal 1,000 VND rounding (V1 & V2)
    const seededRules = app.db.prepare('SELECT id, payload_json FROM payroll_rules').all().map((r) => JSON.parse(r.payload_json));
    assert.ok(seededRules.every((r) => r.roundingStepVND === 1000));
    assert.ok(seededRules.some((r) => r.roundingStepVND === 1000 && r.effectiveFrom === '2020-01-01'));
    assert.ok(seededRules.some((r) => r.roundingStepVND === 1000 && r.effectiveFrom === '2026-12-20'));

    // 3. Pair iOS device & verify Build <=23 client (missing flexible_payroll) gets HTTP 426 without revoking token!
    const code = generatePairingCode(app.db, { label: 'test-b24', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B24 Test' }
    })).json();

    const b23Headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites'
    };
    const b24Headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const blockedPull = await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: b23Headers });
    assert.equal(blockedPull.statusCode, 426);
    assert.equal(blockedPull.json().error, 'upgrade_required');
    const blockedPush = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: b23Headers,
      payload: { deviceId: pair.deviceId, operations: [] }
    });
    assert.equal(blockedPush.statusCode, 426);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/auth/me', headers: b23Headers })).statusCode, 200);

    // 4. Seed Site, duplicate-name workers (birth year + CCCD), equipment, and attendance across 20/12–25/12 (all <= today 26/12/2026)
    const t0 = '2026-12-20T00:00:00.000Z';
    const siteId = crypto.randomUUID().toUpperCase();
    const w1 = crypto.randomUUID().toUpperCase();
    const w2 = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const s20 = crypto.randomUUID().toUpperCase();
    const s22 = crypto.randomUUID().toUpperCase();
    const s24 = crypto.randomUUID().toUpperCase();
    const s25 = crypto.randomUUID().toUpperCase();
    const sW2 = crypto.randomUUID().toUpperCase();

    const seedRes = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: b24Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 0, payload: { worker: { id: w1, fullName: 'Nguyễn Văn An', birthYear: 1985, cccd: null, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w2, baseRevision: 0, payload: { worker: { id: w2, fullName: 'Nguyễn Văn An', birthYear: null, cccd: '001092012345', siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL77', normalizedCode: 'IL77', siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s20, baseRevision: 0, payload: { session: { id: s20, workerId: w1, workDate: '2026-12-20', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }, // 4h = 100k
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s22, baseRevision: 0, payload: { session: { id: s22, workerId: w1, workDate: '2026-12-22', startMinute: 450, endMinute: 720, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }, // 4h30 = 113k
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s24, baseRevision: 0, payload: { session: { id: s24, workerId: w1, workDate: '2026-12-24', startMinute: 450, endMinute: 935, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }, // 8h05 = 243k
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s25, baseRevision: 0, payload: { session: { id: s25, workerId: w1, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }, // 4h = 100k
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sW2, baseRevision: 0, payload: { session: { id: sW2, workerId: w2, workDate: '2026-12-22', startMinute: 450, endMinute: 695, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }  // 4h05 = 103k
        ]
      }
    });
    assert.equal(seedRes.statusCode, 200);
    assert.ok(seedRes.json().results.every((r) => r.status === 'applied'), JSON.stringify(seedRes.json().results));

    // 5. Log in to Web session & verify cash payment sheet PDF + XLSX exports do NOT create any payments!
    const loginRes = await app.inject({
      method: 'POST', url: '/api/web/auth/login',
      payload: { passcode }
    });
    assert.equal(loginRes.statusCode, 200);
    const rawCookie = loginRes.headers['set-cookie'];
    const cookiePair = (Array.isArray(rawCookie) ? rawCookie[0] : rawCookie).split(';')[0];
    const csrfToken = loginRes.json().csrfToken;

    const pdfRes = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/pdf?cycleStart=2026-12-18&siteId=${siteId}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(pdfRes.statusCode, 200);
    assert.ok(pdfRes.headers['content-type'].includes('application/pdf'));
    assert.equal(pdfRes.rawPayload.subarray(0, 5).toString('ascii'), '%PDF-');
    assert.ok(pdfRes.rawPayload.length > 3000);

    const xlsxRes = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/xlsx?cycleStart=2026-12-18&siteId=${siteId}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(xlsxRes.statusCode, 200);
    assert.equal(xlsxRes.rawPayload[0], 0x50);
    assert.equal(xlsxRes.rawPayload[1], 0x4b);
    const xlsxTmpPath = path.join(dir, 'sheet.xlsx');
    fs.writeFileSync(xlsxTmpPath, xlsxRes.rawPayload);
    const { execFileSync } = await import('node:child_process');
    const xlsxStr = execFileSync('unzip', ['-p', xlsxTmpPath], { encoding: 'utf8', maxBuffer: 5 * 1024 * 1024 });
    assert.ok(xlsxStr.includes('BẢNG THANH TOÁN TIỀN CÔNG'));
    assert.ok(xlsxStr.includes('paperSize="9"') && xlsxStr.includes('orientation="landscape"'));
    assert.ok(xlsxStr.includes('_xlnm.Print_Titles'));
    assert.ok(xlsxStr.includes('001092012345'), 'Official payment sheet displays complete 12-digit CCCD (v2.12.3)');
    assert.ok(!xlsxStr.includes('IL77'), 'Equipment code must never appear in cash payment sheet');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c, 0, 'Exporting must NEVER record a payment');

    // 6. Server rejects stale expectedOutstandingVND (Cycle 1 = 18/12–24/12 has 100k+113k+243k = 456k; client claims 400k)
    const payStaleId = crypto.randomUUID().toUpperCase();
    const staleRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push',
      headers: { cookie: cookiePair, 'x-csrf-token': csrfToken },
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: payStaleId, baseRevision: 0,
          payload: { payment: { id: payStaleId, workerId: w1, weekStart: '2026-12-18', cycleEnd: '2026-12-24', amountVND: 400000, expectedOutstandingVND: 400000, paidAt: '2026-12-26T02:00:00.000Z', note: '', idempotencyKey: payStaleId, isVoided: false, allocations: [{ workDate: '2026-12-20', amountVND: 100000 }, { workDate: '2026-12-22', amountVND: 113000 }, { workDate: '2026-12-24', amountVND: 187000 }], updatedAt: '2026-12-26T02:00:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(staleRes.results[0].status, 'conflict');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c, 0);

    // 7. iOS pays full Cycle 1 (18/12–24/12 = 456,000 VND), then Web attempts overlapping Cycle 2 (20/12–26/12) for 556,000 -> SERVER REJECTS!
    const pay1Id = crypto.randomUUID().toUpperCase();
    const pay1Res = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: b24Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: pay1Id, baseRevision: 0,
          payload: { payment: { id: pay1Id, workerId: w1, weekStart: '2026-12-18', cycleEnd: '2026-12-24', amountVND: 456000, expectedOutstandingVND: 456000, paidAt: '2026-12-26T02:00:00.000Z', note: 'Tiền mặt', idempotencyKey: pay1Id, isVoided: false, allocations: [{ workDate: '2026-12-20', amountVND: 100000 }, { workDate: '2026-12-22', amountVND: 113000 }, { workDate: '2026-12-24', amountVND: 243000 }], updatedAt: '2026-12-26T02:00:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(pay1Res.results[0].status, 'applied', JSON.stringify(pay1Res.results));

    // Verify expectedOutstandingVND was stripped from stored payload_json
    const storedPay1 = JSON.parse(app.db.prepare('SELECT payload_json FROM payments WHERE id = ?').get(pay1Id).payload_json);
    assert.equal(storedPay1.expectedOutstandingVND, undefined);
    assert.equal(storedPay1.allocations.length, 3);

    // Concurrent Web client trying to pay 556,000 for overlapping Cycle 2 (20/12–26/12) is rejected because only 100,000 (Dec 25) remains!
    const dupPayId = crypto.randomUUID().toUpperCase();
    const dupRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push',
      headers: { cookie: cookiePair, 'x-csrf-token': csrfToken },
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: dupPayId, baseRevision: 0,
          payload: { payment: { id: dupPayId, workerId: w1, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 556000, paidAt: '2026-12-26T02:05:00.000Z', note: '', idempotencyKey: dupPayId, isVoided: false, allocations: [{ workDate: '2026-12-20', amountVND: 100000 }, { workDate: '2026-12-22', amountVND: 113000 }, { workDate: '2026-12-24', amountVND: 243000 }, { workDate: '2026-12-25', amountVND: 100000 }], updatedAt: '2026-12-26T02:05:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(dupRes.results[0].status, 'conflict');

    // Paying ONLY the remaining Dec 25 balance (100,000 VND) in Cycle 2 SUCCEEDS!
    const pay2Id = crypto.randomUUID().toUpperCase();
    const pay2Res = (await app.inject({
      method: 'POST', url: '/api/web/sync/push',
      headers: { cookie: cookiePair, 'x-csrf-token': csrfToken },
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: pay2Id, baseRevision: 0,
          payload: { payment: { id: pay2Id, workerId: w1, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 100000, expectedOutstandingVND: 100000, paidAt: '2026-12-26T02:06:00.000Z', note: 'Trả ngày 25', idempotencyKey: pay2Id, isVoided: false, allocations: [{ workDate: '2026-12-25', amountVND: 100000 }], updatedAt: '2026-12-26T02:06:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(pay2Res.results[0].status, 'applied', JSON.stringify(pay2Res.results));
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.6.1 Build 25: Authoritative daily payment allocations (exact 50k+100k reproduction), immutability, zero-wage guard & concurrent iOS/Web safety', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'build25.db');
  const passcode = '252525';
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, webPasscodeHash: hashWebPasscode(passcode) });

  try {
    const code = generatePairingCode(app.db, { label: 'test-b25', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST', url: '/api/v1/auth/pair',
      payload: { pairingCode: code.pairingCode, deviceName: 'iPhone B25 Test' }
    })).json();
    const iosHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const loginRes = await app.inject({ method: 'POST', url: '/api/web/auth/login', payload: { passcode } });
    const rawCookie = loginRes.headers['set-cookie'];
    const cookiePair = (Array.isArray(rawCookie) ? rawCookie[0] : rawCookie).split(';')[0];
    const webHeaders = { cookie: cookiePair, 'x-csrf-token': loginRes.json().csrfToken };

    const t0 = '2026-12-20T00:00:00.000Z';
    const siteId = crypto.randomUUID().toUpperCase();
    const eqId = crypto.randomUUID().toUpperCase();
    const wA = crypto.randomUUID().toUpperCase();
    const wZero = crypto.randomUUID().toUpperCase();
    const s23 = crypto.randomUUID().toUpperCase();
    const s24 = crypto.randomUUID().toUpperCase();

    // Seed exact reproduction scenario:
    // Worker A earns 100,000 VND on Dec 23 (4h) and 100,000 VND on Dec 24 (4h).
    // Worker Zero has 0 earned sessions in the cycle.
    const seedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqId, baseRevision: 0, payload: { equipment: { id: eqId, code: 'IL05', normalizedCode: 'IL05', siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1988, cccd: null, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wZero, baseRevision: 0, payload: { worker: { id: wZero, fullName: 'Lê Thị Nghỉ', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s23, baseRevision: 0, payload: { session: { id: s23, workerId: wA, workDate: '2026-12-23', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s24, baseRevision: 0, payload: { session: { id: s24, workerId: wA, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));

    // 1. Web records 50,000 VND partial payment allocated to Dec 23 (remaining: Dec 23 = 50k, Dec 24 = 100k, total = 150k)
    const webPayId = crypto.randomUUID().toUpperCase();
    const webPayOpId = crypto.randomUUID().toUpperCase();
    const webPayPayload = {
      operations: [{
        operationId: webPayOpId, entity: 'payment', entityId: webPayId, baseRevision: 0,
        payload: { payment: { id: webPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 50000, expectedOutstandingVND: 200000, paidAt: '2026-12-26T03:00:00.000Z', note: 'Ứng 50k', idempotencyKey: webPayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:00:00.000Z', revision: 1 } }
      }]
    };
    const webPayRes = (await app.inject({ method: 'POST', url: '/api/web/sync/push', headers: webHeaders, payload: webPayPayload })).json();
    assert.equal(webPayRes.results[0].status, 'applied');

    // Repeated same-operationId retry remains idempotent
    const webPayRetry = (await app.inject({ method: 'POST', url: '/api/web/sync/push', headers: webHeaders, payload: webPayPayload })).json();
    assert.equal(webPayRetry.results[0].status, 'duplicate');

    // 2. EXACT P1-1 REPRODUCTION:
    //    Outdated iOS submits 100,000 VND allocated ENTIRELY to Dec 23 — even if expectedOutstandingVND were forged to 150,000!
    //    Server MUST REJECT because Dec 23 only has 50,000 VND remaining (never corrupting Dec 23 to 150k paid / Dec 24 to 0k paid)!
    const staleAllocId = crypto.randomUUID().toUpperCase();
    const staleAllocRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: staleAllocId, baseRevision: 0,
          payload: { payment: { id: staleAllocId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 100000, expectedOutstandingVND: 150000, paidAt: '2026-12-26T03:01:00.000Z', note: 'Stale Dec 23', idempotencyKey: staleAllocId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 100000 }], updatedAt: '2026-12-26T03:01:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(staleAllocRes.results[0].status, 'conflict');
    assert.equal(staleAllocRes.results[0].conflictKind, 'business_rule_cross_record');
    assert.ok(staleAllocRes.results[0].reason.includes('2026-12-23'));
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c, 1);

    // 3. Reject invalid allocation structures: out-of-period, duplicate dates, incomplete sum, missing allocations, missing expectedOutstandingVND, zero-wage bypass & allowOverpayment bypass!
    const badCases = [
      // Out-of-period date
      { workerId: wA, amountVND: 50000, expectedOutstandingVND: 150000, allocations: [{ workDate: '2026-12-19', amountVND: 50000 }] },
      // Duplicate date
      { workerId: wA, amountVND: 50000, expectedOutstandingVND: 150000, allocations: [{ workDate: '2026-12-23', amountVND: 25000 }, { workDate: '2026-12-23', amountVND: 25000 }] },
      // Incomplete allocation sum (sum < amountVND)
      { workerId: wA, amountVND: 100000, expectedOutstandingVND: 150000, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }] },
      // Out-of-order allocation (skipping unpaid Dec 23 to allocate only Dec 24)
      { workerId: wA, amountVND: 100000, expectedOutstandingVND: 150000, allocations: [{ workDate: '2026-12-24', amountVND: 100000 }] },
      // Missing allocations
      { workerId: wA, amountVND: 50000, expectedOutstandingVND: 150000, allocations: null },
      // Missing expectedOutstandingVND (legacy Build <=24 bypass attempt!)
      { workerId: wA, amountVND: 50000, expectedOutstandingVND: undefined, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }] },
      // Zero-wage worker bypass attempt (previously bypassed when totalWageVND === 0!)
      { workerId: wZero, amountVND: 50000, expectedOutstandingVND: 0, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }] },
      // allowOverpayment bypass attempt
      { workerId: wA, amountVND: 200000, expectedOutstandingVND: 150000, allowOverpayment: true, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }, { workDate: '2026-12-24', amountVND: 150000 }] }
    ];
    for (const c of badCases) {
      const pid = crypto.randomUUID().toUpperCase();
      const paymentObj = {
        id: pid, workerId: c.workerId, weekStart: '2026-12-20', cycleEnd: '2026-12-26',
        amountVND: c.amountVND, paidAt: '2026-12-26T03:02:00.000Z', note: 'Bad case',
        idempotencyKey: pid, isVoided: false, updatedAt: '2026-12-26T03:02:00.000Z', revision: 1
      };
      if (c.expectedOutstandingVND !== undefined) paymentObj.expectedOutstandingVND = c.expectedOutstandingVND;
      if (c.allocations !== undefined) paymentObj.allocations = c.allocations;
      if (c.allowOverpayment !== undefined) paymentObj.allowOverpayment = c.allowOverpayment;
      const r = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: { deviceId: pair.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: pid, baseRevision: 0, payload: { payment: paymentObj } }] }
      })).json();
      assert.equal(r.results[0].status, 'conflict', `Expected conflict for bad case: ${JSON.stringify(c)}`);
    }
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c, 1);

    // 4. Protect existing payment immutability: reject changing workerId, weekStart, amountVND, or allocations!
    for (const tamper of [
      { workerId: wZero },
      { weekStart: '2026-12-21', cycleEnd: '2026-12-27' },
      { amountVND: 40000 },
      { allocations: [{ workDate: '2026-12-24', amountVND: 50000 }] }
    ]) {
      const r = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: webPayId, baseRevision: 1,
            payload: { payment: { id: webPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 50000, paidAt: '2026-12-26T03:00:00.000Z', note: 'Tamper', idempotencyKey: webPayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:03:00.000Z', revision: 2, ...tamper } }
          }]
        }
      })).json();
      assert.equal(r.results[0].status, 'conflict', `Expected immutability conflict for tamper ${JSON.stringify(tamper)}`);
    }

    // 5. Legitimate remaining payment (150,000 = 50k Dec 23 + 100k Dec 24, expectedOutstandingVND: 150000) SUCCEEDS,
    //    and a concurrent Web submission for the same remaining balance is REJECTED!
    const legitPayId = crypto.randomUUID().toUpperCase();
    const concurrentWebPayId = crypto.randomUUID().toUpperCase();
    const [iosLegitRes, webConcurrentRes] = await Promise.all([
      app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: legitPayId, baseRevision: 0,
            payload: { payment: { id: legitPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 150000, expectedOutstandingVND: 150000, paidAt: '2026-12-26T03:04:00.000Z', note: 'Trả nốt', idempotencyKey: legitPayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }, { workDate: '2026-12-24', amountVND: 100000 }], updatedAt: '2026-12-26T03:04:00.000Z', revision: 1 } }
          }]
        }
      }),
      app.inject({
        method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
        payload: {
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: concurrentWebPayId, baseRevision: 0,
            payload: { payment: { id: concurrentWebPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 150000, expectedOutstandingVND: 150000, paidAt: '2026-12-26T03:04:00.000Z', note: 'Web song song', idempotencyKey: concurrentWebPayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }, { workDate: '2026-12-24', amountVND: 100000 }], updatedAt: '2026-12-26T03:04:00.000Z', revision: 1 } }
          }]
        }
      })
    ]);
    const statuses = [iosLegitRes.json().results[0].status, webConcurrentRes.json().results[0].status].sort();
    assert.deepEqual(statuses, ['applied', 'conflict'], 'Exactly one concurrent submission must apply and the other must conflict');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments WHERE is_voided = 0').get().c, 2);

    // 6. Overlapping custom cycle (23/12–29/12) now has 0 remaining — attempting to pay anything is rejected!
    const overlapPayId = crypto.randomUUID().toUpperCase();
    const overlapRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: overlapPayId, baseRevision: 0,
          payload: { payment: { id: overlapPayId, workerId: wA, weekStart: '2026-12-23', cycleEnd: '2026-12-29', amountVND: 50000, expectedOutstandingVND: 0, paidAt: '2026-12-26T03:05:00.000Z', note: 'Chồng kỳ', idempotencyKey: overlapPayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:05:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(overlapRes.results[0].status, 'conflict');

    // 7. Legitimate void of the first 50k payment succeeds, preserves its allocations, and cannot be un-voided!
    const voidRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: webPayId, baseRevision: 1,
          payload: { payment: { id: webPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 50000, paidAt: '2026-12-26T03:00:00.000Z', note: 'Ứng 50k', idempotencyKey: webPayId, isVoided: true, voidedAt: '2026-12-26T03:06:00.000Z', voidReason: 'Nhập nhầm', allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:06:00.000Z', revision: 2 } }
        }]
      }
    })).json();
    assert.equal(voidRes.results[0].status, 'applied');

    const unvoidRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: webPayId, baseRevision: 2,
          payload: { payment: { id: webPayId, workerId: wA, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 50000, paidAt: '2026-12-26T03:00:00.000Z', note: 'Ứng 50k', idempotencyKey: webPayId, isVoided: false, voidedAt: null, voidReason: null, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:07:00.000Z', revision: 3 } }
        }]
      }
    })).json();
    assert.equal(unvoidRes.results[0].status, 'conflict');

    // Now the restored 50,000 VND on Dec 23 CAN be legitimately paid in overlapping cycle 23/12–29/12!
    const repayId = crypto.randomUUID().toUpperCase();
    const repayRes = (await app.inject({
      method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
      payload: {
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: repayId, baseRevision: 0,
          payload: { payment: { id: repayId, workerId: wA, weekStart: '2026-12-23', cycleEnd: '2026-12-29', amountVND: 50000, expectedOutstandingVND: 50000, paidAt: '2026-12-26T03:08:00.000Z', note: 'Trả lại 50k', idempotencyKey: repayId, isVoided: false, allocations: [{ workDate: '2026-12-23', amountVND: 50000 }], updatedAt: '2026-12-26T03:08:00.000Z', revision: 1 } }
        }]
      }
    })).json();
    assert.equal(repayRes.results[0].status, 'applied', JSON.stringify(repayRes.results));
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.6.3 Build 27: Authoritative same-day future-start override, strict boolean enforcement, stripped wire flag & preserved safeguards', async () => {
  const dir = makeTempDir();
  const webPasscodeHash = hashWebPasscode('272727');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'v263.db'),
    webPasscodeHash,
    webPasscodeHashFile: '',
    webLoginFailureDelayMs: 0,
    forceSecureCookie: false
  });
  try {
    const health = (await app.inject({ method: 'GET', url: '/health/ready' })).json();
    assert.equal(health.version, '2.12.7');

    const loginRes = await app.inject({ method: 'POST', url: '/api/web/auth/login', payload: { passcode: '272727' } });
    const cookiePair = String(loginRes.headers['set-cookie']).split(';')[0];
    const { csrfToken } = loginRes.json();
    const webHeaders = { cookie: cookiePair, 'x-csrf-token': csrfToken };

    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone B27', ttlMinutes: 10 });
    const pair = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B27' } })).json();
    const iosHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    // Determine current Vietnam local date & minute so future-start assertions are exact at any test run time
    const vnFmt = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'Asia/Ho_Chi_Minh',
      year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
    });
    const parts = Object.fromEntries(vnFmt.formatToParts(new Date()).map((p) => [p.type, p.value]));
    const todayISO = `${parts.year}-${parts.month}-${parts.day}`;
    const nowMin = Number(parts.hour) * 60 + Number(parts.minute);
    const futureStartMin = Math.min(1439, nowMin + 20);
    const tomorrowDate = new Date(`${todayISO}T00:00:00Z`);
    tomorrowDate.setUTCDate(tomorrowDate.getUTCDate() + 1);
    const tomorrowISO = tomorrowDate.toISOString().slice(0, 10);
    const nowIso = new Date().toISOString();

    const siteId = crypto.randomUUID().toUpperCase();
    const wA = crypto.randomUUID().toUpperCase();
    const wB = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq2 = crypto.randomUUID().toUpperCase();

    // Seed Site, Workers, Equipment
    const seedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Thị Bình', birthYear: 1988, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL75', normalizedCode: 'IL75', siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq2, baseRevision: 0, payload: { equipment: { id: eq2, code: 'IL76', normalizedCode: 'IL76', siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));

    if (futureStartMin > nowMin + 1) {
      // 1. Same-day future start WITHOUT approval MUST be rejected
      const sUnapproved = crypto.randomUUID().toUpperCase();
      const unapprovedRes = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sUnapproved, baseRevision: 0,
            payload: { session: { id: sUnapproved, workerId: wA, workDate: todayISO, startMinute: futureStartMin, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(unapprovedRes.results[0].status, 'conflict');

      // 2. Non-boolean truthy value ("true") MUST NOT bypass validation
      const sFakeFlag = crypto.randomUUID().toUpperCase();
      const fakeFlagRes = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sFakeFlag, baseRevision: 0,
            payload: { session: { id: sFakeFlag, workerId: wA, workDate: todayISO, startMinute: futureStartMin, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: '', source: 'ios_app', allowFutureStartToday: 'true', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(fakeFlagRes.results[0].status, 'conflict');

      // 3. Completed session with future start MUST be rejected even with allowFutureStartToday: true
      const sCompletedFuture = crypto.randomUUID().toUpperCase();
      const completedFutureRes = (await app.inject({
        method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
        payload: {
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sCompletedFuture, baseRevision: 0,
            payload: { session: { id: sCompletedFuture, workerId: wA, workDate: todayISO, startMinute: futureStartMin, endMinute: Math.min(1440, futureStartMin + 10), state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'server', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(completedFutureRes.results[0].status, 'conflict');

      // 4. Approved same-day future active start WITH allowFutureStartToday: true SUCCEEDS, strips flag, and starts custody immediately
      const shiftStartForTest = Math.max(420, Math.floor(futureStartMin / 5) * 5);
      const shiftEndForTest = Math.min(23 * 60 + 55, Math.max(shiftStartForTest + 60, 22 * 60));
      const useShift = futureStartMin < 11 * 60 ? 'morning' : futureStartMin < 17 * 60 ? 'afternoon' : 'evening';
      const testShiftStart = useShift === 'morning' ? 420 : useShift === 'afternoon' ? 780 : 1080;
      const testShiftEnd = useShift === 'morning' ? 660 : useShift === 'afternoon' ? 1020 : 1320;
      const effFutureStart = futureStartMin >= testShiftStart && futureStartMin < testShiftEnd ? futureStartMin : Math.max(nowMin + 5, testShiftStart);
      const effFutureSchedEnd = effFutureStart < testShiftEnd ? testShiftEnd : shiftEndForTest;
      const effShift = effFutureStart >= testShiftStart && effFutureStart < testShiftEnd ? useShift : 'evening';
      if (effFutureStart >= 1320) {
        await app.inject({
          method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
          payload: {
            deviceId: pair.deviceId,
            operations: [{
              operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 1,
              payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, shiftConfig: { morning: { startMinute: 420, endMinute: 660 }, afternoon: { startMinute: 780, endMinute: 1020 }, evening: { startMinute: 1080, endMinute: 1435 } }, createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
            }]
          }
        });
      }
      const sApproved = crypto.randomUUID().toUpperCase();
      const aApproved = crypto.randomUUID().toUpperCase();
      const opIdApproved = crypto.randomUUID().toUpperCase();
      const approvedRes = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [
            {
              operationId: opIdApproved, entity: 'session', entityId: sApproved, baseRevision: 0,
              payload: { session: { id: sApproved, workerId: wA, workDate: todayISO, startMinute: effFutureStart, endMinute: null, scheduledEndMinute: effFutureSchedEnd, scheduledCheckoutAt: nowIso, state: 'active', shift: effShift, equipmentId: eq1, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
            },
            {
              operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aApproved, baseRevision: 0,
              payload: { equipmentAssignment: { id: aApproved, equipmentId: eq1, workerId: wA, workDate: todayISO, sessionId: sApproved, assignedAt: nowIso, returnedAt: null, siteId, notes: '', updatedAt: nowIso, revision: 1 } }
            }
          ]
        }
      })).json();
      assert.ok(approvedRes.results.every((r) => r.status === 'applied'), JSON.stringify(approvedRes.results));

      const stored = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sApproved).payload_json);
      assert.equal(stored.startMinute, effFutureStart);
      assert.equal(Object.prototype.hasOwnProperty.call(stored, 'allowFutureStartToday'), false, 'allowFutureStartToday MUST be stripped before persistence');

      // Idempotent retry succeeds cleanly
      const retryRes = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: opIdApproved, entity: 'session', entityId: sApproved, baseRevision: 0,
            payload: { session: { id: sApproved, workerId: wA, workDate: todayISO, startMinute: effFutureStart, endMinute: null, scheduledEndMinute: effFutureSchedEnd, scheduledCheckoutAt: nowIso, state: 'active', shift: effShift, equipmentId: eq1, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(retryRes.results[0].status, 'duplicate');

      // Equipment custody conflict remains blocked even with allowFutureStartToday: true
      const sEqConflict = crypto.randomUUID().toUpperCase();
      const eqConflictRes = (await app.inject({
        method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
        payload: {
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sEqConflict, baseRevision: 0,
            payload: { session: { id: sEqConflict, workerId: wB, workDate: todayISO, startMinute: futureStartMin, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: '', source: 'server', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(eqConflictRes.results[0].status, 'conflict');

      // Checkout with endMinute <= startMinute MUST be rejected
      const badCheckoutRes = (await app.inject({
        method: 'POST', url: '/api/web/sync/push', headers: webHeaders,
        payload: {
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sApproved, baseRevision: 1,
            payload: { session: { id: sApproved, workerId: wA, workDate: todayISO, startMinute: futureStartMin, endMinute: Math.max(1, futureStartMin - 5), state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'server', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
          }]
        }
      })).json();
      assert.equal(badCheckoutRes.results[0].status, 'conflict');
    }

    // 5. Future calendar date MUST remain unconditionally rejected even with allowFutureStartToday: true
    const sTomorrow = crypto.randomUUID().toUpperCase();
    const tomorrowRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sTomorrow, baseRevision: 0,
          payload: { session: { id: sTomorrow, workerId: wB, workDate: tomorrowISO, startMinute: 480, endMinute: null, state: 'active', equipmentId: eq2, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
        }]
      }
    })).json();
    assert.equal(tomorrowRes.results[0].status, 'conflict');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.6.4 Build 28: Premature checkout hotfix — exact 6 boundary cases, active->completed transition guard, zero 1-min tolerance bypass & offline checkout sync', async () => {
  const dir = makeTempDir();
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'v264.db'),
    webPasscodeHash: hashWebPasscode('282828'),
    webPasscodeHashFile: '',
    webLoginFailureDelayMs: 0,
    forceSecureCookie: false
  });
  try {
    const vn = (hh, mm) => new Date(`2026-12-26T${hh}:${mm}:00+07:00`);
    const t1346 = vn('13', '46');
    const t1349 = vn('13', '49');
    const t1350 = vn('13', '50');
    const t1351 = vn('13', '51');
    const t1420 = vn('14', '20');
    const day = '2026-12-26';
    const start1350 = 13 * 60 + 50; // 830
    const end1400 = 14 * 60;        // 840
    const end1415 = 14 * 60 + 15;   // 855
    const id = () => crypto.randomUUID().toUpperCase();

    const siteId = id(), wA = id(), wB = id(), eq1 = id(), eq2 = id();
    const seed = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Thị Bình', birthYear: 1988, cccd: null, siteId, notes: '', isActive: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL75', normalizedCode: 'IL75', siteId, notes: '', isActive: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eq2, baseRevision: 0, payload: { equipment: { id: eq2, code: 'IL76', normalizedCode: 'IL76', siteId, notes: '', isActive: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: t1346 });
    assert.ok(seed.results.every((r) => r.status === 'applied'));

    // Create approved active session starting at 13:50 when actual time is 13:46 (Build 27 Vẫn thêm preserved!)
    const sA = id(), aA = id();
    const createActive = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 0, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aA, baseRevision: 0, payload: { equipmentAssignment: { id: aA, equipmentId: eq1, workerId: wA, workDate: day, sessionId: sA, assignedAt: t1346.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: t1346.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: t1346 });
    assert.ok(createActive.results.every((r) => r.status === 'applied'));

    // Case 1: 13:46 | start 13:50 | end 14:00 -> REJECT active->completed transition (even with unchanged startMinute & allowFutureStartToday: true!)
    const c1 = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: end1400, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1346 });
    assert.equal(c1.results[0].status, 'conflict');
    assert.match(c1.results[0].reason, /13:50/);

    // Case 2a: 13:49 | start 13:50 | end 14:00 -> REJECT active->completed (NO 1-minute clock tolerance bypass!)
    const c2a = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: end1400, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'server', createdAt: t1346.toISOString(), updatedAt: t1349.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1349 });
    assert.equal(c2a.results[0].status, 'conflict');

    // Case 2b: 13:49 | NEW completed session 13:50–14:00 -> REJECT (NO 1-minute tolerance bypass!)
    const sNewCompleted = id();
    const c2b = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sNewCompleted, baseRevision: 0, payload: { session: { id: sNewCompleted, workerId: wB, workDate: day, startMinute: start1350, endMinute: end1400, state: 'completed', equipmentId: eq2, siteId, notes: '', source: 'server', createdAt: t1349.toISOString(), updatedAt: t1349.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: t1349 });
    assert.equal(c2b.results[0].status, 'conflict');

    // Verify sA is still active & custody still held after rejections
    assert.equal(app.db.prepare('SELECT state FROM attendance_sessions WHERE id = ?').get(sA).state, 'active');
    assert.equal(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(aA).returned_at, null);

    // Case 5: 13:51 | start 13:50 | end 13:50 -> REJECT
    const c5 = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: start1350, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t1346.toISOString(), updatedAt: t1351.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1351 });
    assert.equal(c5.results[0].status, 'conflict');

    // Case 6: 13:51 | start 13:50 | end 14:15 -> REJECT (exceeds rounding ceiling 14:00)
    const c6 = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: end1415, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t1346.toISOString(), updatedAt: t1351.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1351 });
    assert.equal(c6.results[0].status, 'conflict');

    // Case 3: 13:50 | start 13:50 | end 14:00 -> ACCEPT & immediately releases equipment custody!
    const c3 = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sA, baseRevision: 1, payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: start1350, endMinute: end1400, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t1346.toISOString(), updatedAt: t1350.toISOString(), revision: 2 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aA, baseRevision: 1, payload: { equipmentAssignment: { id: aA, equipmentId: eq1, workerId: wA, workDate: day, sessionId: sA, assignedAt: t1346.toISOString(), returnedAt: t1350.toISOString(), siteId, notes: '', updatedAt: t1350.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1350 });
    assert.ok(c3.results.every((r) => r.status === 'applied'), JSON.stringify(c3.results));
    assert.equal(app.db.prepare('SELECT state FROM attendance_sessions WHERE id = ?').get(sA).state, 'completed');
    assert.ok(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(aA).returned_at);

    // Case 4 + Offline Checkout Sync: Worker B starts 13:50 at 13:46, checks out 13:50–14:00 at 13:51 (and offline sync at 14:20 also succeeds!)
    const sB = id(), aB = id();
    const createB = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sB, baseRevision: 0, payload: { session: { id: sB, workerId: wB, workDate: day, startMinute: start1350, endMinute: null, state: 'active', equipmentId: eq2, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: t1346.toISOString(), updatedAt: t1346.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aB, baseRevision: 0, payload: { equipmentAssignment: { id: aB, equipmentId: eq2, workerId: wB, workDate: day, sessionId: sB, assignedAt: t1346.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: t1346.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: t1346 });
    assert.ok(createB.results.every((r) => r.status === 'applied'));

    const c4 = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sB, baseRevision: 1, payload: { session: { id: sB, workerId: wB, workDate: day, startMinute: start1350, endMinute: end1400, state: 'completed', equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t1346.toISOString(), updatedAt: t1351.toISOString(), revision: 2 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aB, baseRevision: 1, payload: { equipmentAssignment: { id: aB, equipmentId: eq2, workerId: wB, workDate: day, sessionId: sB, assignedAt: t1346.toISOString(), returnedAt: t1351.toISOString(), siteId, notes: '', updatedAt: t1351.toISOString(), revision: 2 } } }
    ], { trustedImport: true,  now: t1351 });
    assert.ok(c4.results.every((r) => r.status === 'applied'));

    // Offline checkout synced later at 14:20 succeeds cleanly
    const sOffline = id();
    const offlineComplete = applyPushOperations(app.db, 'dev-b28', [
      { operationId: id(), entity: 'session', entityId: sOffline, baseRevision: 0, payload: { session: { id: sOffline, workerId: wB, workDate: day, startMinute: 14 * 60 + 5, endMinute: 14 * 60 + 20, state: 'completed', equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t1420.toISOString(), updatedAt: t1420.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: t1420 });
    assert.equal(offlineComplete.results[0].status, 'applied');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.7.0 Build 29: Authoritative Site management (create, rename, empty-only delete, archive/active-block/restore, stale offline guards, cross-device sync) & read-only PDF/XLSX export', async () => {
  const dir = makeTempDir();
  const webPasscodeHash = hashWebPasscode('292929');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath: path.join(dir, 'v270.db'),
    webPasscodeHash,
    webPasscodeHashFile: '',
    webLoginFailureDelayMs: 0,
    forceSecureCookie: false,
    nowProvider: () => new Date('2026-12-25T15:00:00+07:00')
  });
  try {
    // 1. Health readiness & auth endpoints (read-only verification)
    const health = await app.inject({ method: 'GET', url: '/health/ready' });
    assert.equal(health.statusCode, 200);
    assert.equal(health.json().ok, true);
    assert.equal(health.json().db, 'ok');
    assert.equal(health.json().version, '2.12.7');

    const badAuth = await app.inject({ method: 'GET', url: '/api/v1/auth/me', headers: { authorization: 'Bearer invalid-token' } });
    assert.equal(badAuth.statusCode, 401);

    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone B29', ttlMinutes: 10 });
    const pair = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B29' } })).json();
    const iosHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };
    const me = await app.inject({ method: 'GET', url: '/api/v1/auth/me', headers: iosHeaders });
    assert.equal(me.statusCode, 200);
    assert.equal(me.json().deviceName, 'iPhone B29');

    const loginRes = await app.inject({ method: 'POST', url: '/api/web/auth/login', payload: { passcode: '292929' } });
    const cookiePair = String(loginRes.headers['set-cookie']).split(';')[0];
    const { csrfToken } = loginRes.json();
    const webHeaders = { cookie: cookiePair, 'x-csrf-token': csrfToken };

    const id = () => crypto.randomUUID().toUpperCase();
    const site1 = id();
    const site2 = id();
    const siteEmpty = id();
    const siteSoftRef = id();
    const nowIso = '2026-12-26T06:00:00.000Z';

    // 2. Create 4 Sites (Trịnh Xá, Khu B, Khu Trống, Khu SoftRef)
    const seedSites = await app.inject({
      method: 'POST',
      url: '/api/web/sync/push',
      headers: webHeaders,
      payload: {
        operations: [
          { operationId: id(), entity: 'workSite', entityId: site1, baseRevision: 0, payload: { workSite: { id: site1, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 0, payload: { workSite: { id: site2, name: 'Khu B', normalizedName: 'khu b', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: id(), entity: 'workSite', entityId: siteEmpty, baseRevision: 0, payload: { workSite: { id: siteEmpty, name: 'Khu Trống', normalizedName: 'khu trong', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: id(), entity: 'workSite', entityId: siteSoftRef, baseRevision: 0, payload: { workSite: { id: siteSoftRef, name: 'Khu SoftRef', normalizedName: 'khu softref', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
        ]
      }
    });
    assert.equal(seedSites.statusCode, 200);
    assert.ok(seedSites.json().results.every((r) => r.status === 'applied'));

    // 3. Seed worker, equipment, completed session & active session in Khu B; soft-deleted worker in Khu SoftRef
    const wB = id(), eqB = id(), sCompleted = id(), sActive = id(), aActive = id(), wSoft = id();
    const seedRecords = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: site2, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqB, baseRevision: 0, payload: { equipment: { id: eqB, code: 'IL29', normalizedCode: 'IL29', siteId: site2, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sCompleted, baseRevision: 0, payload: { session: { id: sCompleted, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqB, siteId: site2, notes: '', source: 'server', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sActive, baseRevision: 0, payload: { session: { id: sActive, workerId: wB, workDate: '2026-12-25', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqB, siteId: site2, notes: '', source: 'server', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aActive, baseRevision: 0, payload: { equipmentAssignment: { id: aActive, equipmentId: eqB, workerId: wB, workDate: '2026-12-25', sessionId: sActive, assignedAt: nowIso, returnedAt: null, siteId: site2, notes: '', updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wSoft, baseRevision: 0, payload: { worker: { id: wSoft, fullName: 'Nhân Công Đã Xóa', birthYear: 1985, cccd: null, siteId: siteSoftRef, notes: '', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: new Date('2026-12-25T15:00:00+07:00') });
    assert.ok(seedRecords.results.every((r) => r.status === 'applied'), JSON.stringify(seedRecords.results));

    // 4. Rename Khu B -> Khu B Mới preserves immutable UUID & all linked records; duplicate name rejected
    const renameOk = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: iosHeaders,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 1, payload: { workSite: { id: site2, name: 'Khu B Mới', normalizedName: 'khu b moi', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
        ]
      }
    });
    assert.equal(renameOk.json().results[0].status, 'applied');
    assert.equal(app.db.prepare('SELECT site_id FROM workers WHERE id = ?').get(wB).site_id, site2);

    const b29Now = new Date('2026-12-25T15:00:00+07:00');
    const renameDup = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 2, payload: { workSite: { id: site2, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(renameDup.results[0].status, 'conflict');
    assert.match(renameDup.results[0].reason, /đã tồn tại/);

    // 5. Reject deleting non-empty Site (Khu B Mới) AND Site with only soft-deleted worker (Khu SoftRef)
    const delNonEmpty = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 2, payload: { workSite: { id: site2, name: 'Khu B Mới', normalizedName: 'khu b moi', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(delNonEmpty.results[0].status, 'conflict');

    const delSoftRef = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: siteSoftRef, baseRevision: 1, payload: { workSite: { id: siteSoftRef, name: 'Khu SoftRef', normalizedName: 'khu softref', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(delSoftRef.results[0].status, 'conflict');
    assert.match(delSoftRef.results[0].reason, /dữ liệu lịch sử/);

    // 6. Delete genuinely empty Site (Khu Trống) succeeds & stale offline mutation CANNOT resurrect it!
    const delEmpty = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: siteEmpty, baseRevision: 1, payload: { workSite: { id: siteEmpty, name: 'Khu Trống', normalizedName: 'khu trong', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(delEmpty.results[0].status, 'applied');

    const resurrectAttempt = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'workSite', entityId: siteEmpty, baseRevision: 2, payload: { workSite: { id: siteEmpty, name: 'Khu Trống', normalizedName: 'khu trong', isActive: true, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(resurrectAttempt.results[0].status, 'conflict');
    assert.match(resurrectAttempt.results[0].reason, /đã bị xóa/);

    // 7. Reject archiving Khu B Mới while active session/custody exist
    const archBlocked = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 2, payload: { workSite: { id: site2, name: 'Khu B Mới', normalizedName: 'khu b moi', isActive: false, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: b29Now });
    assert.equal(archBlocked.results[0].status, 'conflict');
    assert.match(archBlocked.results[0].reason, /phiên đang làm|mã máy đang được giao/);

    // 8. Complete active session & release custody -> Archive Khu B Mới succeeds without losing historical data
    const closeActive = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'session', entityId: sActive, baseRevision: 1, payload: { session: { id: sActive, workerId: wB, workDate: '2026-12-25', startMinute: 480, endMinute: 720, state: 'completed', equipmentId: eqB, siteId: site2, notes: '', source: 'server', createdAt: nowIso, updatedAt: nowIso, revision: 2 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aActive, baseRevision: 1, payload: { equipmentAssignment: { id: aActive, equipmentId: eqB, workerId: wB, workDate: '2026-12-25', sessionId: sActive, assignedAt: nowIso, returnedAt: nowIso, siteId: site2, notes: '', updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: new Date('2026-12-25T15:00:00+07:00') });
    assert.ok(closeActive.results.every((r) => r.status === 'applied'));

    const archOk = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 2, payload: { workSite: { id: site2, name: 'Khu B Mới', normalizedName: 'khu b moi', isActive: false, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true });
    assert.equal(archOk.results[0].status, 'applied');

    // 9. Stale offline check-in / worker / equipment creation targeting archived Site MUST be rejected!
    const staleSess = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: id(), baseRevision: 0, payload: { session: { id: id(), workerId: wB, workDate: '2026-12-26', startMinute: 450, endMinute: null, state: 'active', equipmentId: eqB, siteId: site2, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });
    assert.equal(staleSess.results[0].status, 'conflict');
    const staleSessExactId = id();
    const staleSess2 = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: staleSessExactId, baseRevision: 0, payload: { session: { id: staleSessExactId, workerId: wB, workDate: '2026-12-26', startMinute: 450, endMinute: null, state: 'active', equipmentId: eqB, siteId: site2, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: new Date('2026-12-25T15:00:00+07:00') });
    assert.equal(staleSess2.results[0].status, 'conflict');
    assert.match(staleSess2.results[0].reason, /đã được lưu trữ/);

    // 10. Historical PDF & XLSX Cash Payment Sheet exports remain strictly read-only (0 payments/sessions created)
    const payCountBefore = app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c;
    const sessCountBefore = app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c;
    const pdfRes = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/pdf?cycleStart=2026-12-20&siteId=${site2}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(pdfRes.statusCode, 200);
    assert.equal(pdfRes.rawPayload.subarray(0, 5).toString('ascii'), '%PDF-');

    const xlsxRes = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/xlsx?cycleStart=2026-12-20&siteId=${site2}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(xlsxRes.statusCode, 200);
    assert.equal(xlsxRes.rawPayload.subarray(0, 2).toString('ascii'), 'PK');
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM payments').get().c, payCountBefore);
    assert.equal(app.db.prepare('SELECT COUNT(*) AS c FROM attendance_sessions').get().c, sessCountBefore);

    // 11. Restore archived Site (explicit operator restore) & verify cross-device pull converges
    const restoreOk = applyPushOperations(app.db, 'dev-b29', [
      { operationId: id(), entity: 'workSite', entityId: site2, baseRevision: 3, payload: { workSite: { id: site2, name: 'Khu B Mới', normalizedName: 'khu b moi', isActive: true, explicitRestore: true, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 4 } } }
    ], { trustedImport: true });
    assert.equal(restoreOk.results[0].status, 'applied');

    const pullRes = await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0&capabilities=shift_schedules,independent_sites,flexible_payroll,fixed_shifts', headers: iosHeaders });
    assert.equal(pullRes.statusCode, 200);
    const pulledSites = pullRes.json().snapshot.sites;
    const pulledSite2 = pulledSites.find((s) => s.id === site2);
    const pulledEmpty = pulledSites.find((s) => s.id === siteEmpty);
    assert.equal(pulledSite2.name, 'Khu B Mới');
    assert.equal(pulledSite2.isActive, true);
    assert.ok(pulledEmpty.deletedAt);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.7.1 Build 30 P1-1: Immutable historical Site identity preserves legacy siteId:null ownership across rename, former-name reuse, archive/restore, payroll & actual PDF/XLSX export contents', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'b30-p1-1.db');
  const passcode = '654321';
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, webPasscodeHash: hashWebPasscode(passcode), webPasscodeHashFile: '', webLoginFailureDelayMs: 0, forceSecureCookie: false });
  await app.ready();
  try {
    const { buildCashPaymentSheetData } = await import('../src/paymentSheet.mjs');
    const zlib = await import('node:zlib');

    const extractZipFileText = (zipBuf, targetName) => {
      let offset = 0;
      while (offset + 30 <= zipBuf.length) {
        if (zipBuf.readUInt32LE(offset) !== 0x04034b50) break;
        const compSize = zipBuf.readUInt32LE(offset + 18);
        const nameLen = zipBuf.readUInt16LE(offset + 26);
        const extraLen = zipBuf.readUInt16LE(offset + 28);
        const name = zipBuf.subarray(offset + 30, offset + 30 + nameLen).toString('utf8');
        const dataStart = offset + 30 + nameLen + extraLen;
        const compData = zipBuf.subarray(dataStart, dataStart + compSize);
        if (name === targetName) {
          return zlib.inflateRawSync(compData).toString('utf8');
        }
        offset = dataStart + compSize;
      }
      return null;
    };

    const loginRes = await app.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      headers: { origin: 'https://il.esma.eu.org', host: 'il.esma.eu.org' },
      payload: { passcode }
    });
    assert.equal(loginRes.statusCode, 200);
    const cookiePair = String(loginRes.headers['set-cookie']).split(';')[0];

    const id = () => crypto.randomUUID().toUpperCase();
    const nowIso = '2026-12-26T08:00:00.000Z';
    const checkNow = new Date('2026-12-26T15:00:00+07:00');
    const siteA = id();
    const wLegacy = id();
    const eqLegacy = id();
    const sScoped = id();
    const sUnscoped = id();
    const aUnscoped = id();
    const pay1 = id();

    const seed = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wLegacy, baseRevision: 0, payload: { worker: { id: wLegacy, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqLegacy, baseRevision: 0, payload: { equipment: { id: eqLegacy, code: 'IL04', normalizedCode: 'IL04', siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sScoped, baseRevision: 0, payload: { session: { id: sScoped, workerId: wLegacy, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqLegacy, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sUnscoped, baseRevision: 0, payload: { session: { id: sUnscoped, workerId: wLegacy, workDate: '2026-12-23', startMinute: 480, endMinute: 780, state: 'completed', equipmentId: eqLegacy, siteId: null, notes: '', source: 'xlsx_import', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aUnscoped, baseRevision: 0, payload: { equipmentAssignment: { id: aUnscoped, equipmentId: eqLegacy, workerId: wLegacy, workDate: '2026-12-23', sessionId: sUnscoped, assignedAt: nowIso, returnedAt: nowIso, siteId: null, notes: '', updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'payment', entityId: pay1, baseRevision: 0, payload: { payment: { id: pay1, workerId: wLegacy, weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 125000, expectedOutstandingVND: 225000, paidAt: nowIso, note: 'Tạm ứng', idempotencyKey: 'pay-b30-1', allocations: [{ workDate: '2026-12-23', amountVND: 125000 }], isVoided: false, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.ok(seed.results.every((r) => r.status === 'applied'), JSON.stringify(seed.results));

    // 1. Baseline totals
    const baseSheet = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA });
    assert.equal(baseSheet.totalWorkers, 1);
    assert.equal(baseSheet.totalMinutes, 540);
    assert.equal(baseSheet.totalWageVND, 225000);
    assert.equal(baseSheet.totalPaidVND, 125000);
    assert.equal(baseSheet.totalNetPayableVND, 100000);

    // 2. Rename original Site A: Trịnh Xá -> Trịnh Xá 1
    const renameA = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 1, payload: { workSite: { id: siteA, name: 'Trịnh Xá 1', normalizedName: 'trinh xa 1', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(renameA.results[0].status, 'applied');
    const storedA = JSON.parse(app.db.prepare('SELECT payload_json FROM work_sites WHERE id = ?').get(siteA).payload_json);
    assert.equal(storedA.isLegacyDefault, true);

    // 3. Create Site B using former name "Trịnh Xá" (even attempting spoofed isLegacyDefault: true)
    const siteB = id();
    const createB = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, isLegacyDefault: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });
    assert.equal(createB.results[0].status, 'applied');
    const storedB = JSON.parse(app.db.prepare('SELECT payload_json FROM work_sites WHERE id = ?').get(siteB).payload_json);
    assert.notEqual(storedB.isLegacyDefault, true);

    // 4 & 5. Site A retains ALL historical records & totals; Site B is completely empty
    const afterRenameA = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA });
    assert.equal(afterRenameA.siteName, 'Trịnh Xá 1');
    assert.equal(afterRenameA.totalWorkers, 1);
    assert.equal(afterRenameA.totalMinutes, 540);
    assert.equal(afterRenameA.totalWageVND, 225000);
    assert.equal(afterRenameA.totalPaidVND, 125000);
    assert.equal(afterRenameA.totalNetPayableVND, 100000);

    const afterRenameB = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteB });
    assert.equal(afterRenameB.siteName, 'Trịnh Xá');
    assert.equal(afterRenameB.totalWorkers, 0);
    assert.equal(afterRenameB.totalMinutes, 0);
    assert.equal(afterRenameB.totalWageVND, 0);
    assert.equal(afterRenameB.totalPaidVND, 0);
    assert.equal(afterRenameB.totalNetPayableVND, 0);

    // 6 & 7. Archive & restore Site A -> identical historical totals throughout
    const archA = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 2, payload: { workSite: { id: siteA, name: 'Trịnh Xá 1', normalizedName: 'trinh xa 1', isActive: false, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true });
    assert.equal(archA.results[0].status, 'applied');
    const whileArchivedA = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA });
    assert.equal(whileArchivedA.totalMinutes, 540);
    assert.equal(whileArchivedA.totalWageVND, 225000);
    assert.equal(whileArchivedA.totalNetPayableVND, 100000);

    const restA = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 3, payload: { workSite: { id: siteA, name: 'Trịnh Xá 1', normalizedName: 'trinh xa 1', isActive: true, explicitRestore: true, createdAt: nowIso, updatedAt: nowIso, revision: 4 } } }
    ], { trustedImport: true });
    assert.equal(restA.results[0].status, 'applied');
    const afterRestoreA = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA });
    assert.equal(afterRestoreA.totalMinutes, 540);
    assert.equal(afterRestoreA.totalWageVND, 225000);
    assert.equal(afterRestoreA.totalNetPayableVND, 100000);

    // 8. Verify ACTUAL XLSX XML contents & totals + PDF output for Site A and Site B
    const xlsxA = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/xlsx?cycleStart=2026-12-20&siteId=${siteA}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(xlsxA.statusCode, 200);
    const sheetXmlA = extractZipFileText(xlsxA.rawPayload, 'xl/worksheets/sheet1.xml');
    assert.ok(sheetXmlA);
    assert.match(sheetXmlA, /Trịnh Xá 1/);
    assert.match(sheetXmlA, /Nguyễn Văn An/);
    assert.match(sheetXmlA, /225000|225\.000/);
    assert.match(sheetXmlA, /100000|100\.000/);

    const xlsxB = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/xlsx?cycleStart=2026-12-20&siteId=${siteB}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(xlsxB.statusCode, 200);
    const sheetXmlB = extractZipFileText(xlsxB.rawPayload, 'xl/worksheets/sheet1.xml');
    assert.ok(sheetXmlB);
    assert.doesNotMatch(sheetXmlB, /Nguyễn Văn An/);

    const pdfA = await app.inject({
      method: 'GET',
      url: `/api/web/export/payment-sheet/pdf?cycleStart=2026-12-20&siteId=${siteA}`,
      headers: { cookie: cookiePair }
    });
    assert.equal(pdfA.statusCode, 200);
    assert.equal(pdfA.rawPayload.subarray(0, 5).toString('ascii'), '%PDF-');
    assert.ok(pdfA.rawPayload.length > 5000);

    // 9. Deletion safeguard still detects legacy references on renamed Site A while allowing empty Site B delete
    const delA = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 4, payload: { workSite: { id: siteA, name: 'Trịnh Xá 1', normalizedName: 'trinh xa 1', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 5 } } }
    ], { trustedImport: true });
    assert.equal(delA.results[0].status, 'conflict');
    assert.match(delA.results[0].reason, /dữ liệu lịch sử/);

    const delB = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteB, baseRevision: 1, payload: { workSite: { id: siteB, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(delB.results[0].status, 'applied');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.7.1 Build 30 P1-2: Authoritative archived-Site enforcement blocks omitted/null/inconsistent siteId, worker/equipment/custody/stale-reactivation bypasses while preserving history & explicit restore', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'b30-p1-2.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, webPasscodeHashFile: '', webLoginFailureDelayMs: 0, forceSecureCookie: false });
  await app.ready();
  try {
    const id = () => crypto.randomUUID().toUpperCase();
    const nowIso = '2026-12-26T08:00:00.000Z';
    const checkNow = new Date('2026-12-26T15:00:00+07:00');

    const siteA = id();
    const siteB = id();
    const wA = id();
    const wADeleted = id();
    const eqA = id();
    const eqADeleted = id();
    const wB = id();
    const eqB = id();
    const sHistA = id();

    const seed = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Khu B', normalizedName: 'khu b', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Trần Văn A', birthYear: 1990, cccd: null, siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wADeleted, baseRevision: 0, payload: { worker: { id: wADeleted, fullName: 'Lê Văn Cũ', birthYear: 1985, cccd: null, siteId: siteA, notes: '', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqA, baseRevision: 0, payload: { equipment: { id: eqA, code: 'IL01', normalizedCode: 'IL01', siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqADeleted, baseRevision: 0, payload: { equipment: { id: eqADeleted, code: 'IL02', normalizedCode: 'IL02', siteId: siteA, notes: '', isActive: false, deletedAt: nowIso, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Phạm Thị B', birthYear: 1992, cccd: null, siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqB, baseRevision: 0, payload: { equipment: { id: eqB, code: 'IL01', normalizedCode: 'IL01', siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sHistA, baseRevision: 0, payload: { session: { id: sHistA, workerId: wA, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqA, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.ok(seed.results.every((r) => r.status === 'applied'));

    // Archive Site A ("Trịnh Xá") while Site B remains active
    const archA = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 1, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: false, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(archA.results[0].status, 'applied');

    // 1. Explicit archived siteId -> REJECTED
    const sExp = id();
    const resExp = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: sExp, baseRevision: 0, payload: { session: { id: sExp, workerId: wA, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqA, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resExp.results[0].status, 'conflict');
    assert.match(resExp.results[0].reason, /đã được lưu trữ/);

    // 2. OMITTED siteId -> REJECTED
    const sOmit = id();
    const resOmit = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: sOmit, baseRevision: 0, payload: { session: { id: sOmit, workerId: wA, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resOmit.results[0].status, 'conflict');
    assert.match(resOmit.results[0].reason, /đã được lưu trữ/);

    // 3. EXPLICIT siteId: null -> REJECTED
    const sNull = id();
    const resNull = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: sNull, baseRevision: 0, payload: { session: { id: sNull, workerId: wA, workDate: '2026-12-25', startMinute: 480, endMinute: 720, state: 'completed', equipmentId: eqA, siteId: null, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resNull.results[0].status, 'conflict');
    assert.match(resNull.results[0].reason, /đã được lưu trữ/);

    // 4. Inconsistent references -> REJECTED
    const sInc1 = id();
    const resInc1 = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: sInc1, baseRevision: 0, payload: { session: { id: sInc1, workerId: wA, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqB, siteId: siteB, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resInc1.results[0].status, 'conflict');

    const sInc2 = id();
    const resInc2 = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'session', entityId: sInc2, baseRevision: 0, payload: { session: { id: sInc2, workerId: wA, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqB, siteId: null, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resInc2.results[0].status, 'conflict');
    assert.match(resInc2.results[0].reason, /không thuộc cùng một Site/);

    // 5. Restoring deleted worker/equipment or null-site worker in archived Site -> REJECTED
    const resRestoreW = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'worker', entityId: wADeleted, baseRevision: 1, payload: { worker: { id: wADeleted, fullName: 'Lê Văn Cũ', birthYear: 1985, cccd: null, siteId: siteA, notes: '', isActive: true, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(resRestoreW.results[0].status, 'conflict');
    assert.match(resRestoreW.results[0].reason, /đã được lưu trữ/);

    const resRestoreEq = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'equipment', entityId: eqADeleted, baseRevision: 1, payload: { equipment: { id: eqADeleted, code: 'IL02', normalizedCode: 'IL02', siteId: siteA, notes: '', isActive: true, deletedAt: null, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(resRestoreEq.results[0].status, 'conflict');
    assert.match(resRestoreEq.results[0].reason, /đã được lưu trữ/);

    const wNull = id();
    const resNullWorker = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'worker', entityId: wNull, baseRevision: 0, payload: { worker: { id: wNull, fullName: 'Ngô Văn Lạc', birthYear: 1995, cccd: null, siteId: null, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });
    assert.equal(resNullWorker.results[0].status, 'conflict');
    assert.match(resNullWorker.results[0].reason, /đã được lưu trữ/);

    // 6. Active equipment custody targeting archived Site -> REJECTED
    const aArchived = id();
    const resAssignArch = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'equipmentAssignment', entityId: aArchived, baseRevision: 0, payload: { equipmentAssignment: { id: aArchived, equipmentId: eqA, workerId: wA, workDate: '2026-12-24', sessionId: sHistA, assignedAt: nowIso, returnedAt: null, siteId: null, notes: '', updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });
    assert.equal(resAssignArch.results[0].status, 'conflict');
    assert.match(resAssignArch.results[0].reason, /đã được lưu trữ/);

    // 7. Stale update / conflict retry WITHOUT explicitRestore: true CANNOT implicitly reactivate archived Site A!
    const implicitReactivate = applyPushOperations(app.db, 'dev-stale', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 2, payload: { workSite: { id: siteA, name: 'Trịnh Xá (sửa cũ)', normalizedName: 'trinh xa (sua cu)', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true });
    assert.equal(implicitReactivate.results[0].status, 'conflict');
    assert.match(implicitReactivate.results[0].reason, /Khôi phục Site/);

    // 8. Historical completed correction on existing session remains allowed without reopening Site
    const histFix = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'session', entityId: sHistA, baseRevision: 1, payload: { session: { id: sHistA, workerId: wA, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqA, siteId: siteA, notes: 'Ghi chú lịch sử', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(histFix.results[0].status, 'applied');

    // 9. Intentional explicitRestore: true succeeds, strips flag, and re-enables normal operations
    const explicitRestore = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 2, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, explicitRestore: true, createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true });
    assert.equal(explicitRestore.results[0].status, 'applied');
    const restoredPayload = JSON.parse(app.db.prepare('SELECT payload_json FROM work_sites WHERE id = ?').get(siteA).payload_json);
    assert.equal(restoredPayload.isActive, true);
    assert.equal(Object.prototype.hasOwnProperty.call(restoredPayload, 'explicitRestore'), false);

    const sAfterRestore = id();
    const resAfterRestore = applyPushOperations(app.db, 'dev-b30', [
      { operationId: id(), entity: 'session', entityId: sAfterRestore, baseRevision: 0, payload: { session: { id: sAfterRestore, workerId: wA, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqA, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(resAfterRestore.results[0].status, 'applied');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.7.2 Build 31 P1: Persist authoritative Site ownership across SQLite columns, JSON payloads, change_log, sync pulls, equipment assignments & Site-scoped payroll (all 9 cases)', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'b31-site-ownership.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, webPasscodeHashFile: '', webLoginFailureDelayMs: 0, forceSecureCookie: false });
  await app.ready();
  try {
    const { buildCashPaymentSheetData } = await import('../src/paymentSheet.mjs');
    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone B31', ttlMinutes: 10 });
    const pair = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B31' } })).json();
    const iosHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const id = () => crypto.randomUUID().toUpperCase();
    const nowIso = '2026-12-26T08:00:00.000Z';
    const checkNow = new Date('2026-12-26T15:00:00+07:00');

    const siteA = id();
    const siteB = id();
    const wA = id();
    const eqA = id();
    const wB = id();
    const eqB = id();
    const eqB2 = id();

    const seed = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Khu B', normalizedName: 'khu b', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1990, cccd: null, siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqA, baseRevision: 0, payload: { equipment: { id: eqA, code: 'IL01', normalizedCode: 'IL01', siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Thị B', birthYear: 1992, cccd: null, siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqB, baseRevision: 0, payload: { equipment: { id: eqB, code: 'IL01', normalizedCode: 'IL01', siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqB2, baseRevision: 0, payload: { equipment: { id: eqB2, code: 'IL02', normalizedCode: 'IL02', siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.ok(seed.results.every((r) => r.status === 'applied'));

    // Insert a genuine pre-existing legacy unscoped session directly into SQLite (site_id IS NULL)
    const sLegacyA = id();
    const legacyPayload = {
      id: sLegacyA, workerId: wA, workDate: '2026-12-23', startMinute: 480, endMinute: 720,
      state: 'completed', equipmentId: eqA, siteId: null, notes: 'Lịch sử cũ', source: 'xlsx_import',
      createdAt: nowIso, updatedAt: nowIso, revision: 1
    };
    app.db.prepare(
      'INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, revision, deleted_at, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, NULL, 1, NULL, ?, ?)'
    ).run(sLegacyA, wA, '2026-12-23', 'completed', eqA, nowIso, JSON.stringify(legacyPayload));

    const seqBefore = Number(app.db.prepare('SELECT MAX(seq) s FROM change_log').get().s);

    // 1. New Site B session with OMITTED `siteId` -> MUST persist Site B in SQLite, JSON, change_log & sync pulls!
    const sBOmit = id();
    const aBOmit = id();
    const resOmit = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'session', entityId: sBOmit, baseRevision: 0, payload: { session: { id: sBOmit, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqB, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aBOmit, baseRevision: 0, payload: { equipmentAssignment: { id: aBOmit, equipmentId: eqB, workerId: wB, workDate: '2026-12-24', sessionId: sBOmit, assignedAt: nowIso, returnedAt: nowIso, notes: '', updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.ok(resOmit.results.every((r) => r.status === 'applied'), JSON.stringify(resOmit.results));

    const rowOmit = app.db.prepare('SELECT site_id, payload_json FROM attendance_sessions WHERE id = ?').get(sBOmit);
    assert.equal(rowOmit.site_id, siteB, 'SQLite site_id column must persist Site B');
    assert.equal(JSON.parse(rowOmit.payload_json).siteId, siteB, 'Stored JSON payload must persist Site B');
    const clOmit = app.db.prepare("SELECT payload_json FROM change_log WHERE entity = 'session' AND entity_id = ? ORDER BY seq DESC LIMIT 1").get(sBOmit);
    assert.equal(JSON.parse(clOmit.payload_json).session.siteId, siteB, 'change_log session payload must persist Site B');

    const rowAssignOmit = app.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(aBOmit);
    assert.equal(JSON.parse(rowAssignOmit.payload_json).siteId, siteB, 'Linked equipmentAssignment must persist Site B');

    // 2. New Site B active session with EXPLICIT `siteId: null` + active custody with `siteId: null` -> MUST persist Site B!
    const sBNull = id();
    const aBNull = id();
    const resNull = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'session', entityId: sBNull, baseRevision: 0, payload: { session: { id: sBNull, workerId: wB, workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: eqB2, siteId: null, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aBNull, baseRevision: 0, payload: { equipmentAssignment: { id: aBNull, equipmentId: eqB2, workerId: wB, workDate: '2026-12-26', sessionId: sBNull, assignedAt: nowIso, returnedAt: null, siteId: null, notes: '', updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.ok(resNull.results.every((r) => r.status === 'applied'), JSON.stringify(resNull.results));
    assert.equal(app.db.prepare('SELECT site_id FROM attendance_sessions WHERE id = ?').get(sBNull).site_id, siteB);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sBNull).payload_json).siteId, siteB);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(aBNull).payload_json).siteId, siteB);

    // 3. Existing Site B session updated with OMITTED `siteId` and EXPLICIT `siteId: null` -> MUST keep Site B!
    const updOmit = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'session', entityId: sBOmit, baseRevision: 1, payload: { session: { id: sBOmit, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqB, notes: 'Sửa ghi chú 1', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(updOmit.results[0].status, 'applied');
    assert.equal(app.db.prepare('SELECT site_id FROM attendance_sessions WHERE id = ?').get(sBOmit).site_id, siteB);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sBOmit).payload_json).siteId, siteB);

    const updNull = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'session', entityId: sBOmit, baseRevision: 2, payload: { session: { id: sBOmit, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqB, siteId: null, notes: 'Sửa ghi chú 2', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(updNull.results[0].status, 'applied');
    assert.equal(app.db.prepare('SELECT site_id FROM attendance_sessions WHERE id = ?').get(sBOmit).site_id, siteB);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sBOmit).payload_json).siteId, siteB);

    // 4. Incremental AND full-snapshot sync pulls agree on Site B ownership
    const pullDelta = (await app.inject({ method: 'GET', url: `/api/v1/sync/pull?since=${seqBefore}&capabilities=shift_schedules,independent_sites,flexible_payroll,fixed_shifts`, headers: iosHeaders })).json();
    const pulledOmitChanges = pullDelta.changes.filter((c) => c.entity === 'session' && c.entityId === sBOmit);
    assert.ok(pulledOmitChanges.length >= 3);
    assert.ok(pulledOmitChanges.every((c) => c.payload.session.siteId === siteB));
    const pullFull = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0&capabilities=shift_schedules,independent_sites,flexible_payroll,fixed_shifts', headers: iosHeaders })).json();
    assert.equal(pullFull.snapshot.sessions.find((s) => s.id === sBOmit).siteId, siteB);
    assert.equal(pullFull.snapshot.sessions.find((s) => s.id === sBNull).siteId, siteB);
    assert.equal(pullFull.snapshot.equipmentAssignments.find((a) => a.id === aBNull).siteId, siteB);

    // 5 & 6. Site-scoped attendance minutes, wages, and outstanding balances: Site A does NOT inherit Site B!
    const sheetA = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA });
    const sheetB = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteB });
    assert.equal(sheetA.totalMinutes, 240, 'Site A only has its 4h legacy session');
    assert.equal(sheetA.totalWageVND, 100000);
    assert.equal(sheetA.totalNetPayableVND, 100000);
    assert.equal(sheetB.totalMinutes, 240, 'Site B strictly owns its 4h session');
    assert.equal(sheetB.totalWageVND, 100000);
    assert.equal(sheetB.totalNetPayableVND, 100000);

    // 7. Moving existing Site B session to Site A is REJECTED
    const moveAttempt = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'session', entityId: sBOmit, baseRevision: 3, payload: { session: { id: sBOmit, workerId: wB, workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eqB, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 4 } } }
    ], { trustedImport: true,  now: checkNow });
    assert.equal(moveAttempt.results[0].status, 'conflict');

    // 8 & 9. Genuine legacy unscoped historical session retains site_id IS NULL and survives rename + former-name reuse
    const legacyRow = app.db.prepare('SELECT site_id FROM attendance_sessions WHERE id = ?').get(sLegacyA);
    assert.equal(legacyRow.site_id, null, 'Genuine legacy historical session must NOT be backfilled unnecessarily');

    const renameA = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 1, payload: { workSite: { id: siteA, name: 'Trịnh Xá 1', normalizedName: 'trinh xa 1', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true });
    assert.equal(renameA.results[0].status, 'applied');
    const siteC = id();
    const createC = applyPushOperations(app.db, 'dev-b31', [
      { operationId: id(), entity: 'workSite', entityId: siteC, baseRevision: 0, payload: { workSite: { id: siteC, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });
    assert.equal(createC.results[0].status, 'applied');
    assert.equal(buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteA }).totalWageVND, 100000);
    assert.equal(buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteB }).totalWageVND, 100000);
    assert.equal(buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId: siteC }).totalWageVND, 0);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('22. v2.7.3 Build 32: Payment Sheet Năm sinh / CCCD column (XLSX + PDF, ordinary & prior-payment, privacy) and grouped partial-success + idempotent network retry', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2026-12-26T09:00:00.000Z'); // 16:00 ICT
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, nowProvider: () => nowFixed });
  try {
    const {
      buildCashPaymentSheetData,
      generateCashPaymentSheetXLSX,
      generateCashPaymentSheetPDF
    } = await import('../src/paymentSheet.mjs');
    const { applyPushOperations, applyPushOperationGroups } = await import('../src/sync.mjs');
    const id = () => crypto.randomUUID();
    const nowIso = nowFixed.toISOString();

    const siteId = id();
    const eqIds = Array.from({ length: 6 }, () => id());
    const wYear = id();
    const wCccd = id();
    const wBoth = id();
    const wNone = id();
    const wLong = id();
    const wExtra = id();

    const setupOps = [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wYear, baseRevision: 0, payload: { worker: { id: wYear, siteId, fullName: 'Nguyễn Văn An', birthYear: 1958, cccd: null, isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wCccd, baseRevision: 0, payload: { worker: { id: wCccd, siteId, fullName: 'Nguyễn Văn An', birthYear: null, cccd: '001092011234', isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wBoth, baseRevision: 0, payload: { worker: { id: wBoth, siteId, fullName: 'Lê Văn Dũng', birthYear: 1985, cccd: '001085005678', isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wNone, baseRevision: 0, payload: { worker: { id: wNone, siteId, fullName: 'Phạm Văn Em', birthYear: null, cccd: null, isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wLong, baseRevision: 0, payload: { worker: { id: wLong, siteId, fullName: 'Nguyễn Thị Phương Thanh Huyền', birthYear: 1990, cccd: null, isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wExtra, baseRevision: 0, payload: { worker: { id: wExtra, siteId, fullName: 'Trần Văn Khánh', birthYear: 1979, cccd: null, isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      ...eqIds.map((eid, i) => ({
        operationId: id(),
        entity: 'equipment',
        entityId: eid,
        baseRevision: 0,
        payload: { equipment: { id: eid, siteId, code: `IL${10 + i}`, normalizedCode: `IL${10 + i}`, isActive: true, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
      }))
    ];
    const setupRes = applyPushOperations(app.db, 'dev-b32', setupOps, { trustedImport: true,  now: nowFixed });
    assert.ok(setupRes.results.every((r) => r.status === 'applied'));

    // Record completed sessions on Dec 21..25 for all 5 identity cases
    const sessSpecs = [
      { wid: wYear, date: '2026-12-21', s: 450, e: 690, eq: eqIds[0] }, // 4h = 100k
      { wid: wCccd, date: '2026-12-22', s: 450, e: 720, eq: eqIds[1] }, // 4h30p = 113k
      { wid: wBoth, date: '2026-12-23', s: 450, e: 690, eq: eqIds[2] }, // 4h = 100k
      { wid: wNone, date: '2026-12-24', s: 450, e: 690, eq: eqIds[3] }, // 4h = 100k
      { wid: wLong, date: '2026-12-25', s: 450, e: 935, eq: eqIds[4] }  // 8h05p = 243k
    ];
    for (const sp of sessSpecs) {
      const sid = id();
      const aid = id();
      const r = applyPushOperations(app.db, 'dev-b32', [
        { operationId: id(), entity: 'session', entityId: sid, baseRevision: 0, payload: { session: { id: sid, workerId: sp.wid, workDate: sp.date, startMinute: sp.s, endMinute: sp.e, state: 'completed', equipmentId: sp.eq, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
        { operationId: id(), entity: 'equipmentAssignment', entityId: aid, baseRevision: 0, payload: { equipmentAssignment: { id: aid, equipmentId: sp.eq, workerId: sp.wid, sessionId: sid, workDate: sp.date, siteId, assignedAt: nowIso, returnedAt: nowIso, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
      ], { trustedImport: true,  now: nowFixed });
      assert.ok(r.results.every((x) => x.status === 'applied'));
    }

    // 1. Ordinary payment sheet (no prior payments -> 13 columns A..M; v2.12.3 dedicated full CCCD column)
    const sheetClean = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-20', siteId });
    assert.equal(sheetClean.hasPriorPayments, false);
    assert.equal(sheetClean.rows.length, 5);
    assert.equal(sheetClean.rows[0].displayName, 'Nguyễn Văn An');
    assert.equal(sheetClean.rows[0].cccdDisplay, '');
    assert.equal(sheetClean.rows[1].displayName, 'Nguyễn Văn An');
    assert.equal(sheetClean.rows[1].cccdDisplay, '001092011234');
    assert.equal(sheetClean.rows[2].displayName, 'Lê Văn Dũng');
    assert.equal(sheetClean.rows[2].cccdDisplay, '001085005678');
    assert.equal(sheetClean.rows[3].displayName, 'Phạm Văn Em');
    assert.equal(sheetClean.rows[3].cccdDisplay, '');
    assert.equal(sheetClean.rows[4].displayName, 'Nguyễn Thị Phương Thanh Huyền');
    assert.equal(sheetClean.rows[4].cccdDisplay, '');
    assert.equal(sheetClean.totalWageVND, 656000);
    assert.equal(sheetClean.totalNetPayableVND, 656000);

    const { execFileSync } = await import('node:child_process');
    const xlsxClean = generateCashPaymentSheetXLSX(app.db, { cycleStart: '2026-12-20', siteId });
    const cleanXlsxPath = path.join(dir, 'clean.xlsx');
    fs.writeFileSync(cleanXlsxPath, xlsxClean);
    const cleanText = execFileSync('unzip', ['-p', cleanXlsxPath], { encoding: 'utf8', maxBuffer: 5 * 1024 * 1024 });
    assert.ok(cleanText.includes('<t>CCCD</t>'));
    assert.ok(!cleanText.includes('Năm sinh / CCCD'));
    assert.ok(cleanText.includes('r="C5"'));
    assert.ok(cleanText.includes('<f>SUM(D6:J6)</f>'));
    assert.ok(cleanText.includes('<f>SUM(K6:K10)</f>'));
    assert.ok(cleanText.includes('<f>SUM(L6:L10)</f>'));
    assert.ok(cleanText.includes('ref="A11:J11"'));
    assert.ok(cleanText.includes('_xlnm.Print_Area') && cleanText.includes('$M$'));
    assert.ok(cleanText.includes('_xlnm.Print_Titles'));
    assert.ok(cleanText.includes('orientation="landscape"'));
    // Official payment sheet includes full 12-digit leading-zero CCCDs as text cells and leaves missing CCCDs blank
    assert.ok(cleanText.includes('<c r="C7" s="18" t="inlineStr"><is><t>001092011234</t></is></c>'));
    assert.ok(cleanText.includes('<c r="C8" s="18" t="inlineStr"><is><t>001085005678</t></is></c>'));
    assert.ok(cleanText.includes('<c r="C6" s="18"/>'));
    assert.ok(cleanText.includes('<c r="C9" s="18"/>'));
    assert.ok(cleanText.includes('numFmtId="49"'));

    const pdfClean = await generateCashPaymentSheetPDF(app.db, { cycleStart: '2026-12-20', siteId });
    assert.equal(pdfClean.subarray(0, 5).toString('utf8'), '%PDF-');

    // 2. Prior-payment sheet (15 columns A..O) + read-only guarantee
    const payId = id();
    const payRes = applyPushOperations(app.db, 'dev-b32', [{
      operationId: id(),
      entity: 'payment',
      entityId: payId,
      baseRevision: 0,
      payload: {
        payment: {
          id: payId, workerId: wLong, siteId, weekStart: '2026-12-20', cycleEnd: '2026-12-26',
          amountVND: 100000, paidAt: nowIso, note: 'Tạm ứng', idempotencyKey: `k-${payId}`,
          allocations: [{ workDate: '2026-12-25', amountVND: 100000 }],
          expectedOutstandingVND: 243000, isVoided: false, voidedAt: null, voidReason: null,
          createdAt: nowIso, updatedAt: nowIso, revision: 1
        }
      }
    }], { trustedImport: true,  now: nowFixed });
    assert.equal(payRes.results[0].status, 'applied');

    const paymentsBefore = app.db.prepare('SELECT COUNT(*) c FROM payments').get().c;
    const xlsxPartial = generateCashPaymentSheetXLSX(app.db, { cycleStart: '2026-12-20', siteId });
    const pdfPartial = await generateCashPaymentSheetPDF(app.db, { cycleStart: '2026-12-20', siteId });
    assert.equal(app.db.prepare('SELECT COUNT(*) c FROM payments').get().c, paymentsBefore);

    const partialXlsxPath = path.join(dir, 'partial.xlsx');
    fs.writeFileSync(partialXlsxPath, xlsxPartial);
    const partialText = execFileSync('unzip', ['-p', partialXlsxPath], { encoding: 'utf8', maxBuffer: 5 * 1024 * 1024 });
    assert.ok(partialText.includes('Tổng lương') && partialText.includes('Đã trả') && partialText.includes('Thực nhận'));
    assert.ok(partialText.includes('<f>SUM(K6:K10)</f>'));
    assert.ok(partialText.includes('<f>SUM(L6:L10)</f>'));
    assert.ok(partialText.includes('<f>SUM(M6:M10)</f>'));
    assert.ok(partialText.includes('<f>SUM(N6:N10)</f>'));
    assert.ok(partialText.includes('_xlnm.Print_Area') && partialText.includes('$O$'));
    assert.ok(partialText.includes('001092011234') && partialText.includes('001085005678'));
    assert.equal(pdfPartial.subarray(0, 5).toString('utf8'), '%PDF-');

    // 3. Real grouped partial-success (5 workers: 4 succeed, 1 fails with concurrent equipment conflict -> retry + idempotency)
    // Concurrently occupy eqIds[4] on wExtra so worker 5 (wLong) fails on eqIds[4]
    const sBlock = id();
    const aBlock = id();
    const blockRes = applyPushOperations(app.db, 'dev-other', [
      { operationId: id(), entity: 'session', entityId: sBlock, baseRevision: 0, payload: { session: { id: sBlock, workerId: wExtra, workDate: '2026-12-26', startMinute: 900, endMinute: null, state: 'active', equipmentId: eqIds[4], siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aBlock, baseRevision: 0, payload: { equipmentAssignment: { id: aBlock, equipmentId: eqIds[4], workerId: wExtra, sessionId: sBlock, workDate: '2026-12-26', siteId, assignedAt: nowIso, returnedAt: null, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: nowFixed });
    assert.ok(blockRes.results.every((r) => r.status === 'applied'));

    const targetWorkers = [wYear, wCccd, wBoth, wNone, wLong];
    const groups5 = targetWorkers.map((wid, idx) => {
      const sid = id();
      const aid = id();
      return {
        workerId: wid,
        label: `Worker ${idx + 1}`,
        operations: [
          { operationId: id(), entity: 'session', entityId: sid, baseRevision: 0, payload: { session: { id: sid, workerId: wid, workDate: '2026-12-26', startMinute: 915, endMinute: null, state: 'active', equipmentId: eqIds[idx], siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: id(), entity: 'equipmentAssignment', entityId: aid, baseRevision: 0, payload: { equipmentAssignment: { id: aid, equipmentId: eqIds[idx], workerId: wid, sessionId: sid, workDate: '2026-12-26', siteId, assignedAt: nowIso, returnedAt: null, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
        ]
      };
    });

    const partialPush = applyPushOperationGroups(app.db, 'web-session', groups5, { now: nowFixed, trustedImport: true });
    assert.equal(partialPush.groupResults.filter((g) => g.ok).length, 4);
    assert.equal(partialPush.groupResults.filter((g) => !g.ok).length, 1);
    assert.equal(partialPush.groupResults[4].workerId, wLong);
    assert.equal(partialPush.groupResults[4].ok, false);

    // Network-retry idempotency: replaying exact same groups5 produces duplicate=ok for the 4 already committed, zero duplicate sessions/custody
    const replayPush = applyPushOperationGroups(app.db, 'web-session', groups5, { now: nowFixed, trustedImport: true });
    assert.equal(replayPush.groupResults.filter((g) => g.ok).length, 4);
    assert.equal(replayPush.groupResults[0].results[0].status, 'duplicate');

    // Fix worker 5 to free eqIds[5] and retry ONLY worker 5 -> all 5 now have exactly 1 active session & 1 active custody
    const sFix = id();
    const aFix = id();
    const retry5 = applyPushOperationGroups(app.db, 'web-session', [{
      workerId: wLong,
      label: 'Worker 5',
      operations: [
        { operationId: id(), entity: 'session', entityId: sFix, baseRevision: 0, payload: { session: { id: sFix, workerId: wLong, workDate: '2026-12-26', startMinute: 915, endMinute: null, state: 'active', equipmentId: eqIds[5], siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
        { operationId: id(), entity: 'equipmentAssignment', entityId: aFix, baseRevision: 0, payload: { equipmentAssignment: { id: aFix, equipmentId: eqIds[5], workerId: wLong, sessionId: sFix, workDate: '2026-12-26', siteId, assignedAt: nowIso, returnedAt: null, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
      ]
    }], { now: nowFixed, trustedImport: true });
    assert.equal(retry5.groupResults[0].ok, true);

    const activeToday = app.db.prepare("SELECT COUNT(*) c FROM attendance_sessions WHERE work_date = '2026-12-26' AND state = 'active' AND deleted_at IS NULL").get().c;
    const activeCustody = app.db.prepare('SELECT COUNT(*) c FROM equipment_assignments WHERE returned_at IS NULL AND deleted_at IS NULL').get().c;
    assert.equal(activeToday, 6); // 5 target workers + wExtra
    assert.equal(activeCustody, 6);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.11.6 Universal suggestion windows (15-min intervals with 4-min forward tolerance) for check-in & checkout and separated manual checkout ceiling', async () => {
  for (const hour of [0, 7, 16, 17, 22, 23]) {
    for (let m = 0; m < 60; m++) {
      const actual = hour * 60 + m;
      const expected =
        m <= 10
          ? hour * 60
          : m <= 25
            ? hour * 60 + 15
            : m <= 40
              ? hour * 60 + 30
              : m <= 55
                ? hour * 60 + 45
                : Math.min((hour + 1) * 60, 1440);
      assert.equal(suggestedCheckoutMinute(actual), expected);
      assert.equal(suggestedCheckoutMinute(actual), Math.min(Math.floor((actual + 4) / 15) * 15, 1440));
      assert.equal(suggestedRoundedStartMinute(actual), Math.min(expected, 23 * 60 + 55));
      assert.ok(suggestedCheckoutMinute(actual) <= maxAuthorizedEndMinute(actual));
    }
  }
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 28), 23 * 60 + 30);

  const dir = makeTempDir();
  const dbPath = path.join(dir, 'timing-v274.db');
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });
  const id = () => crypto.randomUUID();
  const now1720 = new Date('2026-12-26T17:20:00+07:00');
  const nowIso = now1720.toISOString();
  try {
    const siteId = id(), wId = id(), eqId = id(), sId = id(), aId = id();
    applyPushOperations(app.db, 'dev-timing', [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wId, baseRevision: 0, payload: { worker: { id: wId, fullName: 'Trần Văn A', birthYear: 1985, siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqId, baseRevision: 0, payload: { equipment: { id: eqId, code: 'IL01', siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sId, baseRevision: 0, payload: { session: { id: sId, workerId: wId, workDate: '2026-12-26', startMinute: 780, endMinute: null, state: 'active', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aId, baseRevision: 0, payload: { equipmentAssignment: { id: aId, equipmentId: eqId, workerId: wId, sessionId: sId, workDate: '2026-12-26', siteId, assignedAt: nowIso, returnedAt: null, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: now1720 });

    // At 17:20, suggestion is 17:00, but manual checkout at 17:20 MUST succeed!
    const manual1720 = applyPushOperations(app.db, 'dev-timing', [
      { operationId: id(), entity: 'session', entityId: sId, baseRevision: 1, payload: { session: { id: sId, workerId: wId, workDate: '2026-12-26', startMinute: 780, endMinute: 1040, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aId, baseRevision: 1, payload: { equipmentAssignment: { id: aId, equipmentId: eqId, workerId: wId, sessionId: sId, workDate: '2026-12-26', siteId, assignedAt: nowIso, returnedAt: nowIso, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 2 } } }
    ], { trustedImport: true,  now: now1720 });
    assert.equal(manual1720.results[0].status, 'applied');

    // Beyond ceiling (17:35 at 17:20, maxAuthorized = 17:30) MUST be rejected!
    const beyondCeiling = applyPushOperations(app.db, 'dev-timing', [
      { operationId: id(), entity: 'session', entityId: sId, baseRevision: 2, payload: { session: { id: sId, workerId: wId, workDate: '2026-12-26', startMinute: 780, endMinute: 1055, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 3 } } }
    ], { trustedImport: true,  now: now1720 });
    assert.equal(beyondCeiling.results[0].status, 'conflict');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.7.5 Universal 1,000 VND rounding: all 11 examples, DB migration with change_log, downgrade block & legacy payment rejection', async () => {
  // 1. All 11 mandatory examples across historical (<2026-12-20), boundary, and future dates
  const cases = [
    [60, 25000], [240, 100000], [245, 103000], [270, 113000],
    [450, 188000], [479, 200000], [480, 240000], [481, 241000],
    [485, 243000], [510, 255000], [540, 270000]
  ];
  const legacySnapshotRules = [
    { id: '00000000-0000-0000-0000-000000000001', effectiveFrom: '2020-01-01', thresholdMinutes: 480, rateBelowThresholdVND: 25000, rateAtOrAboveThresholdVND: 30000, roundingStepVND: 5000, revision: 1, updatedAt: '2023-11-14T22:13:20.000Z' },
    { id: '00000000-0000-0000-0000-000000000002', effectiveFrom: '2026-12-20', thresholdMinutes: 480, rateBelowThresholdVND: 25000, rateAtOrAboveThresholdVND: 30000, roundingStepVND: 1000, revision: 1, updatedAt: '2026-12-20T00:00:00.000Z' }
  ];
  for (const d of ['2026-12-15', '2026-12-19', '2026-12-20', '2026-12-26', '2027-01-10']) {
    const r = ruleForDate(d, legacySnapshotRules);
    assert.equal(r.roundingStepVND, 1000, `date ${d} must normalize legacy built-in 5,000đ rule to 1,000đ`);
    for (const [mins, expected] of cases) {
      assert.equal(dailyWageVND(mins, r), expected, `${d} ${mins}m`);
    }
  }

  // 2. Existing SQLite DB with legacy 5,000 VND rule automatically migrates to 1,000 VND + change_log on openDatabase
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'v275-migration.db');
  const firstApp = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });
  const id = () => crypto.randomUUID();
  try {
    // Simulate pre-v2.7.5 production database having roundingStepVND: 5000 on built-in v1 rule
    const legacyV1 = {
      id: '00000000-0000-0000-0000-000000000001',
      effectiveFrom: '2020-01-01',
      thresholdMinutes: 480,
      rateBelowThresholdVND: 25000,
      rateAtOrAboveThresholdVND: 30000,
      roundingStepVND: 5000,
      createdAt: '2023-11-14T22:13:20.000Z',
      updatedAt: '2023-11-14T22:13:20.000Z',
      revision: 1
    };
    firstApp.db.prepare('UPDATE payroll_rules SET revision = 1, payload_json = ? WHERE id = ?')
      .run(JSON.stringify(legacyV1), legacyV1.id);
  } finally {
    await firstApp.close();
  }

  // Reopen -> migration must upgrade v1 rule to 1,000 VND with revision=2 & change_log entry
  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });
  try {
    const migratedRow = app.db.prepare('SELECT revision, payload_json FROM payroll_rules WHERE id = ?').get('00000000-0000-0000-0000-000000000001');
    const migratedPayload = JSON.parse(migratedRow.payload_json);
    assert.equal(migratedRow.revision, 2);
    assert.equal(migratedPayload.roundingStepVND, 1000);

    const migrationLog = app.db.prepare("SELECT * FROM change_log WHERE entity = 'payrollRule' AND entity_id = ? ORDER BY seq DESC LIMIT 1")
      .get('00000000-0000-0000-0000-000000000001');
    assert.ok(migrationLog, 'Migration must emit change_log entry for already-paired clients');
    assert.equal(JSON.parse(migrationLog.payload_json).payrollRule.roundingStepVND, 1000);

    // 3. Stale client attempting to downgrade built-in rule back to 5,000 VND is rejected
    const downgrade = applyPushOperations(app.db, 'dev-legacy', [{
      operationId: id(),
      entity: 'payrollRule',
      entityId: '00000000-0000-0000-0000-000000000001',
      baseRevision: 2,
      payload: {
        payrollRule: {
          id: '00000000-0000-0000-0000-000000000001',
          effectiveFrom: '2020-01-01',
          thresholdMinutes: 480,
          rateBelowThresholdVND: 25000,
          rateAtOrAboveThresholdVND: 30000,
          roundingStepVND: 5000,
          revision: 3,
          createdAt: '2023-11-14T22:13:20.000Z',
          updatedAt: new Date().toISOString()
        }
      }
    }], { trustedImport: true });
    assert.equal(downgrade.results[0].status, 'conflict');

    // 4. Historical pre-Dec-20 attendance (2026-12-18, 4h05p = 103,000 VND):
    //    outdated client submitting obsolete 5,000 VND payment (105,000 VND) is deterministically rejected!
    const nowIso = new Date('2026-12-26T18:00:00+07:00').toISOString();
    const siteId = id(), wId = id(), eqId = id(), sId = id(), payOldId = id(), payNewId = id();
    applyPushOperations(app.db, 'dev-v275', [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wId, baseRevision: 0, payload: { worker: { id: wId, fullName: 'Nguyễn Lịch Sử', birthYear: 1980, siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqId, baseRevision: 0, payload: { equipment: { id: eqId, code: 'IL01', siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sId, baseRevision: 0, payload: { session: { id: sId, workerId: wId, workDate: '2026-12-18', startMinute: 450, endMinute: 695, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true });

    const obsoletePay = applyPushOperations(app.db, 'dev-old', [{
      operationId: id(),
      entity: 'payment',
      entityId: payOldId,
      baseRevision: 0,
      payload: {
        payment: {
          id: payOldId,
          workerId: wId,
          weekStart: '2026-12-13',
          cycleEnd: '2026-12-19',
          amountVND: 105000,
          expectedOutstandingVND: 105000,
          allocations: [{ workDate: '2026-12-18', amountVND: 105000 }],
          paidAt: nowIso,
          note: 'Legacy 5k rounding payment',
          idempotencyKey: `pay-${payOldId}`,
          isVoided: false,
          createdAt: nowIso,
          updatedAt: nowIso,
          revision: 1
        }
      }
    }], { trustedImport: true });
    assert.equal(obsoletePay.results[0].status, 'conflict');

    const universalPay = applyPushOperations(app.db, 'dev-v275', [{
      operationId: id(),
      entity: 'payment',
      entityId: payNewId,
      baseRevision: 0,
      payload: {
        payment: {
          id: payNewId,
          workerId: wId,
          weekStart: '2026-12-13',
          cycleEnd: '2026-12-19',
          amountVND: 103000,
          expectedOutstandingVND: 103000,
          allocations: [{ workDate: '2026-12-18', amountVND: 103000 }],
          paidAt: nowIso,
          note: 'Universal 1k rounding payment',
          idempotencyKey: `pay-${payNewId}`,
          isVoided: false,
          createdAt: nowIso,
          updatedAt: nowIso,
          revision: 1
        }
      }
    }], { trustedImport: true });
    assert.equal(universalPay.results[0].status, 'applied');

    // 5. v2.7.6 Custom payroll rule universal 1,000 VND invariant:
    //    - Reject ANY custom rule push with non-1,000 VND rounding (5000, 2000, 500)
    //    - Accept valid custom rule with roundingStepVND: 1000 & custom hourly rates
    //    - Verify openDatabase migrates pre-existing custom non-1,000 VND rows to 1000 + change_log
    const customBadId = id();
    const badCustomPush = applyPushOperations(app.db, 'dev-old', [{
      operationId: id(),
      entity: 'payrollRule',
      entityId: customBadId,
      baseRevision: 0,
      payload: {
        payrollRule: {
          id: customBadId,
          effectiveFrom: '2027-02-01',
          thresholdMinutes: 480,
          rateBelowThresholdVND: 28000,
          rateAtOrAboveThresholdVND: 33000,
          roundingStepVND: 5000,
          revision: 1,
          createdAt: nowIso,
          updatedAt: nowIso
        }
      }
    }], { trustedImport: true });
    assert.equal(badCustomPush.results[0].status, 'conflict');
    assert.equal(app.db.prepare('SELECT id FROM payroll_rules WHERE id = ?').get(customBadId), undefined);

    const customGoodId = id();
    const goodCustomPush = applyPushOperations(app.db, 'dev-v276', [{
      operationId: id(),
      entity: 'payrollRule',
      entityId: customGoodId,
      baseRevision: 0,
      payload: {
        payrollRule: {
          id: customGoodId,
          effectiveFrom: '2027-02-01',
          thresholdMinutes: 480,
          rateBelowThresholdVND: 28000,
          rateAtOrAboveThresholdVND: 33000,
          roundingStepVND: 1000,
          revision: 1,
          createdAt: nowIso,
          updatedAt: nowIso
        }
      }
    }], { trustedImport: true });
    assert.equal(goodCustomPush.results[0].status, 'applied');

    // Direct calculation guard: even a raw custom 5,000 VND rule object uses 1,000 VND invariant
    const rawCustom5k = { thresholdMinutes: 480, rateBelowThresholdVND: 28000, rateAtOrAboveThresholdVND: 33000, roundingStepVND: 5000 };
    assert.equal(dailyWageVND(270, rawCustom5k), 126000); // 270*28k/60 = 126,000 (not 130,000!)

    // Inject a pre-existing custom 2,000 VND rule row directly into SQLite, reopen DB -> must auto-upgrade to 1,000 + change_log!
    const customLegacyDbId = id();
    app.db.prepare('INSERT INTO payroll_rules (id, effective_from, revision, updated_at, payload_json) VALUES (?, ?, ?, ?, ?)')
      .run(customLegacyDbId, '2027-03-01', 1, nowIso, JSON.stringify({
        id: customLegacyDbId, effectiveFrom: '2027-03-01', thresholdMinutes: 480,
        rateBelowThresholdVND: 26000, rateAtOrAboveThresholdVND: 31000, roundingStepVND: 2000,
        revision: 1, createdAt: nowIso, updatedAt: nowIso
      }));
  } finally {
    await app.close();
  }

  const reopenedApp = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false });
  try {
    const allRulesAfter = reopenedApp.db.prepare('SELECT id, revision, payload_json FROM payroll_rules').all();
    assert.ok(allRulesAfter.length >= 4);
    for (const r of allRulesAfter) {
      assert.equal(JSON.parse(r.payload_json).roundingStepVND, 1000);
    }
    const customMigrated = allRulesAfter.find((r) => JSON.parse(r.payload_json).effectiveFrom === '2027-03-01');
    assert.equal(customMigrated.revision, 2);
    assert.equal(JSON.parse(customMigrated.payload_json).rateBelowThresholdVND, 26000);
    const customLog = reopenedApp.db.prepare("SELECT * FROM change_log WHERE entity = 'payrollRule' AND entity_id = ?").get(customMigrated.id);
    assert.ok(customLog);
    assert.equal(JSON.parse(customLog.payload_json).payrollRule.roundingStepVND, 1000);
  } finally {
    await reopenedApp.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.9.0 Build 40: Previous-day active session auto-rollover (IL98 incident), administrative releaseReason, stale offline push rejection & same-day custody protection', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'v290.db');
  const id = () => crypto.randomUUID().toUpperCase();
  const siteId = id();
  const wA = id(), wB = id();
  const eq98 = id(), eq04 = id();
  const sComp = id(), sStale = id(), aStale = id();

  // Phase 1: Seed on Dec 27 20:30 VN with 1 completed session + 1 active evening session locking IL98
  const dec27Now = new Date('2026-12-27T20:30:00+07:00');
  const appDec27 = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, nowProvider: () => dec27Now });
  try {
    const nowIso = dec27Now.toISOString();
    const seeded = applyPushOperations(appDec27.db, 'dev-dec27', [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Thị Bình', birthYear: 1988, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eq98, baseRevision: 0, payload: { equipment: { id: eq98, code: 'IL98', normalizedCode: 'IL98', siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eq04, baseRevision: 0, payload: { equipment: { id: eq04, code: 'IL04', normalizedCode: 'IL04', siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sComp, baseRevision: 0, payload: { session: { id: sComp, workerId: wA, workDate: '2026-12-27', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'session', entityId: sStale, baseRevision: 0, payload: { session: { id: sStale, workerId: wA, workDate: '2026-12-27', startMinute: 1230, endMinute: null, state: 'active', equipmentId: eq98, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aStale, baseRevision: 0, payload: { equipmentAssignment: { id: aStale, equipmentId: eq98, workerId: wA, workDate: '2026-12-27', sessionId: sStale, assignedAt: nowIso, returnedAt: null, siteId, notes: '', updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true,  now: dec27Now });
    assert.ok(seeded.results.every((r) => r.status === 'applied'), JSON.stringify(seeded.results));
  } finally {
    await appDec27.close();
  }

  // Phase 2: Reopen server on Dec 28 07:35 VN -> startup automatically reconciles Dec 27 stale session & unlocks IL98!
  const dec28Now = new Date('2026-12-28T07:35:00+07:00');
  const appDec28 = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, nowProvider: () => dec28Now });
  try {
    const staleRow = appDec28.db.prepare('SELECT state, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sStale);
    assert.equal(staleRow.state, 'incomplete');
    assert.equal(staleRow.revision, 2);
    assert.equal(JSON.parse(staleRow.payload_json).state, 'incomplete');
    assert.equal(JSON.parse(staleRow.payload_json).endMinute, null);

    const assignRow = appDec28.db.prepare('SELECT returned_at, revision, payload_json FROM equipment_assignments WHERE id = ?').get(aStale);
    assert.ok(assignRow.returned_at);
    assert.equal(assignRow.revision, 2);
    assert.equal(JSON.parse(assignRow.payload_json).releaseReason, 'auto_day_rollover');

    // Completed session untouched (4h = 240 mins)
    const compRow = appDec28.db.prepare('SELECT state, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sComp);
    assert.equal(compRow.state, 'completed');
    const compPayload = JSON.parse(compRow.payload_json);
    assert.equal(compPayload.endMinute - compPayload.startMinute, 240);
    assert.equal(compRow.revision, 1);

    // Offline/older client trying to create OR resurrect a previous-day .active session or open assignment is REJECTED!
    const sResurrect = id(), aResurrect = id();
    const stalePush = applyPushOperations(appDec28.db, 'dev-offline-old', [
      { operationId: id(), entity: 'session', entityId: sResurrect, baseRevision: 0, payload: { session: { id: sResurrect, workerId: wB, workDate: '2026-12-27', startMinute: 1200, endMinute: null, state: 'active', equipmentId: eq98, siteId, notes: '', source: 'ios_app', createdAt: dec27Now.toISOString(), updatedAt: dec27Now.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aResurrect, baseRevision: 0, payload: { equipmentAssignment: { id: aResurrect, equipmentId: eq98, workerId: wB, workDate: '2026-12-27', sessionId: sStale, assignedAt: dec27Now.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: dec27Now.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: dec28Now });
    assert.equal(stalePush.results[0].status, 'conflict');
    assert.equal(stalePush.results[1].status, 'conflict');

    // Today (Dec 28) check-in with IL98 succeeds immediately!
    const sToday = id(), aToday = id();
    const todayPush = applyPushOperations(appDec28.db, 'dev-dec28', [
      { operationId: id(), entity: 'session', entityId: sToday, baseRevision: 0, payload: { session: { id: sToday, workerId: wB, workDate: '2026-12-28', startMinute: 450, endMinute: null, state: 'active', equipmentId: eq98, siteId, notes: '', source: 'ios_app', createdAt: dec28Now.toISOString(), updatedAt: dec28Now.toISOString(), revision: 1 } } },
      { operationId: id(), entity: 'equipmentAssignment', entityId: aToday, baseRevision: 0, payload: { equipmentAssignment: { id: aToday, equipmentId: eq98, workerId: wB, workDate: '2026-12-28', sessionId: sToday, assignedAt: dec28Now.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: dec28Now.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: dec28Now });
    assert.ok(todayPush.results.every((r) => r.status === 'applied'), JSON.stringify(todayPush.results));

    // Second worker trying to take IL98 on the SAME day is still blocked!
    const sDup = id();
    const dupPush = applyPushOperations(appDec28.db, 'dev-dec28', [
      { operationId: id(), entity: 'session', entityId: sDup, baseRevision: 0, payload: { session: { id: sDup, workerId: wA, workDate: '2026-12-28', startMinute: 455, endMinute: null, state: 'active', equipmentId: eq98, siteId, notes: '', source: 'ios_app', createdAt: dec28Now.toISOString(), updatedAt: dec28Now.toISOString(), revision: 1 } } }
    ], { trustedImport: true,  now: dec28Now });
    assert.equal(dupPush.results[0].status, 'conflict');

    // Sync pull returns the reconciled incomplete session + released assignment in BOTH full snapshot & incremental changes!
    const pulledFull = pullSince(appDec28.db, 0, { now: dec28Now });
    assert.ok(pulledFull.snapshot.sessions.some((s) => s.id === sStale && s.state === 'incomplete' && s.endMinute === null));
    assert.ok(pulledFull.snapshot.equipmentAssignments.some((a) => a.id === aStale && a.releaseReason === 'auto_day_rollover' && Boolean(a.returnedAt)));
    const pulledInc = pullSince(appDec28.db, 1, { now: dec28Now });
    assert.ok(pulledInc.changes.some((c) => c.entity === 'session' && c.entityId === sStale && c.payload.session.state === 'incomplete'));
    assert.ok(pulledInc.changes.some((c) => c.entity === 'equipmentAssignment' && c.entityId === aStale && c.payload.equipmentAssignment.releaseReason === 'auto_day_rollover'));
  } finally {
    await appDec28.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.9.2 Build 42: Web auth returns operatorScopeId & recoveryKey ONLY when authenticated and rotates on passcode change', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'v292-auth.db');
  const hash1 = hashWebPasscode('123456');
  const hash2 = hashWebPasscode('654321');

  const app1 = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, webPasscodeHash: hash1, forceSecureCookie: false });
  let scope1 = null;
  let key1 = null;
  try {
    const ready = await app1.inject({ method: 'GET', url: '/health/ready' });
    assert.equal(ready.statusCode, 200);
    assert.equal(ready.json().version, '2.12.7');

    // Unauthenticated session MUST NOT leak operatorScopeId or recoveryKey
    const unauth = await app1.inject({ method: 'GET', url: '/api/web/auth/session' });
    assert.equal(unauth.statusCode, 200);
    assert.equal(unauth.json().authenticated, false);
    assert.equal(unauth.json().operatorScopeId, undefined);
    assert.equal(unauth.json().recoveryKey, undefined);

    // Authenticated login returns scope & 32-byte base64 AES-256-GCM key
    const login = await app1.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      payload: { passcode: '123456' }
    });
    assert.equal(login.statusCode, 200);
    const loginBody = login.json();
    assert.equal(loginBody.authenticated, true);
    assert.equal(typeof loginBody.operatorScopeId, 'string');
    assert.equal(loginBody.operatorScopeId.length, 24);
    assert.equal(Buffer.from(loginBody.recoveryKey, 'base64').length, 32);
    scope1 = loginBody.operatorScopeId;
    key1 = loginBody.recoveryKey;

    const cookieHeader = String(login.headers['set-cookie'] || '').split(';')[0];
    const sess = await app1.inject({
      method: 'GET',
      url: '/api/web/auth/session',
      headers: { cookie: cookieHeader }
    });
    assert.equal(sess.statusCode, 200);
    assert.equal(sess.json().operatorScopeId, scope1);
    assert.equal(sess.json().recoveryKey, key1);

    // Logout revokes session -> subsequent session check returns unauthenticated with NO recovery key
    const logout = await app1.inject({
      method: 'POST',
      url: '/api/web/auth/logout',
      headers: { cookie: cookieHeader, 'x-csrf-token': loginBody.csrfToken }
    });
    assert.equal(logout.statusCode, 200);
    const afterLogout = await app1.inject({
      method: 'GET',
      url: '/api/web/auth/session',
      headers: { cookie: cookieHeader }
    });
    assert.equal(afterLogout.json().authenticated, false);
    assert.equal(afterLogout.json().recoveryKey, undefined);
  } finally {
    await app1.close();
  }

  // Different passcode / identity MUST produce a distinct operatorScopeId and recoveryKey
  const app2 = buildApp({ allowLegacyFreeformForPreV2120Tests: true,  dbPath, logger: false, webPasscodeHash: hash2, forceSecureCookie: false });
  try {
    const login2 = await app2.inject({
      method: 'POST',
      url: '/api/web/auth/login',
      payload: { passcode: '654321' }
    });
    assert.equal(login2.statusCode, 200);
    assert.notEqual(login2.json().operatorScopeId, scope1);
    assert.notEqual(login2.json().recoveryKey, key1);
  } finally {
    await app2.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.11.0 Build 47: Scheduled Checkout (Cases A–F: future custody retention, autonomous timer, overdue restart exact 17:00, modify/cancel/early, transfer isolation, midnight ordering, legacy guard & convergent offline execution)', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2110-sched-'));
  const dbPath = path.join(dir, 'test.db');
  const passcode = '246810';
  const webPasscodeHash = hashWebPasscode(passcode);
  const vn = (isoDay, hh, mm) => new Date(`${isoDay}T${hh}:${mm}:00+07:00`);
  const day = '2026-12-29';
  const nextDay = '2026-12-30';
  let currentNow = vn(day, '11', '39');

  const siteId = crypto.randomUUID().toUpperCase();
  const [wA, wB, wC, wD, wE] = Array.from({ length: 5 }, () => crypto.randomUUID().toUpperCase());
  const [eq1, eq2, eq3, eq4] = Array.from({ length: 4 }, () => crypto.randomUUID().toUpperCase());
  const [sA, sB, sC, sD, sE] = Array.from({ length: 5 }, () => crypto.randomUUID().toUpperCase());
  const [aA, aB, aC, aD] = Array.from({ length: 4 }, () => crypto.randomUUID().toUpperCase());

  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath,
    logger: false,
    webPasscodeHash,
    forceSecureCookie: false,
    nowProvider: () => currentNow,
    enableScheduledCheckoutTimer: true,
    scheduledCheckoutIntervalMs: 40
  });

  try {
    const health = (await app.inject({ method: 'GET', url: '/health/ready' })).json();
    assert.equal(health.version, '2.12.7');
    assert.equal(health.schemaVersion, 4);

    // Pair modern Build 47 iOS device AND legacy Build 46 iOS device
    const codeModern = generatePairingCode(app.db, { label: 'iPhone Build 47', ttlMinutes: 10 }).pairingCode;
    const codeLegacy = generatePairingCode(app.db, { label: 'iPhone Build 46', ttlMinutes: 10 }).pairingCode;
    const pairModern = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode: codeModern, deviceName: 'iPhone Build 47' } })).json();
    const pairLegacy = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode: codeLegacy, deviceName: 'iPhone Build 46' } })).json();
    const modernHeaders = {
      authorization: `Bearer ${pairModern.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };
    const legacyHeaders = {
      authorization: `Bearer ${pairLegacy.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,fixed_shifts'
    };

    // Seed Site, 5 workers, 4 equipment
    const t0 = vn(day, '07', '30').toISOString();

    const seedPush = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          ...[
            [wA, 'Nguyễn Văn An'],
            [wB, 'Trần Thị Bình'],
            [wC, 'Lê Văn Cường'],
            [wD, 'Phạm Thị Dung'],
            [wE, 'Hoàng Văn Em']
          ].map(([id, fullName]) => ({
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'worker',
            entityId: id,
            baseRevision: 0,
            payload: { worker: { id, fullName, birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } }
          })),
          ...[
            [eq1, 'IL04'],
            [eq2, 'IL09'],
            [eq3, 'IL13'],
            [eq4, 'IL20']
          ].map(([id, code]) => ({
            operationId: crypto.randomUUID().toUpperCase(),
            entity: 'equipment',
            entityId: id,
            baseRevision: 0,
            payload: { equipment: { id, code, normalizedCode: code, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } }
          })),
          // Active sessions starting 07:30 (450)
          ...[
            [sA, wA, eq1, aA],
            [sB, wB, eq2, aB],
            [sC, wC, eq3, aC],
            [sD, wD, eq4, aD]
          ].flatMap(([sid, wid, eid, aid]) => [
            { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sid, baseRevision: 0, payload: { session: { id: sid, workerId: wid, workDate: day, startMinute: 450, endMinute: null, state: 'active', equipmentId: eid, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
            { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aid, baseRevision: 0, payload: { equipmentAssignment: { id: aid, equipmentId: eid, workerId: wid, workDate: day, sessionId: sid, assignedAt: t0, returnedAt: null, siteId, notes: '', updatedAt: t0, revision: 1 } } }
          ])
        ]
      }
    });
    assert.equal(seedPush.statusCode, 200);
    assert.ok(seedPush.json().results.every((r) => r.status === 'applied'), JSON.stringify(seedPush.json().results));

    // CASE A: At 11:39, schedule sA for 17:00 (1020)
    const schedAPush = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(),
          entity: 'session',
          entityId: sA,
          baseRevision: 1,
          payload: {
            session: {
              id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: null, state: 'active',
              scheduledEndMinute: 17 * 60, scheduledCheckoutAt: currentNow.toISOString(),
              equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2
            }
          }
        }]
      }
    });
    assert.equal(schedAPush.statusCode, 200);
    assert.equal(schedAPush.json().results[0].status, 'applied');

    // Verify sA remains active, eq1 remains occupied, 0 completed payroll for wA, audit row logged!
    const rowSA = app.db.prepare('SELECT state, scheduled_end_minute, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sA);
    assert.equal(rowSA.state, 'active');
    assert.equal(JSON.parse(rowSA.payload_json).endMinute, null);
    assert.equal(rowSA.scheduled_end_minute, 1020);
    assert.equal(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(aA).returned_at, null);
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'scheduled'").get(sA).c, 1);

    // Attempting to assign eq1 to wE while sA is scheduled MUST fail (equipment still occupied!)
    const eqConflictPush = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(),
          entity: 'session',
          entityId: sE,
          baseRevision: 0,
          payload: {
            session: { id: sE, workerId: wE, workDate: day, startMinute: 700, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 1 }
          }
        }]
      }
    });
    assert.equal(eqConflictPush.json().results[0].status, 'conflict');

    // Legacy Build 46 client attempting to mutate scheduled sA MUST be rejected!
    const legacyMutate = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: legacyHeaders,
      payload: {
        deviceId: pairLegacy.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(),
          entity: 'session',
          entityId: sA,
          baseRevision: 2,
          payload: {
            session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: null, state: 'active', equipmentId: eq1, siteId, notes: 'legacy overwrite', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 }
          }
        }]
      }
    });
    assert.equal(legacyMutate.json().results[0].status, 'conflict');
    assert.match(String(legacyMutate.json().results[0].reason || ''), /lịch tự ra ca|cập nhật/i);

    // Modern client CANNOT mark future minutes as already completed!
    const futureCompletedReject = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(),
          entity: 'session',
          entityId: sB,
          baseRevision: 1,
          payload: {
            session: { id: sB, workerId: wB, workDate: day, startMinute: 450, endMinute: 1020, state: 'completed', equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 }
          }
        }]
      }
    });
    assert.equal(futureCompletedReject.json().results[0].status, 'conflict');

    // CASE C: Schedule sB for 17:00, modify to 18:00, then cancel; schedule sC for 17:00, then complete early at 15:00!
    // Schedule sB -> 17:00 (rev 2), modify -> 18:00 (rev 3), cancel -> null (rev 4)
    for (const [baseRev, schedVal] of [[1, 1020], [2, 1080], [3, null]]) {
      const r = await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
        payload: {
          deviceId: pairModern.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sB, baseRevision: baseRev,
            payload: { session: { id: sB, workerId: wB, workDate: day, startMinute: 450, endMinute: null, state: 'active', scheduledEndMinute: schedVal, scheduledCheckoutAt: schedVal ? currentNow.toISOString() : null, equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: baseRev + 1 } }
          }]
        }
      });
      assert.equal(r.json().results[0].status, 'applied');
    }
    assert.equal(app.db.prepare('SELECT state, scheduled_end_minute FROM attendance_sessions WHERE id = ?').get(sB).scheduled_end_minute, null);
    assert.equal(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(aB).returned_at, null);
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'modified'").get(sB).c, 1);
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'cancelled'").get(sB).c, 1);

    // Schedule sC -> 17:00 (rev 2)
    await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sC, baseRevision: 1,
          payload: { session: { id: sC, workerId: wC, workDate: day, startMinute: 450, endMinute: null, state: 'active', scheduledEndMinute: 1020, scheduledCheckoutAt: currentNow.toISOString(), equipmentId: eq3, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } }
        }]
      }
    });
    // Advance clock to 15:00 & early checkout sC at 15:00 (900)
    currentNow = vn(day, '15', '00');
    const earlyRes = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sC, baseRevision: 2, payload: { session: { id: sC, workerId: wC, workDate: day, startMinute: 450, endMinute: 900, state: 'completed', scheduledEndMinute: null, equipmentId: eq3, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aC, baseRevision: 1, payload: { equipmentAssignment: { id: aC, equipmentId: eq3, workerId: wC, workDate: day, sessionId: sC, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
        ]
      }
    });
    assert.ok(earlyRes.json().results.every((r) => r.status === 'applied'));
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'early_checkout'").get(sC).c, 1);

    // CASE B (Autonomous Background Timer — ZERO connected clients!):
    // Advance clock to 17:00 and wait 150ms for the 40ms background timer to execute sA automatically!
    currentNow = vn(day, '17', '00');
    await new Promise((r) => setTimeout(r, 150));

    const afterTimerSA = app.db.prepare('SELECT state, scheduled_end_minute, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sA);
    assert.equal(afterTimerSA.state, 'completed');
    assert.equal(JSON.parse(afterTimerSA.payload_json).endMinute, 1020, 'Autonomous execution MUST use exact scheduledEndMinute 17:00');
    assert.equal(afterTimerSA.scheduled_end_minute, null);
    const afterTimerAA = app.db.prepare('SELECT returned_at, payload_json FROM equipment_assignments WHERE id = ?').get(aA);
    assert.ok(afterTimerAA.returned_at);
    assert.equal(JSON.parse(afterTimerAA.payload_json).releaseReason, 'auto_scheduled_checkout');
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'executed'").get(sA).c, 1);

    // CASE D (Convergent Offline Execution): Client pushes its own local auto-execution of sA (+ assignment release) at exact 17:00 with stale baseRevision -> server MUST treat both as `duplicate` (zero conflict!)
    const convergentPush = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, baseRevision: 2,
            payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: 1020, state: 'completed', scheduledEndMinute: null, scheduledCheckoutExecutedAt: currentNow.toISOString(), equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA, baseRevision: 1,
            payload: { equipmentAssignment: { id: aA, equipmentId: eq1, workerId: wA, workDate: day, sessionId: sA, assignedAt: t0, returnedAt: currentNow.toISOString(), releaseReason: 'auto_scheduled_checkout', siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } }
          }
        ]
      }
    });
    assert.equal(convergentPush.json().results[0].status, 'duplicate', 'Simultaneous local+server exact scheduled execution MUST converge as duplicate');
    assert.equal(convergentPush.json().results[1].status, 'duplicate', 'Simultaneous local+server scheduled custody release MUST converge as duplicate');

    // Meanwhile, a stale edit trying to modify sA AFTER automatic execution (baseRevision 2 -> 18:00) MUST conflict!
    const staleModifyAfterExec = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, baseRevision: 2,
          payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: null, state: 'active', scheduledEndMinute: 1080, equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } }
        }]
      }
    });
    assert.equal(staleModifyAfterExec.json().results[0].status, 'conflict');

    // CASE E + F: Schedule sD for 17:30 (1050) while sB remains unscheduled active; STOP server BEFORE 17:30,
    // advance clock past midnight to 2026-12-30 00:12 (overdue across midnight!) and restart server!
    const schedDPush = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: modernHeaders,
      payload: {
        deviceId: pairModern.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sD, baseRevision: 1,
          payload: { session: { id: sD, workerId: wD, workDate: day, startMinute: 450, endMinute: null, state: 'active', scheduledEndMinute: 17 * 60 + 30, scheduledCheckoutAt: currentNow.toISOString(), equipmentId: eq4, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } }
        }]
      }
    });
    assert.equal(schedDPush.json().results[0].status, 'applied');
  } finally {
    await app.close();
  }

  // Restart server at 2026-12-30 00:12 VN (sD was scheduled for 2026-12-29 17:30, sB was unscheduled active on 2026-12-29!)
  currentNow = vn(nextDay, '00', '12');
  const appAfterRestart = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath,
    logger: false,
    webPasscodeHash,
    forceSecureCookie: false,
    nowProvider: () => currentNow,
    enableScheduledCheckoutTimer: false
  });
  try {
    // sD MUST be completed with EXACT 17:30 (1050) — NEVER misclassified as incomplete and NEVER 00:12!
    const rowSD = appAfterRestart.db.prepare('SELECT state, scheduled_end_minute, payload_json FROM attendance_sessions WHERE id = ?').get(sD);
    assert.equal(rowSD.state, 'completed');
    assert.equal(JSON.parse(rowSD.payload_json).endMinute, 17 * 60 + 30, 'Overdue restart execution MUST preserve exact authorized scheduledEndMinute 17:30');
    assert.equal(rowSD.scheduled_end_minute, null);
    assert.equal(appAfterRestart.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'executed_overdue'").get(sD).c, 1);

    // sB (unscheduled) MUST roll over cleanly to .incomplete with end_minute = null and release_reason = auto_day_rollover!
    const rowSB = appAfterRestart.db.prepare('SELECT state, payload_json FROM attendance_sessions WHERE id = ?').get(sB);
    assert.equal(rowSB.state, 'incomplete');
    assert.equal(JSON.parse(rowSB.payload_json).endMinute, null);
    const rowAB = appAfterRestart.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(aB);
    assert.equal(JSON.parse(rowAB.payload_json).releaseReason, 'auto_day_rollover');
  } finally {
    await appAfterRestart.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.11.1 Build 48 P1-1 & P1-2: Custody protection against legacy/stale clients (Cases A & B) + offline scheduled rollover reconciliation & Case F guards', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2111-hotfix-'));
  const dbPath = path.join(dir, 'test.db');
  const vn = (d, h, m) => new Date(`${d}T${h}:${m}:00+07:00`);
  const day = '2026-12-29';
  const nextDay = '2026-12-30';
  let currentNow = vn(day, '11', '39');

  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath,
    logger: false,
    forceSecureCookie: false,
    nowProvider: () => currentNow,
    enableScheduledCheckoutTimer: false
  });

  try {
    const codeMod = generatePairingCode(app.db, { label: 'B48', ttlMinutes: 10 }).pairingCode;
    const codeLeg = generatePairingCode(app.db, { label: 'B46', ttlMinutes: 10 }).pairingCode;
    const pairMod = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode: codeMod, deviceName: 'iPhone B48' } })).json();
    const pairLeg = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode: codeLeg, deviceName: 'iPhone B46' } })).json();
    const hMod = { authorization: `Bearer ${pairMod.token}`, 'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts' };
    const hLeg = { authorization: `Bearer ${pairLeg.token}`, 'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,fixed_shifts' };

    const t0 = vn(day, '08', '00').toISOString();
    const siteId = crypto.randomUUID().toUpperCase();
    const ids = Array.from({ length: 30 }, () => crypto.randomUUID().toUpperCase());
    const [w1, w2, w3, w4, w5, w6, w7, w8, w9] = ids.slice(0, 9);
    const [eq1, eq2, eq3, eq4, eq5, eq6, eq7, eq8, eq9] = ids.slice(9, 18);
    const [s1, s2, s3, s4, s5, s6, s7, s8, s9] = ids.slice(18, 27);
    const aIds = Array.from({ length: 9 }, () => crypto.randomUUID().toUpperCase());
    const [a1, a2, a3, a4, a5, a6, a7, a8, a9] = aIds;

    const workers = [w1, w2, w3, w4, w5, w6, w7, w8, w9];
    const eqs = [eq1, eq2, eq3, eq4, eq5, eq6, eq7, eq8, eq9];
    const sessIds = [s1, s2, s3, s4, s5, s6, s7, s8, s9];

    const seedOps = [
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
      ...workers.map((id, i) => ({
        operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: id, baseRevision: 0,
        payload: { worker: { id, fullName: `Nhân Công ${i + 1}`, birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } }
      })),
      ...eqs.map((id, i) => ({
        operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: id, baseRevision: 0,
        payload: { equipment: { id, code: `IL${10 + i}`, normalizedCode: `IL${10 + i}`, siteId, notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } }
      })),
      ...sessIds.flatMap((sid, i) => [
        { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sid, baseRevision: 0, payload: { session: { id: sid, workerId: workers[i], workDate: day, startMinute: 480, endMinute: null, state: 'active', equipmentId: eqs[i], siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
        { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aIds[i], baseRevision: 0, payload: { equipmentAssignment: { id: aIds[i], equipmentId: eqs[i], workerId: workers[i], workDate: day, sessionId: sid, assignedAt: t0, returnedAt: null, siteId, notes: '', updatedAt: t0, revision: 1 } } }
      ])
    ];
    const seedRes = await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: seedOps } });
    assert.ok(seedRes.json().results.every((r) => r.status === 'applied'));

    // Schedule s1 for 17:00 (Case A) and s2 for 17:00 -> 18:00 (Case B)
    for (const [sid, wid, eid] of [[s1, w1, eq1], [s2, w2, eq2]]) {
      const r = await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hMod,
        payload: { deviceId: pairMod.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sid, baseRevision: 1, payload: { session: { id: sid, workerId: wid, workDate: day, startMinute: 480, endMinute: null, state: 'active', scheduledEndMinute: 1020, scheduledCheckoutAt: currentNow.toISOString(), equipmentId: eid, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } }] }
      });
      assert.equal(r.json().results[0].status, 'applied');
    }

    // === CASE A: Legacy Build 46 batch [complete s1 at 15:00, return a1 at 15:00], standalone return, soft-delete & retry ===
    currentNow = vn(day, '15', '00');
    const legacyBatch = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hLeg,
      payload: {
        deviceId: pairLeg.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s1, baseRevision: 2, payload: { session: { id: s1, workerId: w1, workDate: day, startMinute: 480, endMinute: 900, state: 'completed', equipmentId: eq1, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 1, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: day, sessionId: s1, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(legacyBatch.results[0].status, 'conflict');
    assert.equal(legacyBatch.results[1].status, 'conflict', 'P1-1: Legacy equipmentAssignment return MUST be rejected when parent session is scheduled active!');

    // Standalone legacy return AND soft-delete on a1 MUST also be rejected!
    const standaloneRet = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hLeg,
      payload: { deviceId: pairLeg.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 1, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: day, sessionId: s1, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }] }
    })).json();
    assert.equal(standaloneRet.results[0].status, 'conflict');
    const standaloneDel = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hLeg,
      payload: { deviceId: pairLeg.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 1, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: day, sessionId: s1, assignedAt: t0, returnedAt: currentNow.toISOString(), deletedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }] }
    })).json();
    assert.equal(standaloneDel.results[0].status, 'conflict');
    assert.equal(app.db.prepare('SELECT state, scheduled_end_minute FROM attendance_sessions WHERE id = ?').get(s1).scheduled_end_minute, 1020);
    assert.equal(app.db.prepare('SELECT returned_at, deleted_at FROM equipment_assignments WHERE id = ?').get(a1).returned_at, null);

    // === CASE B: Modern client with STALE session revision (baseRevision=1) pushes [complete s2, return a2 (valid baseRevision=1)] ===
    const staleModern = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hMod,
      payload: {
        deviceId: pairMod.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s2, baseRevision: 1, payload: { session: { id: s2, workerId: w2, workDate: day, startMinute: 480, endMinute: 900, state: 'completed', scheduledEndMinute: null, equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a2, baseRevision: 1, payload: { equipmentAssignment: { id: a2, equipmentId: eq2, workerId: w2, workDate: day, sessionId: s2, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
        ]
      }
    })).json();
    assert.equal(staleModern.results[0].status, 'conflict');
    assert.equal(staleModern.results[1].status, 'conflict', 'P1-1: Stale modern equipmentAssignment return MUST NOT bypass rejected parent session!');
    assert.equal(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(a2).returned_at, null);

    // Explicitly reviewed & authorized early checkout on s2 (current baseRevision=2) MUST succeed!
    const validEarly = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hMod,
      payload: {
        deviceId: pairMod.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s2, baseRevision: 2, payload: { session: { id: s2, workerId: w2, workDate: day, startMinute: 480, endMinute: 900, state: 'completed', scheduledEndMinute: null, equipmentId: eq2, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a2, baseRevision: 1, payload: { equipmentAssignment: { id: a2, equipmentId: eq2, workerId: w2, workDate: day, sessionId: s2, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
        ]
      }
    })).json();
    assert.ok(validEarly.results.every((r) => r.status === 'applied'));
    assert.ok(app.db.prepare('SELECT returned_at FROM equipment_assignments WHERE id = ?').get(a2).returned_at);

    // === CASE F SETUP on Dec 29 BEFORE midnight rollover: ===
    // s4: operator edits startMinute 08:00 -> 08:30
    // s5: operator schedules 16:00 & cancels it
    // s6: operator completes independently at 14:30
    // s7: operator detaches equipment (transfer)
    // s8: operator soft-deletes session
    // s9: ordinary unscheduled rollover, client pushes WITHOUT authorization proof (historical edit) -> MUST conflict!
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s4, baseRevision: 1, payload: { session: { id: s4, workerId: w4, workDate: day, startMinute: 510, endMinute: null, state: 'active', equipmentId: eq4, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } }] } });
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s5, baseRevision: 1, payload: { session: { id: s5, workerId: w5, workDate: day, startMinute: 480, endMinute: null, state: 'active', scheduledEndMinute: 960, scheduledCheckoutAt: currentNow.toISOString(), equipmentId: eq5, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } }] } });
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [{ operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s5, baseRevision: 2, payload: { session: { id: s5, workerId: w5, workDate: day, startMinute: 480, endMinute: null, state: 'active', scheduledEndMinute: null, scheduledCheckoutAt: null, equipmentId: eq5, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 3 } } }] } });
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s6, baseRevision: 1, payload: { session: { id: s6, workerId: w6, workDate: day, startMinute: 480, endMinute: 870, state: 'completed', equipmentId: eq6, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a6, baseRevision: 1, payload: { equipmentAssignment: { id: a6, equipmentId: eq6, workerId: w6, workDate: day, sessionId: s6, assignedAt: t0, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
    ] } });
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s7, baseRevision: 1, payload: { session: { id: s7, workerId: w7, workDate: day, startMinute: 480, endMinute: null, state: 'active', equipmentId: null, siteId, notes: 'transferred', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), revision: 2 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a7, baseRevision: 1, payload: { equipmentAssignment: { id: a7, equipmentId: eq7, workerId: w7, workDate: day, sessionId: s7, assignedAt: t0, returnedAt: currentNow.toISOString(), releaseReason: 'equipment_transfer', siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
    ] } });
    await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hMod, payload: { deviceId: pairMod.deviceId, operations: [
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s8, baseRevision: 1, payload: { session: { id: s8, workerId: w8, workDate: day, startMinute: 480, endMinute: null, state: 'active', equipmentId: eq8, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: currentNow.toISOString(), deletedAt: currentNow.toISOString(), revision: 2 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a8, baseRevision: 1, payload: { equipmentAssignment: { id: a8, equipmentId: eq8, workerId: w8, workDate: day, sessionId: s8, assignedAt: t0, returnedAt: currentNow.toISOString(), deletedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 2 } } }
    ] } });

    // === Advance past midnight to 2026-12-30 08:00: s1 executes at exact 17:00; s3 & s9 roll over to incomplete! ===
    currentNow = vn(nextDay, '08', '00');
    await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: hMod });

    // Verify Case A completion at 17:00 executed exactly once!
    const s1Final = app.db.prepare('SELECT state, payload_json FROM attendance_sessions WHERE id = ?').get(s1);
    assert.equal(s1Final.state, 'completed');
    assert.equal(JSON.parse(s1Final.payload_json).endMinute, 1020);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(a1).payload_json).releaseReason, 'auto_scheduled_checkout');

    // === CASE E: Offline authorized scheduled checkout for s3 reconciles cleanly after server midnight rollover! ===
    const authAt = vn(day, '11', '39').toISOString();
    const execAt = vn(day, '17', '00').toISOString();
    const opS3 = crypto.randomUUID().toUpperCase();
    const opA3 = crypto.randomUUID().toUpperCase();
    const caseEPush = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hMod,
      payload: {
        deviceId: pairMod.deviceId,
        operations: [
          {
            operationId: opS3, entity: 'session', entityId: s3, baseRevision: 1,
            payload: {
              session: {
                id: s3, workerId: w3, workDate: day, startMinute: 480, endMinute: 1020, state: 'completed',
                scheduledEndMinute: null, scheduledCheckoutAt: authAt, scheduledCheckoutExecutedAt: execAt,
                offlineScheduledCheckoutAuthorization: { authorizationId: crypto.randomUUID().toUpperCase(), workDate: day, scheduledEndMinute: 1020, authorizedAt: authAt },
                equipmentId: eq3, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: execAt, revision: 3
              }
            }
          },
          {
            operationId: opA3, entity: 'equipmentAssignment', entityId: a3, baseRevision: 1,
            payload: { equipmentAssignment: { id: a3, equipmentId: eq3, workerId: w3, workDate: day, sessionId: s3, assignedAt: t0, returnedAt: execAt, releaseReason: 'auto_scheduled_checkout', siteId, notes: '', updatedAt: execAt, revision: 2 } }
          }
        ]
      }
    })).json();
    assert.equal(caseEPush.results[0].status, 'applied', JSON.stringify(caseEPush.results));
    assert.equal(caseEPush.results[0].serverRevision, 3);
    assert.equal(caseEPush.results[1].status, 'duplicate', 'Companion assignment released by auto_day_rollover MUST converge as duplicate without double-release!');
    const s3Final = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(s3).payload_json);
    assert.equal(s3Final.state, 'completed');
    assert.equal(s3Final.endMinute, 1020);
    assert.equal(s3Final.offlineScheduledCheckoutAuthorization, undefined, 'Transient auth proof MUST be stripped before persisting');
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(a3).payload_json).releaseReason, 'auto_day_rollover');
    assert.equal(app.db.prepare("SELECT COUNT(*) AS c FROM scheduled_checkout_audit WHERE session_id = ? AND action = 'reconciled_offline_after_rollover'").get(s3).c, 1);

    // Lost-response retry with same operationIds MUST converge idempotently!
    const caseERetry = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hMod,
      payload: {
        deviceId: pairMod.deviceId,
        operations: [
          {
            operationId: opS3, entity: 'session', entityId: s3, baseRevision: 1,
            payload: { session: { id: s3, workerId: w3, workDate: day, startMinute: 480, endMinute: 1020, state: 'completed', scheduledEndMinute: null, scheduledCheckoutAt: authAt, scheduledCheckoutExecutedAt: execAt, offlineScheduledCheckoutAuthorization: { authorizationId: crypto.randomUUID().toUpperCase(), workDate: day, scheduledEndMinute: 1020, authorizedAt: authAt }, equipmentId: eq3, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: execAt, revision: 3 } }
          },
          {
            operationId: opA3, entity: 'equipmentAssignment', entityId: a3, baseRevision: 1,
            payload: { equipmentAssignment: { id: a3, equipmentId: eq3, workerId: w3, workDate: day, sessionId: s3, assignedAt: t0, returnedAt: execAt, releaseReason: 'auto_scheduled_checkout', siteId, notes: '', updatedAt: execAt, revision: 2 } }
          }
        ]
      }
    })).json();
    assert.equal(caseERetry.results[0].status, 'duplicate');
    assert.equal(caseERetry.results[1].status, 'duplicate');

    // === CASE F: Every operator-modified session (s4..s8) AND forged/unproven s9 MUST be REJECTED (never silently overwritten!) ===
    for (const [sid, wid, eid, includeAuth] of [
      [s4, w4, eq4, true],
      [s5, w5, eq5, true],
      [s6, w6, eq6, true],
      [s7, w7, eq7, true],
      [s8, w8, eq8, true],
      [s9, w9, eq9, false] // Missing offlineScheduledCheckoutAuthorization proof!
    ]) {
      const r = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hMod,
        payload: {
          deviceId: pairMod.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sid, baseRevision: 1,
            payload: {
              session: {
                id: sid, workerId: wid, workDate: day, startMinute: 480, endMinute: 1020, state: 'completed',
                scheduledEndMinute: null, scheduledCheckoutAt: authAt, scheduledCheckoutExecutedAt: execAt,
                ...(includeAuth ? { offlineScheduledCheckoutAuthorization: { authorizationId: crypto.randomUUID().toUpperCase(), workDate: day, scheduledEndMinute: 1020, authorizedAt: authAt } } : {}),
                equipmentId: eid, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: execAt, revision: 3
              }
            }
          }]
        }
      })).json();
      assert.equal(r.results[0].status, 'conflict', `Case F session ${sid} MUST be rejected with conflict`);
    }
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.11.2 Backend Rollover Hotfix: Actual autonomous timer (Case A), actual startup (Case B), historical provenance & strict non-rollover system guards (Case D)', async () => {
  const CAPS = 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts';
  const day = '2026-12-29';
  const nextDay = '2026-12-30';
  const t0 = '2026-12-29T01:00:00.000Z';     // 08:00 VN
  const authAt = '2026-12-29T04:39:00.000Z'; // 11:39 VN
  const execAt = '2026-12-29T10:00:00.000Z'; // 17:00 VN

  async function seedActivePair(app, headers, deviceId, { siteId, workerId, eqId, sessId, assignId, eqCode, name, createSite = false }) {
    const ops = [];
    if (createSite) {
      ops.push({
        operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0,
        payload: { workSite: { id: siteId, name: 'Trịnh Xá', address: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 0 } }
      });
    }
    ops.push(
      {
        operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: workerId, baseRevision: 0,
        payload: { worker: { id: workerId, fullName: name, birthYear: 1990, siteId, createdAt: t0, updatedAt: t0, revision: 0 } }
      },
      {
        operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqId, baseRevision: 0,
        payload: { equipment: { id: eqId, code: eqCode, siteId, createdAt: t0, updatedAt: t0, revision: 0 } }
      },
      {
        operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sessId, baseRevision: 0,
        payload: { session: { id: sessId, workerId, workDate: day, startMinute: 480, endMinute: null, state: 'active', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: t0, revision: 0 } }
      },
      {
        operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: assignId, baseRevision: 0,
        payload: { equipmentAssignment: { id: assignId, equipmentId: eqId, workerId, sessionId: sessId, workDate: day, assignedAt: t0, returnedAt: null, notes: '', createdAt: t0, updatedAt: t0, revision: 0 } }
      }
    );
    const res = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: { deviceId, operations: ops }
    })).json();
    assert.ok(res.results.every((r) => r.status === 'applied'), `seed failed: ${JSON.stringify(res.results)}`);
  }

  function makeOfflineCompletedBatch({ sessId, assignId, workerId, eqId, siteId, endMinute = 1020, opS = crypto.randomUUID().toUpperCase(), opA = crypto.randomUUID().toUpperCase() }) {
    return [
      {
        operationId: opS, entity: 'session', entityId: sessId, baseRevision: 1,
        payload: {
          session: {
            id: sessId, workerId, workDate: day, startMinute: 480, endMinute, state: 'completed',
            scheduledEndMinute: null, scheduledCheckoutAt: authAt, scheduledCheckoutExecutedAt: execAt,
            offlineScheduledCheckoutAuthorization: {
              authorizationId: crypto.randomUUID().toUpperCase(),
              workDate: day,
              scheduledEndMinute: endMinute,
              authorizedAt: authAt
            },
            equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: execAt, revision: 2
          }
        }
      },
      {
        operationId: opA, entity: 'equipmentAssignment', entityId: assignId, baseRevision: 1,
        payload: {
          equipmentAssignment: {
            id: assignId, equipmentId: eqId, workerId, sessionId: sessId, workDate: day,
            assignedAt: t0, returnedAt: execAt, releaseReason: 'auto_scheduled_checkout', notes: '',
            createdAt: t0, updatedAt: execAt, revision: 2
          }
        }
      }
    ];
  }

  // === CASE A: Actual autonomous 15-second timer triggers rollover WITHOUT any client request ===
  {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2112-caseA-timer-'));
    let now = new Date('2026-12-29T08:00:00+07:00');
    const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
      dbPath: path.join(dir, 'timer.db'),
      logger: false,
      forceSecureCookie: false,
      nowProvider: () => now,
      enableScheduledCheckoutTimer: true,
      scheduledCheckoutIntervalMs: 30
    });
    try {
      const { pairingCode } = generatePairingCode(app.db, { label: 'CaseA', ttlMinutes: 30 });
      const paired = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B48' } })).json();
      const hdr = { authorization: `Bearer ${paired.token}`, 'x-il-capabilities': CAPS };

      const siteId = crypto.randomUUID().toUpperCase();
      const wA = crypto.randomUUID().toUpperCase();
      const wNext = crypto.randomUUID().toUpperCase();
      const eqA = crypto.randomUUID().toUpperCase();
      const sA = crypto.randomUUID().toUpperCase();
      const aA = crypto.randomUUID().toUpperCase();
      await seedActivePair(app, hdr, paired.deviceId, { siteId, workerId: wA, eqId: eqA, sessId: sA, assignId: aA, eqCode: 'IL71', name: 'Nguyễn Timer A', createSite: true });

      // Advance clock beyond midnight and let the REAL autonomous timer perform rollover (no client request!)
      now = new Date('2026-12-30T00:05:00+07:00');
      const deadline = Date.now() + 2000;
      while (Date.now() < deadline) {
        const sRow = app.db.prepare('SELECT state, revision FROM attendance_sessions WHERE id = ?').get(sA);
        if (sRow?.state === 'incomplete' && Number(sRow.revision) === 2) break;
        await new Promise((r) => setTimeout(r, 25));
      }
      const sRolled = app.db.prepare('SELECT state, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sA);
      const aRolled = app.db.prepare('SELECT returned_at, revision, payload_json FROM equipment_assignments WHERE id = ?').get(aA);
      assert.equal(sRolled.state, 'incomplete');
      assert.equal(Number(sRolled.revision), 2);
      assert.ok(aRolled.returned_at);
      assert.equal(JSON.parse(aRolled.payload_json).releaseReason, 'auto_day_rollover');
      const clRolled = app.db.prepare('SELECT entity, device_id FROM change_log WHERE entity_id IN (?, ?) AND revision = 2 ORDER BY entity').all(sA, aA);
      assert.deepEqual(clRolled, [
        { entity: 'equipmentAssignment', device_id: 'system-scheduled-checkout' },
        { entity: 'session', device_id: 'system-scheduled-checkout' }
      ]);

      // Start a NEW next-day session on the same equipment IL71 (must remain completely untouched!)
      const sNext = crypto.randomUUID().toUpperCase();
      const aNext = crypto.randomUUID().toUpperCase();
      const tNext = '2026-12-30T01:00:00.000Z';
      now = new Date('2026-12-30T08:00:00+07:00');
      const nextSeed = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: {
          deviceId: paired.deviceId,
          operations: [
            { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wNext, baseRevision: 0, payload: { worker: { id: wNext, fullName: 'Trần Next Day', birthYear: 1991, siteId, createdAt: tNext, updatedAt: tNext, revision: 0 } } },
            { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sNext, baseRevision: 0, payload: { session: { id: sNext, workerId: wNext, workDate: nextDay, startMinute: 480, endMinute: null, state: 'active', equipmentId: eqA, siteId, notes: '', source: 'ios_app', createdAt: tNext, updatedAt: tNext, revision: 0 } } },
            { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aNext, baseRevision: 0, payload: { equipmentAssignment: { id: aNext, equipmentId: eqA, workerId: wNext, sessionId: sNext, workDate: nextDay, assignedAt: tNext, returnedAt: null, notes: '', createdAt: tNext, updatedAt: tNext, revision: 0 } } }
          ]
        }
      })).json();
      assert.ok(nextSeed.results.every((r) => r.status === 'applied'));

      // Now offline device reconnects and submits its valid locally executed scheduled checkout
      const opS = crypto.randomUUID().toUpperCase();
      const opA = crypto.randomUUID().toUpperCase();
      const batch = makeOfflineCompletedBatch({ sessId: sA, assignId: aA, workerId: wA, eqId: eqA, siteId, opS, opA });
      const resA = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: batch }
      })).json();
      assert.equal(resA.results[0].status, 'applied');
      assert.equal(resA.results[1].status, 'duplicate');

      const sFinal = app.db.prepare('SELECT state, revision, payload_json FROM attendance_sessions WHERE id = ?').get(sA);
      const sFinalPayload = JSON.parse(sFinal.payload_json);
      assert.equal(sFinal.state, 'completed');
      assert.equal(Number(sFinal.revision), 3);
      assert.equal(sFinalPayload.endMinute, 1020);
      assert.equal(sFinalPayload.validationIssue, null);
      assert.equal(sFinalPayload.offlineScheduledCheckoutAuthorization, undefined);

      // Equipment assignment aA preserved at rev 2 (auto_day_rollover, not double-released), and next-day aNext still active!
      const aFinal = app.db.prepare('SELECT returned_at, revision, payload_json FROM equipment_assignments WHERE id = ?').get(aA);
      assert.equal(Number(aFinal.revision), 2);
      assert.equal(JSON.parse(aFinal.payload_json).releaseReason, 'auto_day_rollover');
      const aNextRow = app.db.prepare('SELECT returned_at, revision FROM equipment_assignments WHERE id = ?').get(aNext);
      assert.equal(aNextRow.returned_at, null);
      assert.equal(Number(aNextRow.revision), 1);

      // Audit distinguishes automatic rollover source from offline schedule reconciliation
      const auditA = app.db.prepare('SELECT action, scheduled_end_minute, effective_end_minute, notes FROM scheduled_checkout_audit WHERE session_id = ?').all(sA);
      assert.equal(auditA.length, 1);
      assert.equal(auditA[0].action, 'reconciled_offline_after_rollover');
      assert.equal(auditA[0].effective_end_minute, 1020);
      assert.match(auditA[0].notes, /system-scheduled-checkout/);

      // Lost-response retry with identical opIds -> both duplicate
      const retryA = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: batch }
      })).json();
      assert.equal(retryA.results[0].status, 'duplicate');
      assert.equal(retryA.results[1].status, 'duplicate');
    } finally {
      await app.close();
      fs.rmSync(dir, { recursive: true, force: true });
    }
  }

  // === CASE B: Actual backend stop + restart triggers startup rollover BEFORE reconnect ===
  {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2112-caseB-startup-'));
    const dbPath = path.join(dir, 'startup.db');
    let now = new Date('2026-12-29T08:00:00+07:00');
    let app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
      dbPath,
      logger: false,
      forceSecureCookie: false,
      nowProvider: () => now,
      enableScheduledCheckoutTimer: false
    });
    try {
      const { pairingCode } = generatePairingCode(app.db, { label: 'CaseB', ttlMinutes: 30 });
      const paired = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B48' } })).json();
      const hdr = { authorization: `Bearer ${paired.token}`, 'x-il-capabilities': CAPS };

      const siteId = crypto.randomUUID().toUpperCase();
      const wB = crypto.randomUUID().toUpperCase();
      const eqB = crypto.randomUUID().toUpperCase();
      const sB = crypto.randomUUID().toUpperCase();
      const aB = crypto.randomUUID().toUpperCase();
      await seedActivePair(app, hdr, paired.deviceId, { siteId, workerId: wB, eqId: eqB, sessId: sB, assignId: aB, eqCode: 'IL72', name: 'Lê Startup B', createSite: true });

      // Stop backend completely before midnight, advance clock past midnight, and restart backend!
      await app.close();
      now = new Date('2026-12-30T08:00:00+07:00');
      app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
        dbPath,
        logger: false,
        forceSecureCookie: false,
        nowProvider: () => now,
        enableScheduledCheckoutTimer: false
      });

      const sRolled = app.db.prepare('SELECT state, revision FROM attendance_sessions WHERE id = ?').get(sB);
      const aRolled = app.db.prepare('SELECT returned_at, revision, payload_json FROM equipment_assignments WHERE id = ?').get(aB);
      assert.equal(sRolled.state, 'incomplete');
      assert.equal(Number(sRolled.revision), 2);
      assert.ok(aRolled.returned_at);
      assert.equal(JSON.parse(aRolled.payload_json).releaseReason, 'auto_day_rollover');
      const clRolled = app.db.prepare('SELECT entity, device_id FROM change_log WHERE entity_id IN (?, ?) AND revision = 2 ORDER BY entity').all(sB, aB);
      assert.deepEqual(clRolled, [
        { entity: 'equipmentAssignment', device_id: 'system-startup-reconcile' },
        { entity: 'session', device_id: 'system-startup-reconcile' }
      ]);

      const batch = makeOfflineCompletedBatch({ sessId: sB, assignId: aB, workerId: wB, eqId: eqB, siteId });
      const resB = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: batch }
      })).json();
      assert.equal(resB.results[0].status, 'applied');
      assert.equal(resB.results[1].status, 'duplicate');
      assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sB).payload_json).endMinute, 1020);
      assert.equal(Number(app.db.prepare('SELECT revision FROM equipment_assignments WHERE id = ?').get(aB).revision), 2);
      const auditB = app.db.prepare('SELECT action, effective_end_minute, notes FROM scheduled_checkout_audit WHERE session_id = ?').all(sB);
      assert.equal(auditB.length, 1);
      assert.equal(auditB[0].action, 'reconciled_offline_after_rollover');
      assert.equal(auditB[0].effective_end_minute, 1020);
      assert.match(auditB[0].notes, /system-startup-reconcile/);
    } finally {
      await app.close();
      fs.rmSync(dir, { recursive: true, force: true });
    }
  }

  // === CASE D: Negative guards for unrelated system-actor mutations (actor ID alone NEVER authorizes overwrite!) ===
  {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2112-caseD-guards-'));
    let now = new Date('2026-12-29T08:00:00+07:00');
    const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
      dbPath: path.join(dir, 'guards.db'),
      logger: false,
      forceSecureCookie: false,
      nowProvider: () => now,
      enableScheduledCheckoutTimer: false
    });
    try {
      const { pairingCode } = generatePairingCode(app.db, { label: 'CaseD', ttlMinutes: 30 });
      const paired = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B48' } })).json();
      const hdr = { authorization: `Bearer ${paired.token}`, 'x-il-capabilities': CAPS };

      const siteId = crypto.randomUUID().toUpperCase();
      // D1: Session mutated to `incomplete` by `system-startup-reconcile` WITHOUT automatic rollover validationIssue
      const w1 = crypto.randomUUID().toUpperCase();
      const eq1 = crypto.randomUUID().toUpperCase();
      const s1 = crypto.randomUUID().toUpperCase();
      const a1 = crypto.randomUUID().toUpperCase();
      await seedActivePair(app, hdr, paired.deviceId, { siteId, workerId: w1, eqId: eq1, sessId: s1, assignId: a1, eqCode: 'IL81', name: 'System Non-Rollover 1', createSite: true });

      // D2: Assignment released via `auto_orphan_release` by `system-startup-reconcile` (NOT `auto_day_rollover`!)
      const w2 = crypto.randomUUID().toUpperCase();
      const eq2 = crypto.randomUUID().toUpperCase();
      const s2 = crypto.randomUUID().toUpperCase();
      const a2 = crypto.randomUUID().toUpperCase();
      await seedActivePair(app, hdr, paired.deviceId, { siteId, workerId: w2, eqId: eq2, sessId: s2, assignId: a2, eqCode: 'IL82', name: 'System Orphan 2' });

      // D3: Session autonomously completed by `system-scheduled-checkout` at 16:00 (960) — MUST NOT be overwritten by 17:00 (1020) offline payload!
      const w3 = crypto.randomUUID().toUpperCase();
      const eq3 = crypto.randomUUID().toUpperCase();
      const s3 = crypto.randomUUID().toUpperCase();
      const a3 = crypto.randomUUID().toUpperCase();
      await seedActivePair(app, hdr, paired.deviceId, { siteId, workerId: w3, eqId: eq3, sessId: s3, assignId: a3, eqCode: 'IL83', name: 'System Sched 3' });

      // Schedule s3 for 16:00 at 10:00, then advance clock to 2026-12-30 so `system-scheduled-checkout` completes s3 at 16:00
      now = new Date('2026-12-29T10:00:00+07:00');
      const sched3 = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: {
          deviceId: paired.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s3, baseRevision: 1,
            payload: { session: { id: s3, workerId: w3, workDate: day, startMinute: 480, endMinute: null, state: 'active', scheduledEndMinute: 960, scheduledCheckoutAt: now.toISOString(), equipmentId: eq3, siteId, notes: '', source: 'ios_app', createdAt: t0, updatedAt: now.toISOString(), revision: 2 } }
          }]
        }
      })).json();
      assert.equal(sched3.results[0].status, 'applied');

      now = new Date('2026-12-30T08:00:00+07:00');
      const nextIso = now.toISOString();

      // Inject D1: unrelated system-startup-reconcile incomplete mutation (different validationIssue)
      const s1Prev = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(s1).payload_json);
      const s1NonRollover = { ...s1Prev, state: 'incomplete', endMinute: null, validationIssue: 'Kiểm tra hệ thống khác', updatedAt: nextIso, revision: 2 };
      app.db.prepare('UPDATE attendance_sessions SET state = ?, revision = 2, payload_json = ?, updated_at = ? WHERE id = ?')
        .run('incomplete', JSON.stringify(s1NonRollover), nextIso, s1);
      app.db.prepare('INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, 2, ?, ?, ?)')
        .run('session', s1, JSON.stringify({ session: s1NonRollover }), 'system-startup-reconcile', nextIso);

      // Inject D2: s2 genuinely rolled over by system-startup-reconcile, BUT a2 was released via `auto_orphan_release` (NOT `auto_day_rollover`)
      const s2Prev = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(s2).payload_json);
      const s2Rolled = { ...s2Prev, state: 'incomplete', endMinute: null, validationIssue: 'Chưa chốt giờ ra (tự động chuyển khi qua ngày)', updatedAt: nextIso, revision: 2 };
      app.db.prepare('UPDATE attendance_sessions SET state = ?, revision = 2, payload_json = ?, updated_at = ? WHERE id = ?')
        .run('incomplete', JSON.stringify(s2Rolled), nextIso, s2);
      app.db.prepare('INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, 2, ?, ?, ?)')
        .run('session', s2, JSON.stringify({ session: s2Rolled }), 'system-startup-reconcile', nextIso);

      const a2Prev = JSON.parse(app.db.prepare('SELECT payload_json FROM equipment_assignments WHERE id = ?').get(a2).payload_json);
      const a2Orphan = { ...a2Prev, returnedAt: nextIso, releaseReason: 'auto_orphan_release', updatedAt: nextIso, revision: 2 };
      app.db.prepare('UPDATE equipment_assignments SET returned_at = ?, revision = 2, payload_json = ?, updated_at = ? WHERE id = ?')
        .run(nextIso, JSON.stringify(a2Orphan), nextIso, a2);
      app.db.prepare('INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES (?, ?, 2, ?, ?, ?)')
        .run('equipmentAssignment', a2, JSON.stringify({ equipmentAssignment: a2Orphan }), 'system-startup-reconcile', nextIso);

      // Trigger pull so s3 executes autonomously at 16:00 via `system-scheduled-checkout`
      await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: hdr });
      assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(s3).payload_json).endMinute, 960);

      // D1 push -> MUST return conflict (actor ID `system-startup-reconcile` alone cannot authorize overwrite!)
      const resD1 = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: makeOfflineCompletedBatch({ sessId: s1, assignId: a1, workerId: w1, eqId: eq1, siteId }) }
      })).json();
      assert.equal(resD1.results[0].status, 'conflict');

      // D2 push -> s2 reconciles, BUT a2 (`auto_orphan_release`) MUST return conflict (NOT falsely converge as duplicate!)
      const resD2 = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: makeOfflineCompletedBatch({ sessId: s2, assignId: a2, workerId: w2, eqId: eq2, siteId }) }
      })).json();
      assert.equal(resD2.results[0].status, 'applied');
      assert.equal(resD2.results[1].status, 'conflict');

      // D3 push (baseRevision 2 -> currentRev 3 executed by `system-scheduled-checkout` at 16:00, trying to push 17:00) -> MUST return conflict!
      const batchD3 = makeOfflineCompletedBatch({ sessId: s3, assignId: a3, workerId: w3, eqId: eq3, siteId, endMinute: 1020 });
      batchD3[0].baseRevision = 2;
      const resD3 = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: hdr,
        payload: { deviceId: paired.deviceId, operations: [batchD3[0]] }
      })).json();
      assert.equal(resD3.results[0].status, 'conflict');
      assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(s3).payload_json).endMinute, 960);
    } finally {
      await app.close();
      fs.rmSync(dir, { recursive: true, force: true });
    }
  }
});

test('v2.11.7 Build 53: Complete same-day future attendance ranges (00:06 -> 07:30-11:30), immediate custody, premature completion guard, autonomous execution & offline rollover convergence', async () => {
  const dir = makeTempDir();
  const dbPath = path.join(dir, 'v2117.db');
  const webPasscodeHash = hashWebPasscode('535353');
  const vn = (isoDay, hh, mm) => new Date(`${isoDay}T${hh}:${mm}:00+07:00`);
  const day = '2026-12-31';
  const nextDay = '2027-01-01';
  let currentNow = vn(day, '00', '06');

  const siteId = crypto.randomUUID().toUpperCase();
  const wA = crypto.randomUUID().toUpperCase();
  const wB = crypto.randomUUID().toUpperCase();
  const wC = crypto.randomUUID().toUpperCase();
  const eq04 = crypto.randomUUID().toUpperCase();
  const eq05 = crypto.randomUUID().toUpperCase();
  const sA = crypto.randomUUID().toUpperCase();
  const aA = crypto.randomUUID().toUpperCase();
  const sC = crypto.randomUUID().toUpperCase();
  const aC = crypto.randomUUID().toUpperCase();

  const app = buildApp({ allowLegacyFreeformForPreV2120Tests: true, 
    dbPath,
    logger: false,
    webPasscodeHash,
    forceSecureCookie: false,
    nowProvider: () => currentNow
  });

  try {
    const health = (await app.inject({ method: 'GET', url: '/health/ready' })).json();
    assert.equal(health.version, '2.12.7');
    assert.equal(health.schemaVersion, 4);

    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone B53', ttlMinutes: 10 });
    const pair = (await app.inject({ method: 'POST', url: '/api/v1/auth/pair', payload: { pairingCode, deviceName: 'iPhone B53' } })).json();
    const hdr = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const seedOps = [
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, type: 'upsert', baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, type: 'upsert', baseRevision: 0, payload: { worker: { id: wA, fullName: 'Lê Thị Anh', birthYear: 1984, siteId, notes: '', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wB, type: 'upsert', baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Văn Bình', birthYear: 1990, siteId, notes: '', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wC, type: 'upsert', baseRevision: 0, payload: { worker: { id: wC, fullName: 'Nguyễn Thị Cúc', birthYear: 1988, siteId, notes: '', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq04, type: 'upsert', baseRevision: 0, payload: { equipment: { id: eq04, code: 'IL04', normalizedCode: 'IL04', siteId, notes: '', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } },
      { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq05, type: 'upsert', baseRevision: 0, payload: { equipment: { id: eq05, code: 'IL05', normalizedCode: 'IL05', siteId, notes: '', isActive: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } } }
    ];
    const seedRes = (await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: hdr, payload: { deviceId: pair.deviceId, operations: seedOps } })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));

    // 1. Unapproved future range (missing allowFutureStartToday) MUST be rejected!
    const unapprovedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, type: 'upsert', baseRevision: 0,
          payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: null, scheduledEndMinute: 690, scheduledCheckoutAt: currentNow.toISOString(), state: 'active', equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } }
        }]
      }
    })).json();
    assert.equal(unapprovedRes.results[0].status, 'conflict');

    // 2. Premature COMPLETED future range (state: 'completed' at 00:06!) MUST STILL be rejected even with allowFutureStartToday: true!
    const prematureCompletedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, type: 'upsert', baseRevision: 0,
          payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq04, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } }
        }]
      }
    })).json();
    assert.equal(prematureCompletedRes.results[0].status, 'conflict');

    // 3. Approved complete future range (07:30-11:30 at 00:06 -> active + scheduledEndMinute=690 + open IL04 assignment) SUCCEEDS!
    const okRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sA, type: 'upsert', baseRevision: 0,
            payload: { session: { id: sA, workerId: wA, workDate: day, startMinute: 450, endMinute: null, scheduledEndMinute: 690, scheduledCheckoutAt: currentNow.toISOString(), state: 'active', equipmentId: eq04, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aA, type: 'upsert', baseRevision: 0,
            payload: { equipmentAssignment: { id: aA, equipmentId: eq04, workerId: wA, workDate: day, sessionId: sA, assignedAt: currentNow.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 0 } }
          }
        ]
      }
    })).json();
    assert.equal(okRes.results[0].status, 'applied');
    assert.equal(okRes.results[1].status, 'applied');
    // Stripped wire flag verified!
    const savedA = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sA).payload_json);
    assert.equal(savedA.state, 'active');
    assert.equal(savedA.endMinute, null);
    assert.equal(savedA.scheduledEndMinute, 690);
    assert.equal(savedA.allowFutureStartToday, undefined);

    // 4. Conflicting worker trying to claim IL04 at 00:06 MUST be blocked!
    const conflictEqRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), type: 'upsert', baseRevision: 0,
          payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: wB, workDate: day, startMinute: 450, endMinute: null, scheduledEndMinute: 690, scheduledCheckoutAt: currentNow.toISOString(), state: 'active', equipmentId: eq04, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } }
        }]
      }
    })).json();
    assert.equal(conflictEqRes.results[0].status, 'conflict');

    // 5. Seed wC (07:30 active without schedule at 00:06) to verify offline rollover reconciliation when authorizedAt = 00:06 (< startMinute 07:30)!
    const seedC = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sC, type: 'upsert', baseRevision: 0,
            payload: { session: { id: sC, workerId: wC, workDate: day, startMinute: 450, endMinute: null, state: 'active', equipmentId: eq05, siteId, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: currentNow.toISOString(), updatedAt: currentNow.toISOString(), revision: 0 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aC, type: 'upsert', baseRevision: 0,
            payload: { equipmentAssignment: { id: aC, equipmentId: eq05, workerId: wC, workDate: day, sessionId: sC, assignedAt: currentNow.toISOString(), returnedAt: null, siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 0 } }
          }
        ]
      }
    })).json();
    assert.ok(seedC.results.every((r) => r.status === 'applied'));

    // 6. Advance clock to 11:30 -> pull triggers autonomous scheduled checkout for sA (240m, 100,000 VND, releases IL04)!
    currentNow = vn(day, '11', '30');
    const pull1130 = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: hdr })).json();
    const afterA = pull1130.snapshot.sessions.find((s) => s.id === sA);
    const assignAfterA = pull1130.snapshot.equipmentAssignments.find((a) => a.id === aA);
    assert.equal(afterA.state, 'completed');
    assert.equal(afterA.startMinute, 450);
    assert.equal(afterA.endMinute, 690);
    assert.equal(afterA.scheduledEndMinute, null);
    assert.ok(assignAfterA.returnedAt);
    assert.equal(assignAfterA.releaseReason, 'auto_scheduled_checkout');

    // 7. Advance past midnight to 2027-01-01 08:00 -> sC rolls over to incomplete (`auto_day_rollover`),
    // then offline device pushes completed sC (07:30-11:30) with authorization proof from 00:06 (< 07:30 start!) -> MUST reconcile cleanly!
    currentNow = vn(nextDay, '08', '00');
    await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: hdr });
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sC).payload_json).state, 'incomplete');

    const offlineRolloverRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: hdr,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sC, type: 'upsert', baseRevision: 1,
            payload: {
              session: {
                id: sC, workerId: wC, workDate: day, startMinute: 450, endMinute: 690, state: 'completed',
                equipmentId: eq05, siteId, notes: '', source: 'ios_app',
                scheduledCheckoutAt: vn(day, '00', '06').toISOString(),
                scheduledCheckoutExecutedAt: vn(day, '11', '30').toISOString(),
                createdAt: vn(day, '00', '06').toISOString(), updatedAt: vn(day, '11', '30').toISOString(), revision: 2,
                offlineScheduledCheckoutAuthorization: {
                  authorizationId: crypto.randomUUID().toUpperCase(),
                  workDate: day,
                  scheduledEndMinute: 690,
                  authorizedAt: vn(day, '00', '06').toISOString()
                }
              }
            }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aC, type: 'upsert', baseRevision: 1,
            payload: {
              equipmentAssignment: {
                id: aC, equipmentId: eq05, workerId: wC, workDate: day, sessionId: sC,
                assignedAt: vn(day, '00', '06').toISOString(), returnedAt: vn(day, '11', '30').toISOString(),
                releaseReason: 'auto_scheduled_checkout', siteId, notes: '', updatedAt: vn(day, '11', '30').toISOString(), revision: 2
              }
            }
          }
        ]
      }
    })).json();
    assert.equal(offlineRolloverRes.results[0].status, 'applied');
    assert.equal(offlineRolloverRes.results[1].status, 'duplicate');
    const finalC = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sC).payload_json);
    assert.equal(finalC.state, 'completed');
    assert.equal(finalC.endMinute, 690);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.0 Build 57: Three-shift config validation & historical preservation, authoritative shift boundaries, legacy 426 guard, Monday–Sunday payroll & 8-day Dec 27–Jan 3 transitional cycle + PDF/XLSX export', async () => {
  const {
    defaultPayrollCycleStartISO,
    cycleDaysISO,
    cycleEndISO,
    suggestedPaydayISO,
    previousPayrollCycleStartISO,
    nextPayrollCycleStartISO,
    dailyWageVND
  } = await import('../src/payroll.mjs');
  const {
    buildCashPaymentSheetData,
    generateCashPaymentSheetPDF,
    generateCashPaymentSheetXLSX
  } = await import('../src/paymentSheet.mjs');

  // 1. Wage calculation examples from Section 11 (default 25k/30k rule, universal 1,000 VND daily upward rounding)
  assert.equal(dailyWageVND(240), 100000); // 4:00 full morning shift
  assert.equal(dailyWageVND(225), 94000);  // 3:45 late 15m
  assert.equal(dailyWageVND(210), 88000);  // 3:30 early 30m
  assert.equal(dailyWageVND(195), 82000);  // 3:15 late 15m + early 30m
  assert.equal(dailyWageVND(480), 240000); // 8:00 full morning + afternoon
  assert.equal(dailyWageVND(465), 194000); // 7:45 morning 3:45 + afternoon 4:00
  assert.equal(dailyWageVND(720), 360000); // 12:00 all 3 shifts

  // 2. Monday–Sunday regular cycles & exact 8-day transitional cycle (Dec 27, 2026 – Jan 3, 2027, payday Jan 4)
  assert.equal(defaultPayrollCycleStartISO('2027-01-02'), '2026-12-27');
  assert.equal(defaultPayrollCycleStartISO('2027-01-03'), '2026-12-27');
  assert.equal(defaultPayrollCycleStartISO('2027-01-04'), '2026-12-27'); // Monday Jan 4 opens completed 8-day transitional cycle
  assert.equal(defaultPayrollCycleStartISO('2027-01-05'), '2027-01-04'); // Tuesday Jan 5 opens first regular Mon-Sun cycle
  assert.equal(defaultPayrollCycleStartISO('2027-01-10'), '2027-01-04'); // Sunday Jan 10 still in Jan 4-10
  assert.equal(defaultPayrollCycleStartISO('2027-01-11'), '2027-01-04'); // Monday Jan 11 payday opens completed Jan 4-10
  assert.equal(defaultPayrollCycleStartISO('2027-01-12'), '2027-01-11'); // Tuesday Jan 12 opens Jan 11-17

  const transDays = cycleDaysISO('2026-12-27');
  assert.equal(transDays.length, 8);
  assert.equal(transDays[0], '2026-12-27');
  assert.equal(transDays[7], '2027-01-03');
  assert.equal(cycleEndISO('2026-12-27'), '2027-01-03');
  assert.equal(suggestedPaydayISO('2026-12-27'), '2027-01-04');

  const regDays = cycleDaysISO('2027-01-04');
  assert.equal(regDays.length, 7);
  assert.equal(regDays[0], '2027-01-04');
  assert.equal(regDays[6], '2027-01-10');
  assert.equal(cycleEndISO('2027-01-04'), '2027-01-10');
  assert.equal(suggestedPaydayISO('2027-01-04'), '2027-01-11');
  assert.ok(!regDays.includes('2027-01-03'), 'Jan 3 must NOT appear in Jan 4-10 regular cycle');

  // Navigation chain without gaps or overlaps
  assert.equal(previousPayrollCycleStartISO('2027-01-04'), '2026-12-27');
  assert.equal(nextPayrollCycleStartISO('2026-12-27'), '2027-01-04');
  assert.equal(previousPayrollCycleStartISO('2026-12-27'), '2026-12-20');
  assert.equal(nextPayrollCycleStartISO('2026-12-20'), '2026-12-27');

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v212-'));
  const dbPath = path.join(dir, 'test.db');
  const vn = (d, h, m) => new Date(`${d}T${h}:${m}:00+07:00`);
  let currentNow = vn('2027-01-03', '09', '00');
  const app = buildApp({
    dbPath,
    logger: false,
    nowProvider: () => currentNow,
    enableScheduledCheckoutTimer: false
  });
  try {
    const { pairingCode: code } = generatePairingCode(app.db, { label: 'v212-test' });
    const pair = (await app.inject({
      method: 'POST', url: '/api/v1/auth/pair',
      payload: { pairingCode: code, deviceName: 'iPhone Build 57' }
    })).json();
    const legacyHeaders = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout'
    };
    const v212Headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    // 3. Build <=56 client lacking `fixed_shifts` receives HTTP 426 Upgrade Required (never 401/403)
    const legacyPull = await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers: legacyHeaders });
    assert.equal(legacyPull.statusCode, 426);
    assert.equal(legacyPull.json().error, 'upgrade_required');
    const legacyPush = await app.inject({ method: 'POST', url: '/api/v1/sync/push', headers: legacyHeaders, payload: { deviceId: pair.deviceId, operations: [] } });
    assert.equal(legacyPush.statusCode, 426);

    const siteId = crypto.randomUUID().toUpperCase();
    const wA = crypto.randomUUID().toUpperCase();
    const eq04 = crypto.randomUUID().toUpperCase();
    const nowIso = currentNow.toISOString();

    // Seed Site, Worker, Equipment
    const seedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, type: 'upsert', baseRevision: 0, payload: { workSite: { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 0 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wA, type: 'upsert', baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 0 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq04, type: 'upsert', baseRevision: 0, payload: { equipment: { id: eq04, code: 'IL04', normalizedCode: 'IL04', siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 0 } } }
        ]
      }
    })).json();
    assert.ok(seedRes.results.every((r) => r.status === 'applied'));

    // 4. Reject overlapping shift configuration on WorkSite
    const badCfgRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, type: 'upsert', baseRevision: 1,
          payload: {
            workSite: {
              id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true,
              shiftConfig: {
                morning: { startMinute: 420, endMinute: 800 }, // overlaps afternoon 13:00 (780)!
                afternoon: { startMinute: 780, endMinute: 1020 },
                evening: { startMinute: 1080, endMinute: 1320 }
              },
              createdAt: nowIso, updatedAt: nowIso, revision: 1
            }
          }
        }]
      }
    })).json();
    assert.equal(badCfgRes.results[0].status, 'conflict');

    // 5. Reject out-of-range shift attendance (06:30–11:00 and 07:00–11:30 for default morning 07:00–11:00)
    const outOfRangeRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), type: 'upsert', baseRevision: 0,
            payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: wA, workDate: '2027-01-03', startMinute: 390, endMinute: null, scheduledEndMinute: 660, state: 'active', shift: 'morning', equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 0 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), type: 'upsert', baseRevision: 0,
            payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: wA, workDate: '2027-01-03', startMinute: 420, endMinute: null, scheduledEndMinute: 690, state: 'active', shift: 'morning', equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 0 } }
          }
        ]
      }
    })).json();
    assert.equal(outOfRangeRes.results[0].status, 'conflict');
    assert.equal(outOfRangeRes.results[1].status, 'conflict');

    // 6. Accept valid morning shift (07:00–11:00 active with scheduledEndMinute=660) & persist shiftWindow bounds
    const sMorning = crypto.randomUUID().toUpperCase();
    const aMorning = crypto.randomUUID().toUpperCase();
    const okMorning = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sMorning, type: 'upsert', baseRevision: 0,
            payload: { session: { id: sMorning, workerId: wA, workDate: '2027-01-03', startMinute: 420, endMinute: null, scheduledEndMinute: 660, scheduledCheckoutAt: nowIso, state: 'active', shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660, equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 0 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aMorning, type: 'upsert', baseRevision: 0,
            payload: { equipmentAssignment: { id: aMorning, equipmentId: eq04, workerId: wA, workDate: '2027-01-03', sessionId: sMorning, assignedAt: nowIso, returnedAt: null, siteId, notes: '', updatedAt: nowIso, revision: 0 } }
          }
        ]
      }
    })).json();
    assert.ok(okMorning.results.every((r) => r.status === 'applied'));

    // 7. Update Site morning shift config to 07:30–11:30 -> MUST NOT break existing 07:00–11:00 session or early checkout!
    const updateCfg = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, type: 'upsert', baseRevision: 1,
          payload: {
            workSite: {
              id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true,
              shiftConfig: {
                morning: { startMinute: 450, endMinute: 690 },
                afternoon: { startMinute: 780, endMinute: 1020 },
                evening: { startMinute: 1080, endMinute: 1320 }
              },
              createdAt: nowIso, updatedAt: nowIso, revision: 1
            }
          }
        }]
      }
    })).json();
    assert.equal(updateCfg.results[0].status, 'applied');

    // Early checkout of existing 07:00–11:00 session at 10:30 (630) STILL SUCCEEDS even though morning config is now 07:30–11:30!
    currentNow = vn('2027-01-03', '10', '30');
    const earlyOut = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sMorning, type: 'upsert', baseRevision: 1,
            payload: { session: { id: sMorning, workerId: wA, workDate: '2027-01-03', startMinute: 420, endMinute: 630, scheduledEndMinute: null, state: 'completed', shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660, equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: currentNow.toISOString(), revision: 1 } }
          },
          {
            operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aMorning, type: 'upsert', baseRevision: 1,
            payload: { equipmentAssignment: { id: aMorning, equipmentId: eq04, workerId: wA, workDate: '2027-01-03', sessionId: sMorning, assignedAt: nowIso, returnedAt: currentNow.toISOString(), siteId, notes: '', updatedAt: currentNow.toISOString(), revision: 1 } }
          }
        ]
      }
    })).json();
    assert.ok(earlyOut.results.every((r) => r.status === 'applied'));

    // 8. Also add Dec 27 completed session (4h = 100,000 VND) + verify 8-day transitional payment & PDF/XLSX export!
    const sDec27 = crypto.randomUUID().toUpperCase();
    const seedDec27 = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sDec27, type: 'upsert', baseRevision: 0,
          payload: { session: { id: sDec27, workerId: wA, workDate: '2026-12-27', startMinute: 450, endMinute: 690, state: 'completed', shift: 'morning', equipmentId: eq04, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 0 } }
        }]
      }
    })).json();
    assert.equal(seedDec27.results[0].status, 'applied');

    // Dec 27 (100,000) + Jan 3 (3:30 = 88,000) = 188,000 VND across 8-day transitional cycle
    const sheet = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-27', siteId });
    assert.equal(sheet.days.length, 8);
    assert.equal(sheet.cycleEnd, '2027-01-03');
    assert.equal(sheet.payday, '2027-01-04');
    assert.equal(sheet.totalWageVND, 188000);
    assert.equal(sheet.rows[0].dailyCompletedMinutes.length, 8);
    assert.equal(sheet.rows[0].dailyCompletedMinutes[0], 240);
    assert.equal(sheet.rows[0].dailyCompletedMinutes[7], 210);

    const pdfBuf = await generateCashPaymentSheetPDF(app.db, { cycleStart: '2026-12-27', siteId });
    assert.ok(pdfBuf.subarray(0, 5).toString('utf8') === '%PDF-');
    const xlsxBuf = generateCashPaymentSheetXLSX(app.db, { cycleStart: '2026-12-27', siteId });
    assert.ok(xlsxBuf.subarray(0, 2).toString('utf8') === 'PK');

    // Reject stale 7-day cycleEnd ('2027-01-02') for transitional '2026-12-27'
    const badPay = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: crypto.randomUUID().toUpperCase(), type: 'upsert', baseRevision: 0,
          payload: { payment: { id: crypto.randomUUID().toUpperCase(), workerId: wA, weekStart: '2026-12-27', cycleEnd: '2027-01-02', amountVND: 100000, expectedOutstandingVND: 100000, paidAt: currentNow.toISOString(), note: 'Stale 7d', idempotencyKey: crypto.randomUUID(), allocations: [{ workDate: '2026-12-27', amountVND: 100000 }], isVoided: false, updatedAt: currentNow.toISOString(), revision: 0 } }
        }]
      }
    })).json();
    assert.equal(badPay.results[0].status, 'conflict');

    // Accept valid 8-day transitional payment spanning Dec 27 & Jan 3
    const pTrans = crypto.randomUUID().toUpperCase();
    const okPay = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: v212Headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: pTrans, type: 'upsert', baseRevision: 0,
          payload: {
            payment: {
              id: pTrans, workerId: wA, weekStart: '2026-12-27', cycleEnd: '2027-01-03',
              amountVND: 188000, expectedOutstandingVND: 188000, paidAt: currentNow.toISOString(),
              note: 'Trả lương kỳ chuyển tiếp 8 ngày', idempotencyKey: pTrans,
              allocations: [{ workDate: '2026-12-27', amountVND: 100000 }, { workDate: '2027-01-03', amountVND: 88000 }],
              isVoided: false, updatedAt: currentNow.toISOString(), revision: 0
            }
          }
        }]
      }
    })).json();
    assert.equal(okPay.results[0].status, 'applied');

    // First regular Mon–Sun cycle (Jan 4–10) has 0 VND for wA — Jan 3 is NOT double-counted!
    const regSheet = buildCashPaymentSheetData(app.db, { cycleStart: '2027-01-04', siteId });
    assert.equal(regSheet.days.length, 7);
    assert.equal(regSheet.totalWageVND, 0);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.1 Build 58: Universal fixed-shift enforcement (Case A), Jan 2 morning classification (Case B) & legacy Dec 27 payment compatibility (Case E)', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2121-'));
  const dbPath = path.join(dir, 'test.db');
  let currentNow = new Date('2027-01-02T04:15:00.000Z'); // 11:15 VN
  const app = buildApp({ dbPath, nowProvider: () => currentNow, enableScheduledCheckoutTimer: false });
  await app.ready();

  try {
    const { pairingCode } = generatePairingCode(app.db, { label: 'iPhone Build 58', ttlMinutes: 10 });
    const pair = (await app.inject({
      method: 'POST', url: '/api/v1/auth/pair',
      payload: { pairingCode, deviceName: 'iPhone 16 Pro Max', deviceModel: 'iPhone17,2', osVersion: 'iOS 27.0', appVersion: '2.12.1' }
    })).json();
    const headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const siteA = crypto.randomUUID().toUpperCase();
    const siteB = crypto.randomUUID().toUpperCase();
    const w1 = crypto.randomUUID().toUpperCase();
    const w2 = crypto.randomUUID().toUpperCase();
    const wOtherSite = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq2 = crypto.randomUUID().toUpperCase();
    const eqOther = crypto.randomUUID().toUpperCase();
    const nowIso = currentNow.toISOString();

    const seed = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Hưng Yên', normalizedName: 'hung yen', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteB, baseRevision: 0, payload: { workSite: { id: siteB, name: 'Site Phụ', normalizedName: 'site phu', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 0, payload: { worker: { id: w1, fullName: 'Nguyễn Văn A', birthYear: 1984, siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w2, baseRevision: 0, payload: { worker: { id: w2, fullName: 'Trần Thị B', birthYear: 1988, siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: wOtherSite, baseRevision: 0, payload: { worker: { id: wOtherSite, fullName: 'Lê Văn C', birthYear: 1990, siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL01', normalizedCode: 'IL01', siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq2, baseRevision: 0, payload: { equipment: { id: eq2, code: 'IL02', normalizedCode: 'IL02', siteId: siteA, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eqOther, baseRevision: 0, payload: { equipment: { id: eqOther, code: 'IL99', normalizedCode: 'IL99', siteId: siteB, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(seed.results.every((r) => r.status === 'applied'));

    // --- CASE A: Universal fixed-shift bypass attempts MUST be rejected ---
    const sNoShift = crypto.randomUUID().toUpperCase();
    const noShiftRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sNoShift, baseRevision: 0,
          payload: { session: { id: sNoShift, workerId: w1, workDate: '2027-01-02', startMinute: 780, endMinute: 1020, state: 'completed', shift: null, equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
        }]
      }
    })).json();
    assert.equal(noShiftRes.results[0].status, 'conflict');
    assert.match(noShiftRes.results[0].reason, /ba ca cố định/);

    const sAfternoon = crypto.randomUUID().toUpperCase();
    const aAfternoon = crypto.randomUUID().toUpperCase();
    const okShiftRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAfternoon, baseRevision: 0, payload: { session: { id: sAfternoon, workerId: w1, workDate: '2027-01-02', startMinute: 780, endMinute: null, scheduledEndMinute: 1020, scheduledCheckoutAt: nowIso, state: 'active', shift: 'afternoon', equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', allowFutureStartToday: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: aAfternoon, baseRevision: 0, payload: { equipmentAssignment: { id: aAfternoon, equipmentId: eq1, workerId: w1, workDate: '2027-01-02', sessionId: sAfternoon, assignedAt: nowIso, returnedAt: null, siteId: siteA, notes: '', updatedAt: nowIso, revision: 1 } } }
        ]
      }
    })).json();
    assert.ok(okShiftRes.results.every((r) => r.status === 'applied'));

    const stripShift = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAfternoon, baseRevision: 1,
          payload: { session: { id: sAfternoon, workerId: w1, workDate: '2027-01-02', startMinute: 780, endMinute: null, scheduledEndMinute: 1020, state: 'active', shift: null, equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
        }]
      }
    })).json();
    assert.equal(stripShift.results[0].status, 'conflict');

    const cancelSched = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sAfternoon, baseRevision: 1,
          payload: { session: { id: sAfternoon, workerId: w1, workDate: '2027-01-02', startMinute: 780, endMinute: null, scheduledEndMinute: null, state: 'active', shift: 'afternoon', equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
        }]
      }
    })).json();
    assert.equal(cancelSched.results[0].status, 'conflict');
    assert.match(cancelSched.results[0].reason, /giờ kết thúc dự kiến/);

    // --- CASE B: Isolated Jan 2 Morning Classification ---
    const preIso = '2027-01-02T00:50:00.000Z';
    const sLegDone = crypto.randomUUID().toUpperCase();
    const sLegSched1130 = crypto.randomUUID().toUpperCase();
    const aLegSched1130 = crypto.randomUUID().toUpperCase();
    const sOtherSite = crypto.randomUUID().toUpperCase();
    const sHistDec27 = crypto.randomUUID().toUpperCase();

    const insertSess = app.db.prepare('INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, scheduled_end_minute, updated_at, deleted_at, revision, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?)');
    const insertAssign = app.db.prepare('INSERT INTO equipment_assignments (id, equipment_id, worker_id, session_id, work_date, returned_at, revision, deleted_at, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, 1, NULL, ?, ?)');

    const pLegDone = { id: sLegDone, workerId: w1, workDate: '2027-01-02', startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', createdAt: preIso, updatedAt: preIso, revision: 1 };
    const pLegSched = { id: sLegSched1130, workerId: w2, workDate: '2027-01-02', startMinute: 420, endMinute: null, scheduledEndMinute: 690, scheduledCheckoutAt: preIso, state: 'active', shift: null, equipmentId: eq2, siteId: siteA, notes: '', source: 'ios_app', createdAt: preIso, updatedAt: preIso, revision: 1 };
    const pOther = { id: sOtherSite, workerId: wOtherSite, workDate: '2027-01-02', startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eqOther, siteId: siteB, notes: '', source: 'ios_app', createdAt: preIso, updatedAt: preIso, revision: 1 };
    const pHist = { id: sHistDec27, workerId: w1, workDate: '2026-12-27', startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eq1, siteId: siteA, notes: '', source: 'ios_app', createdAt: '2026-12-27T01:00:00.000Z', updatedAt: '2026-12-27T04:00:00.000Z', revision: 1 };

    insertSess.run(sLegDone, w1, '2027-01-02', 'completed', eq1, siteA, null, preIso, JSON.stringify(pLegDone));
    insertSess.run(sLegSched1130, w2, '2027-01-02', 'active', eq2, siteA, 690, preIso, JSON.stringify(pLegSched));
    insertAssign.run(aLegSched1130, eq2, w2, sLegSched1130, '2027-01-02', null, preIso, JSON.stringify({ id: aLegSched1130, equipmentId: eq2, workerId: w2, workDate: '2027-01-02', sessionId: sLegSched1130, assignedAt: preIso, returnedAt: null, siteId: siteA, notes: '', updatedAt: preIso, revision: 1 }));
    insertSess.run(sOtherSite, wOtherSite, '2027-01-02', 'completed', eqOther, siteB, null, preIso, JSON.stringify(pOther));
    insertSess.run(sHistDec27, w1, '2026-12-27', 'completed', eq1, siteA, null, '2026-12-27T04:00:00.000Z', JSON.stringify(pHist));

    const dry = auditJan2MorningClassification(app.db, { targetSiteId: siteA });
    assert.equal(dry.eligibleCount, 2);
    assert.deepEqual(new Set(dry.eligibleIds), new Set([sLegDone, sLegSched1130]));
    assert.equal(dry.otherSiteCount, 1);
    assert.equal(dry.alreadyClassifiedCount, 1);

    const mig = executeJan2MorningClassification(app.db, { targetSiteId: siteA, nowIso: currentNow.toISOString() });
    assert.equal(mig.executed, true);
    assert.equal(mig.updatedCount, 2);
    assert.equal(mig.financialParityOk, true);

    const mig2 = executeJan2MorningClassification(app.db, { targetSiteId: siteA, nowIso: currentNow.toISOString() });
    assert.equal(mig2.updatedCount, 0);

    const stored1130 = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sLegSched1130).payload_json);
    assert.equal(stored1130.shift, 'morning');
    assert.equal(stored1130.scheduledEndMinute, 690);
    assert.equal(stored1130.shiftWindowEndMinute, undefined);

    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sOtherSite).payload_json).shift, null);
    assert.equal(JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sHistDec27).payload_json).shift, null);

    // Scheduled checkout at 11:30 VN executes cleanly without violating morning 11:00 default!
    currentNow = new Date('2027-01-02T04:31:00.000Z'); // 11:31 VN
    const pullAfter = (await app.inject({ method: 'GET', url: '/api/v1/sync/pull?since=0', headers })).json();
    const synced1130 = pullAfter.snapshot.sessions.find((s) => s.id === sLegSched1130);
    assert.equal(synced1130.shift, 'morning');
    assert.equal(synced1130.state, 'completed');
    assert.equal(synced1130.endMinute, 690);

    // Legitimate historical correction of legacy classified 07:00-11:30 -> 07:05-11:30 succeeds
    const legEditRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sLegSched1130, baseRevision: synced1130.revision,
          payload: { session: { ...synced1130, startMinute: 425, endMinute: 690, updatedAt: currentNow.toISOString(), revision: synced1130.revision + 1 } }
        }]
      }
    })).json();
    assert.equal(legEditRes.results[0].status, 'applied');

    // --- CASE E: Legacy Dec 27 payment lacking explicit cycleEnd preserves original 7-day period ---
    const legPayId = crypto.randomUUID().toUpperCase();
    const legPayPayload = {
      id: legPayId, workerId: w1, weekStart: '2026-12-27',
      amountVND: 100000, paidAt: '2027-01-01T10:00:00.000Z', note: 'Legacy 7d', idempotencyKey: legPayId,
      allocations: null, isVoided: false, updatedAt: '2027-01-01T10:00:00.000Z', revision: 1
    };
    app.db.prepare('INSERT INTO payments (id, worker_id, week_start, idempotency_key, is_voided, revision, updated_at, payload_json) VALUES (?, ?, ?, ?, 0, 1, ?, ?)').run(
      legPayId, w1, '2026-12-27', legPayId, '2027-01-01T10:00:00.000Z', JSON.stringify(legPayPayload)
    );
    const voidLegPay = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'payment', entityId: legPayId, baseRevision: 1,
          payload: { payment: { ...legPayPayload, isVoided: true, voidedAt: currentNow.toISOString(), voidReason: 'Hủy đối soát', updatedAt: currentNow.toISOString(), revision: 2 } }
        }]
      }
    })).json();
    assert.equal(voidLegPay.results[0].status, 'applied', JSON.stringify(voidLegPay.results));
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.2 Build 59: Close authoritative fixed-shift bypasses & preserve immutable shift-window snapshots', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-timesheet-v2122-'));
  const dbPath = path.join(dir, 'test.db');
  const app = buildApp({ dbPath, logger: false, enableAutonomousTimers: false });
  await app.ready();
  try {
    const { pairingCode } = generatePairingCode(app.db, { ttlMinutes: 15, label: 'v2122-test' });
    const pair = (await app.inject({
      method: 'POST',
      url: '/api/v1/auth/pair',
      payload: { pairingCode, deviceName: 'iPhone 16 Pro Max', deviceModel: 'iPhone17,2', osVersion: 'iOS 27.0', appVersion: '2.12.2' }
    })).json();
    const headers = {
      authorization: `Bearer ${pair.token}`,
      'x-il-capabilities': 'independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts'
    };

    const siteId = crypto.randomUUID().toUpperCase();
    const w1 = crypto.randomUUID().toUpperCase();
    const eq1 = crypto.randomUUID().toUpperCase();
    const eq2 = crypto.randomUUID().toUpperCase();
    const nowIso = new Date().toISOString();

    const seedRes = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 0,
            payload: { workSite: { id: siteId, name: 'Site V2122', normalizedName: 'site v2122', isActive: true, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 0,
            payload: { worker: { id: w1, fullName: 'Nguyễn Văn Kiểm Thử', birthYear: 1990, cccd: null, siteId, notes: '', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0,
            payload: { equipment: { id: eq1, code: 'IL01', normalizedCode: 'IL01', siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq2, baseRevision: 0,
            payload: { equipment: { id: eq2, code: 'IL02', normalizedCode: 'IL02', siteId, isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
        ]
      }
    })).json();
    assert.equal(seedRes.results.every((r) => r.status === 'applied'), true);

    // 1. Bypass attempt #1: Client claims source: 'xlsx_import' without shift -> MUST BE REJECTED
    const xlsxBypass = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0,
          payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: w1, workDate: '2026-12-28', startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eq1, siteId, source: 'xlsx_import', notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
        }]
      }
    })).json();
    assert.equal(xlsxBypass.results[0].status, 'conflict');

    // 2. Bypass attempt #2: Client claims old createdAt (< 2027-01-02T03:45:00Z) on Dec 28 AND Jan 2 -> MUST BE REJECTED with reconciliation guidance
    for (const wd of ['2026-12-28', '2027-01-02']) {
      const sid = crypto.randomUUID().toUpperCase();
      const oldCreatedBypass = (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers,
        payload: {
          deviceId: pair.deviceId,
          operations: [{
            operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: sid, baseRevision: 0,
            payload: { session: { id: sid, workerId: w1, workDate: wd, startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: '2027-01-02T01:00:00.000Z', updatedAt: nowIso, revision: 1 } }
          }]
        }
      })).json();
      assert.equal(oldCreatedBypass.results[0].status, 'conflict');
      assert.match(oldCreatedBypass.results[0].reason, /đối chiếu|chọn ca/i);
    }

    // 3. Bypass attempt #3: Brand-new unclassified `incomplete` session -> MUST BE REJECTED (closes incomplete->completed bypass!)
    const incId = crypto.randomUUID().toUpperCase();
    const incBypass = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: incId, baseRevision: 0,
          payload: { session: { id: incId, workerId: w1, workDate: '2026-12-29', startMinute: 420, endMinute: null, state: 'incomplete', shift: null, equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
        }]
      }
    })).json();
    assert.equal(incBypass.results[0].status, 'conflict');

    // 4. Server-internal trustedImport: true STILL supports genuine administrative XLSX import
    const trustedId = crypto.randomUUID().toUpperCase();
    const trustedImportRes = applyPushOperations(
      app.db,
      'admin-cli-import',
      [{
        operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: trustedId, baseRevision: 0,
        payload: { session: { id: trustedId, workerId: w1, workDate: '2026-12-28', startMinute: 420, endMinute: 660, state: 'completed', shift: null, equipmentId: eq1, siteId, source: 'xlsx_import', notes: '', createdAt: '2026-12-28T10:00:00.000Z', updatedAt: nowIso, revision: 1 } }
      }],
      { trustedImport: true, supportsScheduledCheckout: true }
    );
    assert.equal(trustedImportRes.results[0].status, 'applied');

    // 5. Classified Jan 2 legacy session (without bounds) CANNOT have shift stripped to null by stale client!
    const jan2LegId = crypto.randomUUID().toUpperCase();
    const jan2LegPayload = {
      id: jan2LegId, workerId: w1, workDate: '2027-01-02', startMinute: 420, endMinute: 690, state: 'completed',
      shift: 'morning', equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: '2027-01-02T00:50:00.000Z', updatedAt: nowIso, revision: 2
    };
    app.db.prepare(
      'INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, scheduled_end_minute, revision, deleted_at, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, NULL, 2, NULL, ?, ?)'
    ).run(jan2LegId, w1, '2027-01-02', 'completed', eq1, siteId, nowIso, JSON.stringify(jan2LegPayload));
    const stripJan2 = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: jan2LegId, baseRevision: 2,
          payload: { session: { ...jan2LegPayload, shift: null, revision: 3 } }
        }]
      }
    })).json();
    assert.equal(stripJan2.results[0].status, 'conflict');
    assert.match(stripJan2.results[0].reason, /bỏ ca làm việc/);

    // 6. Immutable shift-window snapshot when Site shift config EXPANDS (07:00-11:00 -> 07:00-12:00):
    // Expand Morning shift on server to 07:00-12:00 (420..720)
    const expandSite = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 1,
          payload: {
            workSite: {
              id: siteId, name: 'Site V2122', normalizedName: 'site v2122', isActive: true,
              shiftConfig: {
                morning: { startMinute: 420, endMinute: 720 },
                afternoon: { startMinute: 780, endMinute: 1020 },
                evening: { startMinute: 1080, endMinute: 1320 }
              },
              updatedAt: nowIso, revision: 2
            }
          }
        }]
      }
    })).json();
    assert.equal(expandSite.results[0].status, 'applied');

    // Offline session recorded under original 07:00-11:00 (420..660) syncs after expansion ->
    // MUST succeed AND preserve ORIGINAL snapshot 420..660 (NEVER silently overwritten to 420..720!)
    const expandedSessId = crypto.randomUUID().toUpperCase();
    const expandedPush = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: expandedSessId, baseRevision: 0,
          payload: {
            session: {
              id: expandedSessId, workerId: w1, workDate: '2026-12-30', startMinute: 420, endMinute: 660, state: 'completed',
              shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660,
              equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1
            }
          }
        }]
      }
    })).json();
    assert.equal(expandedPush.results[0].status, 'applied', JSON.stringify(expandedPush.results));
    const storedExpanded = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(expandedSessId).payload_json);
    assert.equal(storedExpanded.shiftWindowStartMinute, 420);
    assert.equal(storedExpanded.shiftWindowEndMinute, 660, 'Original immutable snapshot 420..660 MUST NOT be silently replaced with expanded 420..720');

    // 7. Forged / untrusted client shift window (e.g. 05:00-12:00 that never existed) -> MUST BE REJECTED!
    const forgedId = crypto.randomUUID().toUpperCase();
    const forgedPush = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: forgedId, baseRevision: 0,
          payload: {
            session: {
              id: forgedId, workerId: w1, workDate: '2026-12-31', startMinute: 420, endMinute: 660, state: 'completed',
              shift: 'morning', shiftWindowStartMinute: 300, shiftWindowEndMinute: 720,
              equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1
            }
          }
        }]
      }
    })).json();
    assert.equal(forgedPush.results[0].status, 'conflict');

    // 8. Narrowed Site shift config (08:00-10:00 = 480..600): offline 07:00-11:00 session conflicts -> MUST BE REJECTED cleanly,
    // while already-committed `expandedSessId` (snapshot 420..660) remains editable inside its original 420..660 bounds!
    const narrowSite = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'workSite', entityId: siteId, baseRevision: 2,
          payload: {
            workSite: {
              id: siteId, name: 'Site V2122', normalizedName: 'site v2122', isActive: true,
              shiftConfig: {
                morning: { startMinute: 480, endMinute: 600 },
                afternoon: { startMinute: 780, endMinute: 1020 },
                evening: { startMinute: 1080, endMinute: 1320 }
              },
              updatedAt: nowIso, revision: 3
            }
          }
        }]
      }
    })).json();
    assert.equal(narrowSite.results[0].status, 'applied');

    const narrowedConflictId = crypto.randomUUID().toUpperCase();
    const narrowedPush = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: narrowedConflictId, baseRevision: 0,
          payload: {
            session: {
              id: narrowedConflictId, workerId: w1, workDate: '2026-12-31', startMinute: 420, endMinute: 660, state: 'completed',
              shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660,
              equipmentId: eq1, siteId, source: 'ios_app', notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1
            }
          }
        }]
      }
    })).json();
    assert.equal(narrowedPush.results[0].status, 'conflict');
    assert.match(narrowedPush.results[0].reason, /08:00–10:00/);

    // Existing already-committed session `expandedSessId` still preserves 420..660 and can be edited to 425..660
    const editExistingAfterNarrow = (await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers,
      payload: {
        deviceId: pair.deviceId,
        operations: [{
          operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: expandedSessId, baseRevision: 1,
          payload: { session: { ...storedExpanded, startMinute: 425, endMinute: 660, revision: 2 } }
        }]
      }
    })).json();
    assert.equal(editExistingAfterNarrow.results[0].status, 'applied');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});


test('v2.12.3 Build 60 — Case D: Historical shift classification migration (multi-Site, irregular, ambiguous, idempotent, 0 VND delta)', async () => {
  const { auditHistoricalShiftClassification, executeHistoricalShiftClassification } = await import('../src/migrations/classifyHistoricalShifts.mjs');
  const id = () => crypto.randomUUID().toUpperCase();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2123-caseD-'));
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2027-01-02T07:00:00.000Z');
  const nowIso = nowFixed.toISOString();
  const app = buildApp({ dbPath, nowProvider: () => nowFixed });

  try {
    const siteA = id();
    const siteB = id();
    const wA = id();
    const wB = id();
    const eqA = id();
    const eqB = id();

    const setup = applyPushOperations(app.db, 'dev-setup', [
      {
        operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 0,
        payload: {
          workSite: {
            id: siteA, name: 'Site Alpha', normalizedName: 'site alpha', isActive: true,
            shiftConfig: { morning: { startMinute: 420, endMinute: 660 }, afternoon: { startMinute: 780, endMinute: 1020 }, evening: { startMinute: 1140, endMinute: 1320 } },
            createdAt: nowIso, updatedAt: nowIso, revision: 1
          }
        }
      },
      {
        operationId: id(), entity: 'workSite', entityId: siteB, baseRevision: 0,
        payload: {
          workSite: {
            id: siteB, name: 'Site Beta', normalizedName: 'site beta', isActive: true,
            // No shiftConfig -> uses documented fallback (evening 18:00-22:00)
            createdAt: nowIso, updatedAt: nowIso, revision: 1
          }
        }
      },
      { operationId: id(), entity: 'worker', entityId: wA, baseRevision: 0, payload: { worker: { id: wA, fullName: 'Nguyễn Văn A', birthYear: 1980, cccd: null, siteId: siteA, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wB, baseRevision: 0, payload: { worker: { id: wB, fullName: 'Trần Văn B', birthYear: 1985, cccd: null, siteId: siteB, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqA, baseRevision: 0, payload: { equipment: { id: eqA, code: 'IL01', normalizedCode: 'IL01', siteId: siteA, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqB, baseRevision: 0, payload: { equipment: { id: eqB, code: 'IL02', normalizedCode: 'IL02', siteId: siteB, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true, now: nowFixed });
    assert.ok(setup.results.every((r) => r.status === 'applied'));

    const specs = [
      // Site A: morning (06:30-11:30 early start + late finish), afternoon (13:00-17:30), evening (18:00-22:00),
      // cross-shift dominant afternoon (15:45-18:30 -> 75m afternoon, 0m evening under Site A 19:00-22:00),
      // ambiguous gap (17:15-18:15 -> 0m overlap with all configured windows),
      // incomplete morning (start 08:00, end null),
      // already classified Jan 2 morning (must stay untouched at revision 1!)
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-28', s: 390, e: 690, state: 'completed', shift: undefined, expect: 'morning' },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-28', s: 780, e: 1050, state: 'completed', shift: undefined, expect: 'afternoon' },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-28', s: 1080, e: 1320, state: 'completed', shift: undefined, expect: 'evening' },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-29', s: 945, e: 1110, state: 'completed', shift: undefined, expect: 'afternoon' },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-31', s: 1035, e: 1095, state: 'completed', shift: undefined, expect: null },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2026-12-30', s: 480, e: null, state: 'incomplete', shift: undefined, expect: 'morning' },
      { id: id(), wid: wA, siteId: siteA, eq: eqA, date: '2027-01-02', s: 420, e: 660, state: 'completed', shift: 'morning', expect: 'morning', preClassified: true },
      // Site B (fallback evening 18:00-22:00): equal cross-shift overlap (09:00-15:00 -> 120m morning, 120m afternoon => ambiguous!)
      { id: id(), wid: wB, siteId: siteB, eq: eqB, date: '2026-12-28', s: 540, e: 900, state: 'completed', shift: undefined, expect: null },
      { id: id(), wid: wB, siteId: siteB, eq: eqB, date: '2026-12-28', s: 1080, e: 1260, state: 'completed', shift: undefined, expect: 'evening' }
    ];

    for (const sp of specs) {
      const aid = id();
      const sObj = {
        id: sp.id, workerId: sp.wid, workDate: sp.date, startMinute: sp.s, endMinute: sp.e,
        state: sp.state, equipmentId: sp.eq, siteId: sp.siteId, notes: 'giữ nguyên ghi chú',
        source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1
      };
      const r = applyPushOperations(app.db, 'dev-setup', [
        { operationId: id(), entity: 'session', entityId: sp.id, baseRevision: 0, payload: { session: sObj } },
        { operationId: id(), entity: 'equipmentAssignment', entityId: aid, baseRevision: 0, payload: { equipmentAssignment: { id: aid, equipmentId: sp.eq, workerId: sp.wid, sessionId: sp.id, workDate: sp.date, siteId: sp.siteId, assignedAt: nowIso, returnedAt: nowIso, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
      ], { trustedImport: true, now: nowFixed });
      assert.ok(r.results.every((x) => x.status === 'applied'));
      if (sp.preClassified) {
        // Simulate Build 58's pre-classified Jan 2 morning cohort (classified without restrictive bounds)
        const stored = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sp.id).payload_json);
        stored.shift = 'morning';
        app.db.prepare('UPDATE attendance_sessions SET payload_json = ? WHERE id = ?').run(JSON.stringify(stored), sp.id);
      }
    }

    const seqBefore = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const audit = auditHistoricalShiftClassification(app.db);
    assert.equal(audit.eligibleUnclassifiedCount, 8);
    assert.equal(audit.willClassifyCount, 6);
    assert.equal(audit.ambiguousCount, 2);
    assert.deepEqual(audit.classifiedCounts, { morning: 2, afternoon: 2, evening: 2 });
    assert.equal(audit.jan2MorningPreClassifiedCount, 1);

    const execRes = executeHistoricalShiftClassification(app.db, { now: nowFixed });
    assert.equal(execRes.updatedCount, 6);
    assert.equal(execRes.financialDeltaVND, 0);
    assert.equal(execRes.minutesDelta, 0);
    assert.equal(execRes.ambiguousCount, 2);

    // Verify every session preserved UUID, timing, notes, no restrictive bounds attached, and pre-classified untouched
    for (const sp of specs) {
      const row = app.db.prepare('SELECT revision, payload_json FROM attendance_sessions WHERE id = ?').get(sp.id);
      const p = JSON.parse(row.payload_json);
      assert.equal(p.startMinute, sp.s);
      assert.equal(p.endMinute, sp.e);
      assert.equal(p.notes, 'giữ nguyên ghi chú');
      assert.equal(p.shiftWindowStartMinute, undefined);
      assert.equal(p.shiftWindowEndMinute, undefined);
      if (sp.preClassified) {
        assert.equal(row.revision, 1);
        assert.equal(p.shift, 'morning');
      } else if (sp.expect === null) {
        assert.equal(row.revision, 1);
        assert.equal(p.shift ?? null, null);
      } else {
        assert.equal(row.revision, 2);
        assert.equal(p.shift, sp.expect);
      }
    }

    // Verify change_log wrapped payload sync uses canonical `session` entity (v2.12.4 contract)
    const pulled = pullSince(app.db, seqBefore, { now: nowFixed });
    assert.equal(pulled.changes.length, 6);
    assert.ok(pulled.changes.every((c) => c.entity === 'session' && c.payload?.session?.shift));

    // Idempotent re-run must change 0 rows and emit 0 change_log entries
    const seqAfterFirst = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const rerun = executeHistoricalShiftClassification(app.db, { now: nowFixed });
    assert.equal(rerun.updatedCount, 0);
    assert.equal(app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s, seqAfterFirst);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.3 Build 60 — Case F: Notes-to-CCCD migration (all edge cases, privacy redaction, idempotency, sync)', async () => {
  const { auditNotesCccdMigration, executeNotesCccdMigration } = await import('../src/migrations/migrateNotesCccd.mjs');
  const id = () => crypto.randomUUID().toUpperCase();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2123-caseF-'));
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2027-01-02T07:00:00.000Z');
  const nowIso = nowFixed.toISOString();
  const app = buildApp({ dbPath, nowProvider: () => nowFixed });

  try {
    const siteA = id();
    const workersSpec = {
      plainLeadingZero: { id: id(), name: 'Test Plain', birthYear: 1982, cccd: null, notes: '001082001111' },
      labeledPrefix: { id: id(), name: 'Test Labeled', birthYear: 1985, cccd: null, notes: 'CCCD: 034085002222' },
      withUnrelatedNotes: { id: id(), name: 'Test Mixed', birthYear: 1979, cccd: null, notes: 'Tổ máy 1 - CCCD: 034079003333; hay làm tối' },
      plainWithNotes: { id: id(), name: 'Test PlainMixed', birthYear: 1990, cccd: null, notes: '034090004444 - Thợ lành nghề' },
      existingMatching: { id: id(), name: 'Test Match', birthYear: 1988, cccd: '034088005555', notes: 'CCCD 034088005555 - Ghi chú giữ lại' },
      existingDiffering: { id: id(), name: 'Test Diff', birthYear: 1987, cccd: '034087006666', notes: '034087009999' },
      dupExistingOwner: { id: id(), name: 'Test Owner', birthYear: 1981, cccd: '034081007777', notes: '' },
      dupConflictTarget: { id: id(), name: 'Test DupTarget', birthYear: 1983, cccd: null, notes: '034081007777' },
      dupCand1: { id: id(), name: 'Test DupCand1', birthYear: 1984, cccd: null, notes: '034084008888' },
      dupCand2: { id: id(), name: 'Test DupCand2', birthYear: 1986, cccd: null, notes: '034084008888' },
      multiAmbiguous: { id: id(), name: 'Test Multi', birthYear: 1975, cccd: null, notes: '034075001001 / 034075001002' },
      bankNotCccd: { id: id(), name: 'Test Bank', birthYear: 1991, cccd: null, notes: 'STK: 190345678901 - VCB' },
      invalidShort: { id: id(), name: 'Test Short', birthYear: 1992, cccd: null, notes: 'CCCD: 12345678' },
      noCccdNote: { id: id(), name: 'Test NoteOnly', birthYear: 1993, cccd: null, notes: 'Ưu tiên ca sáng' }
    };

    const ops = [
      { operationId: id(), entity: 'workSite', entityId: siteA, baseRevision: 0, payload: { workSite: { id: siteA, name: 'Site CCCD', normalizedName: 'site cccd', isActive: true, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      ...Object.values(workersSpec).map((w) => ({
        operationId: id(), entity: 'worker', entityId: w.id, baseRevision: 0,
        payload: { worker: { id: w.id, fullName: w.name, birthYear: w.birthYear, cccd: w.cccd, siteId: siteA, notes: w.notes, createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
      }))
    ];
    const setupRes = applyPushOperations(app.db, 'dev-cccd', ops, { trustedImport: true, now: nowFixed });
    assert.ok(setupRes.results.every((r) => r.status === 'applied'));

    const seqBefore = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const audit = auditNotesCccdMigration(app.db);
    assert.equal(audit.summary.eligibleMigrateCount, 4);
    assert.equal(audit.summary.eligibleCleanRedundantCount, 1);
    assert.equal(audit.summary.conflictExistingDifferingCount, 1);
    assert.equal(audit.summary.conflictDuplicateInSiteCount, 3); // dupConflictTarget + dupCand1 + dupCand2
    assert.equal(audit.summary.ambiguousMultipleCount, 1);
    assert.equal(audit.summary.skippedNoValidCccdCount, 3); // bankNotCccd + invalidShort + noCccdNote

    const execRes = executeNotesCccdMigration(app.db, { now: nowFixed });
    assert.equal(execRes.updatedCount, 5);
    assert.equal(execRes.migratedCount, 4);
    assert.equal(execRes.cleanedRedundantCount, 1);
    assert.equal(execRes.clearedNotesCount, 2);
    assert.equal(execRes.preservedNotesCount, 3);
    assert.equal(execRes.financialDeltaVND, 0);

    // Privacy check: raw synthetic CCCDs and names MUST NEVER appear in serialized audit/exec reports!
    const reportJson = JSON.stringify({ auditSummary: audit.summary, execRes });
    for (const secret of ['001082001111', '034085002222', '034079003333', '034088005555', '034087009999', '034081007777', 'Test Plain']) {
      assert.ok(!reportJson.includes(secret), `Report must not expose ${secret}`);
    }

    const getW = (wid) => JSON.parse(app.db.prepare('SELECT payload_json FROM workers WHERE id = ?').get(wid).payload_json);

    // Verify migrated rows preserve birthYear + leading zeros and clean/preserve notes appropriately
    const p1 = getW(workersSpec.plainLeadingZero.id);
    assert.equal(p1.cccd, '001082001111');
    assert.equal(p1.birthYear, 1982);
    assert.equal(p1.notes, '');

    const p2 = getW(workersSpec.labeledPrefix.id);
    assert.equal(p2.cccd, '034085002222');
    assert.equal(p2.notes, '');

    const p3 = getW(workersSpec.withUnrelatedNotes.id);
    assert.equal(p3.cccd, '034079003333');
    assert.equal(p3.birthYear, 1979);
    assert.ok(p3.notes.includes('Tổ máy 1') && p3.notes.includes('hay làm tối') && !p3.notes.includes('034079003333'));

    const p4 = getW(workersSpec.plainWithNotes.id);
    assert.equal(p4.cccd, '034090004444');
    assert.equal(p4.notes, 'Thợ lành nghề');

    const p5 = getW(workersSpec.existingMatching.id);
    assert.equal(p5.cccd, '034088005555');
    assert.equal(p5.notes, 'Ghi chú giữ lại');

    // Verify conflicts, ambiguities, and non-CCCD notes are completely untouched
    assert.equal(getW(workersSpec.existingDiffering.id).cccd, '034087006666');
    assert.equal(getW(workersSpec.existingDiffering.id).notes, '034087009999');
    assert.equal(getW(workersSpec.dupConflictTarget.id).cccd, null);
    assert.equal(getW(workersSpec.dupConflictTarget.id).notes, '034081007777');
    assert.equal(getW(workersSpec.dupCand1.id).cccd, null);
    assert.equal(getW(workersSpec.dupCand2.id).cccd, null);
    assert.equal(getW(workersSpec.multiAmbiguous.id).cccd, null);
    assert.equal(getW(workersSpec.bankNotCccd.id).cccd, null);
    assert.equal(getW(workersSpec.bankNotCccd.id).notes, 'STK: 190345678901 - VCB');
    assert.equal(getW(workersSpec.invalidShort.id).cccd, null);
    assert.equal(getW(workersSpec.noCccdNote.id).notes, 'Ưu tiên ca sáng');

    // Change-log sync check
    const pulled = pullSince(app.db, seqBefore, { now: nowFixed });
    assert.equal(pulled.changes.length, 5);
    assert.ok(pulled.changes.every((c) => c.entity === 'worker' && c.payload?.worker?.cccd));

    // Idempotent re-run
    const seqAfter = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const rerun = executeNotesCccdMigration(app.db, { now: nowFixed });
    assert.equal(rerun.updatedCount, 0);
    assert.equal(app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s, seqAfter);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.3 Build 60 — Case G & Case H.2: 8-day full-CCCD payment sheet, ordinary masking, empty-string shift-strip rejection & independent worker identity sync', async () => {
  const { generateCSV } = await import('../src/export.mjs');
  const { buildCashPaymentSheetData, generateCashPaymentSheetXLSX, generateCashPaymentSheetPDF } = await import('../src/paymentSheet.mjs');
  const id = () => crypto.randomUUID().toUpperCase();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2123-caseGH-'));
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2027-01-04T07:00:00.000Z');
  const nowIso = nowFixed.toISOString();
  const app = buildApp({ dbPath, nowProvider: () => nowFixed });

  try {
    const siteId = id();
    const wWithCccd = id();
    const wBirthOnly = id();
    const eqId = id();
    const sessLegacyClassified = id();

    const setup = applyPushOperations(app.db, 'dev-gh', [
      { operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0, payload: { workSite: { id: siteId, name: 'Site GH', normalizedName: 'site gh', isActive: true, shiftConfig: { morning: { startMinute: 420, endMinute: 660 }, afternoon: { startMinute: 780, endMinute: 1020 }, evening: { startMinute: 1080, endMinute: 1320 } }, createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wWithCccd, baseRevision: 0, payload: { worker: { id: wWithCccd, fullName: 'Nguyễn Văn A', birthYear: 1968, cccd: '001068012345', siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'worker', entityId: wBirthOnly, baseRevision: 0, payload: { worker: { id: wBirthOnly, fullName: 'Lê Thị C', birthYear: 1995, cccd: null, siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      { operationId: id(), entity: 'equipment', entityId: eqId, baseRevision: 0, payload: { equipment: { id: eqId, code: 'IL10', normalizedCode: 'IL10', siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } },
      // Legacy historical session imported unclassified, then classified by Migration #1 (without restrictive shiftWindow bounds)
      { operationId: id(), entity: 'session', entityId: sessLegacyClassified, baseRevision: 0, payload: { session: { id: sessLegacyClassified, workerId: wWithCccd, workDate: '2026-12-27', startMinute: 420, endMinute: 690, state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { trustedImport: true, now: nowFixed });
    assert.ok(setup.results.every((r) => r.status === 'applied'));
    const { executeHistoricalShiftClassification } = await import('../src/migrations/classifyHistoricalShifts.mjs');
    const migRes = executeHistoricalShiftClassification(app.db, { now: nowFixed });
    assert.equal(migRes.updatedCount, 1); // sessLegacyClassified is now revision 2, shift='morning', no restrictive bounds!
    const sess2Id = id();
    const s2 = applyPushOperations(app.db, 'dev-gh', [
      { operationId: id(), entity: 'session', entityId: sess2Id, baseRevision: 0, payload: { session: { id: sess2Id, workerId: wBirthOnly, workDate: '2027-01-03', startMinute: 780, endMinute: 1020, state: 'completed', shift: 'afternoon', shiftWindowStartMinute: 780, shiftWindowEndMinute: 1020, equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 1 } } }
    ], { now: nowFixed });
    assert.equal(s2.results[0].status, 'applied');

    // Case G: 8-day transitional official payment sheet (2026-12-27..2027-01-03)
    const sheet8 = buildCashPaymentSheetData(app.db, { cycleStart: '2026-12-27', siteId });
    assert.equal(sheet8.days.length, 8);
    const rowA = sheet8.rows.find((r) => r.workerId === wWithCccd);
    const rowC = sheet8.rows.find((r) => r.workerId === wBirthOnly);
    assert.equal(rowA.cccdDisplay, '001068012345');
    assert.equal(rowC.cccdDisplay, ''); // Blank — NEVER birth year '1995' or '—'

    const { execFileSync } = await import('node:child_process');
    const xlsx8 = generateCashPaymentSheetXLSX(app.db, { cycleStart: '2026-12-27', siteId });
    const xlsx8Path = path.join(dir, 'sheet8.xlsx');
    fs.writeFileSync(xlsx8Path, xlsx8);
    const xlsx8Text = execFileSync('unzip', ['-p', xlsx8Path], { encoding: 'utf8', maxBuffer: 5 * 1024 * 1024 });
    assert.ok(xlsx8Text.includes('<t>CCCD</t>'));
    assert.ok(!xlsx8Text.includes('Năm sinh / CCCD'));
    assert.ok(xlsx8Text.includes('<t>001068012345</t>'));
    assert.ok(!xlsx8Text.includes('<t>1995</t>')); // birth year must NOT be substituted into CCCD column
    assert.ok(xlsx8Text.includes('numFmtId="49"'));

    const pdf8 = await generateCashPaymentSheetPDF(app.db, { cycleStart: '2026-12-27', siteId });
    assert.equal(pdf8.subarray(0, 5).toString('utf8'), '%PDF-');

    // Ordinary CSV export default MUST remain masked (includeFullCccd: false)
    const csvDefault = generateCSV(app.db, { startDate: '2026-12-27', endDate: '2027-01-03', siteId }).toString('utf8');
    assert.ok(!csvDefault.includes('001068012345'));
    assert.ok(csvDefault.includes('••••••••2345'));

    // Case H.2 (10.2): Close empty-string, whitespace, null, and malformed shift-stripping bypasses
    const stripPayloads = [null, '', '   ', 123, false, {}, 'invalid_shift'];
    for (const badShift of stripPayloads) {
      const res = applyPushOperations(app.db, 'dev-gh', [{
        operationId: id(), entity: 'session', entityId: sessLegacyClassified, baseRevision: 2,
        payload: { session: { id: sessLegacyClassified, workerId: wWithCccd, workDate: '2026-12-27', startMinute: 420, endMinute: 690, state: 'completed', shift: badShift, equipmentId: eqId, siteId, notes: '', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
      }], { now: nowFixed });
      assert.equal(res.results[0].status, 'conflict', `Expected conflict for shift=${JSON.stringify(badShift)}`);
    }

    // Omitted shift (`undefined`) preserves existing classification AND allows editing legacy classified session without restrictive bounds!
    const omitRes = applyPushOperations(app.db, 'dev-gh', [{
      operationId: id(), entity: 'session', entityId: sessLegacyClassified, baseRevision: 2,
      payload: { session: { id: sessLegacyClassified, workerId: wWithCccd, workDate: '2026-12-27', startMinute: 420, endMinute: 705, state: 'completed', equipmentId: eqId, siteId, notes: 'edited', source: 'ios_app', createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
    }], { now: nowFixed });
    assert.equal(omitRes.results[0].status, 'applied');
    const savedSess = JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sessLegacyClassified).payload_json);
    assert.equal(savedSess.shift, 'morning');
    assert.equal(savedSess.endMinute, 705); // 11:45 allowed on legacy classified-without-bounds session!
    assert.equal(savedSess.shiftWindowStartMinute, undefined);

    // Independent worker identity updates: editing birthYear preserves cccd; clearing cccd preserves birthYear; omitting birthYear preserves birthYear
    const wEdit1 = applyPushOperations(app.db, 'dev-gh', [{
      operationId: id(), entity: 'worker', entityId: wWithCccd, baseRevision: 1,
      payload: { worker: { id: wWithCccd, fullName: 'Nguyễn Văn A', birthYear: 1969, siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 1 } }
    }], { now: nowFixed });
    assert.equal(wEdit1.results[0].status, 'applied');
    let savedW = JSON.parse(app.db.prepare('SELECT payload_json FROM workers WHERE id = ?').get(wWithCccd).payload_json);
    assert.equal(savedW.birthYear, 1969);
    assert.equal(savedW.cccd, '001068012345'); // preserved when omitted!

    const wEdit2 = applyPushOperations(app.db, 'dev-gh', [{
      operationId: id(), entity: 'worker', entityId: wWithCccd, baseRevision: 2,
      payload: { worker: { id: wWithCccd, fullName: 'Nguyễn Văn A', cccd: null, siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 2 } }
    }], { now: nowFixed });
    assert.equal(wEdit2.results[0].status, 'applied');
    savedW = JSON.parse(app.db.prepare('SELECT payload_json FROM workers WHERE id = ?').get(wWithCccd).payload_json);
    assert.equal(savedW.birthYear, 1969); // preserved when omitted!
    assert.equal(savedW.cccd, null); // explicitly cleared!

    const wEdit3 = applyPushOperations(app.db, 'dev-gh', [{
      operationId: id(), entity: 'worker', entityId: wWithCccd, baseRevision: 3,
      payload: { worker: { id: wWithCccd, fullName: 'Nguyễn Văn A', birthYear: null, cccd: '001068012345', siteId, notes: '', createdAt: nowIso, updatedAt: nowIso, revision: 3 } }
    }], { now: nowFixed });
    assert.equal(wEdit3.results[0].status, 'applied');
    savedW = JSON.parse(app.db.prepare('SELECT payload_json FROM workers WHERE id = ?').get(wWithCccd).payload_json);
    assert.equal(savedW.birthYear, null); // explicitly cleared!
    assert.equal(savedW.cccd, '001068012345'); // restored with leading zero!
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.4 — Change-log entity repair, idempotency, Web one-shot reconciliation & owner-authorized 1581B9B3 afternoon classification', async () => {
  const {
    auditMalformedChangeLogEntities,
    repairMalformedChangeLogEntities,
    classifyAuthorizedHistoricalSession
  } = await import('../src/migrations/repairSyncChangeLogAndClassify1581.mjs');
  const { appendCanonicalChangeLog } = await import('../src/sync.mjs');
  const { hashWebPasscode } = await import('../src/webAuth.mjs');

  const id = () => crypto.randomUUID().toUpperCase();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2124-hotfix-'));
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2027-01-02T08:30:00.000Z');
  const nowIso = nowFixed.toISOString();
  const passcode = '13572468';
  const app = buildApp({
    dbPath,
    nowProvider: () => nowFixed,
    webPasscodeHash: hashWebPasscode(passcode),
    forceSecureCookie: false
  });

  try {
    // Canonical guard rejects non-canonical entity names
    assert.throws(
      () => appendCanonicalChangeLog(app.db, {
        entity: 'attendance_session',
        entityId: id(),
        revision: 1,
        payload: { session: {} },
        deviceId: 'test',
        createdAt: nowIso
      }),
      /Invalid canonical sync entity/
    );

    const siteId = id();
    const wId = id();
    const eqId = id();
    const sGood = id();
    const s1581 = '1581B9B3-A816-4A31-9107-BF1AC9179D50';

    const seed = applyPushOperations(app.db, 'dev-v2124', [
      {
        operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0,
        payload: {
          workSite: {
            id: siteId, name: 'Hưng Yên', normalizedName: 'hung yen', isActive: true, isLegacyDefault: true,
            shiftConfig: {
              morning: { startMinute: 420, endMinute: 660 },
              afternoon: { startMinute: 780, endMinute: 1020 },
              evening: { startMinute: 1140, endMinute: 1320 }
            },
            revision: 1, createdAt: nowIso, updatedAt: nowIso
          }
        }
      },
      {
        operationId: id(), entity: 'worker', entityId: wId, baseRevision: 0,
        payload: { worker: { id: wId, fullName: 'Nguyễn Văn Repair', birthYear: 1980, cccd: null, siteId, notes: '', isActive: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
      },
      {
        operationId: id(), entity: 'equipment', entityId: eqId, baseRevision: 0,
        payload: { equipment: { id: eqId, code: 'IL09', siteId, isActive: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
      }
    ], { now: nowFixed });
    assert.ok(seed.results.every((r) => r.status === 'applied'));

    // Insert historical sessions directly (matching pre-migration legacy state)
    const insertLegacySession = (sid, startMinute, endMinute, rev, shift = null) => {
      const rec = {
        id: sid, workerId: wId, workDate: '2026-12-28', startMinute, endMinute,
        state: 'completed', equipmentId: eqId, siteId, notes: 'giữ nguyên', source: 'ios_app',
        ...(shift ? { shift } : {}), revision: rev, createdAt: '2026-12-28T10:00:00.000Z', updatedAt: '2026-12-28T10:00:00.000Z'
      };
      app.db.prepare('INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, revision, deleted_at, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?)')
        .run(sid, wId, rec.workDate, 'completed', eqId, siteId, rev, nowIso, JSON.stringify(rec));
      appendCanonicalChangeLog(app.db, { entity: 'session', entityId: sid, revision: rev, payload: { session: rec }, deviceId: 'dev-v2124', createdAt: nowIso });
    };
    insertLegacySession(sGood, 420, 660, 1, null);
    insertLegacySession(s1581, 1035, 1095, 2, null);

    const preMigrationSeq = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;

    // Simulate the defective Build 60 migration emitting `attendance_session`
    const sGoodUpdated = {
      ...JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sGood).payload_json),
      shift: 'morning', revision: 2, updatedAt: nowIso
    };
    app.db.prepare('UPDATE attendance_sessions SET revision = 2, updated_at = ?, payload_json = ? WHERE id = ?')
      .run(nowIso, JSON.stringify(sGoodUpdated), sGood);
    const badInsert = app.db.prepare(
      "INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES ('attendance_session', ?, 2, ?, 'system-historical-shift-migration', ?)"
    ).run(sGood, JSON.stringify({ session: sGoodUpdated }), nowIso);
    const badSeq = Number(badInsert.lastInsertRowid);

    // Simulate a Web client logged in & polling during the defective window, advancing its cursor to badSeq
    const loginResp = await app.inject({ method: 'POST', url: '/api/web/auth/login', payload: { passcode } });
    assert.equal(loginResp.statusCode, 200);
    const setCookie = loginResp.headers['set-cookie'];
    const cookieHeader = Array.isArray(setCookie) ? setCookie[0].split(';')[0] : String(setCookie).split(';')[0];

    const staleWebPull = await app.inject({
      method: 'GET',
      url: `/api/web/sync/pull?since=${preMigrationSeq}`,
      headers: { cookie: cookieHeader }
    });
    assert.equal(staleWebPull.statusCode, 200);
    const staleWebBody = staleWebPull.json();
    assert.equal(staleWebBody.fullSnapshot, false);
    assert.equal(staleWebBody.latestSeq, badSeq);

    // Now run audit & repair
    const audit = auditMalformedChangeLogEntities(app.db);
    assert.equal(audit.malformedCount, 1);
    assert.equal(audit.minSeq, badSeq);
    assert.equal(audit.maxSeq, badSeq);
    assert.equal(audit.validWrappedPayloadCount, 1);

    const repair1 = repairMalformedChangeLogEntities(app.db, { now: nowFixed });
    assert.equal(repair1.repairedCount, 1);
    assert.equal(repair1.financialDeltaVND, 0);
    assert.equal(repair1.minutesDelta, 0);

    // Verify exact seq, revision, payload, device_id preserved
    const repairedRow = app.db.prepare('SELECT seq, entity, entity_id, revision, device_id, created_at FROM change_log WHERE seq = ?').get(badSeq);
    assert.equal(repairedRow.entity, 'session');
    assert.equal(repairedRow.entity_id, sGood);
    assert.equal(repairedRow.revision, 2);
    assert.equal(repairedRow.device_id, 'system-historical-shift-migration');

    // Idempotent second run changes 0 rows
    const repair2 = repairMalformedChangeLogEntities(app.db, { now: nowFixed });
    assert.equal(repair2.repairedCount, 0);
    assert.equal(repair2.alreadyClean, true);

    // Already-open Web tab at cursor == badSeq gets authoritative fullSnapshot: true + syncEpoch;
    // echoing syncEpoch returns immediately to incremental sync even when latestSeq === badSeq!
    const webReconcilePull = await app.inject({
      method: 'GET',
      url: `/api/web/sync/pull?since=${badSeq}&epoch=`,
      headers: { cookie: cookieHeader }
    });
    assert.equal(webReconcilePull.statusCode, 200);
    const webReconcileBody = webReconcilePull.json();
    assert.equal(webReconcileBody.fullSnapshot, true);
    assert.ok(typeof webReconcileBody.syncEpoch === 'string' && webReconcileBody.syncEpoch.startsWith('repair:'));
    assert.equal(webReconcileBody.snapshot.sessions.find((s) => s.id === sGood)?.shift, 'morning');

    const webNextPull = await app.inject({
      method: 'GET',
      url: `/api/web/sync/pull?since=${webReconcileBody.latestSeq}&epoch=${encodeURIComponent(webReconcileBody.syncEpoch)}`,
      headers: { cookie: cookieHeader }
    });
    assert.equal(webNextPull.statusCode, 200);
    assert.equal(webNextPull.json().fullSnapshot, false);

    // Native /api/v1/sync/pull from unchanged preMigrationSeq remains strictly incremental with canonical 'session'!
    const nativePull = pullSince(app.db, preMigrationSeq, { now: nowFixed });
    assert.equal(nativePull.fullSnapshot, false);
    assert.equal(nativePull.changes.length, 1);
    assert.equal(nativePull.changes[0].seq, badSeq);
    assert.equal(nativePull.changes[0].entity, 'session');

    // Owner-authorized afternoon classification of 1581B9B3 (17:15-18:15, 60 min, no restrictive bounds, idempotent)
    const seqBefore1581 = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const cls1 = classifyAuthorizedHistoricalSession(app.db, { now: nowFixed });
    assert.equal(cls1.updated, true);
    assert.equal(cls1.sessionId, s1581);
    assert.equal(cls1.revision, 3);
    assert.equal(cls1.shift, 'afternoon');
    assert.equal(cls1.startMinute, 1035);
    assert.equal(cls1.endMinute, 1095);
    assert.equal(cls1.durationMinutes, 60);
    assert.equal(cls1.shiftWindowStartMinute, null);
    assert.equal(cls1.shiftWindowEndMinute, null);
    assert.equal(cls1.financialDeltaVND, 0);
    assert.equal(cls1.minutesDelta, 0);

    const pull1581 = pullSince(app.db, seqBefore1581, { now: nowFixed });
    assert.equal(pull1581.changes.length, 1);
    assert.equal(pull1581.changes[0].entity, 'session');
    assert.equal(pull1581.changes[0].payload.session.shift, 'afternoon');
    assert.equal(pull1581.changes[0].payload.session.shiftWindowStartMinute, undefined);

    // Idempotent second run changes 0 rows and emits 0 change_log entries
    const seqAfter1581 = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;
    const cls2 = classifyAuthorizedHistoricalSession(app.db, { now: nowFixed });
    assert.equal(cls2.updated, false);
    assert.equal(cls2.alreadyClassified, true);
    assert.equal(app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s, seqAfter1581);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('v2.12.5 — Stateless Web Sync Recovery over real HTTP: Case A (Lost Response), Case B (Two Shared-Cookie Tabs), Case C (All Cursor/Epoch Boundaries)', async () => {
  const {
    repairMalformedChangeLogEntities,
    classifyAuthorizedHistoricalSession
  } = await import('../src/migrations/repairSyncChangeLogAndClassify1581.mjs');
  const { appendCanonicalChangeLog } = await import('../src/sync.mjs');
  const { hashWebPasscode } = await import('../src/webAuth.mjs');

  const id = () => crypto.randomUUID().toUpperCase();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'il-v2125-http-'));
  const dbPath = path.join(dir, 'test.db');
  const nowFixed = new Date('2027-01-02T09:15:00.000Z');
  const nowIso = nowFixed.toISOString();
  const passcode = '56781234';
  const app = buildApp({
    dbPath,
    nowProvider: () => nowFixed,
    webPasscodeHash: hashWebPasscode(passcode),
    forceSecureCookie: false
  });

  try {
    const siteId = id();
    const wId = id();
    const eqId = id();
    const sHist = id();
    const s1581 = '1581B9B3-A816-4A31-9107-BF1AC9179D50';

    applyPushOperations(app.db, 'seed-v2125', [
      {
        operationId: id(), entity: 'workSite', entityId: siteId, baseRevision: 0,
        payload: { workSite: { id: siteId, name: 'Hưng Yên', normalizedName: 'hung yen', isActive: true, isLegacyDefault: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
      },
      {
        operationId: id(), entity: 'worker', entityId: wId, baseRevision: 0,
        payload: { worker: { id: wId, fullName: 'Nguyễn Văn HTTP', birthYear: 1984, cccd: null, siteId, notes: '', isActive: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
      },
      {
        operationId: id(), entity: 'equipment', entityId: eqId, baseRevision: 0,
        payload: { equipment: { id: eqId, code: 'IL12', siteId, isActive: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
      }
    ], { now: nowFixed });

    for (const [sid, sm, em, rev] of [[sHist, 420, 660, 1], [s1581, 1035, 1095, 2]]) {
      const rec = {
        id: sid, workerId: wId, workDate: '2026-12-28', startMinute: sm, endMinute: em,
        state: 'completed', equipmentId: eqId, siteId, notes: '', source: 'ios_app',
        revision: rev, createdAt: '2026-12-28T10:00:00.000Z', updatedAt: '2026-12-28T10:00:00.000Z'
      };
      app.db.prepare('INSERT INTO attendance_sessions (id, worker_id, work_date, state, equipment_id, site_id, revision, deleted_at, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?)')
        .run(sid, wId, rec.workDate, 'completed', eqId, siteId, rev, nowIso, JSON.stringify(rec));
      appendCanonicalChangeLog(app.db, { entity: 'session', entityId: sid, revision: rev, payload: { session: rec }, deviceId: 'seed-v2125', createdAt: nowIso });
    }

    const preMalformedSeq = app.db.prepare('SELECT MAX(seq) AS s FROM change_log').get().s;

    // Defective Build 60 migration row
    const sHistUpdated = {
      ...JSON.parse(app.db.prepare('SELECT payload_json FROM attendance_sessions WHERE id = ?').get(sHist).payload_json),
      shift: 'morning', revision: 2, updatedAt: nowIso
    };
    app.db.prepare('UPDATE attendance_sessions SET revision = 2, updated_at = ?, payload_json = ? WHERE id = ?')
      .run(nowIso, JSON.stringify(sHistUpdated), sHist);
    const badSeq = Number(
      app.db.prepare("INSERT INTO change_log (entity, entity_id, revision, payload_json, device_id, created_at) VALUES ('attendance_session', ?, 2, ?, 'system-historical-shift-migration', ?)")
        .run(sHist, JSON.stringify({ session: sHistUpdated }), nowIso).lastInsertRowid
    );

    // Subsequent worker edit before repair (reconcileThroughSeq = postEditSeq > badSeq)
    const editRes = applyPushOperations(app.db, 'web-operator', [{
      operationId: id(), entity: 'worker', entityId: wId, baseRevision: 1,
      payload: { worker: { id: wId, fullName: 'Nguyễn Văn HTTP', birthYear: 1984, cccd: '001084001234', siteId, notes: '', isActive: true, revision: 1, createdAt: nowIso, updatedAt: nowIso } }
    }], { now: nowFixed });
    assert.equal(editRes.results[0].status, 'applied');
    const boundarySeq = editRes.latestSeq;

    // Repair change_log + classify 1581B9B3 (mirroring live production state: latestSeq = boundarySeq + 1)
    const repair = repairMalformedChangeLogEntities(app.db, { now: nowFixed });
    assert.equal(repair.repairedCount, 1);
    const cls = classifyAuthorizedHistoricalSession(app.db, { now: nowFixed });
    assert.equal(cls.updated, true);
    const postRepairLatestSeq = cls.changeLogSeq;
    assert.ok(postRepairLatestSeq > boundarySeq);

    const baseUrl = await app.listen({ host: '127.0.0.1', port: 0 });
    const loginResp = await fetch(`${baseUrl}/api/web/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ passcode })
    });
    assert.equal(loginResp.status, 200);
    const sharedCookie = loginResp.headers.get('set-cookie').split(';')[0];

    const pullHttp = async (query) => {
      const resp = await fetch(`${baseUrl}/api/web/sync/pull?${query}`, { headers: { Cookie: sharedCookie } });
      assert.equal(resp.status, 200);
      return resp.json();
    };

    // CASE A — Lost reconciliation response (BOTH pre-hotfix & v2.12.5 clients!)
    // Pre-hotfix tab (no epoch param) at stale cursor `badSeq`: attempt 1 dropped -> attempt 2 STILL fullSnapshot!
    const preHotfixDrop1 = await pullHttp(`since=${badSeq}`);
    assert.equal(preHotfixDrop1.fullSnapshot, true);
    const preHotfixRetry2 = await pullHttp(`since=${badSeq}`);
    assert.equal(preHotfixRetry2.fullSnapshot, true);
    assert.equal(preHotfixRetry2.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    assert.equal(preHotfixRetry2.snapshot.sessions.find((s) => s.id === s1581)?.shift, 'afternoon');
    // v2.12.6 P1-1 closure: legacy tab (omitting `epoch`) at `postRepairLatestSeq` (beyond reconcileThroughSeq)
    // STILL receives authoritative fullSnapshot rather than silently operating with stale historical shifts!
    const preHotfixBeyond3 = await pullHttp(`since=${preHotfixRetry2.latestSeq}`);
    assert.equal(preHotfixBeyond3.fullSnapshot, true);
    assert.equal(preHotfixBeyond3.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    assert.equal(preHotfixBeyond3.snapshot.sessions.find((s) => s.id === s1581)?.shift, 'afternoon');

    // v2.12.5 tab (explicit epoch param) at cursor `postRepairLatestSeq` (EVEN BEYOND reconcileThroughSeq!):
    // Missing/stale epoch -> attempt 1 dropped -> attempt 2 STILL fullSnapshot!
    const v2125Drop1 = await pullHttp(`since=${postRepairLatestSeq}&epoch=`);
    assert.equal(v2125Drop1.fullSnapshot, true);
    assert.ok(v2125Drop1.syncEpoch);
    const v2125Retry2 = await pullHttp(`since=${postRepairLatestSeq}&epoch=`);
    assert.equal(v2125Retry2.fullSnapshot, true);
    assert.equal(v2125Retry2.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    // Once applied, echoing syncEpoch returns immediately to incremental!
    const v2125Next3 = await pullHttp(`since=${v2125Retry2.latestSeq}&epoch=${encodeURIComponent(v2125Retry2.syncEpoch)}`);
    assert.equal(v2125Next3.fullSnapshot, false);

    // CASE B — Two independent tabs sharing the SAME cookie (both pre-hotfix AND modern!)
    // Tab A reconciles first; Tab B (same sharedCookie!) MUST still independently receive fullSnapshot!
    const tabA = await pullHttp(`since=${badSeq}`);
    assert.equal(tabA.fullSnapshot, true);
    const tabB = await pullHttp(`since=${boundarySeq}`);
    assert.equal(tabB.fullSnapshot, true);
    assert.equal(tabB.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    assert.equal(tabB.snapshot.sessions.find((s) => s.id === s1581)?.shift, 'afternoon');
    // Modern tabs echoing syncEpoch return immediately to incremental after applying;
    // legacy tabs omitting epoch remain safely served authoritative snapshots beyond boundary.
    assert.equal((await pullHttp(`since=${tabA.latestSeq}&epoch=${encodeURIComponent(tabA.syncEpoch)}`)).fullSnapshot, false);
    assert.equal((await pullHttp(`since=${tabB.latestSeq}&epoch=${encodeURIComponent(tabB.syncEpoch)}`)).fullSnapshot, false);
    assert.equal((await pullHttp(`since=${tabA.latestSeq}`)).fullSnapshot, true);
    assert.equal((await pullHttp(`since=${tabB.latestSeq}`)).fullSnapshot, true);

    // CASE C — Boundary conditions (both legacy WITHOUT epoch AND modern WITH epoch):
    // 1. Cursor BEFORE malformed range (preMalformedSeq) receives canonical incremental changes (no unnecessary fullSnapshot)
    const legacyBeforeRange = await pullHttp(`since=${preMalformedSeq}`);
    assert.equal(legacyBeforeRange.fullSnapshot, false);
    assert.ok(legacyBeforeRange.changes.some((c) => c.entity === 'session' && c.entityId === sHist && c.payload?.session?.shift === 'morning'));
    const beforeRange = await pullHttp(`since=${preMalformedSeq}&epoch=`);
    assert.equal(beforeRange.fullSnapshot, false);
    assert.ok(beforeRange.changes.some((c) => c.entity === 'session' && c.entityId === sHist && c.payload?.session?.shift === 'morning'));
    assert.ok(beforeRange.syncEpoch);
    // 2. Cursor AT previous boundary (`boundarySeq`) without epoch -> fullSnapshot
    assert.equal((await pullHttp(`since=${boundarySeq}`)).fullSnapshot, true);
    assert.equal((await pullHttp(`since=${boundarySeq}&epoch=stale-epoch`)).fullSnapshot, true);
    // 3. Subsequent legitimate production change AFTER recovery:
    const postLegit = applyPushOperations(app.db, 'web-operator', [{
      operationId: id(), entity: 'worker', entityId: wId, baseRevision: 2,
      payload: { worker: { id: wId, fullName: 'Nguyễn Văn HTTP Updated', birthYear: 1984, cccd: '001084001234', siteId, notes: '', isActive: true, revision: 2, createdAt: nowIso, updatedAt: nowIso } }
    }], { now: nowFixed });
    assert.equal(postLegit.results[0].status, 'applied');
    // Reconciled modern tab receives only the new worker edit incrementally
    const incAfterLegit = await pullHttp(`since=${postRepairLatestSeq}&epoch=${encodeURIComponent(v2125Retry2.syncEpoch)}`);
    assert.equal(incAfterLegit.fullSnapshot, false);
    assert.equal(incAfterLegit.changes.length, 1);
    assert.equal(incAfterLegit.changes[0].entity, 'worker');
    // Unreconciled modern tab AND legacy tab (NO epoch param!) at the NEW HIGHER cursor (`postLegit.latestSeq`)
    // BOTH receive full authoritative corrected dataset (repaired sHist + 1581B9B3 + updated worker)!
    const modernBeyondCheck = await pullHttp(`since=${postLegit.latestSeq}&epoch=`);
    assert.equal(modernBeyondCheck.fullSnapshot, true);
    assert.equal(modernBeyondCheck.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    const legacyBeyondAfterLegit = await pullHttp(`since=${postLegit.latestSeq}`);
    assert.equal(legacyBeyondAfterLegit.fullSnapshot, true);
    assert.equal(legacyBeyondAfterLegit.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    assert.equal(legacyBeyondAfterLegit.snapshot.sessions.find((s) => s.id === s1581)?.shift, 'afternoon');
    assert.equal(legacyBeyondAfterLegit.snapshot.workers.find((w) => w.id === wId)?.fullName, 'Nguyễn Văn HTTP Updated');
    // Interrupted retry & second shared-cookie legacy tab beyond boundary BOTH recover independently!
    const legacyBeyondRetry = await pullHttp(`since=${postLegit.latestSeq}`);
    assert.equal(legacyBeyondRetry.fullSnapshot, true);
    assert.equal(legacyBeyondRetry.snapshot.sessions.find((s) => s.id === sHist)?.shift, 'morning');
    // 4. Legitimately new Web session (`since=0`) receives full snapshot + syncEpoch, then incremental
    const freshTab = await pullHttp('since=0&epoch=');
    assert.equal(freshTab.fullSnapshot, true);
    assert.ok(freshTab.syncEpoch);
    const freshTabNext = await pullHttp(`since=${freshTab.latestSeq}&epoch=${encodeURIComponent(freshTab.syncEpoch)}`);
    assert.equal(freshTabNext.fullSnapshot, false);
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
