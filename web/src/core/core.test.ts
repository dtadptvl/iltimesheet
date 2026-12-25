import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { dailyWageVND, hourlyRateVND } from './payroll.ts';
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
import { buildQuickTextSaveOps, buildRecordSessionOps, DomainValidationError } from './operations.ts';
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
