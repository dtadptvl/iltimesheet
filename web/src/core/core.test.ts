import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { dailySiteSummaryForWorker, dailyWageVND, hourlyRateVND, weeklyPayrollForWorker } from './payroll.ts';
import {
  formatDurationShortVietnamese,
  suggestedRoundedEndMinute,
  suggestedRoundedStartMinute,
  parseQuickSessionsText
} from './time.ts';
import {
  compareEquipmentCodes,
  compareWorkers,
  maskCCCD,
  parseWorkerIdentifier,
  workerDisplayName
} from './vietnamese.ts';
import {
  buildCreateWorkerOps,
  buildFindOrCreateEquipmentOps,
  buildQuickTextSaveOps,
  buildRecordSessionOps,
  buildTransferEquipmentSiteOps,
  buildTransferWorkerSiteOps,
  DomainValidationError
} from './operations.ts';
import type { AppDataset, Worker } from './types.ts';

test('Web TypeScript payroll matches shared backend/iOS payroll_fixtures.json', () => {
  const fixturePath = path.resolve(import.meta.dirname, '../../../backend/shared/payroll_fixtures.json');
  const fixtures = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
  for (const c of fixtures.dailyCases) {
    assert.equal(dailyWageVND(c.minutes, fixtures.rule), c.expectedWageVND, c.label);
    assert.equal(hourlyRateVND(c.minutes, fixtures.rule), c.expectedRateVND, c.label);
  }
});

test('Worker-friendly rounding and compact Vietnamese duration formatting match iOS rules', () => {
  assert.equal(suggestedRoundedStartMinute(7 * 60 + 38), 7 * 60 + 30);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 14), 13 * 60);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 59), 13 * 60 + 45);

  assert.equal(suggestedRoundedEndMinute(11 * 60 + 26), 11 * 60 + 30);
  assert.equal(suggestedRoundedEndMinute(16 * 60 + 42), 16 * 60 + 45);
  assert.equal(suggestedRoundedEndMinute(16 * 60 + 45), 17 * 60);
  assert.equal(suggestedRoundedEndMinute(16 * 60 + 53), 17 * 60);
  assert.equal(suggestedRoundedEndMinute(17 * 60), 17 * 60);

  assert.equal(formatDurationShortVietnamese(30), '0.5h');
  assert.equal(formatDurationShortVietnamese(90), '1.5h');
  assert.equal(formatDurationShortVietnamese(130), '2h10p');
  assert.equal(formatDurationShortVietnamese(480), '8h');
  assert.equal(formatDurationShortVietnamese(510), '8.5h');
});

test('Vietnamese given-name-first sorting, natural equipment sorting, and Năm sinh / CCCD parsing + masking', () => {
  const makeW = (id: string, fullName: string, birthYear: number | null, cccd: string | null = null): Worker => ({
    id,
    fullName,
    birthYear,
    cccd,
    notes: '',
    isActive: true,
    createdAt: '2026-12-25T00:00:00Z',
    updatedAt: '2026-12-25T00:00:00Z',
    revision: 1
  });

  const sorted = [
    makeW('3', 'Lê Văn Dũng', 1985),
    makeW('1', 'Bùi Văn An', 1982),
    makeW('2', 'Trần Thị Bình', 1988)
  ].sort(compareWorkers);
  assert.deepEqual(sorted.map((w) => w.fullName), ['Bùi Văn An', 'Trần Thị Bình', 'Lê Văn Dũng']);

  const eqs = ['IL148', 'IL43', 'IL04', 'IL116', 'IL09', 'IL13'].sort(compareEquipmentCodes);
  assert.deepEqual(eqs, ['IL04', 'IL09', 'IL13', 'IL43', 'IL116', 'IL148']);

  assert.deepEqual(parseWorkerIdentifier(''), { ok: true, value: { kind: 'empty' } });
  assert.deepEqual(parseWorkerIdentifier('1992'), { ok: true, value: { kind: 'birthYear', birthYear: 1992 } });
  assert.deepEqual(parseWorkerIdentifier('001092012345'), { ok: true, value: { kind: 'cccd', cccd: '001092012345' } });
  assert.equal(parseWorkerIdentifier('12345').ok, false);
  assert.equal(parseWorkerIdentifier('00109201234a').ok, false);

  assert.equal(maskCCCD('001092012345'), '••••••••2345');
  assert.equal(workerDisplayName(makeW('9', 'Lê Văn An', null, '001092012345')), 'Lê Văn An · CCCD ••••••••2345');
  assert.equal(workerDisplayName(makeW('10', 'Lê Văn An', 1992, null)), 'Lê Văn An · 1992');
});

test('Quick-text parser & Build 17 stale revision guard protect against silent overwrite', () => {
  const parsed = parseQuickSessionsText('7h30-11h30\n13h-');
  assert.equal(parsed.errors.length, 0);
  assert.equal(parsed.tokens.length, 2);
  assert.equal(parsed.tokens[0].startMinute, 450);
  assert.equal(parsed.tokens[0].endMinute, 690);
  assert.equal(parsed.tokens[1].startMinute, 780);
  assert.equal(parsed.tokens[1].endMinute, null);

  const ds: AppDataset = {
    workers: [],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [
      {
        id: 'S1',
        workerId: 'W1',
        workDate: '2026-12-24',
        startMinute: 450,
        endMinute: 690,
        state: 'completed',
        equipmentId: 'EQ1',
        siteId: 'SITE1',
        notes: '',
        source: 'ios_app',
        createdAt: '2026-12-24T00:00:00Z',
        updatedAt: '2026-12-24T00:00:00Z',
        revision: 2
      }
    ],
    payments: [],
    payrollRules: [],
    latestSeq: 5
  };

  assert.throws(
    () =>
      buildQuickTextSaveOps(ds, {
        workerId: 'W1',
        workDate: '2026-12-24',
        text: '7h30-11h00',
        defaultEquipmentId: 'EQ1',
        defaultSiteId: 'SITE1',
        expectedBaselineRevisions: { S1: 1 } // stale!
      }),
    (err: unknown) => err instanceof DomainValidationError && err.code === 'stale_quick_text'
  );

  // Verify web-created attendance uses iOS-compatible wire source 'server' (never 'web_app')
  const recOps = buildRecordSessionOps(ds, {
    workerId: 'W2',
    workDate: '2026-12-24',
    startMinute: 450,
    endMinute: 690,
    equipmentId: 'EQ1',
    siteId: 'SITE1'
  });
  const sessPayload = recOps.find((o) => o.entity === 'session')?.payload as { session?: { source?: string } } | undefined;
  assert.equal(sessPayload?.session?.source, 'server');
});

test('Build 20: Web Site ownership, cross-Site uniqueness, active transfer rejection & cross-Site daily/weekly payroll reconciliation', () => {
  const ds: AppDataset = {
    sites: [
      { id: 'SITE-A', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '2026-12-25T00:00:00Z', updatedAt: '2026-12-25T00:00:00Z', revision: 1 },
      { id: 'SITE-B', name: 'Đông Anh', normalizedName: 'dong anh', isActive: true, createdAt: '2026-12-25T00:00:00Z', updatedAt: '2026-12-25T00:00:00Z', revision: 1 }
    ],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: '001090000123', siteId: 'SITE-A', notes: '', isActive: true, createdAt: '2026-12-25T00:00:00Z', updatedAt: '2026-12-25T00:00:00Z', revision: 1 }
    ],
    equipment: [
      { id: 'EQ1', code: 'IL04', normalizedCode: 'IL04', siteId: 'SITE-A', notes: '', isActive: true, createdAt: '2026-12-25T00:00:00Z', updatedAt: '2026-12-25T00:00:00Z', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      { id: 'S-ACT', workerId: 'W1', workDate: '2026-12-25', startMinute: 450, endMinute: null, state: 'active', equipmentId: 'EQ1', siteId: 'SITE-A', notes: '', source: 'server', createdAt: '2026-12-25T00:30:00Z', updatedAt: '2026-12-25T00:30:00Z', revision: 1 }
    ],
    payments: [],
    payrollRules: [],
    latestSeq: 1
  };

  // Duplicate CCCD & duplicate equipment code across Sites throw transfer-hint errors
  assert.throws(
    () => buildCreateWorkerOps(ds, { fullName: 'Trùng CCCD', identifierText: '001090000123', siteId: 'SITE-B' }),
    (err: unknown) => err instanceof DomainValidationError && err.code === 'worker_in_other_site'
  );
  assert.throws(
    () => buildFindOrCreateEquipmentOps(ds, 'il04', 'SITE-B'),
    (err: unknown) => err instanceof DomainValidationError && err.code === 'equipment_in_other_site'
  );

  // Active worker & equipment transfers rejected
  assert.throws(() => buildTransferWorkerSiteOps(ds, ds.workers[0], 'SITE-B'), DomainValidationError);
  assert.throws(() => buildTransferEquipmentSiteOps(ds, ds.equipment[0], 'SITE-B'), DomainValidationError);

  // Complete morning 4h at Site A + add 4h afternoon at Site B -> transfer succeeds & combined 8h = 240,000 VND (120k + 120k)
  ds.sessions[0] = { ...ds.sessions[0], endMinute: 690, state: 'completed' };
  const wTransferOps = buildTransferWorkerSiteOps(ds, ds.workers[0], 'SITE-B');
  const eqTransferOps = buildTransferEquipmentSiteOps(ds, ds.equipment[0], 'SITE-B');
  assert.equal(wTransferOps.length, 1);
  assert.equal(eqTransferOps.length, 1);

  ds.sessions.push({
    id: 'S-PM', workerId: 'W1', workDate: '2026-12-25', startMinute: 780, endMinute: 1020, state: 'completed',
    equipmentId: 'EQ1', siteId: 'SITE-B', notes: '', source: 'server', createdAt: '2026-12-25T06:00:00Z', updatedAt: '2026-12-25T10:00:00Z', revision: 1
  });
  ds.payments.push({
    id: 'PAY1', workerId: 'W1', weekStart: '2026-12-21', amountVND: 150000, paidAt: '2026-12-25T11:00:00Z',
    note: 'Ứng', idempotencyKey: 'PAY1', isVoided: false, updatedAt: '2026-12-25T11:00:00Z', revision: 1
  });

  const dayA = dailySiteSummaryForWorker('W1', '2026-12-25', 'SITE-A', 'SITE-A', ds.sessions, ds.payrollRules);
  const dayB = dailySiteSummaryForWorker('W1', '2026-12-25', 'SITE-B', 'SITE-A', ds.sessions, ds.payrollRules);
  assert.equal(dayA.dailyWageVND, 120000);
  assert.equal(dayB.dailyWageVND, 120000);

  const wpA = weeklyPayrollForWorker(ds.workers[0], '2026-12-21', ds.sessions, ds.payments, ds.payrollRules, 'SITE-A', 'SITE-A');
  const wpB = weeklyPayrollForWorker(ds.workers[0], '2026-12-21', ds.sessions, ds.payments, ds.payrollRules, 'SITE-B', 'SITE-A');
  assert.equal(wpA.scopedWageVND, 120000);
  assert.equal(wpB.scopedWageVND, 120000);
  assert.equal(wpA.totalWageVND, 240000);
  assert.equal(wpA.totalPaidVND, 150000);
  assert.equal(wpA.outstandingVND, 90000);
  assert.equal(wpB.outstandingVND, 90000);
  assert.equal(wpA.isMultiSiteWeek, true);
});
