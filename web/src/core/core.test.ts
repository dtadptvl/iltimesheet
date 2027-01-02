import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { applyPullToDataset, hasUnrecognizedPullEntity, WebSyncTabController } from './api.ts';
import type { SyncPullResponse } from './types.ts';
import {
  computeLiveDailyEstimate,
  dailySiteSummaryForWorker,
  dailyWageVND,
  hourlyRateVND,
  partitionAttendanceRows,
  sessionCompletedMinutes,
  weeklyPayrollForWorker,
  computeOldestDayFirstAllocations,
  V1_PAYROLL_RULE,
  V2_PAYROLL_RULE,
  ruleForDate
} from './payroll.ts';
import {
  addDaysISO,
  cycleDaysISO,
  cycleEndISO,
  defaultPayrollCycleStartISO,
  formatClockVietnamese,
  formatDurationHMM,
  formatDurationHMMParts,
  formatDurationShortVietnamese,
  formatLiveElapsed,
  formatSessionsForQuickEditing,
  formatWallClockRangeVietnamese,
  formatWallClockVietnamese,
  liveElapsedMinutes,
  maxAuthorizedEndMinute,
  nowMinuteOfDayVN,
  safeSuggestedCheckoutMinute,
  suggestedCheckoutMinute,
  suggestedPaydayISO,
  suggestedRoundedEndMinute,
  suggestedRoundedStartMinute,
  parseQuickSessionsText,
  todayVN
} from './time.ts';
import {
  CHECKOUT_SORT_STORAGE_KEY,
  checkOutSearchPlaceholder,
  compareEquipmentCodes,
  compareWorkers,
  filterCheckOutItems,
  loadCheckOutSortOption,
  maskCCCD,
  parseWorkerIdentifier,
  saveCheckOutSortOption,
  sortCheckOutItems,
  workerDisplayIdentifier,
  workerDisplayName,
  workerPayrollDisplayName
} from './vietnamese.ts';
import {
  buildEffectiveDraftEquipmentMap,
  evaluateSmartEquipmentPicker,
  extractSiteEquipmentPrefixes,
  resolveDraftWorkerEquipmentPickerContext,
  resolveEquipmentPickerContext,
  validateNewEquipmentCode
} from './equipmentSuggestions.ts';
import {
  applyWebDraftRevalidation,
  clearWebCheckInDraft,
  countUnownedLegacyDrafts,
  countUnresolvedDraftsAcrossSites,
  emptyNestedEquipmentDraft,
  emptyNestedNewWorkerDraft,
  hasMeaningfulWebDraftChanges,
  hasUnresolvedWebOperations,
  legacyCheckInDraftStorageKey,
  loadWebCheckInDraft,
  restoreAndReconcileVaultedUnresolvedOps,
  revalidateWebCheckInDraft,
  saveWebCheckInDraft,
  unresolvedVaultStorageKey,
  vaultUnresolvedWebOperationsOnLogout,
  checkInDraftStorageKey,
  webDraftContentFingerprint,
  type DraftStorageAdapter,
  type WebCheckInDraft
} from './checkInDraft.ts';
import {
  acknowledgeWebCheckOutMaterialChanges,
  applyWebCheckOutDraftRevalidation,
  buildWebCheckOutSessionContext,
  checkOutDraftStorageKey,
  clearWebCheckOutDraft,
  detectWebCheckOutSessionContextMismatch,
  discardOrdinaryWebCheckOutWork,
  loadWebCheckOutDraft,
  restoreAndReconcileVaultedCheckOutOps,
  revalidateWebCheckOutDraft,
  saveWebCheckOutDraft,
  unresolvedCheckOutVaultStorageKey,
  vaultUnresolvedWebCheckOutOperationsOnLogout,
  webCheckOutDraftContentFingerprint,
  type WebCheckOutDraft
} from './checkoutDraft.ts';
import {
  buildArchiveSiteOps,
  buildBulkPayGroups,
  buildCancelScheduledCheckoutOps,
  buildCheckInIntentFingerprint,
  buildCheckoutSessionOps,
  buildCreateSiteOps,
  buildCreateWorkerOps,
  buildUpdateWorkerOps,
  canonicalLegacyDefaultSiteId,
  findDefaultSiteId,
  isScheduledCheckoutTarget,
  buildDeleteEmptySiteOps,
  buildFindOrCreateEquipmentOps,
  buildQuickTextSaveOps,
  buildRecordPaymentOps,
  buildRecordSessionOps,
  buildRenameSiteOps,
  buildRestoreSiteOps,
  buildUpdateSessionOps,
  DomainValidationError,
  getSiteUsageStats,
  planBulkCheckInGroupRetry,
  planBulkCheckoutGroupRetry,
  reconcileBulkCheckInDraft,
  reconcileBulkCheckoutDraft,
  type UnresolvedCheckInGroup,
  type UnresolvedCheckoutGroup
} from './operations.ts';
import type { AppDataset, AttendanceSession, EquipmentAssignment, PaymentRecord, Worker, WorkSite } from './types.ts';

test('Web TypeScript payroll matches shared backend/iOS payroll_fixtures.json', () => {
  const fixturePath = path.resolve(import.meta.dirname, '../../../backend/shared/payroll_fixtures.json');
  const fixtures = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
  for (const c of fixtures.dailyCases) {
    assert.equal(dailyWageVND(c.minutes, fixtures.rule), c.expectedWageVND, c.label);
    assert.equal(hourlyRateVND(c.minutes, fixtures.rule), c.expectedRateVND, c.label);
  }
  for (const c of fixtures.v2DailyCases) {
    assert.equal(dailyWageVND(c.minutes, fixtures.v2Rule), c.expectedWageVND, `v2 ${c.label}`);
    assert.equal(hourlyRateVND(c.minutes, fixtures.v2Rule), c.expectedRateVND, `v2 ${c.label}`);
  }
});

test('Worker-friendly rounding and compact Vietnamese duration formatting match iOS rules', () => {
  assert.equal(suggestedRoundedStartMinute(7 * 60 + 38), 7 * 60 + 30);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 10), 13 * 60);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 14), 13 * 60 + 15);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 59), 14 * 60);
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 28), 23 * 60 + 30);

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
  // v2.12.7: Ordinary display hides CCCD (even masked); Payroll display retains masked CCCD
  assert.equal(workerDisplayName(makeW('9', 'Lê Văn An', null, '001092012345')), 'Lê Văn An');
  assert.equal(workerPayrollDisplayName(makeW('9', 'Lê Văn An', null, '001092012345')), 'Lê Văn An · CCCD ••••••••2345');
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
    startMinute: 420,
    endMinute: 660,
    shift: 'morning',
    equipmentId: 'EQ1',
    siteId: 'SITE1'
  });
  const sessPayload = recOps.find((o) => o.entity === 'session')?.payload as { session?: { source?: string } } | undefined;
  assert.equal(sessPayload?.session?.source, 'server');
});

test('Build 21 (v2.5.0): Web Independent Sites, Site-local uniqueness, independent payroll (4h+4h=200k) & live elapsed timer', () => {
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
    sessions: [],
    payments: [],
    payrollRules: [],
    latestSeq: 1
  };

  // Site-local uniqueness: identical CCCD & equipment code allowed independently in Site B, blocked in Site A!
  const createdB = buildCreateWorkerOps(ds, { fullName: 'Nguyễn Văn An', identifierText: '001090000123', siteId: 'SITE-B' });
  assert.notEqual(createdB.worker.id, 'W1');
  assert.equal(createdB.worker.siteId, 'SITE-B');
  ds.workers.push(createdB.worker);

  assert.throws(
    () => buildCreateWorkerOps(ds, { fullName: 'Trùng Site A', identifierText: '001090000123', siteId: 'SITE-A' }),
    DomainValidationError
  );

  const createdEqB = buildFindOrCreateEquipmentOps(ds, 'il04', 'SITE-B');
  assert.notEqual(createdEqB.equipment.id, 'EQ1');
  assert.equal(createdEqB.equipment.code, 'IL04');
  assert.equal(createdEqB.equipment.siteId, 'SITE-B');
  ds.equipment.push(createdEqB.equipment);

  // Independent Site Payroll: 4h Site A (100k) + 4h Site B (100k) = 200k combined (NOT 240k!)
  ds.sessions.push(
    {
      id: 'S-AM', workerId: 'W1', workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed',
      equipmentId: 'EQ1', siteId: 'SITE-A', notes: '', source: 'server', createdAt: '2026-12-25T00:30:00Z', updatedAt: '2026-12-25T04:30:00Z', revision: 1
    },
    {
      id: 'S-PM', workerId: createdB.worker.id, workDate: '2026-12-25', startMinute: 780, endMinute: 1020, state: 'completed',
      equipmentId: createdEqB.equipment.id, siteId: 'SITE-B', notes: '', source: 'server', createdAt: '2026-12-25T06:00:00Z', updatedAt: '2026-12-25T10:00:00Z', revision: 1
    }
  );
  ds.payments.push({
    id: 'PAY1', workerId: 'W1', weekStart: '2026-12-21', amountVND: 60000, paidAt: '2026-12-25T11:00:00Z',
    note: 'Ứng Site A', idempotencyKey: 'PAY1', isVoided: false, updatedAt: '2026-12-25T11:00:00Z', revision: 1
  });

  const dayA = dailySiteSummaryForWorker('W1', '2026-12-25', 'SITE-A', 'SITE-A', ds.sessions, ds.payrollRules);
  const dayB = dailySiteSummaryForWorker(createdB.worker.id, '2026-12-25', 'SITE-B', 'SITE-A', ds.sessions, ds.payrollRules);
  assert.equal(dayA.dailyWageVND, 100000);
  assert.equal(dayB.dailyWageVND, 100000);

  const wpA = weeklyPayrollForWorker(ds.workers[0], '2026-12-21', ds.sessions, ds.payments, ds.payrollRules, 'SITE-A', 'SITE-A');
  const wpB = weeklyPayrollForWorker(createdB.worker, '2026-12-21', ds.sessions, ds.payments, ds.payrollRules, 'SITE-B', 'SITE-A');
  assert.equal(wpA.totalWageVND, 100000);
  assert.equal(wpA.totalPaidVND, 60000);
  assert.equal(wpA.outstandingVND, 40000);
  assert.equal(wpB.totalWageVND, 100000);
  assert.equal(wpB.totalPaidVND, 0);
  assert.equal(wpB.outstandingVND, 100000);

  // Live elapsed & session row duration formatting (17h–20h • 3h, 17h • 1h, 17h15 • 45p, 3h05p)
  const now1005 = new Date('2026-12-26T03:05:00.000Z'); // 10:05 +07:00
  assert.equal(liveElapsedMinutes(420, '2026-12-26', now1005), 185);
  assert.equal(formatClockVietnamese(17 * 60), '17h');
  assert.equal(formatClockVietnamese(17 * 60 + 15), '17h15');
  assert.equal(formatLiveElapsed(180), '3h');
  assert.equal(formatLiveElapsed(185), '3h05p');
  assert.equal(formatLiveElapsed(60), '1h');
  assert.equal(formatLiveElapsed(45), '45p');
  assert.equal(formatLiveElapsed(0), '0p');
  assert.equal(sessionCompletedMinutes(ds.sessions[0]), 240);
  assert.equal(formatLiveElapsed(sessionCompletedMinutes(ds.sessions[0])), '4h');
  assert.equal(liveElapsedMinutes(720, '2026-12-26', now1005), 0);
});

test('v2.6.0 / v2.12.0: Historical 7-day cycle, 8-day transitional Dec 27–Jan 3 cycle, Monday–Sunday default cycle, 1,000 VND rounding & overlap-safe day allocations', () => {
  // Historical Dec 20–26 cycle remains 7 days untouched
  assert.equal(cycleEndISO('2026-12-20'), '2026-12-26');
  assert.equal(suggestedPaydayISO('2026-12-20'), '2026-12-27');

  // v2.12.0 one-time 8-day transitional cycle (Dec 27, 2026 – Jan 3, 2027, payday Jan 4, 2027)
  assert.equal(defaultPayrollCycleStartISO('2026-12-27'), '2026-12-27');
  assert.equal(defaultPayrollCycleStartISO('2026-12-28'), '2026-12-27');
  assert.equal(defaultPayrollCycleStartISO('2027-01-04'), '2026-12-27');
  assert.equal(cycleEndISO('2026-12-27'), '2027-01-03');
  assert.equal(suggestedPaydayISO('2026-12-27'), '2027-01-04');
  assert.equal(cycleDaysISO('2026-12-27').length, 8);
  assert.equal(cycleDaysISO('2026-12-23').length, 7);

  // Regular Monday–Sunday cycles starting Jan 4, 2027
  assert.equal(defaultPayrollCycleStartISO('2027-01-05'), '2027-01-04');
  assert.equal(defaultPayrollCycleStartISO('2027-01-11'), '2027-01-04');
  assert.equal(cycleEndISO('2027-01-04'), '2027-01-10');
  assert.equal(suggestedPaydayISO('2027-01-04'), '2027-01-11');

  // Universal 1,000 VND rounding (v2.7.5): applies before, on, and after 2026-12-20
  assert.equal(ruleForDate('2026-12-19', [V1_PAYROLL_RULE, V2_PAYROLL_RULE]).roundingStepVND, 1000);
  assert.equal(ruleForDate('2026-12-20', [V1_PAYROLL_RULE, V2_PAYROLL_RULE]).roundingStepVND, 1000);

  // Overlapping cycles: 20/12–26/12 vs 23/12–29/12
  const w: Worker = {
    id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1',
    notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1
  };
  const sessions = [
    { id: 'S1', workerId: 'W1', workDate: '2026-12-21', startMinute: 450, endMinute: 690, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server' as const, createdAt: '', updatedAt: '', revision: 1 }, // 4h = 100k
    { id: 'S2', workerId: 'W1', workDate: '2026-12-24', startMinute: 450, endMinute: 720, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server' as const, createdAt: '', updatedAt: '', revision: 1 }, // 4h30 = 113k
    { id: 'S3', workerId: 'W1', workDate: '2026-12-26', startMinute: 450, endMinute: 935, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server' as const, createdAt: '', updatedAt: '', revision: 1 }, // 8h05 = 243k
    { id: 'S4', workerId: 'W1', workDate: '2026-12-28', startMinute: 450, endMinute: 690, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server' as const, createdAt: '', updatedAt: '', revision: 1 }  // 4h = 100k
  ];
  const { allocations: alloc1 } = computeOldestDayFirstAllocations(
    'W1', '2026-12-20', 456000,
    sessions, [], [V1_PAYROLL_RULE, V2_PAYROLL_RULE], 'S1', 'S1'
  );
  assert.deepEqual(alloc1, [
    { workDate: '2026-12-21', amountVND: 100000 },
    { workDate: '2026-12-24', amountVND: 113000 },
    { workDate: '2026-12-26', amountVND: 243000 }
  ]);
  const payments = [{
    id: 'P1', workerId: 'W1', weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 456000,
    paidAt: '2026-12-27T02:00:00Z', note: '', idempotencyKey: 'P1', isVoided: false,
    allocations: alloc1, updatedAt: '2026-12-27T02:00:00Z', revision: 1
  }];
  const overlapPayroll = weeklyPayrollForWorker(w, '2026-12-23', sessions, payments, [V1_PAYROLL_RULE, V2_PAYROLL_RULE], 'S1', 'S1');
  assert.equal(overlapPayroll.totalWageVND, 456000);
  assert.equal(overlapPayroll.totalPaidVND, 356000);
  assert.equal(overlapPayroll.outstandingVND, 100000);
});

test('v2.6.1 Build 25: Web payment confirmation guards, stale balance rejection, bulk per-worker expectedOutstandingVND & conservative legacy overlap', () => {
  const ds: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1988, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Thị Bình', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [],
    equipmentAssignments: [],
    sessions: [
      { id: 'SE1', workerId: 'W1', workDate: '2026-12-23', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: null, siteId: 'S1', notes: '', source: 'server', createdAt: '', updatedAt: '', revision: 1 }, // 100k
      { id: 'SE2', workerId: 'W1', workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: null, siteId: 'S1', notes: '', source: 'server', createdAt: '', updatedAt: '', revision: 1 }, // 100k
      { id: 'SE3', workerId: 'W2', workDate: '2026-12-24', startMinute: 450, endMinute: 720, state: 'completed', equipmentId: null, siteId: 'S1', notes: '', source: 'server', createdAt: '', updatedAt: '', revision: 1 }  // 113k
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // Single payment always attaches expectedOutstandingVND & exact oldest-day-first allocations
  const ops1 = buildRecordPaymentOps({
    dataset: ds, workerId: 'W1', weekStart: '2026-12-20', amountVND: 50000, note: 'Ứng', siteId: 'S1', expectedOutstandingVND: 200000
  });
  const p1 = (ops1[0].payload as { payment: { expectedOutstandingVND?: number; allocations?: Array<{ workDate: string; amountVND: number }> } }).payment;
  assert.equal(p1.expectedOutstandingVND, 200000);
  assert.deepEqual(p1.allocations, [{ workDate: '2026-12-23', amountVND: 50000 }]);

  // Stale expectedOutstandingVND throws immediately before sync
  assert.throws(
    () => buildRecordPaymentOps({
      dataset: ds, workerId: 'W1', weekStart: '2026-12-20', amountVND: 100000, note: '', siteId: 'S1', expectedOutstandingVND: 150000
    }),
    DomainValidationError
  );

  // Bulk pay groups preserve per-worker expectedOutstandingVND & allocations
  const groups = buildBulkPayGroups({
    dataset: ds, weekStart: '2026-12-20', siteId: 'S1',
    entries: [
      { workerId: 'W1', workerName: 'Nguyễn Văn An', expectedOutstandingVND: 200000 },
      { workerId: 'W2', workerName: 'Trần Thị Bình', expectedOutstandingVND: 113000 }
    ]
  });
  assert.equal(groups.length, 2);
  const gp2 = (groups[1].operations[0].payload as { payment: { expectedOutstandingVND?: number; allocations?: Array<{ workDate: string; amountVND: number }> } }).payment;
  assert.equal(gp2.expectedOutstandingVND, 113000);
  assert.deepEqual(gp2.allocations, [{ workDate: '2026-12-24', amountVND: 113000 }]);

  // Conservative legacy unallocated payment across partial overlap prevents duplicate payment (150k legacy on 200k period overlapping 100k day -> attributes full 100k conservatively!)
  ds.payments.push({
    id: 'LEG-1', workerId: 'W1', weekStart: '2026-12-20', cycleEnd: '2026-12-26', amountVND: 150000,
    paidAt: '2026-12-26T00:00:00Z', note: 'Legacy', idempotencyKey: 'LEG-1', isVoided: false, allocations: null, updatedAt: '', revision: 1
  });
  const overlapLegacy = weeklyPayrollForWorker(ds.workers[0], '2026-12-24', ds.sessions, ds.payments, ds.payrollRules, 'S1', 'S1');
  assert.equal(overlapLegacy.totalWageVND, 100000);
  assert.equal(overlapLegacy.totalPaidVND, 100000);
  assert.equal(overlapLegacy.outstandingVND, 0);
});

test('v2.6.2 Build 26: Web live cumulative wage estimation matches all 7 examples, 7h59/8h/8h01 boundary & clamps invalid/future/historical timestamps', () => {
  const vnTime = (d: string, hh: string, mm: string) => new Date(`${d}T${hh}:${mm}:00+07:00`);
  const cases = [
    { completed: 0,   start: 8 * 60,  now: vnTime('2026-12-26', '12', '00'), mins: 240, wage: 100000, reached: false },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '15', '15'), mins: 375, wage: 157000, reached: false },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '16', '30'), mins: 450, wage: 188000, reached: false },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '16', '59'), mins: 479, wage: 200000, reached: false },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '17', '00'), mins: 480, wage: 240000, reached: true },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '17', '01'), mins: 481, wage: 241000, reached: true },
    { completed: 240, start: 13 * 60, now: vnTime('2026-12-26', '18', '00'), mins: 540, wage: 270000, reached: true }
  ];
  for (const c of cases) {
    const est = computeLiveDailyEstimate(c.completed, c.start, '2026-12-26', V2_PAYROLL_RULE, c.now);
    assert.equal(est.cumulativeMinutes, c.mins);
    assert.equal(est.estimatedWageVND, c.wage);
    assert.equal(est.reachedThreshold, c.reached);
  }
  // Future & invalid timestamps clamp safely to 0 active elapsed
  assert.equal(computeLiveDailyEstimate(240, 15 * 60, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '00')).activeElapsedMinutes, 0);
  assert.equal(computeLiveDailyEstimate(0, -5, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '00')).estimatedWageVND, 0);
  // Historical active session clamps at midnight of that calendar day (1440 - 780 = 660m)
  const hist = computeLiveDailyEstimate(0, 13 * 60, '2026-12-23', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '00'));
  assert.equal(hist.activeElapsedMinutes, 660);
  assert.equal(hist.estimatedWageVND, 330000);
});

test('v2.6.3 Build 27: Future-start override rules, 2h30p duration formatting & future-start wage progression', () => {
  const vnTime = (d: string, hh: string, mm: string) => new Date(`${d}T${hh}:${mm}:00+07:00`);
  // Consistent 2h30p formatting on attendance cards
  assert.equal(formatLiveElapsed(0), '0p');
  assert.equal(formatLiveElapsed(54), '54p');
  assert.equal(formatLiveElapsed(150), '2h30p');
  assert.equal(formatLiveElapsed(294), '4h54p');

  // Future-start progression examples (start = 14:00)
  assert.deepEqual(
    [
      computeLiveDailyEstimate(0, 14 * 60, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '13', '59')),
      computeLiveDailyEstimate(0, 14 * 60, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '00')),
      computeLiveDailyEstimate(0, 14 * 60, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '01')),
      computeLiveDailyEstimate(0, 14 * 60, '2026-12-26', V2_PAYROLL_RULE, vnTime('2026-12-26', '14', '30'))
    ].map((e) => [e.activeElapsedMinutes, e.estimatedWageVND]),
    [
      [0, 0],
      [0, 0],
      [1, 1000],
      [30, 13000]
    ]
  );

  // Operations validation for same-day future start & future dates
  const today = todayVN();
  const nowMin = nowMinuteOfDayVN();
  const futureStart = Math.min(1439, nowMin + 20);
  const tomorrow = addDaysISO(today, 1);
  const ds: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: [{ id: 'E1', code: 'IL75', normalizedCode: 'IL75', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipmentAssignments: [],
    sessions: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // Future calendar date ALWAYS throws even with allowFutureStartToday: true
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: tomorrow, startMinute: 480, endMinute: null, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true }),
    DomainValidationError
  );

  if (futureStart > nowMin) {
    // Unapproved same-day future start throws
    assert.throws(
      () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: today, startMinute: futureStart, endMinute: null, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: false }),
      DomainValidationError
    );
    // Future range WITH approval (v2.11.7) schedules an active session (NOT completed, zero premature wages)
    if (futureStart + 5 <= 1435) {
      const schedOps = buildRecordSessionOps(ds, { workerId: 'W1', workDate: today, startMinute: futureStart, endMinute: futureStart + 5, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true, allowLegacyUnclassified: true });
      const schedWire = (schedOps[0].payload as { session: { state: string; endMinute: number | null; scheduledEndMinute?: number | null; allowFutureStartToday?: boolean } }).session;
      assert.equal(schedWire.state, 'active');
      assert.equal(schedWire.endMinute, null);
      assert.equal(schedWire.scheduledEndMinute, futureStart + 5);
      assert.equal(schedWire.allowFutureStartToday, true);
    }
    // Missing equipment ALWAYS throws even with approval
    assert.throws(
      () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: today, startMinute: futureStart, endMinute: null, equipmentId: null, siteId: 'S1', allowFutureStartToday: true, allowLegacyUnclassified: true }),
      DomainValidationError
    );
    // Approved active future start succeeds & emits wire allowFutureStartToday: true
    const ops = buildRecordSessionOps(ds, { workerId: 'W1', workDate: today, startMinute: futureStart, endMinute: null, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true, allowLegacyUnclassified: true });
    assert.equal(ops.length, 2);
    const sessionWire = (ops[0].payload as { session: { allowFutureStartToday?: boolean; startMinute: number } }).session;
    assert.equal(sessionWire.startMinute, futureStart);
    assert.equal(sessionWire.allowFutureStartToday, true);
  }
});

test('v2.6.4 Build 28: Premature checkout hotfix — exact 6 boundary cases across checkout, edit & quick-text', () => {
  const vn = (hh: string, mm: string) => new Date(`2026-12-26T${hh}:${mm}:00+07:00`);
  const day = '2026-12-26';
  const start1350 = 13 * 60 + 50;
  const end1400 = 14 * 60;
  const end1415 = 14 * 60 + 15;

  const activeSession = {
    id: 'S-FUT',
    workerId: 'W1',
    workDate: day,
    startMinute: start1350,
    endMinute: null,
    state: 'active' as const,
    equipmentId: 'E1',
    siteId: 'S1',
    notes: '',
    source: 'server' as const,
    createdAt: vn('13', '46').toISOString(),
    updatedAt: vn('13', '46').toISOString(),
    revision: 1
  };
  const ds: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: [{ id: 'E1', code: 'IL75', normalizedCode: 'IL75', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipmentAssignments: [{ id: 'A1', equipmentId: 'E1', workerId: 'W1', workDate: day, sessionId: 'S-FUT', assignedAt: vn('13', '46').toISOString(), returnedAt: null, siteId: 'S1', notes: '', updatedAt: vn('13', '46').toISOString(), revision: 1 }],
    sessions: [activeSession],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // 1. 13:46 -> Premature immediate completion (<= now) MUST throw, while scheduling future checkout (14:00 > 13:50) keeps session active & custody intact!
  assert.throws(() => buildCheckoutSessionOps(ds, activeSession, 13 * 60 + 46, vn('13', '46')), DomainValidationError);
  const sched1346 = buildCheckoutSessionOps(ds, activeSession, end1400, vn('13', '46'));
  assert.equal(sched1346.length, 1);
  assert.equal((sched1346[0].payload as { session: { state: string; endMinute: number | null; scheduledEndMinute: number } }).session.state, 'active');
  assert.equal((sched1346[0].payload as { session: { endMinute: number | null } }).session.endMinute, null);
  assert.equal((sched1346[0].payload as { session: { scheduledEndMinute: number } }).session.scheduledEndMinute, end1400);

  const editSched1346 = buildUpdateSessionOps(ds, activeSession, { startMinute: start1350, endMinute: end1400, equipmentId: 'E1', siteId: 'S1', notes: '', allowFutureStartToday: true, now: vn('13', '46') });
  assert.equal((editSched1346[0].payload as { session: { state: string; endMinute: number | null; scheduledEndMinute: number } }).session.state, 'active');
  assert.equal((editSched1346[0].payload as { session: { scheduledEndMinute: number } }).session.scheduledEndMinute, end1400);

  const quickSched1346 = buildQuickTextSaveOps(ds, { workerId: 'W1', workDate: day, text: '13h50-14h', defaultEquipmentId: 'E1', defaultSiteId: 'S1', expectedBaselineRevisions: { 'S-FUT': 1 }, allowFutureStartToday: true, now: vn('13', '46') });
  assert.equal((quickSched1346[0].payload as { session: { state: string; endMinute: number | null; scheduledEndMinute: number } }).session.state, 'active');
  assert.equal((quickSched1346[0].payload as { session: { scheduledEndMinute: number } }).session.scheduledEndMinute, end1400);

  // 2. 13:49 -> Premature immediate completion STILL throws; future 14:00 schedules active session!
  assert.throws(() => buildCheckoutSessionOps(ds, activeSession, 13 * 60 + 49, vn('13', '49')), DomainValidationError);
  const sched1349 = buildCheckoutSessionOps(ds, activeSession, end1400, vn('13', '49'));
  assert.equal((sched1349[0].payload as { session: { state: string; scheduledEndMinute: number } }).session.state, 'active');

  // 3. 13:50 | 14:00 -> v2.11.0 Scheduled Checkout (`14:00 > 13:50`): stays active & keeps equipment occupied until 14:00!
  const ops1350 = buildCheckoutSessionOps(ds, activeSession, end1400, vn('13', '50'));
  assert.equal(ops1350.length, 1);
  const sched1350 = (ops1350[0].payload as { session: { state: string; endMinute: number | null; scheduledEndMinute: number | null } }).session;
  assert.equal(sched1350.state, 'active');
  assert.equal(sched1350.endMinute, null);
  assert.equal(sched1350.scheduledEndMinute, end1400);

  // 4. 13:51 | 13:51 -> Immediate checkout (`<= nowMin`), immediately releases equipment custody!
  const ops1351Immediate = buildCheckoutSessionOps(ds, activeSession, 13 * 60 + 51, vn('13', '51'));
  assert.equal(ops1351Immediate.length, 2);
  assert.equal((ops1351Immediate[0].payload as { session: { state: string; endMinute: number } }).session.state, 'completed');
  assert.ok((ops1351Immediate[1].payload as { equipmentAssignment: { returnedAt: string | null } }).equipmentAssignment.returnedAt);

  // 5. 13:51 | 13:50 -> REJECT (end <= start)
  assert.throws(() => buildCheckoutSessionOps(ds, activeSession, start1350, vn('13', '51')), DomainValidationError);

  // 6. 13:51 | 14:15 -> v2.11.0 Scheduled Checkout (upper-limit restriction removed, stays active until 14:15!)
  const ops1415 = buildCheckoutSessionOps(ds, activeSession, end1415, vn('13', '51'));
  assert.equal(ops1415.length, 1);
  assert.equal((ops1415[0].payload as { session: { state: string; scheduledEndMinute: number } }).session.state, 'active');
  assert.equal((ops1415[0].payload as { session: { scheduledEndMinute: number } }).session.scheduledEndMinute, end1415);
});

test('v2.7.0 Build 29: Web Site management lifecycle (create, rename preserving UUID, empty delete, reject non-empty/active, archive, restore & operational guards)', () => {
  const siteA = { id: 'SITE-A', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 };
  const siteEmpty = { id: 'SITE-E', name: 'Khu Trống', normalizedName: 'khu trong', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 };
  const siteHist = { id: 'SITE-H', name: 'Khu Cũ', normalizedName: 'khu cu', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 };

  const ds: AppDataset = {
    sites: [siteA, siteEmpty, siteHist],
    workers: [
      { id: 'W-H', fullName: 'Trần Thị Bình', birthYear: 1988, cccd: null, siteId: 'SITE-H', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    equipment: [
      { id: 'E-H', code: 'IL09', normalizedCode: 'IL09', siteId: 'SITE-H', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      { id: 'S-H1', workerId: 'W-H', workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: 'E-H', siteId: 'SITE-H', notes: '', source: 'server', createdAt: '2026-12-24T00:00:00Z', updatedAt: '2026-12-24T00:00:00Z', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // Rename preserves immutable UUID & rejects duplicate name
  const renamed = buildRenameSiteOps(ds, siteHist, 'Khu Cũ Mới');
  assert.equal(renamed.site.id, 'SITE-H');
  assert.equal(renamed.site.name, 'Khu Cũ Mới');
  assert.throws(() => buildRenameSiteOps(ds, siteHist, 'trinh xa'), DomainValidationError);

  // Empty Site can be deleted; non-empty Site CANNOT be deleted
  assert.equal(getSiteUsageStats(ds, 'SITE-E').canDeleteEmpty, true);
  const delOps = buildDeleteEmptySiteOps(ds, siteEmpty);
  assert.equal(delOps.length, 1);
  assert.ok((delOps[0].payload as { workSite: { deletedAt: string | null } }).workSite.deletedAt);

  assert.equal(getSiteUsageStats(ds, 'SITE-H').canDeleteEmpty, false);
  assert.throws(() => buildDeleteEmptySiteOps(ds, siteHist), /dữ liệu lịch sử/);

  // Archival blocked while active session exists
  const dsWithActive: AppDataset = {
    ...ds,
    sessions: [
      ...ds.sessions,
      { id: 'S-ACT', workerId: 'W-H', workDate: '2026-12-26', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E-H', siteId: 'SITE-H', notes: '', source: 'server', createdAt: '2026-12-26T00:00:00Z', updatedAt: '2026-12-26T00:00:00Z', revision: 1 }
    ]
  };
  assert.throws(() => buildArchiveSiteOps(dsWithActive, siteHist), /phiên đang làm/);

  // Archival succeeds once active session ends; archived Site blocks new check-ins/workers/equipment until restored
  const archOps = buildArchiveSiteOps(ds, siteHist);
  assert.equal((archOps[0].payload as { workSite: { isActive: boolean } }).workSite.isActive, false);
  const archivedSite = (archOps[0].payload as { workSite: typeof siteHist }).workSite;
  const dsArchived: AppDataset = { ...ds, sites: [siteA, siteEmpty, archivedSite] };

  assert.throws(() => buildCreateWorkerOps(dsArchived, { fullName: 'Lê Văn Mới', identifierText: '1995', siteId: 'SITE-H' }), /đã được lưu trữ/);
  assert.throws(() => buildFindOrCreateEquipmentOps(dsArchived, 'IL99', 'SITE-H'), /đã được lưu trữ/);
  assert.throws(() => buildRecordSessionOps(dsArchived, { workerId: 'W-H', workDate: '2026-12-25', startMinute: 450, endMinute: 690, equipmentId: 'E-H', siteId: 'SITE-H' }), /đã được lưu trữ/);
  assert.throws(() => buildCreateSiteOps(dsArchived, 'Khu Cũ'), /đang được lưu trữ/);

  // Historical payroll for archived Site remains intact and readable
  const archivedPayroll = weeklyPayrollForWorker(dsArchived.workers[0], '2026-12-20', dsArchived.sessions, dsArchived.payments, dsArchived.payrollRules, 'SITE-H', 'SITE-A');
  assert.equal(archivedPayroll.scopedWageVND, 100_000);

  // Restore archived Site succeeds & carries explicitRestore: true
  const restoreOps = buildRestoreSiteOps(dsArchived, archivedSite);
  assert.equal((restoreOps[0].payload as { workSite: { isActive: boolean; explicitRestore?: boolean } }).workSite.isActive, true);
  assert.equal((restoreOps[0].payload as { workSite: { explicitRestore?: boolean } }).workSite.explicitRestore, true);
});

test('v2.7.1 Build 30: Immutable historical Site identity across rename/former-name reuse & operational fallback when Trịnh Xá is archived', () => {
  const siteA = { id: 'SITE-A', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 };
  const siteB = { id: 'SITE-B', name: 'Khu B', normalizedName: 'khu b', isActive: true, createdAt: '2026-12-21T00:00:00Z', updatedAt: '2026-12-21T00:00:00Z', revision: 1 };

  const baseDs: AppDataset = {
    sites: [siteA, siteB],
    workers: [
      { id: 'W-A', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'SITE-A', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    equipment: [
      { id: 'E-A', code: 'IL04', normalizedCode: 'IL04', siteId: 'SITE-A', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      // Legacy session with siteId: null
      { id: 'S-LEG', workerId: 'W-A', workDate: '2026-12-23', startMinute: 480, endMinute: 780, state: 'completed', equipmentId: 'E-A', siteId: null, notes: '', source: 'xlsx_import', createdAt: '2026-12-23T00:00:00Z', updatedAt: '2026-12-23T00:00:00Z', revision: 1 },
      // Scoped session with explicit siteId: SITE-A
      { id: 'S-EXP', workerId: 'W-A', workDate: '2026-12-24', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: 'E-A', siteId: 'SITE-A', notes: '', source: 'ios_app', createdAt: '2026-12-24T00:00:00Z', updatedAt: '2026-12-24T00:00:00Z', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // 1. Rename Trịnh Xá -> Trịnh Xá 1 stamps isLegacyDefault: true
  const renamed = buildRenameSiteOps(baseDs, siteA, 'Trịnh Xá 1');
  assert.equal(renamed.site.isLegacyDefault, true);
  const dsAfterRename: AppDataset = { ...baseDs, sites: [renamed.site, siteB] };

  // 2. Create brand-new Site using former name "Trịnh Xá" -> MUST NOT inherit legacy sessions!
  const createdFormerName = buildCreateSiteOps(dsAfterRename, 'Trịnh Xá');
  assert.notEqual(createdFormerName.site.isLegacyDefault, true);
  const dsWithReuse: AppDataset = { ...dsAfterRename, sites: [renamed.site, siteB, createdFormerName.site] };

  const legacyId = canonicalLegacyDefaultSiteId(dsWithReuse);
  assert.equal(legacyId, 'SITE-A', 'Immutable historical identity must stay on renamed SITE-A');

  const payrollA = weeklyPayrollForWorker(dsWithReuse.workers[0], '2026-12-20', dsWithReuse.sessions, [], dsWithReuse.payrollRules, 'SITE-A', legacyId);
  assert.equal(payrollA.scopedWageVND, 225_000);
  const payrollNewTrinhXa = weeklyPayrollForWorker(dsWithReuse.workers[0], '2026-12-20', dsWithReuse.sessions, [], dsWithReuse.payrollRules, createdFormerName.site.id, legacyId);
  assert.equal(payrollNewTrinhXa.scopedWageVND, 0);

  // Deletion safeguard recognizes legacy refs on renamed SITE-A while new "Trịnh Xá" is genuinely empty
  assert.equal(getSiteUsageStats(dsWithReuse, 'SITE-A').canDeleteEmpty, false);
  assert.equal(getSiteUsageStats(dsWithReuse, createdFormerName.site.id).canDeleteEmpty, true);

  // 3. Archive legacy SITE-A -> findDefaultSiteId MUST NOT return archived SITE-A (operational fallback to active Site),
  //    while canonicalLegacyDefaultSiteId STILL returns SITE-A for read-only historical inspection!
  const archOps = buildArchiveSiteOps(dsAfterRename, renamed.site);
  const archivedSiteA = (archOps[0].payload as { workSite: typeof siteA }).workSite;
  const dsArchivedLegacy: AppDataset = { ...dsAfterRename, sites: [archivedSiteA, siteB] };

  assert.equal(canonicalLegacyDefaultSiteId(dsArchivedLegacy), 'SITE-A');
  assert.equal(findDefaultSiteId(dsArchivedLegacy), 'SITE-B', 'Operational workspace fallback MUST pick active SITE-B, never archived SITE-A');
  assert.throws(
    () => buildRecordSessionOps(dsArchivedLegacy, { workerId: 'W-A', workDate: '2026-12-25', startMinute: 450, endMinute: 690, equipmentId: 'E-A', siteId: null }),
    /đã được lưu trữ/
  );
});

test('v2.7.3 Build 32: Web grouped partial-success reconciliation for Vào ca & Ra ca (5->4+1, retry->close, complete failure, network interruption)', () => {
  const submitted5 = [
    { workerId: 'W1', label: 'Nguyễn Văn A' },
    { workerId: 'W2', label: 'Trần Thị B' },
    { workerId: 'W3', label: 'Lê Văn C' },
    { workerId: 'W4', label: 'Phạm Thị D' },
    { workerId: 'W5', label: 'Hoàng Văn E' }
  ];
  const initialDraft = {
    selectedMap: { W1: 'EQ1', W2: 'EQ2', W3: 'EQ3', W4: 'EQ4', W5: 'EQ5' },
    customStartMap: { W2: 465, W5: 480 },
    customEndMap: { W2: null, W5: null }
  };

  // 1. Partial success: 4 commit, W5 fails -> remove W1..W4, keep ONLY W5 with its equipment & custom hours
  const partial = reconcileBulkCheckInDraft(initialDraft, submitted5, {
    allSucceeded: false,
    succeededCount: 4,
    failedCount: 1,
    totalCount: 5,
    networkError: null,
    groupResults: [
      { workerId: 'W1', label: 'Nguyễn Văn A', ok: true, rolledBack: false, reason: null, results: [] },
      { workerId: 'W2', label: 'Trần Thị B', ok: true, rolledBack: false, reason: null, results: [] },
      { workerId: 'W3', label: 'Lê Văn C', ok: true, rolledBack: false, reason: null, results: [] },
      { workerId: 'W4', label: 'Phạm Thị D', ok: true, rolledBack: false, reason: null, results: [] },
      { workerId: 'W5', label: 'Hoàng Văn E', ok: false, rolledBack: true, reason: 'Máy EQ5 đang bận', results: [] }
    ]
  });
  assert.equal(partial.shouldClose, false);
  assert.equal(partial.succeededCount, 4);
  assert.equal(partial.failedCount, 1);
  assert.equal(partial.summaryMessage, 'Đã lưu 4/5 nhân công. Còn 1 nhân công cần xử lý.');
  assert.deepEqual(Object.keys(partial.nextDraft.selectedMap), ['W5']);
  assert.equal(partial.nextDraft.selectedMap.W5, 'EQ5');
  assert.deepEqual(partial.nextDraft.customStartMap, { W5: 480 });
  assert.deepEqual(partial.nextDraft.customEndMap, { W5: null });
  assert.equal(partial.failedItems[0].reason, 'Máy EQ5 đang bận');

  // 2. Retry remaining W5 with corrected EQ6 -> complete success closes modal
  const retryDraft = {
    selectedMap: { W5: 'EQ6' },
    customStartMap: { W5: 480 },
    customEndMap: { W5: null }
  };
  const retryDone = reconcileBulkCheckInDraft(retryDraft, [{ workerId: 'W5', label: 'Hoàng Văn E' }], {
    allSucceeded: true,
    succeededCount: 1,
    failedCount: 0,
    totalCount: 1,
    networkError: null,
    groupResults: [{ workerId: 'W5', label: 'Hoàng Văn E', ok: true, rolledBack: false, reason: null, results: [] }]
  });
  assert.equal(retryDone.shouldClose, true);
  assert.deepEqual(retryDone.nextDraft.selectedMap, {});
  assert.deepEqual(retryDone.nextDraft.customStartMap, {});

  // 3. Complete failure preserves entire draft
  const allFailed = reconcileBulkCheckInDraft(initialDraft, submitted5, {
    allSucceeded: false,
    succeededCount: 0,
    failedCount: 5,
    totalCount: 5,
    networkError: null,
    groupResults: submitted5.map((g) => ({ workerId: g.workerId, label: g.label, ok: false, rolledBack: true, reason: 'Site đã lưu trữ', results: [] }))
  });
  assert.equal(allFailed.shouldClose, false);
  assert.deepEqual(Object.keys(allFailed.nextDraft.selectedMap), ['W1', 'W2', 'W3', 'W4', 'W5']);
  assert.equal(allFailed.nextDraft.customStartMap.W5, 480);

  // 4. Network interruption preserves entire draft cleanly
  const netErr = reconcileBulkCheckInDraft(initialDraft, submitted5, {
    allSucceeded: false,
    succeededCount: 0,
    failedCount: 5,
    totalCount: 5,
    networkError: 'Failed to fetch',
    groupResults: []
  });
  assert.equal(netErr.shouldClose, false);
  assert.deepEqual(netErr.nextDraft.selectedMap, initialDraft.selectedMap);
  assert.match(netErr.summaryMessage || '', /Failed to fetch/);

  // 5. Grouped checkout (`Ra ca`) partial success retains only failed session & custom end override
  const outPartial = reconcileBulkCheckoutDraft(
    { selectedIds: ['S1', 'S2', 'S3'], customEndMap: { S2: 1010, S3: 1020 } },
    [
      { sessionId: 'S1', workerId: 'W1', label: 'Nguyễn Văn A' },
      { sessionId: 'S2', workerId: 'W2', label: 'Trần Thị B' },
      { sessionId: 'S3', workerId: 'W3', label: 'Lê Văn C' }
    ],
    {
      allSucceeded: false,
      succeededCount: 2,
      failedCount: 1,
      totalCount: 3,
      networkError: null,
      groupResults: [
        { workerId: 'W1', label: 'Nguyễn Văn A', ok: true, rolledBack: false, reason: null, results: [] },
        { workerId: 'W2', label: 'Trần Thị B', ok: true, rolledBack: false, reason: null, results: [] },
        { workerId: 'W3', label: 'Lê Văn C', ok: false, rolledBack: true, reason: 'Chưa đến giờ vào ca', results: [] }
      ]
    }
  );
  assert.equal(outPartial.shouldClose, false);
  assert.equal(outPartial.summaryMessage, 'Đã lưu 2/3 nhân công. Còn 1 nhân công cần xử lý.');
  assert.deepEqual(outPartial.nextDraft.selectedIds, ['S3']);
  assert.deepEqual(outPartial.nextDraft.customEndMap, { S3: 1020 });
});

test('Web Hotfix: Unresolved grouped retry planners preserve operationIds across disappeared activeItems, future-start clock crossing, and material edits', () => {
  const siteId = 'SITE-1';
  const worker: Worker = {
    id: 'W1',
    fullName: 'Nguyễn Văn An',
    birthYear: 1988,
    cccd: null,
    siteId,
    notes: '',
    isActive: true,
    createdAt: '2026-12-26T00:00:00Z',
    updatedAt: '2026-12-26T00:00:00Z',
    revision: 1
  };
  const sessionOrig = {
    id: 'S1',
    workerId: 'W1',
    workDate: '2026-12-26',
    startMinute: 900,
    endMinute: null,
    state: 'active' as const,
    equipmentId: 'EQ1',
    siteId,
    notes: '',
    source: 'ios_app' as const,
    createdAt: '2026-12-26T08:00:00Z',
    updatedAt: '2026-12-26T08:00:00Z',
    revision: 1
  };

  // 1. Checkout replay when session disappeared from activeItems after post-commit response loss + best-effort refresh
  const unresolvedOut: UnresolvedCheckoutGroup = {
    sessionId: 'S1',
    workerId: 'W1',
    label: 'Nguyễn Văn An',
    targetEnd: 1020,
    baseRevision: 1,
    startMinute: 900,
    equipmentCode: 'IL10',
    operations: [
      { operationId: 'OP-OUT-1', entity: 'session', entityId: 'S1', baseRevision: 1, payload: {} },
      { operationId: 'OP-OUT-2', entity: 'equipmentAssignment', entityId: 'A1', baseRevision: 1, payload: {} }
    ]
  };
  const outReplay = planBulkCheckoutGroupRetry({
    sessionId: 'S1',
    targetEnd: 1020,
    unresolved: unresolvedOut,
    activeItem: undefined // disappeared from activeItems!
  });
  assert.equal(outReplay.mode, 'replay_unresolved');
  assert.equal(outReplay.group.operations[0].operationId, 'OP-OUT-1');
  assert.equal(outReplay.group.operations[1].operationId, 'OP-OUT-2');

  // 2. Checkout material edit when authoritative refresh proves earlier checkout NEVER committed -> safe build_fresh
  const dsStillActive: AppDataset = {
    sites: [],
    workers: [worker],
    equipment: [],
    equipmentAssignments: [],
    sessions: [sessionOrig],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 10
  };
  const outEditUncommitted = planBulkCheckoutGroupRetry({
    sessionId: 'S1',
    targetEnd: 1035,
    unresolved: unresolvedOut,
    activeItem: { session: sessionOrig, worker },
    freshDataset: dsStillActive
  });
  assert.equal(outEditUncommitted.mode, 'build_fresh');
  assert.equal(outEditUncommitted.clearUnresolved, true);

  // 3. Checkout material edit when another device modified session (rev 2) -> blocks fresh op with reconcile_conflict!
  const dsModifiedByOther: AppDataset = {
    ...dsStillActive,
    sessions: [{ ...sessionOrig, revision: 2, notes: 'Sửa từ iPhone' }]
  };
  const outEditConcurrent = planBulkCheckoutGroupRetry({
    sessionId: 'S1',
    targetEnd: 1035,
    unresolved: unresolvedOut,
    freshDataset: dsModifiedByOther
  });
  assert.equal(outEditConcurrent.mode, 'reconcile_conflict');

  // 4. Future-start check-in (16:00 approved at 15:55): intent fingerprint excludes allowFutureStartToday ->
  //    retrying BOTH before 16:00 AND after 16:00 replays exact original operationIds!
  const fp1600 = buildCheckInIntentFingerprint({
    workDate: '2026-12-26',
    startMinute: 960,
    endMinute: null,
    equipmentId: 'EQ1',
    siteId
  });
  const unresolvedIn: UnresolvedCheckInGroup = {
    workerId: 'W1',
    label: 'Nguyễn Văn An',
    sessionId: 'S-FUT-1',
    intentFingerprint: fp1600,
    approvedFutureStartToday: true,
    workDate: '2026-12-26',
    startMinute: 960,
    endMinute: null,
    equipmentId: 'EQ1',
    operations: [
      { operationId: 'OP-IN-1', entity: 'session', entityId: 'S-FUT-1', baseRevision: 0, payload: { session: { allowFutureStartToday: true } } },
      { operationId: 'OP-IN-2', entity: 'equipmentAssignment', entityId: 'A-FUT-1', baseRevision: 0, payload: {} }
    ]
  };
  const inReplayAfter1600 = planBulkCheckInGroupRetry({
    workerId: 'W1',
    currentIntentFingerprint: fp1600,
    unresolved: unresolvedIn
  });
  assert.equal(inReplayAfter1600.mode, 'replay_unresolved');
  assert.equal(inReplayAfter1600.group.operations[0].operationId, 'OP-IN-1');
  assert.equal(inReplayAfter1600.approvedFutureStartToday, true);

  // 5. Material edit (16:00 -> 16:15) while unresolved:
  //    a) Without freshDataset -> need_refresh (never fabricates duplicate while unknown)
  const fp1615 = buildCheckInIntentFingerprint({
    workDate: '2026-12-26',
    startMinute: 975,
    endMinute: null,
    equipmentId: 'EQ1',
    siteId
  });
  assert.equal(
    planBulkCheckInGroupRetry({ workerId: 'W1', currentIntentFingerprint: fp1615, unresolved: unresolvedIn }).mode,
    'need_refresh'
  );
  //    b) Fresh server pull shows S-FUT-1 ALREADY committed -> replays original op to confirm duplicate, ZERO duplicate session!
  const dsCommitted: AppDataset = {
    ...dsStillActive,
    sessions: [{ ...sessionOrig, id: 'S-FUT-1', startMinute: 960 }]
  };
  const inEditAlreadyCommitted = planBulkCheckInGroupRetry({
    workerId: 'W1',
    currentIntentFingerprint: fp1615,
    unresolved: unresolvedIn,
    freshDataset: dsCommitted
  });
  assert.equal(inEditAlreadyCommitted.mode, 'replay_unresolved');
  assert.equal(inEditAlreadyCommitted.alreadyCommittedOnServer, true);
  assert.equal(inEditAlreadyCommitted.group.operations[0].operationId, 'OP-IN-1');

  //    c) Fresh server pull proves S-FUT-1 NEVER committed -> safe build_fresh (clears old approval, requires fresh approval for 16:15)
  const inEditUncommitted = planBulkCheckInGroupRetry({
    workerId: 'W1',
    currentIntentFingerprint: fp1615,
    unresolved: unresolvedIn,
    freshDataset: dsStillActive
  });
  assert.equal(inEditUncommitted.mode, 'build_fresh');
  assert.equal(inEditUncommitted.clearUnresolved, true);
});

test('v2.11.6 Universal time suggestions: all 60 minutes per hour follow 15-min windows (4-min forward tolerance) for BOTH check-in & checkout', () => {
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
      assert.equal(suggestedCheckoutMinute(actual), expected, `checkout hour=${hour} min=${m}`);
      assert.equal(suggestedCheckoutMinute(actual), Math.min(Math.floor((actual + 4) / 15) * 15, 1440));
      assert.equal(suggestedRoundedStartMinute(actual), Math.min(expected, 23 * 60 + 55), `start hour=${hour} min=${m}`);
      assert.ok(suggestedCheckoutMinute(actual) <= maxAuthorizedEndMinute(actual), `suggestion <= ceiling at ${hour}:${m}`);
    }
  }
  // Exact owner-approved boundary table (both check-in & checkout)
  assert.equal(suggestedCheckoutMinute(17 * 60 + 9), 17 * 60);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 10), 17 * 60);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 11), 17 * 60 + 15);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 14), 17 * 60 + 15);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 25), 17 * 60 + 15);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 26), 17 * 60 + 30);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 40), 17 * 60 + 30);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 41), 17 * 60 + 45);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 42), 17 * 60 + 45);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 55), 17 * 60 + 45);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 56), 18 * 60);
  assert.equal(suggestedCheckoutMinute(17 * 60 + 59), 18 * 60);
  assert.equal(suggestedCheckoutMinute(22 * 60 + 54), 22 * 60 + 45);
  // Universal check-in suggestions incl. owner's 23:28 -> 23:30 scenario & midnight-safe 23:55 cap
  assert.equal(suggestedRoundedStartMinute(7 * 60 + 9), 7 * 60);
  assert.equal(suggestedRoundedStartMinute(7 * 60 + 11), 7 * 60 + 15);
  assert.equal(suggestedRoundedStartMinute(7 * 60 + 14), 7 * 60 + 15);
  assert.equal(suggestedRoundedStartMinute(13 * 60 + 28), 13 * 60 + 30);
  assert.equal(suggestedRoundedStartMinute(17 * 60 + 42), 17 * 60 + 45);
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 28), 23 * 60 + 30);
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 55), 23 * 60 + 45);
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 56), 23 * 60 + 55);
  assert.equal(suggestedRoundedStartMinute(23 * 60 + 59), 23 * 60 + 55);
  // Case D: Invalid intermediate interval (13:00-12:00) MUST NOT authorize transfer or live custody
  const invalidCtx = resolveEquipmentPickerContext({
    workDate: '2026-12-30',
    today: '2026-12-30',
    effectiveStartMinute: 13 * 60,
    effectiveEndMinute: 12 * 60,
    nowMinute: 17 * 60,
    supportsActiveTransfer: true
  });
  assert.equal(invalidCtx.hasInvalidInterval, true);
  assert.equal(invalidCtx.isEffectiveActive, false);
  assert.equal(invalidCtx.isEffectiveScheduledFuture, false);
  assert.equal(invalidCtx.requiresLiveCustody, false);
  assert.equal(invalidCtx.allowTransferOccupied, false);
  assert.equal(invalidCtx.allowSelectingOccupied, false);
  // Recently started fallbacks never invent future payable time
  assert.equal(safeSuggestedCheckoutMinute(17 * 60 + 8, 17 * 60), 17 * 60 + 5);
  assert.equal(safeSuggestedCheckoutMinute(17 * 60 + 18, 17 * 60), 17 * 60 + 15);
  assert.equal(safeSuggestedCheckoutMinute(17 * 60 + 3, 17 * 60), 17 * 60 + 3);
  assert.equal(safeSuggestedCheckoutMinute(22 * 60 + 54, 22 * 60 + 30), 22 * 60 + 45);
  assert.equal(safeSuggestedCheckoutMinute(23 * 60 + 57, 20 * 60), 23 * 60 + 55);
  // Manual checkout after suggestion (e.g. 17:20 at 17:20, 17:45 at 17:45) remains authorized!
  assert.equal(maxAuthorizedEndMinute(17 * 60 + 20), 17 * 60 + 30);
  assert.equal(maxAuthorizedEndMinute(17 * 60 + 45), 18 * 60);
});

test('v2.7.5 Universal 1,000 VND rounding: all 11 examples across historical/future dates, legacy rule upgrade & overpayment preservation', () => {
  const legacyV1Rule = { ...V1_PAYROLL_RULE, roundingStepVND: 5000 };
  const cases: Array<[number, number]> = [
    [60, 25000], [240, 100000], [245, 103000], [270, 113000],
    [450, 188000], [479, 200000], [480, 240000], [481, 241000],
    [485, 243000], [510, 255000], [540, 270000]
  ];
  for (const date of ['2026-12-15', '2026-12-19', '2026-12-20', '2026-12-26', '2027-01-10']) {
    const r = ruleForDate(date, [legacyV1Rule, V2_PAYROLL_RULE]);
    assert.equal(r.roundingStepVND, 1000, `Expected 1,000đ on ${date}`);
    for (const [mins, expected] of cases) {
      assert.equal(dailyWageVND(mins, r), expected, `${date} ${mins}m`);
    }
  }

  // Historical overpayment preservation: worker worked 4h05p on 2026-12-18 (now 103k), previously paid 105k
  const w: Worker = {
    id: 'W-HIST', fullName: 'Trần Lịch Sử', birthYear: 1982, cccd: null, siteId: 'S1',
    notes: '', isActive: true, createdAt: '2026-12-15T00:00:00Z', updatedAt: '2026-12-15T00:00:00Z', revision: 1
  };
  const sessions = [
    { id: 'S-OLD', workerId: 'W-HIST', workDate: '2026-12-18', startMinute: 450, endMinute: 695, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app' as const, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'S-NEXT', workerId: 'W-HIST', workDate: '2026-12-21', startMinute: 450, endMinute: 690, state: 'completed' as const, equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app' as const, createdAt: '', updatedAt: '', revision: 1 }
  ];
  const payments = [
    { id: 'P-OLD', workerId: 'W-HIST', weekStart: '2026-12-13', cycleEnd: '2026-12-19', amountVND: 105000, paidAt: '2026-12-19T18:00:00Z', note: 'Đã trả theo mức cũ', idempotencyKey: 'k-old', isVoided: false, createdAt: '', updatedAt: '', revision: 1 }
  ];

  const histCycle = weeklyPayrollForWorker(w, '2026-12-13', sessions, payments, [legacyV1Rule, V2_PAYROLL_RULE], 'S1', 'S1');
  assert.equal(histCycle.totalWageVND, 103000);
  assert.equal(histCycle.totalPaidVND, 105000);
  assert.equal(histCycle.outstandingVND, 0);
  assert.equal(histCycle.overpaidVND, 2000);
  assert.equal(histCycle.status, 'overpaid');

  // Next cycle MUST NOT auto-deduct the 2,000 VND historical overpayment!
  const nextCycle = weeklyPayrollForWorker(w, '2026-12-20', sessions, payments, [legacyV1Rule, V2_PAYROLL_RULE], 'S1', 'S1');
  assert.equal(nextCycle.totalWageVND, 100000);
  assert.equal(nextCycle.totalPaidVND, 0);
  assert.equal(nextCycle.outstandingVND, 100000);
  assert.equal(nextCycle.status, 'unpaid');

  // v2.7.6: Custom payroll rule with non-1,000 rounding step STILL enforces universal 1,000 VND invariant while preserving custom rates
  const custom5kRule = {
    id: 'CUSTOM-5K',
    effectiveFrom: '2027-02-01',
    thresholdMinutes: 480,
    rateBelowThresholdVND: 28000,
    rateAtOrAboveThresholdVND: 33000,
    roundingStepVND: 5000,
    revision: 1,
    updatedAt: '2027-02-01T00:00:00Z'
  };
  const resolvedCustom = ruleForDate('2027-02-15', [legacyV1Rule, V2_PAYROLL_RULE, custom5kRule]);
  assert.equal(resolvedCustom.roundingStepVND, 1000);
  assert.equal(resolvedCustom.rateBelowThresholdVND, 28000);
  assert.equal(dailyWageVND(270, custom5kRule), 126000); // 270*28k/60 = 126,000 (NOT 130,000!)
  assert.equal(dailyWageVND(245, { ...custom5kRule, rateBelowThresholdVND: 25000, roundingStepVND: 2000 }), 103000);
});

test('v2.8.1: 7-state mixed attendance partitioning & transitions preserve active state under incomplete filter', () => {
  const workDate = '2026-12-27';
  const siteId = 'S1';
  const makeWorker = (id: string, name: string, birthYear: number): Worker => ({
    id, fullName: name, birthYear, cccd: null, siteId, notes: '', isActive: true,
    createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T00:00:00Z', revision: 1
  });
  const makeSession = (
    id: string,
    workerId: string,
    startMinute: number,
    endMinute: number | null,
    state: 'active' | 'completed' | 'incomplete',
    equipmentId: string
  ) => ({
    id, workerId, workDate, startMinute, endMinute, state, equipmentId, siteId,
    notes: '', source: 'ios_app' as const, createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T00:00:00Z', revision: 1
  });

  const w1 = makeWorker('W1', 'Nguyễn Văn An', 1978);      // 1. active only
  const w2 = makeWorker('W2', 'Trần Thị Bình', 1982);      // 2. completed only
  const w3 = makeWorker('W3', 'Lê Văn Cường', 1990);       // 3. incomplete only
  const w4 = makeWorker('W4', 'Phạm Thị Dung', 1975);      // 4. active + completed
  const w5 = makeWorker('W5', 'Hoàng Văn Em', 1988);       // 5. active + incomplete
  const w6 = makeWorker('W6', 'Vũ Thị Hoa', 1981);         // 6. active + completed + incomplete
  const w7 = makeWorker('W7', 'Đặng Văn Giang', 1985);     // 7. completed + incomplete

  const workers = [w1, w2, w3, w4, w5, w6, w7];
  let sessions = [
    makeSession('S1', 'W1', 780, null, 'active', 'E1'),
    makeSession('S2', 'W2', 450, 690, 'completed', 'E2'),
    makeSession('S3', 'W3', 450, null, 'incomplete', 'E3'),
    makeSession('S4A', 'W4', 450, 690, 'completed', 'E4'),
    makeSession('S4B', 'W4', 780, null, 'active', 'E5'),
    makeSession('S5A', 'W5', 450, null, 'incomplete', 'E6'),
    makeSession('S5B', 'W5', 780, null, 'active', 'E7'),
    makeSession('S6A', 'W6', 450, 690, 'completed', 'E8'),
    makeSession('S6B', 'W6', 720, null, 'incomplete', 'E9'),
    makeSession('S6C', 'W6', 780, null, 'active', 'E10'),
    makeSession('S7A', 'W7', 450, 690, 'completed', 'E11'),
    makeSession('S7B', 'W7', 720, null, 'incomplete', 'E12'),
  ];

  const buildRows = () =>
    workers.map((worker) => ({
      worker,
      summary: dailySiteSummaryForWorker(worker.id, workDate, siteId, siteId, sessions, [V1_PAYROLL_RULE, V2_PAYROLL_RULE])
    }));

  const rows = buildRows();
  const byId = new Map(rows.map((r) => [r.worker.id, r.summary]));

  // Verify exact flags for all 7 combinations
  assert.equal(byId.get('W1')!.hasActiveSession, true);
  assert.equal(byId.get('W1')!.hasIncompleteSession, false);
  assert.equal(byId.get('W2')!.hasActiveSession, false);
  assert.equal(byId.get('W2')!.hasIncompleteSession, false);
  assert.equal(byId.get('W2')!.status, 'completed');
  assert.equal(byId.get('W3')!.hasActiveSession, false);
  assert.equal(byId.get('W3')!.hasIncompleteSession, true);
  assert.equal(byId.get('W4')!.hasActiveSession, true);
  assert.equal(byId.get('W4')!.hasIncompleteSession, false);
  assert.equal(byId.get('W5')!.hasActiveSession, true);
  assert.equal(byId.get('W5')!.hasIncompleteSession, true);
  assert.equal(byId.get('W6')!.hasActiveSession, true);
  assert.equal(byId.get('W6')!.hasIncompleteSession, true);
  assert.equal(byId.get('W7')!.hasActiveSession, false);
  assert.equal(byId.get('W7')!.hasIncompleteSession, true);

  // Filter: ALL -> 4 active (W1,W4,W5,W6), 2 incomplete-only (W3,W7), 1 completed (W2), zero duplicates
  const allP = partitionAttendanceRows(rows, 'all');
  assert.deepEqual(allP.activeRows.map((r) => r.worker.id), ['W1', 'W4', 'W5', 'W6']);
  assert.deepEqual(allP.incompleteRows.map((r) => r.worker.id), ['W3', 'W7']);
  assert.deepEqual(allP.completedRows.map((r) => r.worker.id), ['W2']);
  assert.equal(allP.activeRows.length + allP.incompleteRows.length + allP.completedRows.length, 7);

  // Filter: ACTIVE -> 4 active (W1,W4,W5,W6)
  const actP = partitionAttendanceRows(rows, 'active');
  assert.deepEqual(actP.activeRows.map((r) => r.worker.id), ['W1', 'W4', 'W5', 'W6']);
  assert.equal(actP.incompleteRows.length, 0);
  assert.equal(actP.completedRows.length, 0);

  // Filter: COMPLETED -> 1 completed (W2)
  const compP = partitionAttendanceRows(rows, 'completed');
  assert.equal(compP.activeRows.length, 0);
  assert.equal(compP.incompleteRows.length, 0);
  assert.deepEqual(compP.completedRows.map((r) => r.worker.id), ['W2']);

  // Filter: INCOMPLETE -> active+incomplete (W5,W6) STAY in activeRows (preserving live card + Stop!), incomplete-only (W3,W7) in incompleteRows!
  const incP = partitionAttendanceRows(rows, 'incomplete');
  assert.deepEqual(incP.activeRows.map((r) => r.worker.id), ['W5', 'W6']);
  assert.deepEqual(incP.incompleteRows.map((r) => r.worker.id), ['W3', 'W7']);
  assert.equal(incP.completedRows.length, 0);
  // Zero duplicate cards across activeRows and incompleteRows
  const incIds = [...incP.activeRows, ...incP.incompleteRows].map((r) => r.worker.id);
  assert.equal(new Set(incIds).size, incIds.length);

  // Transition 1: Check out W5 (active+incomplete -> completed+incomplete)
  sessions = sessions.map((s) => s.id === 'S5B' ? { ...s, endMinute: 900, state: 'completed' as const } : s);
  const afterCheckout = partitionAttendanceRows(buildRows(), 'incomplete');
  assert.deepEqual(afterCheckout.activeRows.map((r) => r.worker.id), ['W6']);
  assert.deepEqual(afterCheckout.incompleteRows.map((r) => r.worker.id), ['W3', 'W5', 'W7']);

  // Transition 2: Correct W5's incomplete session S5A (07:30-11:30) -> W5 leaves incomplete filter & enters completed!
  sessions = sessions.map((s) => s.id === 'S5A' ? { ...s, endMinute: 690, state: 'completed' as const } : s);
  const afterCorrectionInc = partitionAttendanceRows(buildRows(), 'incomplete');
  assert.deepEqual(afterCorrectionInc.activeRows.map((r) => r.worker.id), ['W6']);
  assert.deepEqual(afterCorrectionInc.incompleteRows.map((r) => r.worker.id), ['W3', 'W7']);
  const afterCorrectionComp = partitionAttendanceRows(buildRows(), 'completed');
  assert.deepEqual(afterCorrectionComp.completedRows.map((r) => r.worker.id), ['W2', 'W5']);

  // v2.8.1 Web checkout guard: checking out an active+incomplete worker MUST NOT falsely collide with the incomplete session
  const checkoutDataset: AppDataset = {
    latestSeq: 1,
    workers: [w5],
    equipment: [
      { id: 'E6', code: 'IL06', normalizedCode: 'IL06', siteId, notes: '', isActive: true, createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T00:00:00Z', revision: 1 },
      { id: 'E7', code: 'IL07', normalizedCode: 'IL07', siteId, notes: '', isActive: true, createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T00:00:00Z', revision: 1 }
    ],
    equipmentAssignments: [
      { id: 'A7', equipmentId: 'E7', workerId: 'W5', workDate, sessionId: 'S5B', siteId, assignedAt: '2026-12-27T06:00:00Z', returnedAt: null, notes: '', updatedAt: '2026-12-27T06:00:00Z', revision: 1 }
    ],
    sites: [
      { id: siteId, name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T00:00:00Z', revision: 1 }
    ],
    sessions: [
      makeSession('S5A', 'W5', 450, null, 'incomplete', 'E6'),
      makeSession('S5B', 'W5', 780, null, 'active', 'E7')
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };
  const checkoutOps = buildCheckoutSessionOps(checkoutDataset, checkoutDataset.sessions[1], 900, new Date('2026-12-27T08:05:00Z')); // 15:05 VN
  assert.equal(checkoutOps.length, 2);
  assert.equal((checkoutOps[0].payload as any).session.state, 'completed');
  assert.equal((checkoutOps[0].payload as any).session.endMinute, 900);
});

test('v2.9.0 Build 40: Smart equipment picker dynamic Site prefixes, durable check-in drafts, revalidation & H:MM duration formatting', () => {
  // 1. H:MM formatting & parts while formatLiveElapsed stays untouched
  assert.equal(formatDurationHMM(0), '0:00');
  assert.equal(formatDurationHMM(35), '0:35');
  assert.equal(formatDurationHMM(240), '4:00');
  assert.equal(formatDurationHMM(255), '4:15');
  assert.equal(formatDurationHMM(485), '8:05');
  assert.equal(formatDurationHMM(182 * 60 + 35), '182:35');
  assert.deepEqual(formatDurationHMMParts(485), { hours: '8', minutes: '05' });
  assert.equal(formatLiveElapsed(255), '4h15p');

  // 2. Smart equipment picker with dynamic Site prefixes (never hardcoded IL/EX)
  const siteEq = [
    { id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'E2', code: 'IL36', normalizedCode: 'IL36', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'E3', code: 'EX12', normalizedCode: 'EX12', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'E4', code: 'IL98', normalizedCode: 'IL98', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'E5', code: 'IL77', normalizedCode: 'IL77', siteId: 'S1', notes: '', isActive: false, deletedAt: '2026-12-20T00:00:00Z', createdAt: '', updatedAt: '', revision: 1 }
  ];
  assert.deepEqual(extractSiteEquipmentPrefixes(siteEq), ['IL', 'EX']);
  assert.deepEqual(extractSiteEquipmentPrefixes([
    { id: 'C1', code: 'CAM01', normalizedCode: 'CAM01', siteId: 'S2', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
    { id: 'C2', code: 'VN-05', normalizedCode: 'VN-05', siteId: 'S2', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
  ]), ['CAM', 'VN-']);

  // Query "36" when IL36 is occupied today -> shows IL36 as occupied_today, NEVER suggests duplicate IL36, DOES suggest EX36 + custom action!
  const res36 = evaluateSmartEquipmentPicker({
    query: '36',
    siteEquipment: siteEq,
    occupiedTodayByEqId: new Map([['E2', { holderName: 'Nguyễn Thị Hằng', sessionId: 'S-OCC' }]]),
    draftSelectedByEqId: new Map([['E4', { workerId: 'W2', workerName: 'Trần Văn B' }]]),
    currentWorkerId: 'W1',
    currentEquipmentId: 'E1'
  });
  assert.equal(res36.matches.length, 1);
  assert.equal(res36.matches[0].state.kind, 'occupied_today');
  assert.deepEqual(res36.creationSuggestions.map((s) => s.canonicalCode), ['EX36']);
  assert.equal(res36.showCustomCodeAction, true);

  // Archived IL77 surfaces as archived_restorable on search "77"
  const res77 = evaluateSmartEquipmentPicker({
    query: '77',
    siteEquipment: siteEq,
    occupiedTodayByEqId: new Map(),
    draftSelectedByEqId: new Map(),
    currentWorkerId: 'W1',
    currentEquipmentId: null
  });
  assert.equal(res77.matches[0].state.kind, 'archived_restorable');

  // Numeric-only code rejected; valid code normalized preserving leading zeros
  assert.equal(validateNewEquipmentCode('36').ok, false);
  const validCode = validateNewEquipmentCode(' ex007 ');
  assert.equal(validCode.ok, true);
  if (validCode.ok) assert.equal(validCode.canonicalCode, 'EX007');

  // 3. Durable Web Check-In Draft persistence, storage failure handling & previous-day revalidation
  const backing = new Map<string, string>();
  const memStorage: DraftStorageAdapter = {
    getItem: (k) => backing.get(k) ?? null,
    setItem: (k, v) => { backing.set(k, v); },
    removeItem: (k) => { backing.delete(k); }
  };
  const draft: WebCheckInDraft = {
    version: 1,
    draftId: 'DRAFT-1',
    siteId: 'S1',
    workDate: '2026-12-27',
    startMinute: 780,
    endMinute: null,
    didManuallyEditStart: true,
    didManuallyEditEnd: false,
    selectedMap: { W1: 'E1' },
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: ['W1'],
    query: 'Tuấn Anh',
    nestedNewWorker: { ...emptyNestedNewWorkerDraft(), isOpen: true, fullName: 'Nguyễn Tuấn Anh', equipmentId: 'E3' },
    nestedEquipment: { ...emptyNestedEquipmentDraft(), customCodeInput: 'EX36', isCustomExpanded: true },
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {
      W1: {
        workerId: 'W1',
        label: 'Nguyễn Văn An',
        sessionId: 'S-PENDING',
        intentFingerprint: 'W1|2026-12-27|780|null|E1',
        approvedFutureStartToday: false,
        workDate: '2026-12-27',
        startMinute: 780,
        endMinute: null,
        equipmentId: 'E1',
        operations: [{ operationId: 'OP-ORIG-1', entity: 'session', entityId: 'S-PENDING', baseRevision: 0, payload: {} }]
      }
    },
    unresolvedDirectoryOps: [],
    validationMessage: null,
    createdAt: '2026-12-27T06:00:00Z',
    updatedAt: '2026-12-27T06:05:00Z'
  };
  assert.equal(hasMeaningfulWebDraftChanges(draft), true);
  assert.equal(saveWebCheckInDraft(draft, memStorage).ok, true);
  const restored = loadWebCheckInDraft('S1', memStorage);
  assert.deepEqual(restored, draft);
  assert.equal(restored?.unresolvedMap.W1.operations[0].operationId, 'OP-ORIG-1');

  // Failing storage surfaces clear error instead of silent swallow
  const failingStorage: DraftStorageAdapter = {
    getItem: () => null,
    setItem: () => { throw new Error('QuotaExceededError'); },
    removeItem: () => {}
  };
  assert.equal(saveWebCheckInDraft(draft, failingStorage).ok, false);

  // Revalidating Dec 27 draft on Dec 28 flags previous-day active intent & reconciles already-committed session
  const ds: AppDataset = {
    latestSeq: 5,
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: siteEq,
    equipmentAssignments: [],
    sessions: [
      { id: 'S-PENDING', workerId: 'W1', workDate: '2026-12-27', startMinute: 780, endMinute: 1020, state: 'completed', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };
  const reval = revalidateWebCheckInDraft(draft, ds, new Date('2026-12-28T08:00:00+07:00'));
  assert.equal(reval.isPreviousDayDraft, true);
  assert.equal(reval.requiresHistoricalEndTime, true);
  assert.deepEqual(reval.confirmedSubmittedWorkerIds, ['W1']);
  assert.ok(reval.conflicts.some((c) => c.id === 'previous_day_active'));

  clearWebCheckInDraft('S1', memStorage);
  assert.equal(loadWebCheckInDraft('S1', memStorage), null);
});

test('v2.9.1 Build 41: Zero-loop content fingerprint, Build 40 draft backward-compat & unresolved directory op recovery (worker/equipment/transfer)', () => {
  const backing = new Map<string, string>();
  const storage: DraftStorageAdapter = {
    getItem: (k) => backing.get(k) ?? null,
    setItem: (k, v) => { backing.set(k, v); },
    removeItem: (k) => { backing.delete(k); }
  };

  // 1. Build 40 draft without unresolvedDirectoryOps loads cleanly with backward compatibility
  const build40Payload = {
    version: 1,
    draftId: 'B40-DRAFT',
    siteId: 'S1',
    workDate: '2026-12-28',
    startMinute: 450,
    endMinute: null,
    didManuallyEditStart: false,
    didManuallyEditEnd: false,
    selectedMap: { W1: 'E1' },
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: [],
    query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(),
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {},
    validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z',
    updatedAt: '2026-12-28T01:00:00Z'
  };
  backing.set('il_checkin_draft_v1_S1', JSON.stringify(build40Payload));
  const migrated = loadWebCheckInDraft('S1', storage);
  assert.ok(migrated);
  assert.deepEqual(migrated!.unresolvedDirectoryOps, []);
  assert.equal(migrated!.selectedMap.W1, 'E1');

  // 2. Content fingerprint ignores updatedAt -> unchanged state never triggers redundant autosaves
  const d1 = { ...migrated!, updatedAt: '2026-12-28T01:00:00.000Z' };
  const d2 = { ...migrated!, updatedAt: '2026-12-28T02:30:00.000Z' };
  assert.equal(webDraftContentFingerprint(d1), webDraftContentFingerprint(d2));

  // 3. Nested worker_create + equipment_create + equipment_transfer recovery after server commit + response loss
  const draftWithDirOps: WebCheckInDraft = {
    ...d1,
    selectedMap: { W1: '', W2: 'E2' },
    nestedNewWorker: {
      ...emptyNestedNewWorkerDraft(),
      isOpen: true,
      fullName: 'Nguyễn Tuấn Anh',
      equipmentId: 'E-NEW',
      useCustomTime: true,
      customStartMinute: 480,
      customEndMinute: null
    },
    unresolvedDirectoryOps: [
      {
        id: 'OP-W-NEW',
        kind: 'worker_create',
        entityId: 'W-NEW',
        label: 'Nguyễn Tuấn Anh',
        cccd: '001095001234',
        intendedEquipmentId: 'E-NEW',
        intendedUseCustomTime: true,
        intendedCustomStartMinute: 480,
        intendedCustomEndMinute: null,
        operations: [{ operationId: 'OP-W-NEW', entity: 'worker', entityId: 'W-NEW', baseRevision: 0, payload: {} }],
        submittedAt: '2026-12-28T01:05:00Z'
      },
      {
        id: 'OP-EQ-NEW',
        kind: 'equipment_create',
        entityId: 'E-NEW',
        label: 'IL88',
        canonicalCode: 'IL88',
        targetWorkerId: 'W1',
        operations: [{ operationId: 'OP-EQ-NEW', entity: 'equipment', entityId: 'E-NEW', baseRevision: 0, payload: {} }],
        submittedAt: '2026-12-28T01:04:00Z'
      },
      {
        id: 'OP-TRF-1',
        kind: 'equipment_transfer',
        entityId: 'S-TRF-1',
        label: 'Chuyển máy IL02 → Trần Văn B',
        canonicalCode: 'IL02',
        targetWorkerId: 'W2',
        intendedEquipmentId: 'E2',
        operations: [{ operationId: 'OP-TRF-1', entity: 'session', entityId: 'S-TRF-1', baseRevision: 0, payload: {} }],
        submittedAt: '2026-12-28T01:06:00Z'
      }
    ]
  };
  assert.equal(hasUnresolvedWebOperations(draftWithDirOps), true);

  // Authoritative server dataset already committed W-NEW, E-NEW, and S-TRF-1 before response dropped!
  const dsAfterCommit: AppDataset = {
    latestSeq: 12,
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Lê Văn A', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Văn B', birthYear: 1988, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W-NEW', fullName: 'Nguyễn Tuấn Anh', birthYear: null, cccd: '001095001234', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E2', code: 'IL02', normalizedCode: 'IL02', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E-NEW', code: 'IL88', normalizedCode: 'IL88', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      { id: 'S-TRF-1', workerId: 'W2', workDate: '2026-12-28', startMinute: 450, endMinute: null, state: 'active', equipmentId: 'E2', siteId: 'S1', notes: '', source: 'server', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  const reval = revalidateWebCheckInDraft(draftWithDirOps, dsAfterCommit, new Date('2026-12-28T08:30:00+07:00'));
  assert.equal(reval.recoveredDirectoryOps.length, 3);
  assert.equal(reval.pendingDirectoryOps.length, 0);

  const applied = applyWebDraftRevalidation(draftWithDirOps, reval);
  assert.equal(applied.didChange, true);
  assert.ok(applied.nextDraft);
  // W-NEW recovered & attached with its equipment + custom time; E-NEW assigned to W1; W2 pruned because transfer committed!
  assert.equal(applied.nextDraft!.selectedMap['W-NEW'], 'E-NEW');
  assert.equal(applied.nextDraft!.customStartMap['W-NEW'], 480);
  assert.equal(applied.nextDraft!.selectedMap['W1'], 'E-NEW');
  assert.equal('W2' in applied.nextDraft!.selectedMap, false);
  assert.equal(applied.nextDraft!.unresolvedDirectoryOps.length, 0);
  assert.equal(hasUnresolvedWebOperations(applied.nextDraft!), false);
});

test('v2.9.2 Build 42: Encrypted logout vault preserves unresolved ops across Sites, hides plaintext/CCCD, isolates identities, and reconciles on login', async () => {
  const backing = new Map<string, string>();
  const storage: DraftStorageAdapter = {
    getItem: (k) => backing.get(k) ?? null,
    setItem: (k, v) => {
      backing.set(k, v);
    },
    removeItem: (k) => {
      backing.delete(k);
    },
    keys: () => Array.from(backing.keys())
  };

  const scopeA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
  const keyA = Buffer.alloc(32, 0x41).toString('base64');
  const scopeB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
  const keyB = Buffer.alloc(32, 0x42).toString('base64');

  // Site 1 has 1 unresolved attendance op (will be committed on server) + 1 unrelated unsent selection + sensitive CCCD in nested form
  const draftS1: WebCheckInDraft = {
    version: 1,
    draftId: 'D-S1',
    operatorScopeId: scopeA,
    siteId: 'S1',
    workDate: '2026-12-28',
    startMinute: 480,
    endMinute: null,
    didManuallyEditStart: false,
    didManuallyEditEnd: false,
    selectedMap: { W1: 'E1', W_UNSENT: 'E2' },
    customStartMap: { W_UNSENT: 500 },
    customEndMap: {},
    recentlyCreatedIds: [],
    query: 'Nguyễn Bí Mật',
    nestedNewWorker: {
      ...emptyNestedNewWorkerDraft(),
      isOpen: true,
      fullName: 'Trần Văn Nháp Riêng',
      identifierText: '001095009876'
    },
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {
      W1: {
        workerId: 'W1',
        label: 'Lê Văn Công',
        sessionId: 'SESS-COMMITTED-1',
        intentFingerprint: 'fp-1',
        approvedFutureStartToday: false,
        workDate: '2026-12-28',
        startMinute: 480,
        endMinute: null,
        equipmentId: 'E1',
        operations: [{ operationId: 'OP-SESS-1', entity: 'session', entityId: 'SESS-COMMITTED-1', baseRevision: 0, payload: {} }]
      }
    },
    unresolvedDirectoryOps: [],
    validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z',
    updatedAt: '2026-12-28T01:05:00Z'
  };

  // Site 2 has 1 server-committed worker_create + 1 genuinely unreceived equipment_create (must stay recoverable with original operationId!)
  const draftS2: WebCheckInDraft = {
    version: 1,
    draftId: 'D-S2',
    operatorScopeId: scopeA,
    siteId: 'S2',
    workDate: '2026-12-28',
    startMinute: 480,
    endMinute: null,
    didManuallyEditStart: false,
    didManuallyEditEnd: false,
    selectedMap: {},
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: [],
    query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(),
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {},
    unresolvedDirectoryOps: [
      {
        id: 'OP-W-S2',
        kind: 'worker_create',
        entityId: 'W-NEW-S2',
        label: 'Phạm Thị Chi',
        cccd: '001090001122',
        operations: [{ operationId: 'OP-W-S2', entity: 'worker', entityId: 'W-NEW-S2', baseRevision: 0, payload: {} }],
        submittedAt: '2026-12-28T01:06:00Z'
      },
      {
        id: 'OP-EQ-LOST-S2',
        kind: 'equipment_create',
        entityId: 'EQ-LOST-S2',
        label: 'EX99',
        canonicalCode: 'EX99',
        targetWorkerId: 'W2',
        operations: [{ operationId: 'OP-EQ-LOST-S2', entity: 'equipment', entityId: 'EQ-LOST-S2', baseRevision: 0, payload: {} }],
        submittedAt: '2026-12-28T01:07:00Z'
      }
    ],
    validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z',
    updatedAt: '2026-12-28T01:07:00Z'
  };

  assert.equal(saveWebCheckInDraft(draftS1, storage).ok, true);
  assert.equal(saveWebCheckInDraft(draftS2, storage).ok, true);

  // 1. Logout vaults ONLY unresolved ops encrypted with AES-256-GCM and wipes ALL plaintext drafts!
  const vaultRes = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, storage);
  assert.equal(vaultRes.ok, true);
  if (vaultRes.ok) {
    assert.equal(vaultRes.vaultedSites, 2);
    assert.equal(vaultRes.vaultedOperations, 3);
  }
  assert.equal(loadWebCheckInDraft('S1', storage), null, 'Plaintext Site 1 draft MUST be wiped on logout');
  assert.equal(loadWebCheckInDraft('S2', storage), null, 'Plaintext Site 2 draft MUST be wiped on logout');

  // Inspect raw storage while logged out: ZERO plaintext worker names, ZERO CCCD, ZERO unsent selections!
  const allRawValues = Array.from(backing.values()).join('\n');
  assert.equal(allRawValues.includes('Trần Văn Nháp Riêng'), false);
  assert.equal(allRawValues.includes('001095009876'), false);
  assert.equal(allRawValues.includes('001090001122'), false);
  assert.equal(allRawValues.includes('Lê Văn Công'), false);
  assert.equal(allRawValues.includes('Phạm Thị Chi'), false);
  assert.equal(allRawValues.includes('EX99'), false);
  assert.ok(backing.has(unresolvedVaultStorageKey(scopeA, 'S1')));
  assert.ok(backing.has(unresolvedVaultStorageKey(scopeA, 'S2')));

  // Authoritative dataset after login: SESS-COMMITTED-1 & W-NEW-S2 were committed; EQ-LOST-S2 never reached server
  const authoritativeDataset: AppDataset = {
    latestSeq: 20,
    sites: [
      { id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'S2', name: 'Site 2', normalizedName: 'site 2', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    workers: [
      { id: 'W1', fullName: 'Lê Văn Công', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W-NEW-S2', fullName: 'Phạm Thị Chi', birthYear: null, cccd: '001090001122', siteId: 'S2', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL01', normalizedCode: 'IL01', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      { id: 'SESS-COMMITTED-1', workerId: 'W1', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  // 2. Unauthorized / different identity (scopeB / keyB) MUST NOT see, decrypt, or delete scopeA's vault!
  const wrongIdentityRes = await restoreAndReconcileVaultedUnresolvedOps(scopeB, keyB, authoritativeDataset, storage);
  assert.equal(wrongIdentityRes.reconciledCount, 0);
  assert.equal(wrongIdentityRes.restoredPendingCount, 0);
  assert.ok(backing.has(unresolvedVaultStorageKey(scopeA, 'S1')), 'Different identity must not destroy operator A vault');

  // 3. Authorized operator A logs back in -> reconciles Site 1 & Site 2 automatically!
  const authRes = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, authoritativeDataset, storage);
  assert.equal(authRes.reconciledCount, 2, 'SESS-COMMITTED-1 and W-NEW-S2 reconciled automatically');
  assert.equal(authRes.restoredPendingCount, 1, 'EQ-LOST-S2 genuinely unreceived -> restored for manual retry');

  // Site 1 had ONLY confirmed attendance + discarded unsent draft -> ZERO draft restored for Site 1!
  assert.equal(loadWebCheckInDraft('S1', storage, scopeA), null);
  assert.equal(backing.has(unresolvedVaultStorageKey(scopeA, 'S1')), false);

  // Site 2 restores ONLY the unreceived OP-EQ-LOST-S2 with its EXACT original operationId & entityId!
  const restoredS2 = loadWebCheckInDraft('S2', storage, scopeA);
  assert.ok(restoredS2);
  assert.equal(restoredS2!.unresolvedDirectoryOps.length, 1);
  assert.equal(restoredS2!.unresolvedDirectoryOps[0].id, 'OP-EQ-LOST-S2');
  assert.equal(restoredS2!.unresolvedDirectoryOps[0].entityId, 'EQ-LOST-S2');
  assert.equal(restoredS2!.unresolvedDirectoryOps[0].operations[0].operationId, 'OP-EQ-LOST-S2');
  assert.equal(Object.keys(restoredS2!.selectedMap).length, 0, 'Confirmed worker_create must not fabricate unsent attendance');
  assert.equal(backing.has(unresolvedVaultStorageKey(scopeA, 'S2')), false);

  // Scope isolation check on live draft too: identity B cannot read identity A's live draft!
  assert.equal(loadWebCheckInDraft('S2', storage, scopeB), null);
});

test('v2.9.3 Web Recovery Isolation: Case A (session expiry + vault-write failure), Case B (same Site two identities), Case C (all 5 interrupted migration boundaries), and legacy Build 40–42 compatibility', async () => {
  const scopeA = '111111111111111111111111';
  const keyA = Buffer.alloc(32, 0x11).toString('base64');
  const scopeB = '222222222222222222222222';
  const keyB = Buffer.alloc(32, 0x22).toString('base64');

  const makeMemStorage = (opts?: {
    failSetPrefix?: string;
    failRemovePrefix?: string;
    failSetPredicate?: (k: string) => boolean;
    failRemovePredicate?: (k: string) => boolean;
  }) => {
    const map = new Map<string, string>();
    let setFilter = opts?.failSetPredicate ?? null;
    let removeFilter = opts?.failRemovePredicate ?? null;
    const adapter: DraftStorageAdapter & {
      map: Map<string, string>;
      setFailSet(fn: ((k: string) => boolean) | null): void;
      setFailRemove(fn: ((k: string) => boolean) | null): void;
    } = {
      map,
      setFailSet: (fn) => {
        setFilter = fn;
      },
      setFailRemove: (fn) => {
        removeFilter = fn;
      },
      getItem: (k) => map.get(k) ?? null,
      setItem: (k, v) => {
        if ((opts?.failSetPrefix && k.startsWith(opts.failSetPrefix)) || (setFilter && setFilter(k))) {
          throw new Error('QuotaExceededError');
        }
        map.set(k, v);
      },
      removeItem: (k) => {
        if ((opts?.failRemovePrefix && k.startsWith(opts.failRemovePrefix)) || (removeFilter && removeFilter(k))) {
          throw new Error('RemoveDeniedError');
        }
        map.delete(k);
      },
      keys: () => Array.from(map.keys())
    };
    return adapter;
  };

  const makeDraft = (
    siteId: string,
    operatorScopeId: string | undefined,
    opId: string,
    workerId: string,
    sessionId: string
  ): WebCheckInDraft => ({
    version: 1,
    draftId: `DRAFT-${opId}`,
    ...(operatorScopeId ? { operatorScopeId } : {}),
    siteId,
    workDate: '2026-12-28',
    startMinute: 480,
    endMinute: null,
    didManuallyEditStart: false,
    didManuallyEditEnd: false,
    selectedMap: { [workerId]: 'E1' },
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: [],
    query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(),
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {
      [workerId]: {
        workerId,
        label: `Worker ${workerId}`,
        sessionId,
        intentFingerprint: `fp-${opId}`,
        approvedFutureStartToday: false,
        workDate: '2026-12-28',
        startMinute: 480,
        endMinute: null,
        equipmentId: 'E1',
        operations: [{ operationId: opId, entity: 'session', entityId: sessionId, baseRevision: 0, payload: {} }]
      }
    },
    unresolvedDirectoryOps: [],
    validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z',
    updatedAt: '2026-12-28T01:05:00Z'
  });

  const baseDataset: AppDataset = {
    latestSeq: 10,
    sites: [
      { id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'S2', name: 'Site 2', normalizedName: 'site 2', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    workers: [
      { id: 'WA', fullName: 'Nguyễn Văn A', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'WB', fullName: 'Trần Thị B', birthYear: 1991, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL01', normalizedCode: 'IL01', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  // --- CASE A: Session expires while vault write FAILS -> Operator B logs into SAME Site -> B cannot access, overwrite, vault, or delete A's op -> A logs back in & recovers! ---
  const stA = makeMemStorage();
  const draftA = makeDraft('S1', scopeA, 'OP-A-1', 'WA', 'SESS-A-1');
  assert.equal(saveWebCheckInDraft(draftA, stA).ok, true);
  assert.ok(stA.map.has(checkInDraftStorageKey('S1', scopeA)));

  // Vault write fails during A's 401 session expiration!
  stA.setFailSet((k) => k.startsWith('il_web_unresolved_recovery_v1_'));
  const expRes = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, stA, { mode: 'session_expired' });
  assert.equal(expRes.ok, false);
  assert.equal(expRes.failedVaultSites, 1);
  // A's scoped draft MUST still exist intact (never deleted when vault failed!)
  assert.ok(stA.map.has(checkInDraftStorageKey('S1', scopeA)));

  // Storage recovers; Operator B logs into the SAME Site S1!
  stA.setFailSet(null);
  assert.equal(loadWebCheckInDraft('S1', stA, scopeB), null, 'B must NOT see A draft');
  assert.equal(countUnresolvedDraftsAcrossSites(stA, scopeB), 0, 'B must NOT count A unresolved ops');

  // B creates & saves their own draft on the SAME Site S1, then logs out!
  const draftB = makeDraft('S1', scopeB, 'OP-B-1', 'WB', 'SESS-B-1');
  assert.equal(saveWebCheckInDraft(draftB, stA).ok, true);
  assert.ok(stA.map.has(checkInDraftStorageKey('S1', scopeA)), 'B save MUST NOT overwrite A draft key');
  assert.ok(stA.map.has(checkInDraftStorageKey('S1', scopeB)));

  const logoutB = await vaultUnresolvedWebOperationsOnLogout(scopeB, keyB, stA, { mode: 'explicit_logout' });
  assert.equal(logoutB.ok, true);
  if (logoutB.ok) {
    assert.equal(logoutB.vaultedSites, 1);
    assert.equal(logoutB.vaultedOperations, 1);
  }
  // A's draft MUST still exist untouched, and B's vault MUST NOT contain A's operation!
  assert.ok(stA.map.has(checkInDraftStorageKey('S1', scopeA)), 'B logout MUST NOT delete or adopt A draft');
  assert.equal(stA.map.has(checkInDraftStorageKey('S1', scopeB)), false);

  // B logs back in -> gets ONLY OP-B-1, NEVER OP-A-1!
  const loginB = await restoreAndReconcileVaultedUnresolvedOps(scopeB, keyB, baseDataset, stA);
  assert.equal(loginB.restoredPendingCount, 1);
  const restoredB = loadWebCheckInDraft('S1', stA, scopeB);
  assert.ok(restoredB);
  assert.deepEqual(Object.keys(restoredB!.unresolvedMap), ['WB']);
  assert.equal(restoredB!.unresolvedMap.WB.operations[0].operationId, 'OP-B-1');

  // A logs back in (now server HAS committed SESS-A-1) -> reconciles A's surviving draft cleanly without touching B's draft!
  const dsWithACommitted: AppDataset = {
    ...baseDataset,
    sessions: [
      { id: 'SESS-A-1', workerId: 'WA', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
    ]
  };
  const loginA = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsWithACommitted, stA);
  assert.equal(loginA.reconciledCount, 1);
  assert.equal(loadWebCheckInDraft('S1', stA, scopeA), null, 'A draft reconciled & cleared');
  assert.ok(loadWebCheckInDraft('S1', stA, scopeB), 'A reconciliation MUST NOT touch B live draft');

  // --- CASE C: Interrupted migration across multiple Sites + plaintext removal failure + vault restoration failure ---
  const stC = makeMemStorage();
  const draftAS1 = makeDraft('S1', scopeA, 'OP-C-S1', 'WA', 'SESS-C-S1');
  const draftAS2 = makeDraft('S2', scopeA, 'OP-C-S2', 'WB', 'SESS-C-S2');
  saveWebCheckInDraft(draftAS1, stC);
  saveWebCheckInDraft(draftAS2, stC);

  // C1. Partial failure across 2 Sites: S1 vault succeeds, S2 vault fails -> S1 vaulted & cleaned, S2 plaintext preserved!
  stC.setFailSet((k) => k === unresolvedVaultStorageKey(scopeA, 'S2'));
  const partialRes = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, stC, { mode: 'session_expired' });
  assert.equal(partialRes.ok, false);
  assert.equal(partialRes.vaultedSites, 1);
  assert.equal(partialRes.failedVaultSites, 1);
  assert.ok(stC.map.has(unresolvedVaultStorageKey(scopeA, 'S1')));
  assert.equal(stC.map.has(checkInDraftStorageKey('S1', scopeA)), false);
  assert.ok(stC.map.has(checkInDraftStorageKey('S2', scopeA)), 'Failed S2 must retain its scoped plaintext copy');

  // C2. Plaintext removal failure AFTER vault write succeeded (now S2 vault succeeds, removeItem fails)
  stC.setFailSet(null);
  stC.setFailRemove((k) => k === checkInDraftStorageKey('S2', scopeA));
  const cleanupFailRes = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, stC, { mode: 'explicit_logout' });
  assert.equal(cleanupFailRes.ok, false);
  assert.equal(cleanupFailRes.failedVaultSites, 0);
  assert.equal(cleanupFailRes.failedCleanupSites, 1);
  assert.ok(stC.map.has(unresolvedVaultStorageKey(scopeA, 'S2')), 'Encrypted vault for S2 written durably');

  // C3. Vault restoration storage-write failure MUST NOT delete the encrypted vault copy!
  stC.setFailRemove(null);
  stC.setFailSet((k) => k === checkInDraftStorageKey('S1', scopeA));
  const restoreFail = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, stC);
  assert.equal(restoreFail.failedRestoreSites, 1);
  assert.ok(restoreFail.error);
  assert.ok(stC.map.has(unresolvedVaultStorageKey(scopeA, 'S1')), 'Vault key MUST remain intact when live restore write fails');

  // C4. Storage recovers -> A logs in again -> BOTH S1 & S2 recovered with exact original operationIds!
  stC.setFailSet(null);
  const restoreOk = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, stC);
  assert.equal(restoreOk.failedRestoreSites, 0);
  assert.equal(loadWebCheckInDraft('S1', stC, scopeA)?.unresolvedMap.WA.operations[0].operationId, 'OP-C-S1');
  assert.equal(loadWebCheckInDraft('S2', stC, scopeA)?.unresolvedMap.WB.operations[0].operationId, 'OP-C-S2');

  // --- COMPATIBILITY: Build 40–41 unowned legacy draft vs Build 42 identity-stamped v1 draft ---
  const stLegacy = makeMemStorage();
  // Unowned Build 40–41 draft (no operatorScopeId) on S1
  const unownedLegacy = makeDraft('S1', undefined, 'OP-LEG-1', 'WA', 'SESS-LEG-1');
  stLegacy.map.set(legacyCheckInDraftStorageKey('S1'), JSON.stringify(unownedLegacy));
  // Build 42 identity-stamped v1 draft on S2 owned by scopeA
  const build42Stamped = makeDraft('S2', scopeA, 'OP-B42-1', 'WB', 'SESS-B42-1');
  stLegacy.map.set(legacyCheckInDraftStorageKey('S2'), JSON.stringify(build42Stamped));

  assert.equal(countUnownedLegacyDrafts(stLegacy), 1);
  // Neither A nor B silently adopts unowned Build 40–41 draft on S1, and neither overwrites or deletes it!
  assert.equal(loadWebCheckInDraft('S1', stLegacy, scopeA), null);
  assert.equal(loadWebCheckInDraft('S1', stLegacy, scopeB), null);
  assert.equal(saveWebCheckInDraft(makeDraft('S1', scopeB, 'OP-B-NEW', 'WB', 'SESS-B-NEW'), stLegacy).ok, true);
  assert.ok(stLegacy.map.has(legacyCheckInDraftStorageKey('S1')), 'Unowned legacy draft preserved untouched');

  // Operator B CANNOT read or vault A's Build 42 stamped v1 draft on S2
  assert.equal(loadWebCheckInDraft('S2', stLegacy, scopeB), null);
  const bLogoutLegacy = await vaultUnresolvedWebOperationsOnLogout(scopeB, keyB, stLegacy, { mode: 'explicit_logout' });
  assert.equal(bLogoutLegacy.ok, true);
  assert.ok(stLegacy.map.has(legacyCheckInDraftStorageKey('S2')), 'B logout MUST NOT touch A Build 42 v1 draft');
  assert.ok(stLegacy.map.has(legacyCheckInDraftStorageKey('S1')), 'B logout MUST NOT touch unowned legacy v1 draft');

  // Operator A CAN load and migrate their own Build 42 stamped v1 draft on S2 into scoped v2!
  const loadedB42 = loadWebCheckInDraft('S2', stLegacy, scopeA);
  assert.ok(loadedB42);
  assert.equal(loadedB42!.unresolvedMap.WB.operations[0].operationId, 'OP-B42-1');
  const migratedA = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, stLegacy);
  assert.equal(migratedA.failedRestoreSites, 0);
  assert.ok(stLegacy.map.has(checkInDraftStorageKey('S2', scopeA)), 'Build 42 stamped v1 draft migrated to scoped v2');
  assert.equal(stLegacy.map.has(legacyCheckInDraftStorageKey('S2')), false, 'Old Build 42 v1 key removed after v2 migration');
  assert.ok(stLegacy.map.has(legacyCheckInDraftStorageKey('S1')), 'Unowned legacy v1 draft STILL preserved untouched');
});

test('v2.9.4 Web Draft Migration Safety: Case A (coexisting v1+v2 reconciliation), Case B (unique unresolved ops in both), Case C (storage failures at every boundary), Case D (two-identity & Build 40-42 compatibility)', async () => {
  const scopeA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
  const keyA = Buffer.alloc(32, 0xaa).toString('base64');
  const scopeB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
  const keyB = Buffer.alloc(32, 0xbb).toString('base64');

  const makeStorage = () => {
    const map = new Map<string, string>();
    let failSet: ((k: string) => boolean) | null = null;
    let failRemove: ((k: string) => boolean) | null = null;
    const adapter: DraftStorageAdapter & {
      map: Map<string, string>;
      setFailSet(fn: ((k: string) => boolean) | null): void;
      setFailRemove(fn: ((k: string) => boolean) | null): void;
      reorderKeys(order: string[]): void;
    } = {
      map,
      setFailSet: (fn) => { failSet = fn; },
      setFailRemove: (fn) => { failRemove = fn; },
      reorderKeys: (order) => {
        const snapshot = new Map(map);
        map.clear();
        for (const k of order) {
          if (snapshot.has(k)) map.set(k, snapshot.get(k)!);
        }
        for (const [k, v] of snapshot) {
          if (!map.has(k)) map.set(k, v);
        }
      },
      getItem: (k) => map.get(k) ?? null,
      setItem: (k, v) => {
        if (failSet && failSet(k)) throw new Error('QuotaExceededError');
        map.set(k, v);
      },
      removeItem: (k) => {
        if (failRemove && failRemove(k)) throw new Error('RemoveDeniedError');
        map.delete(k);
      },
      keys: () => Array.from(map.keys())
    };
    return adapter;
  };

  const mkGroup = (wid: string, opId: string, sid: string, eqId: string, startMinute = 480): UnresolvedCheckInGroup => ({
    workerId: wid,
    label: `Worker ${wid}`,
    sessionId: sid,
    intentFingerprint: `fp-${opId}`,
    approvedFutureStartToday: false,
    workDate: '2026-12-28',
    startMinute,
    endMinute: null,
    equipmentId: eqId,
    operations: [
      { operationId: opId, entity: 'session', entityId: sid, baseRevision: 0, payload: { session: { id: sid, workerId: wid, equipmentId: eqId, startMinute } } }
    ]
  });

  const mkDirOp = (id: string, kind: 'worker_create' | 'equipment_create', entityId: string, label: string) => ({
    id,
    kind,
    entityId,
    label,
    ...(kind === 'equipment_create' ? { canonicalCode: label } : {}),
    operations: [{ operationId: id, entity: kind === 'worker_create' ? ('worker' as const) : ('equipment' as const), entityId, baseRevision: 0, payload: {} }],
    submittedAt: '2026-12-28T01:00:00Z'
  });

  const mkDraft = (overrides: Partial<WebCheckInDraft> = {}): WebCheckInDraft => ({
    version: 1,
    draftId: 'D-BASE',
    operatorScopeId: scopeA,
    siteId: 'S1',
    workDate: '2026-12-28',
    startMinute: 480,
    endMinute: null,
    didManuallyEditStart: false,
    didManuallyEditEnd: false,
    selectedMap: {},
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: [],
    query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(),
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {},
    unresolvedDirectoryOps: [],
    validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z',
    updatedAt: '2026-12-28T01:00:00Z',
    ...overrides
  });

  const baseDataset: AppDataset = {
    latestSeq: 10,
    sites: [
      { id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'S2', name: 'Site 2', normalizedName: 'site 2', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    workers: [
      { id: 'WA', fullName: 'Nguyễn Văn A', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'WB', fullName: 'Trần Thị B', birthYear: 1991, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'WC', fullName: 'Lê Văn C', birthYear: 1992, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'WD', fullName: 'Phạm Thị D', birthYear: 1993, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL01', normalizedCode: 'IL01', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E2', code: 'IL02', normalizedCode: 'IL02', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E3', code: 'IL03', normalizedCode: 'IL03', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E4', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  // --- CASE A: Legacy v1 has OP-A; v2 migration succeeds while v1 removal fails; operator adds OP-B to v2; server commits OP-A only ---
  for (const keyOrder of ['v2_first', 'v1_first'] as const) {
    const st = makeStorage();
    const v1Key = legacyCheckInDraftStorageKey('S1');
    const v2Key = checkInDraftStorageKey('S1', scopeA);

    const legacyV1 = mkDraft({
      draftId: 'D-V1',
      selectedMap: { WA: 'E1' },
      unresolvedMap: { WA: mkGroup('WA', 'OP-A', 'SESS-A', 'E1') }
    });
    st.map.set(v1Key, JSON.stringify(legacyV1));

    // Inject v1 removal failure during migration + subsequent edit adding OP-B to v2
    st.setFailRemove((k) => k === v1Key);
    const v2Updated = mkDraft({
      draftId: 'D-V2',
      selectedMap: { WA: 'E1', WB: 'E2' },
      customStartMap: { WB: 510 },
      unresolvedMap: {
        WA: mkGroup('WA', 'OP-A', 'SESS-A', 'E1'),
        WB: mkGroup('WB', 'OP-B', 'SESS-B', 'E2', 510)
      },
      updatedAt: '2026-12-28T01:10:00Z'
    });
    const saveRes = saveWebCheckInDraft(v2Updated, st);
    assert.equal(saveRes.ok, true);
    if (saveRes.ok) assert.equal(saveRes.legacyCleanupFailed, true);
    assert.ok(st.map.has(v1Key) && st.map.has(v2Key), 'Both v1 and v2 coexist after v1 removeItem failure');
    assert.equal(countUnresolvedDraftsAcrossSites(st, scopeA), 1, 'Coexisting v1+v2 for one Site must count as 1 Site, not 2');

    // Test BOTH storage enumeration orders (v2 before v1 AND v1 before v2)
    st.setFailRemove(null);
    st.reorderKeys(keyOrder === 'v2_first' ? [v2Key, v1Key] : [v1Key, v2Key]);

    const dsACommitted: AppDataset = {
      ...baseDataset,
      sessions: [
        { id: 'SESS-A', workerId: 'WA', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
      ]
    };

    const rec1 = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(rec1.reconciledCount, 1, `[${keyOrder}] OP-A reconciled exactly once (never double-counted)`);
    assert.equal(rec1.failedRestoreSites, 0);
    assert.equal(rec1.failedCleanupSites, 0);
    assert.equal(st.map.has(v1Key), false, `[${keyOrder}] Obsolete v1 key removed ONLY after reconciled v2 saved`);
    assert.ok(st.map.has(v2Key), `[${keyOrder}] Reconciled v2 draft preserved`);

    const loadedAfter = loadWebCheckInDraft('S1', st, scopeA);
    assert.ok(loadedAfter);
    assert.equal('WA' in loadedAfter!.unresolvedMap, false, `[${keyOrder}] Confirmed OP-A pruned`);
    assert.equal('WA' in loadedAfter!.selectedMap, false);
    assert.deepEqual(Object.keys(loadedAfter!.unresolvedMap), ['WB'], `[${keyOrder}] Unresolved OP-B preserved intact`);
    assert.equal(loadedAfter!.unresolvedMap.WB.operations[0].operationId, 'OP-B');
    assert.equal(loadedAfter!.unresolvedMap.WB.sessionId, 'SESS-B');
    assert.equal(loadedAfter!.customStartMap.WB, 510);

    // Repeated reconciliation MUST be 100% idempotent
    const rec2 = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(rec2.reconciledCount, 0);
    assert.equal(rec2.failedRestoreSites, 0);
    assert.equal(rec2.failedCleanupSites, 0);
    const loadedRepeat = loadWebCheckInDraft('S1', st, scopeA);
    assert.deepEqual(Object.keys(loadedRepeat!.unresolvedMap), ['WB']);
    assert.equal(loadedRepeat!.unresolvedMap.WB.operations[0].operationId, 'OP-B');

    // Retrying OP-B uses exact original operationId and NEVER includes OP-A
    const planB = planBulkCheckInGroupRetry({
      workerId: 'WB',
      currentIntentFingerprint: 'fp-OP-B',
      unresolved: loadedRepeat!.unresolvedMap.WB
    });
    assert.equal(planB.mode, 'replay_unresolved');
    assert.equal(planB.group.operations[0].operationId, 'OP-B');
  }

  // --- CASE B: Both coexisting v1 and v2 contain unique unresolved attendance + directory ops, plus stale v1 unsent selection vs newer v2 edits ---
  {
    const st = makeStorage();
    const v1Key = legacyCheckInDraftStorageKey('S1');
    const v2Key = checkInDraftStorageKey('S1', scopeA);

    const legacyV1 = mkDraft({
      draftId: 'D-V1-OLD',
      workDate: '2026-12-28',
      startMinute: 450,
      query: 'stale-v1-query',
      selectedMap: { WA: 'E1', WC: 'E3' }, // WC is stale ordinary unsent selection in v1 -> MUST NOT resurrect!
      customStartMap: { WA: 465, WC: 465 },
      nestedNewWorker: { ...emptyNestedNewWorkerDraft(), isOpen: true, fullName: 'Stale V1 Nested' },
      unresolvedMap: { WA: mkGroup('WA', 'OP-ATT-V1', 'SESS-V1', 'E1', 465) },
      unresolvedDirectoryOps: [mkDirOp('OP-DIR-V1', 'equipment_create', 'EQ-V1', 'IL91')]
    });
    const newerV2 = mkDraft({
      draftId: 'D-V2-NEW',
      workDate: '2026-12-28',
      startMinute: 480,
      query: 'newer-v2-query',
      selectedMap: { WB: 'E2', WD: 'E4' }, // WD is newer v2 unsent edit -> MUST be preserved!
      customStartMap: { WD: 525 },
      nestedNewWorker: { ...emptyNestedNewWorkerDraft(), isOpen: true, fullName: 'Newer V2 Nested' },
      unresolvedMap: { WB: mkGroup('WB', 'OP-ATT-V2', 'SESS-V2', 'E2', 480) },
      unresolvedDirectoryOps: [mkDirOp('OP-DIR-V2', 'worker_create', 'W-V2', 'Đỗ Văn Mới')],
      updatedAt: '2026-12-28T02:00:00Z'
    });
    st.map.set(v1Key, JSON.stringify(legacyV1));
    st.map.set(v2Key, JSON.stringify(newerV2));

    // Even direct loadWebCheckInDraft merges unique unresolved ops from v1 without resurrecting stale WC or overwriting newer v2 edits!
    const directLoaded = loadWebCheckInDraft('S1', st, scopeA);
    assert.ok(directLoaded);
    assert.equal(directLoaded!.draftId, 'D-V2-NEW');
    assert.equal(directLoaded!.query, 'newer-v2-query');
    assert.equal(directLoaded!.nestedNewWorker.fullName, 'Newer V2 Nested');
    assert.equal(directLoaded!.selectedMap.WD, 'E4');
    assert.equal(directLoaded!.customStartMap.WD, 525);
    assert.equal('WC' in directLoaded!.selectedMap, false, 'Stale v1 unsent selection WC MUST NOT be resurrected');
    assert.equal(directLoaded!.unresolvedMap.WA.operations[0].operationId, 'OP-ATT-V1');
    assert.equal(directLoaded!.unresolvedMap.WB.operations[0].operationId, 'OP-ATT-V2');
    assert.deepEqual(directLoaded!.unresolvedDirectoryOps.map((o) => o.id).sort(), ['OP-DIR-V1', 'OP-DIR-V2']);

    // Post-login reconciliation preserves ALL 4 unique unresolved ops + newer v2 edits, strips stale WC, and cleans up obsolete v1
    const recB = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, st);
    assert.equal(recB.failedRestoreSites, 0);
    assert.equal(recB.failedCleanupSites, 0);
    assert.equal(st.map.has(v1Key), false);
    const mergedAfter = loadWebCheckInDraft('S1', st, scopeA);
    assert.ok(mergedAfter);
    assert.equal(mergedAfter!.query, 'newer-v2-query');
    assert.equal(mergedAfter!.nestedNewWorker.fullName, 'Newer V2 Nested');
    assert.equal(mergedAfter!.selectedMap.WD, 'E4');
    assert.equal(mergedAfter!.customStartMap.WD, 525);
    assert.equal('WC' in mergedAfter!.selectedMap, false);
    assert.equal(mergedAfter!.unresolvedMap.WA.operations[0].operationId, 'OP-ATT-V1');
    assert.equal(mergedAfter!.customStartMap.WA, 465);
    assert.equal(mergedAfter!.unresolvedMap.WB.operations[0].operationId, 'OP-ATT-V2');
    assert.deepEqual(mergedAfter!.unresolvedDirectoryOps.map((o) => o.id).sort(), ['OP-DIR-V1', 'OP-DIR-V2']);

    // Logout vaulting with coexisting v1 + v2 ALSO merges into ONE vault entry with newer v2 metadata and both unique ops
    st.map.set(v1Key, JSON.stringify(legacyV1));
    st.map.set(v2Key, JSON.stringify(newerV2));
    const vaultRes = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, st, { mode: 'explicit_logout' });
    assert.equal(vaultRes.ok, true);
    if (vaultRes.ok) {
      assert.equal(vaultRes.vaultedSites, 1, 'Coexisting v1+v2 for S1 vaults as 1 Site');
      assert.equal(vaultRes.vaultedOperations, 4, 'All 4 unique unresolved ops vaulted');
    }
    assert.equal(st.map.has(v1Key), false);
    assert.equal(st.map.has(v2Key), false);
    assert.ok(st.map.has(unresolvedVaultStorageKey(scopeA, 'S1')));

    const recFromVault = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, st);
    assert.equal(recFromVault.restoredPendingCount, 4);
    const afterVault = loadWebCheckInDraft('S1', st, scopeA);
    assert.deepEqual(Object.keys(afterVault!.unresolvedMap).sort(), ['WA', 'WB']);
    assert.deepEqual(afterVault!.unresolvedDirectoryOps.map((o) => o.id).sort(), ['OP-DIR-V1', 'OP-DIR-V2']);
    assert.equal('WC' in afterVault!.selectedMap, false, 'Vault never resurrects stale unsent selections');
  }

  // --- CASE C: Interrupted migration & storage failures at every boundary (v2 write fail, v1 remove fail, vault remove fail, restart before cleanup) ---
  {
    const st = makeStorage();
    const v1Key = legacyCheckInDraftStorageKey('S1');
    const v2Key = checkInDraftStorageKey('S1', scopeA);
    const vaultKey = unresolvedVaultStorageKey(scopeA, 'S1');

    // Seed v1 (OP-A confirmed + OP-V1-ONLY pending) + v2 (OP-B pending)
    st.map.set(
      v1Key,
      JSON.stringify(
        mkDraft({
          draftId: 'D-V1',
          selectedMap: { WA: 'E1', WC: 'E3' },
          unresolvedMap: {
            WA: mkGroup('WA', 'OP-A', 'SESS-A', 'E1'),
            WC: mkGroup('WC', 'OP-V1-ONLY', 'SESS-V1-ONLY', 'E3')
          }
        })
      )
    );
    st.map.set(
      v2Key,
      JSON.stringify(
        mkDraft({
          draftId: 'D-V2',
          selectedMap: { WB: 'E2' },
          unresolvedMap: { WB: mkGroup('WB', 'OP-B', 'SESS-B', 'E2') }
        })
      )
    );

    const dsACommitted: AppDataset = {
      ...baseDataset,
      sessions: [
        { id: 'SESS-A', workerId: 'WA', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
      ]
    };

    // C1. Failure while writing reconciled v2 -> MUST NOT delete v1 (which holds OP-V1-ONLY) or v2 (which holds OP-B)!
    st.setFailSet((k) => k === v2Key);
    const failWrite = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(failWrite.failedRestoreSites, 1);
    assert.ok(failWrite.error);
    assert.ok(st.map.has(v1Key), 'v1 MUST NOT be deleted when reconciled v2 write fails');
    assert.ok(st.map.has(v2Key), 'v2 MUST NOT be deleted when reconciled v2 write fails');

    // C2. v2 write succeeds, but removing legacy v1 fails -> reconciled v2 has BOTH OP-B & OP-V1-ONLY, failedCleanupSites reported
    st.setFailSet(null);
    st.setFailRemove((k) => k === v1Key);
    const failV1Remove = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(failV1Remove.failedRestoreSites, 0);
    assert.equal(failV1Remove.failedCleanupSites, 1);
    assert.ok(failV1Remove.error);
    assert.ok(st.map.has(v1Key), 'v1 still present after injected removeItem failure');
    const persistedV2 = JSON.parse(st.map.get(v2Key)!) as WebCheckInDraft;
    assert.deepEqual(Object.keys(persistedV2.unresolvedMap).sort(), ['WB', 'WC']);

    // C3. Restart / re-authenticate before cleanup completes (now remove succeeds) -> reconciles cleanly, removes v1, preserves WB & WC!
    st.setFailRemove(null);
    const retryAfterCleanupFail = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(retryAfterCleanupFail.failedRestoreSites, 0);
    assert.equal(retryAfterCleanupFail.failedCleanupSites, 0);
    assert.equal(st.map.has(v1Key), false, 'Obsolete v1 cleaned up on subsequent re-auth');
    const finalAfterC3 = loadWebCheckInDraft('S1', st, scopeA);
    assert.deepEqual(Object.keys(finalAfterC3!.unresolvedMap).sort(), ['WB', 'WC']);

    // C4. Vault obsolete-copy removal failure -> live v2 saved durably, vault stays until next login, next login cleans vault idempotently
    const vOut = await vaultUnresolvedWebOperationsOnLogout(scopeA, keyA, st, { mode: 'explicit_logout' });
    assert.equal(vOut.ok, true);
    assert.ok(st.map.has(vaultKey));

    st.setFailRemove((k) => k === vaultKey);
    const failVaultRemove = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(failVaultRemove.failedRestoreSites, 0);
    assert.equal(failVaultRemove.failedCleanupSites, 1);
    assert.ok(st.map.has(v2Key), 'Live v2 restored durably even when vault removeItem fails');
    assert.ok(st.map.has(vaultKey), 'Vault still present after removeItem failure');

    st.setFailRemove(null);
    const cleanAfterVaultFail = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, dsACommitted, st);
    assert.equal(cleanAfterVaultFail.failedRestoreSites, 0);
    assert.equal(cleanAfterVaultFail.failedCleanupSites, 0);
    assert.equal(st.map.has(vaultKey), false, 'Obsolete vault cleaned up on retry');
    assert.deepEqual(Object.keys(loadWebCheckInDraft('S1', st, scopeA)!.unresolvedMap).sort(), ['WB', 'WC']);
  }

  // --- CASE D: Two identities on SAME Site + unowned Build 40–41 draft + Build 42 vault compatibility ---
  {
    const st = makeStorage();
    const v1KeyS1 = legacyCheckInDraftStorageKey('S1');
    const v1KeyS2 = legacyCheckInDraftStorageKey('S2');

    // S1 has Identity A's Build 42 stamped v1 + Identity A's v2 + Identity B's v2
    st.map.set(v1KeyS1, JSON.stringify(mkDraft({ siteId: 'S1', operatorScopeId: scopeA, unresolvedMap: { WA: mkGroup('WA', 'OP-A1', 'SESS-A1', 'E1') }, selectedMap: { WA: 'E1' } })));
    st.map.set(checkInDraftStorageKey('S1', scopeA), JSON.stringify(mkDraft({ siteId: 'S1', operatorScopeId: scopeA, unresolvedMap: { WB: mkGroup('WB', 'OP-A2', 'SESS-A2', 'E2') }, selectedMap: { WB: 'E2' } })));
    st.map.set(checkInDraftStorageKey('S1', scopeB), JSON.stringify(mkDraft({ siteId: 'S1', operatorScopeId: scopeB, unresolvedMap: { WC: mkGroup('WC', 'OP-B1', 'SESS-B1', 'E3') }, selectedMap: { WC: 'E3' } })));

    // S2 has an unowned Build 40–41 legacy draft (no operatorScopeId)
    st.map.set(v1KeyS2, JSON.stringify(mkDraft({ siteId: 'S2', operatorScopeId: undefined, unresolvedMap: { WD: mkGroup('WD', 'OP-UNOWNED', 'SESS-UNOWNED', 'E4') }, selectedMap: { WD: 'E4' } })));

    // Identity B reconciles -> touches ONLY B's v2, never reads/merges/deletes A's v1/v2 or unowned S2!
    const recB = await restoreAndReconcileVaultedUnresolvedOps(scopeB, keyB, baseDataset, st);
    assert.equal(recB.failedRestoreSites, 0);
    assert.ok(st.map.has(v1KeyS1), 'B MUST NOT delete A stamped v1');
    assert.ok(st.map.has(checkInDraftStorageKey('S1', scopeA)), 'B MUST NOT touch A v2');
    assert.ok(st.map.has(v1KeyS2), 'B MUST NOT touch unowned Build 40–41 draft');
    assert.deepEqual(Object.keys(loadWebCheckInDraft('S1', st, scopeB)!.unresolvedMap), ['WC']);

    // Identity A reconciles -> merges A's v1+v2 safely without touching B's v2 or unowned S2!
    const recA = await restoreAndReconcileVaultedUnresolvedOps(scopeA, keyA, baseDataset, st);
    assert.equal(recA.failedRestoreSites, 0);
    assert.equal(st.map.has(v1KeyS1), false, 'A obsolete v1 cleaned up');
    assert.deepEqual(Object.keys(loadWebCheckInDraft('S1', st, scopeA)!.unresolvedMap).sort(), ['WA', 'WB']);
    assert.deepEqual(Object.keys(loadWebCheckInDraft('S1', st, scopeB)!.unresolvedMap), ['WC']);
    assert.ok(st.map.has(v1KeyS2), 'Unowned Build 40–41 draft STILL preserved untouched');
    assert.equal(countUnownedLegacyDrafts(st), 1);
  }
});

test('v2.10.0 Durable Checkout Recovery & Wall-Clock vs Elapsed Duration Formatting', async () => {
  // 1. Wall-clock Vietnamese HhMM vs compact H:MM elapsed duration formatting
  assert.equal(formatWallClockVietnamese(7 * 60 + 30), '7h30');
  assert.equal(formatWallClockVietnamese(11 * 60 + 45), '11h45');
  assert.equal(formatWallClockVietnamese(12 * 60), '12h00');
  assert.equal(formatWallClockVietnamese(13 * 60), '13h00');
  assert.equal(
    formatWallClockRangeVietnamese({
      id: 'S1', workerId: 'W1', workDate: '2026-12-28', startMinute: 450, endMinute: 720,
      state: 'completed', equipmentId: 'E1', siteId: 'SITE1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1
    }),
    '7h30–12h00'
  );
  assert.equal(formatDurationHMM(35), '0:35');
  assert.equal(formatDurationHMM(240), '4:00');
  assert.equal(formatDurationHMM(255), '4:15');
  assert.equal(formatDurationHMM(510), '8:30');
  assert.equal(formatDurationHMM(182 * 60 + 35), '182:35');

  const scopeA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
  const keyA = Buffer.alloc(32, 0xa1).toString('base64');
  const scopeB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
  const keyB = Buffer.alloc(32, 0xb2).toString('base64');

  const map = new Map<string, string>();
  let failSet: ((k: string) => boolean) | null = null;
  const st: DraftStorageAdapter = {
    getItem: (k) => map.get(k) ?? null,
    setItem: (k, v) => {
      if (failSet && failSet(k)) throw new Error('QuotaExceededError');
      map.set(k, v);
    },
    removeItem: (k) => { map.delete(k); },
    keys: () => Array.from(map.keys())
  };

  // 2. Coexistence of independent check-in and checkout drafts on same Site + zero-loop fingerprint
  const inDraft: WebCheckInDraft = {
    version: 1, draftId: 'IN-1', operatorScopeId: scopeA, siteId: 'S1', workDate: '2026-12-28',
    startMinute: 480, endMinute: null, didManuallyEditStart: false, didManuallyEditEnd: false,
    selectedMap: { W1: 'E1' }, customStartMap: {}, customEndMap: {}, recentlyCreatedIds: [], query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(), nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [], unresolvedMap: {}, unresolvedDirectoryOps: [], validationMessage: null,
    createdAt: '2026-12-28T01:00:00Z', updatedAt: '2026-12-28T01:00:00Z'
  };
  const outDraft: WebCheckOutDraft = {
    version: 1, workflowType: 'checkout', draftId: 'OUT-1', operatorScopeId: scopeA, siteId: 'S1', workDate: '2026-12-28',
    selectedSessionIds: ['SESS-1', 'SESS-2'],
    sessionContextMap: {
      'SESS-1': { sessionId: 'SESS-1', workerId: 'W1', label: 'Nguyễn Văn An', startMinute: 450, equipmentId: 'E1', equipmentCode: 'IL01', baseRevision: 1 },
      'SESS-2': { sessionId: 'SESS-2', workerId: 'W2', label: 'Trần Thị Bình', startMinute: 480, equipmentId: 'E2', equipmentCode: 'IL02', baseRevision: 1 }
    },
    sharedEndMinute: 1005, // explicit 16:45
    useCurrentTime: false,
    didManuallyEditSharedEnd: true,
    customEndMap: { 'SESS-1': 990 },
    unresolvedMap: {
      'SESS-1': {
        sessionId: 'SESS-1', workerId: 'W1', label: 'Nguyễn Văn An', targetEnd: 990, baseRevision: 1,
        startMinute: 450, equipmentCode: 'IL01',
        operations: [{ operationId: 'OP-CO-1', entity: 'session', entityId: 'SESS-1', baseRevision: 1, payload: {} }]
      }
    },
    failedMessagesBySessionId: {},
    validationMessage: null,
    createdAt: '2026-12-28T08:00:00Z', updatedAt: '2026-12-28T08:00:00Z'
  };

  assert.equal(saveWebCheckInDraft(inDraft, st).ok, true);
  assert.equal(saveWebCheckOutDraft(outDraft, st).ok, true);
  assert.equal(
    webCheckOutDraftContentFingerprint(outDraft),
    webCheckOutDraftContentFingerprint({ ...outDraft, updatedAt: '2026-12-28T09:59:59Z' }),
    'Fingerprint ignores updatedAt -> zero idle writes'
  );

  // Clearing check-in draft MUST NOT touch checkout draft!
  clearWebCheckInDraft('S1', st, scopeA);
  assert.equal(loadWebCheckInDraft('S1', st, scopeA), null);
  const loadedOut = loadWebCheckOutDraft('S1', st, scopeA);
  assert.ok(loadedOut);
  assert.equal(loadedOut!.sharedEndMinute, 1005);
  assert.equal(loadedOut!.customEndMap['SESS-1'], 990);

  // 3. Discarding ordinary work preserves unresolved submission OP-CO-1
  const discarded = discardOrdinaryWebCheckOutWork(loadedOut!);
  assert.ok(discarded);
  assert.deepEqual(discarded!.selectedSessionIds, ['SESS-1']);
  assert.equal(discarded!.unresolvedMap['SESS-1'].operations[0].operationId, 'OP-CO-1');

  // 4. Session-specific identity protection: W2 completed SESS-2 externally & started NEW SESS-2-NEW -> MUST NOT select/close SESS-2-NEW!
  const ds: AppDataset = {
    latestSeq: 20,
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Thị Bình', birthYear: 1988, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL01', normalizedCode: 'IL01', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E2', code: 'IL02', normalizedCode: 'IL02', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [
      { id: 'SESS-1', workerId: 'W1', workDate: '2026-12-28', startMinute: 450, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 },
      { id: 'SESS-2', workerId: 'W2', workDate: '2026-12-28', startMinute: 480, endMinute: 720, state: 'completed', equipmentId: 'E2', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 2 },
      { id: 'SESS-2-NEW', workerId: 'W2', workDate: '2026-12-28', startMinute: 780, endMinute: null, state: 'active', equipmentId: 'E2', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };
  const reval = revalidateWebCheckOutDraft(loadedOut!, ds, new Date('2026-12-28T09:00:00Z'));
  assert.deepEqual(reval.externallyCompletedSessionIds, ['SESS-2']);
  assert.ok(reval.conflicts.some((c) => c.kind === 'worker_started_new_session'));
  const applied = applyWebCheckOutDraftRevalidation(loadedOut!, reval);
  assert.ok(applied.nextDraft);
  assert.deepEqual(applied.nextDraft!.selectedSessionIds, ['SESS-1']);
  assert.equal(applied.nextDraft!.selectedSessionIds.includes('SESS-2-NEW'), false);

  // 5. Identity isolation + AES-256-GCM vaulting across logout & 401 expiry
  failSet = (k) => k === unresolvedCheckOutVaultStorageKey(scopeA, 'S1');
  const failExp = await vaultUnresolvedWebCheckOutOperationsOnLogout(scopeA, keyA, st, { mode: 'session_expired' });
  assert.equal(failExp.ok, false);
  assert.ok(map.has(checkOutDraftStorageKey('S1', scopeA)), 'Failed vault write keeps scoped plaintext intact');
  assert.equal(loadWebCheckOutDraft('S1', st, scopeB), null, 'Identity B cannot read Identity A checkout draft');

  failSet = null;
  const vaultOk = await vaultUnresolvedWebCheckOutOperationsOnLogout(scopeA, keyA, st, { mode: 'explicit_logout' });
  assert.equal(vaultOk.ok, true);
  assert.ok(map.has(unresolvedCheckOutVaultStorageKey(scopeA, 'S1')));
  assert.equal(map.has(checkOutDraftStorageKey('S1', scopeA)), false);

  // Identity B login MUST NOT decrypt or delete Identity A checkout vault
  const bRestore = await restoreAndReconcileVaultedCheckOutOps(scopeB, keyB, ds, st);
  assert.equal(bRestore.restoredPendingCount, 0);
  assert.ok(map.has(unresolvedCheckOutVaultStorageKey(scopeA, 'S1')));

  // Identity A logs back in -> OP-CO-1 restored with exact original operationId!
  const aRestore = await restoreAndReconcileVaultedCheckOutOps(scopeA, keyA, ds, st);
  assert.equal(aRestore.restoredPendingCount, 1);
  const restoredA = loadWebCheckOutDraft('S1', st, scopeA);
  assert.equal(restoredA?.unresolvedMap['SESS-1'].operations[0].operationId, 'OP-CO-1');
  assert.equal(map.has(unresolvedCheckOutVaultStorageKey(scopeA, 'S1')), false);

  // Once server commits SESS-1 with targetEnd 990 & revision 2 -> next reconciliation confirms & clears!
  const dsCommitted: AppDataset = {
    ...ds,
    sessions: ds.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, endMinute: 990, state: 'completed' as const, revision: 2 } : s))
  };
  const aConfirm = await restoreAndReconcileVaultedCheckOutOps(scopeA, keyA, dsCommitted, st);
  assert.equal(aConfirm.reconciledCount, 1);
  assert.equal(loadWebCheckOutDraft('S1', st, scopeA), null);
});

test('v2.10.1 P1 Checkout Integrity: exact intent/opId preservation, reconciled changed intent, and remote baseline conflict detection', () => {
  const dsBase: AppDataset = {
    latestSeq: 30,
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Thị An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Văn Bình', birthYear: 1988, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E2', code: 'IL09', normalizedCode: 'IL09', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E3', code: 'IL13', normalizedCode: 'IL13', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [
      { id: 'A1', equipmentId: 'E1', workerId: 'W1', sessionId: 'SESS-1', siteId: 'S1', workDate: '2026-12-28', assignedAt: '2026-12-28T01:00:00Z', returnedAt: null, notes: '', updatedAt: '', revision: 1 }
    ],
    sessions: [
      { id: 'SESS-1', workerId: 'W1', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 },
      { id: 'SESS-2', workerId: 'W2', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E2', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  const fixedNow = new Date('2026-12-28T10:30:00Z'); // 17:30 VN
  const origOps = buildCheckoutSessionOps(dsBase, dsBase.sessions[0], 990, fixedNow);
  const unresolved: UnresolvedCheckoutGroup = {
    sessionId: 'SESS-1',
    workerId: 'W1',
    label: 'Nguyễn Thị An',
    targetEnd: 990,
    baseRevision: 1,
    startMinute: 480,
    equipmentId: 'E1',
    equipmentCode: 'IL04',
    operations: origOps
  };

  // 1. Unchanged target -> MUST replay exact original operationIds & payload
  const replay = planBulkCheckoutGroupRetry({ sessionId: 'SESS-1', targetEnd: 990, unresolved });
  assert.equal(replay.mode, 'replay_unresolved');
  if (replay.mode === 'replay_unresolved') {
    assert.equal(replay.group.operations[0].operationId, origOps[0].operationId);
  }

  // 2. Changed target (16h30 -> 17h00) WITHOUT freshDataset -> need_refresh
  const needRef = planBulkCheckoutGroupRetry({ sessionId: 'SESS-1', targetEnd: 1020, unresolved, freshDataset: null });
  assert.equal(needRef.mode, 'need_refresh');

  // 3. Changed target when server ALREADY committed our 16h30 op -> already_confirmed (NEVER overwrite with 17h00!)
  const dsCommittedOrig: AppDataset = {
    ...dsBase,
    sessions: dsBase.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, state: 'completed' as const, endMinute: 990, revision: 2 } : s))
  };
  const alreadyConf = planBulkCheckoutGroupRetry({ sessionId: 'SESS-1', targetEnd: 1020, unresolved, freshDataset: dsCommittedOrig });
  assert.equal(alreadyConf.mode, 'already_confirmed');

  // 4. Changed target when another device edited SESS-1 (start/equipment/revision) -> reconcile_conflict (NEVER build fresh blindly!)
  const dsRemoteEdited: AppDataset = {
    ...dsBase,
    sessions: dsBase.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, startMinute: 510, equipmentId: 'E3', revision: 2 } : s))
  };
  const conflictPlan = planBulkCheckoutGroupRetry({ sessionId: 'SESS-1', targetEnd: 1020, unresolved, freshDataset: dsRemoteEdited });
  assert.equal(conflictPlan.mode, 'reconcile_conflict');

  // 5. Changed target when server confirms SESS-1 STILL active & untouched at rev 1 -> build_fresh (clearUnresolved: true)
  const freshPlan = planBulkCheckoutGroupRetry({ sessionId: 'SESS-1', targetEnd: 1020, unresolved, freshDataset: dsBase });
  assert.equal(freshPlan.mode, 'build_fresh');
  if (freshPlan.mode === 'build_fresh') {
    assert.equal(freshPlan.clearUnresolved, true);
    const newOps = buildCheckoutSessionOps(dsBase, freshPlan.session, 1020, fixedNow);
    assert.notEqual(newOps[0].operationId, origOps[0].operationId, 'Changed intent MUST mint brand-new operationId');
  }

  // 6. P1 #2: Baseline context revalidation detects revision-only edit, start-time edit, and equipment/custody change!
  const draft: WebCheckOutDraft = {
    version: 1,
    workflowType: 'checkout',
    draftId: 'D-REV',
    siteId: 'S1',
    workDate: '2026-12-28',
    selectedSessionIds: ['SESS-1', 'SESS-2'],
    sessionContextMap: {
      'SESS-1': { sessionId: 'SESS-1', workerId: 'W1', label: 'Nguyễn Thị An', startMinute: 480, equipmentId: 'E1', equipmentCode: 'IL04', baseRevision: 1 },
      'SESS-2': { sessionId: 'SESS-2', workerId: 'W2', label: 'Trần Văn Bình', startMinute: 480, equipmentId: 'E2', equipmentCode: 'IL09', baseRevision: 1 }
    },
    sharedEndMinute: 990,
    useCurrentTime: false,
    didManuallyEditSharedEnd: false,
    customEndMap: {},
    unresolvedMap: {},
    failedMessagesBySessionId: {},
    validationMessage: null,
    createdAt: '2026-12-28T08:00:00Z',
    updatedAt: '2026-12-28T08:00:00Z'
  };

  // Revision-only remote edit on SESS-1 while SESS-2 is untouched
  const dsRevOnly: AppDataset = {
    ...dsBase,
    sessions: dsBase.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, notes: 'edited remotely', revision: 2 } : s))
  };
  const revalRev = revalidateWebCheckOutDraft(draft, dsRevOnly, new Date('2026-12-28T09:00:00Z'));
  assert.deepEqual(revalRev.materiallyChangedActiveSessionIds, ['SESS-1']);
  assert.ok(revalRev.conflicts.some((c) => c.sessionId === 'SESS-1' && c.kind === 'session_edited_remotely'));
  assert.equal(revalRev.conflicts.some((c) => c.sessionId === 'SESS-2'), false);

  // Start + equipment remote edit on SESS-1
  const revalBoth = revalidateWebCheckOutDraft(draft, dsRemoteEdited, new Date('2026-12-28T09:00:00Z'));
  assert.deepEqual(revalBoth.materiallyChangedActiveSessionIds, ['SESS-1']);
  assert.ok(revalBoth.conflicts.some((c) => c.sessionId === 'SESS-1' && c.kind === 'equipment_custody_changed'));
  assert.ok(revalBoth.conflicts.some((c) => c.sessionId === 'SESS-1' && c.kind === 'session_edited_remotely'));
});

test('v2.10.2 Case A (Web): exact reviewed-context acknowledgment blocks subsequent rev 3 / equipment / custody changes while unaffected sessions pass', () => {
  const dsRev1: AppDataset = {
    latestSeq: 40,
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Thị An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Văn Bình', birthYear: 1988, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E2', code: 'IL09', normalizedCode: 'IL09', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E3', code: 'IL13', normalizedCode: 'IL13', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [
      { id: 'A1', equipmentId: 'E1', workerId: 'W1', sessionId: 'SESS-1', siteId: 'S1', workDate: '2026-12-28', assignedAt: '2026-12-28T01:00:00Z', returnedAt: null, notes: '', updatedAt: '', revision: 1 },
      { id: 'A2', equipmentId: 'E2', workerId: 'W2', sessionId: 'SESS-2', siteId: 'S1', workDate: '2026-12-28', assignedAt: '2026-12-28T01:00:00Z', returnedAt: null, notes: '', updatedAt: '', revision: 1 }
    ],
    sessions: [
      { id: 'SESS-1', workerId: 'W1', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 },
      { id: 'SESS-2', workerId: 'W2', workDate: '2026-12-28', startMinute: 480, endMinute: null, state: 'active', equipmentId: 'E2', siteId: 'S1', notes: '', source: 'ios_app', createdAt: '', updatedAt: '', revision: 1 }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE]
  };

  // 1. Capture exact rev 1 baselines (including assignmentId & assignmentBaseRevision)
  let contextMap = {
    'SESS-1': buildWebCheckOutSessionContext(dsRev1, dsRev1.sessions[0], 'Nguyễn Thị An'),
    'SESS-2': buildWebCheckOutSessionContext(dsRev1, dsRev1.sessions[1], 'Trần Văn Bình')
  };
  assert.equal(contextMap['SESS-1'].assignmentId, 'A1');
  assert.equal(contextMap['SESS-1'].assignmentBaseRevision, 1);

  // 2. Remote change #1 on SESS-1 -> rev 2 (08:30)
  const dsRev2: AppDataset = {
    ...dsRev1,
    latestSeq: 41,
    sessions: dsRev1.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, startMinute: 510, revision: 2 } : s))
  };
  assert.ok(detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsRev2.sessions[0], dsRev2).length > 0);
  assert.deepEqual(detectWebCheckOutSessionContextMismatch(contextMap['SESS-2'], dsRev2.sessions[1], dsRev2), []);

  // Operator clicks "Đã kiểm tra — dùng dữ liệu mới" on rev 2 -> binds strictly to rev 2 (08:30, A1 rev 1)
  contextMap = acknowledgeWebCheckOutMaterialChanges(contextMap, dsRev2, ['SESS-1']) as typeof contextMap;
  assert.equal(contextMap['SESS-1'].baseRevision, 2);
  assert.equal(contextMap['SESS-1'].startMinute, 510);
  assert.deepEqual(detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsRev2.sessions[0], dsRev2), []);

  // 3. Remote change #2 on SESS-1 -> rev 3 (09:00) BEFORE submit!
  const dsRev3: AppDataset = {
    ...dsRev2,
    latestSeq: 42,
    sessions: dsRev2.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, startMinute: 540, revision: 3 } : s))
  };
  const rev3Reasons = detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsRev3.sessions[0], dsRev3);
  assert.ok(rev3Reasons.some((r) => r.includes('9h00')), 'Second remote edit (09:00) MUST NOT be bypassed by earlier rev 2 ack');
  assert.deepEqual(detectWebCheckOutSessionContextMismatch(contextMap['SESS-2'], dsRev3.sessions[1], dsRev3), []);

  // 4. Acknowledge rev 3, then test equipment swap AND custody assignment revision bump!
  contextMap = acknowledgeWebCheckOutMaterialChanges(contextMap, dsRev3, ['SESS-1']) as typeof contextMap;
  assert.deepEqual(detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsRev3.sessions[0], dsRev3), []);

  const dsEqSwap: AppDataset = {
    ...dsRev3,
    latestSeq: 43,
    sessions: dsRev3.sessions.map((s) => (s.id === 'SESS-1' ? { ...s, equipmentId: 'E3', revision: 4 } : s)),
    equipmentAssignments: [
      { ...dsRev3.equipmentAssignments[0], returnedAt: '2026-12-28T03:00:00Z', revision: 2 },
      dsRev3.equipmentAssignments[1],
      { id: 'A3', equipmentId: 'E3', workerId: 'W1', sessionId: 'SESS-1', siteId: 'S1', workDate: '2026-12-28', assignedAt: '2026-12-28T03:00:00Z', returnedAt: null, notes: '', updatedAt: '', revision: 1 }
    ]
  };
  const eqSwapReasons = detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsEqSwap.sessions[0], dsEqSwap);
  assert.ok(eqSwapReasons.some((r) => r.includes('IL13')));

  // Acknowledge rev 4 (E3, A3 rev 1), then bump ONLY A3.revision -> 2 (custody-only edit!)
  contextMap = acknowledgeWebCheckOutMaterialChanges(contextMap, dsEqSwap, ['SESS-1']) as typeof contextMap;
  assert.equal(contextMap['SESS-1'].assignmentId, 'A3');
  assert.equal(contextMap['SESS-1'].assignmentBaseRevision, 1);

  const dsAssignRevBump: AppDataset = {
    ...dsEqSwap,
    latestSeq: 44,
    equipmentAssignments: dsEqSwap.equipmentAssignments.map((a) => (a.id === 'A3' ? { ...a, revision: 2 } : a))
  };
  const assignRevReasons = detectWebCheckOutSessionContextMismatch(contextMap['SESS-1'], dsAssignRevBump.sessions[0], dsAssignRevBump);
  assert.ok(assignRevReasons.length > 0, 'Custody assignment revision change MUST trigger mismatch');

  // Unresolved checkout group planner ALSO blocks custody assignment swap/revision change!
  const fixedNow = new Date('2026-12-28T10:30:00Z');
  const unresolvedWithAssign: UnresolvedCheckoutGroup = {
    sessionId: 'SESS-1',
    workerId: 'W1',
    label: 'Nguyễn Thị An',
    targetEnd: 990,
    baseRevision: 4,
    startMinute: 540,
    equipmentId: 'E3',
    equipmentCode: 'IL13',
    assignmentId: 'A3',
    assignmentBaseRevision: 1,
    operations: buildCheckoutSessionOps(dsEqSwap, dsEqSwap.sessions[0], 990, fixedNow)
  };
  const custodyConflictPlan = planBulkCheckoutGroupRetry({
    sessionId: 'SESS-1',
    targetEnd: 1020,
    unresolved: unresolvedWithAssign,
    freshDataset: dsAssignRevBump
  });
  assert.equal(custodyConflictPlan.mode, 'reconcile_conflict');
});

test('v2.11.0 Build 47: Web Scheduled Checkout (future custody retention, modify, cancel, early checkout, 23h55 max, live elapsed clamp & draft confirmation)', () => {
  const day = '2026-12-29';
  const vn = (hh: string, mm: string) => new Date(`${day}T${hh}:${mm}:00+07:00`);
  const s1 = {
    id: 'SESS-SCH-1',
    workerId: 'W1',
    workDate: day,
    startMinute: 7 * 60 + 30,
    endMinute: null as number | null,
    state: 'active' as const,
    equipmentId: 'E1',
    siteId: 'SITE-1',
    notes: '',
    source: 'server' as const,
    createdAt: vn('07', '30').toISOString(),
    updatedAt: vn('07', '30').toISOString(),
    revision: 1
  };
  const ds: AppDataset = {
    sites: [{ id: 'SITE-1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'SITE-1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: [{ id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'SITE-1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipmentAssignments: [{ id: 'A1', equipmentId: 'E1', workerId: 'W1', workDate: day, sessionId: s1.id, assignedAt: vn('07', '30').toISOString(), returnedAt: null, siteId: 'SITE-1', notes: '', updatedAt: vn('07', '30').toISOString(), revision: 1 }],
    sessions: [s1],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // 1. At 11:39, scheduling checkout for 17:00 (1020) keeps session active, omits equipment return, and sets scheduledEndMinute
  assert.equal(isScheduledCheckoutTarget(day, 17 * 60, vn('11', '39')), true);
  assert.equal(isScheduledCheckoutTarget(day, 11 * 60 + 30, vn('11', '39')), false);
  const opsSched = buildCheckoutSessionOps(ds, s1, 17 * 60, vn('11', '39'));
  assert.equal(opsSched.length, 1, 'Scheduled checkout MUST NOT emit an equipmentAssignment return op');
  const scheduledSess = (opsSched[0].payload as { session: AppDataset['sessions'][number] }).session;
  assert.equal(scheduledSess.state, 'active');
  assert.equal(scheduledSess.endMinute, null);
  assert.equal(scheduledSess.scheduledEndMinute, 17 * 60);
  assert.ok(scheduledSess.scheduledCheckoutAt);

  // 2. Maximum manual checkout time is 23:55 (1435); > 1435 rejected
  const ops2355 = buildCheckoutSessionOps(ds, s1, 23 * 60 + 55, vn('11', '39'));
  assert.equal(ops2355.length, 1);
  assert.equal((ops2355[0].payload as { session: { scheduledEndMinute: number } }).session.scheduledEndMinute, 1435);
  assert.throws(() => buildCheckoutSessionOps(ds, s1, 24 * 60, vn('11', '39')), DomainValidationError);

  // 3. Cancel schedule keeps worker active & equipment occupied (single session op clearing scheduledEndMinute)
  const opsCancel = buildCancelScheduledCheckoutOps(scheduledSess, vn('12', '00'));
  assert.equal(opsCancel.length, 1);
  const cancelledSess = (opsCancel[0].payload as { session: AppDataset['sessions'][number] }).session;
  assert.equal(cancelledSess.state, 'active');
  assert.equal(cancelledSess.scheduledEndMinute, null);
  assert.equal(cancelledSess.scheduledCheckoutAt, null);

  // 4. Early immediate checkout at 15:00 retires prior 17:00 schedule and immediately returns equipment!
  const opsEarly = buildCheckoutSessionOps({ ...ds, sessions: [scheduledSess] }, scheduledSess, 15 * 60, vn('15', '00'));
  assert.equal(opsEarly.length, 2);
  const completedSess = (opsEarly[0].payload as { session: AppDataset['sessions'][number] }).session;
  assert.equal(completedSess.state, 'completed');
  assert.equal(completedSess.endMinute, 15 * 60);
  assert.equal(completedSess.scheduledEndMinute, null);
  assert.ok((opsEarly[1].payload as { equipmentAssignment: { returnedAt: string | null } }).equipmentAssignment.returnedAt);

  // 5. Live elapsed & ~wage clamp at scheduledEndMinute (17:00) even if clock is 17:04 before server refresh!
  const estAt1400 = computeLiveDailyEstimate(0, 7 * 60 + 30, day, V2_PAYROLL_RULE, vn('14', '00'), 17 * 60);
  assert.equal(estAt1400.activeElapsedMinutes, 390);
  const estAt1704 = computeLiveDailyEstimate(0, 7 * 60 + 30, day, V2_PAYROLL_RULE, vn('17', '04'), 17 * 60);
  assert.equal(estAt1704.activeElapsedMinutes, 570, 'Must clamp at 17:00 - 07:30 = 570m, never exceeding scheduledEndMinute');
  assert.equal(estAt1704.estimatedWageVND, dailyWageVND(570, V2_PAYROLL_RULE));

  // 6. Unresolved checkout draft revalidation confirms a scheduled checkout once authoritative dataset reflects it!
  const dsScheduled: AppDataset = { ...ds, sessions: [scheduledSess] };
  const draftWithSched: WebCheckOutDraft = {
    version: 1,
    workflowType: 'checkout',
    draftId: 'D-SCH',
    siteId: 'SITE-1',
    workDate: day,
    selectedSessionIds: [s1.id],
    sessionContextMap: { [s1.id]: buildWebCheckOutSessionContext(ds, s1, 'Nguyễn Văn An') },
    sharedEndMinute: 17 * 60,
    useCurrentTime: false,
    didManuallyEditSharedEnd: true,
    customEndMap: { [s1.id]: 17 * 60 },
    unresolvedMap: {
      [s1.id]: {
        sessionId: s1.id,
        workerId: 'W1',
        label: 'Nguyễn Văn An',
        targetEnd: 17 * 60,
        baseRevision: 1,
        startMinute: 450,
        equipmentId: 'E1',
        equipmentCode: 'IL04',
        operations: opsSched
      }
    },
    failedMessagesBySessionId: {},
    validationMessage: null,
    createdAt: vn('11', '39').toISOString(),
    updatedAt: vn('11', '39').toISOString()
  };
  const reval = revalidateWebCheckOutDraft(draftWithSched, dsScheduled, vn('11', '40'));
  assert.deepEqual(reval.confirmedCompletedSessionIds, [s1.id]);
  assert.equal(reval.conflicts.length, 0);
});

test('v2.11.4 Case A: per-worker effective equipment picker context handles mixed shared/individual, scheduled future, and historical dates', () => {
  const today = '2026-12-30';
  const yesterday = '2026-12-29';
  const nowMin = 13 * 60 + 30; // 13:30

  // 1. Shared active (13h00-active), Worker A has completed individual hours (8h00-12h00)
  const ctxA = resolveDraftWorkerEquipmentPickerContext({
    workerId: 'WA',
    workDate: today,
    today,
    sharedStartMinute: 13 * 60,
    sharedEndMinute: null,
    customStartMap: { WA: 8 * 60 },
    customEndMap: { WA: 12 * 60 },
    nowMinute: nowMin
  });
  assert.equal(ctxA.isEffectiveActive, false);
  assert.equal(ctxA.isEffectiveScheduledFuture, false);
  assert.equal(ctxA.requiresLiveCustody, false);
  assert.equal(ctxA.allowTransferOccupied, false);
  assert.equal(ctxA.allowSelectingOccupied, true);

  // 2. Inverse: Shared completed (8h00-12h00), Worker B has EXPLICIT null active individual override
  const ctxB = resolveDraftWorkerEquipmentPickerContext({
    workerId: 'WB',
    workDate: today,
    today,
    sharedStartMinute: 8 * 60,
    sharedEndMinute: 12 * 60,
    customStartMap: { WB: 13 * 60 },
    customEndMap: { WB: null },
    nowMinute: nowMin
  });
  assert.equal(ctxB.isEffectiveActive, true);
  assert.equal(ctxB.requiresLiveCustody, true);
  assert.equal(ctxB.allowTransferOccupied, true);
  assert.equal(ctxB.allowSelectingOccupied, false);

  // 3. Same-day future scheduled checkout (13h00-17h00 while now=13h30) claims live custody!
  const ctxSched = resolveDraftWorkerEquipmentPickerContext({
    workerId: 'WC',
    workDate: today,
    today,
    sharedStartMinute: 13 * 60,
    sharedEndMinute: null,
    customStartMap: { WC: 13 * 60 },
    customEndMap: { WC: 17 * 60 },
    nowMinute: nowMin
  });
  assert.equal(ctxSched.isEffectiveActive, false);
  assert.equal(ctxSched.isEffectiveScheduledFuture, true);
  assert.equal(ctxSched.requiresLiveCustody, true);
  assert.equal(ctxSched.allowTransferOccupied, false);
  assert.equal(ctxSched.allowSelectingOccupied, false);

  // 4. Historical date (yesterday) even with unset end never allows transfer and allows historical occupied selection
  const ctxHist = resolveEquipmentPickerContext({
    workDate: yesterday,
    today,
    effectiveStartMinute: 8 * 60,
    effectiveEndMinute: null,
    nowMinute: nowMin
  });
  assert.equal(ctxHist.isToday, false);
  assert.equal(ctxHist.requiresLiveCustody, false);
  assert.equal(ctxHist.allowTransferOccupied, false);
  assert.equal(ctxHist.allowSelectingOccupied, true);
});

test('v2.11.4 Case B: bulk checkout sorting (Theo tên / Theo mã máy) preserves natural equipment order, ties, missing last, and clean preference storage', () => {
  const mkW = (id: string, fullName: string, birthYear: number): AppDataset['workers'][number] => ({
    id,
    fullName,
    birthYear,
    cccd: null,
    notes: '',
    siteId: 'SITE-1',
    isActive: true,
    createdAt: '2026-12-30T00:00:00Z',
    updatedAt: '2026-12-30T00:00:00Z',
    deletedAt: null,
    revision: 1
  });

  const rows = [
    { sessionId: 'S1', worker: mkW('W1', 'Dương Văn Hoa', 1975), label: 'Dương Văn Hoa · 1975', equipmentCode: 'IL36' },
    { sessionId: 'S2', worker: mkW('W2', 'Đỗ Thị Giang', 1989), label: 'Đỗ Thị Giang · 1989', equipmentCode: 'IL10' },
    { sessionId: 'S3', worker: mkW('W3', 'Vũ Thị Lan', 1995), label: 'Vũ Thị Lan · 1995', equipmentCode: null },
    { sessionId: 'S4', worker: mkW('W4', 'Phạm Văn Em', 1992), label: 'Phạm Văn Em · 1992', equipmentCode: 'EX12' },
    { sessionId: 'S5', worker: mkW('W5', 'Lê Thị Dung', 1988), label: 'Lê Thị Dung · 1988', equipmentCode: 'IL02' },
    { sessionId: 'S6', worker: mkW('W6', 'Trần Văn Cường', 1985), label: 'Trần Văn Cường · 1985', equipmentCode: 'EX02' },
    { sessionId: 'S7', worker: mkW('W7', 'Nguyễn Thị Hằng', 1973), label: 'Nguyễn Thị Hằng · 1973', equipmentCode: 'IL09' },
    { sessionId: 'S8', worker: mkW('W8', 'Chu Thị Bính', 1980), label: 'Chu Thị Bính · 1980', equipmentCode: 'EX09' },
    { sessionId: 'S9', worker: mkW('W9', 'Nguyễn Văn An', 1990), label: 'Nguyễn Văn An · 1990', equipmentCode: 'IL02' },
    { sessionId: 'S10', worker: mkW('W10', 'Hoàng Văn Bảo', 1991), label: 'Hoàng Văn Bảo · 1991', equipmentCode: '' }
  ];

  const byName = sortCheckOutItems(rows, 'name');
  assert.deepEqual(
    byName.map((r) => r.worker?.fullName),
    [
      'Nguyễn Văn An',
      'Hoàng Văn Bảo',
      'Chu Thị Bính',
      'Trần Văn Cường',
      'Lê Thị Dung',
      'Phạm Văn Em',
      'Đỗ Thị Giang',
      'Nguyễn Thị Hằng',
      'Dương Văn Hoa',
      'Vũ Thị Lan'
    ]
  );

  const byEq = sortCheckOutItems(rows, 'equipment');
  assert.deepEqual(
    byEq.map((r) => `${r.equipmentCode ?? 'NONE'}|${r.worker?.fullName}`),
    [
      'EX02|Trần Văn Cường',
      'EX09|Chu Thị Bính',
      'EX12|Phạm Văn Em',
      'IL02|Nguyễn Văn An',
      'IL02|Lê Thị Dung',
      'IL09|Nguyễn Thị Hằng',
      'IL10|Đỗ Thị Giang',
      'IL36|Dương Văn Hoa',
      '|Hoàng Văn Bảo',
      'NONE|Vũ Thị Lan'
    ]
  );

  // Natural IL2 < IL10 check
  const nat = sortCheckOutItems(
    [
      { sessionId: 'A', worker: mkW('WA', 'Nguyễn Văn A', 1990), label: 'Nguyễn Văn A', equipmentCode: 'IL10' },
      { sessionId: 'B', worker: mkW('WB', 'Nguyễn Văn B', 1990), label: 'Nguyễn Văn B', equipmentCode: 'IL2' }
    ],
    'equipment'
  );
  assert.deepEqual(nat.map((r) => r.equipmentCode), ['IL2', 'IL10']);

  // Local preference storage stays completely isolated from checkout drafts!
  const mem = new Map<string, string>();
  const fakeStorage = {
    getItem: (k: string) => mem.get(k) ?? null,
    setItem: (k: string, v: string) => { mem.set(k, v); }
  };
  assert.equal(loadCheckOutSortOption(fakeStorage), 'name');
  saveCheckOutSortOption('equipment', fakeStorage);
  assert.equal(loadCheckOutSortOption(fakeStorage), 'equipment');
  assert.deepEqual(Array.from(mem.keys()), [CHECKOUT_SORT_STORAGE_KEY]);
});

test('v2.11.7 Cases A & B: Complete same-day future attendance ranges (00:06 -> 07:30-11:30), custody reservation, modify/cancel & premature-completion guards', () => {
  const vn = (iso: string) => new Date(iso);
  const t0006 = vn('2026-12-31T00:06:00+07:00');
  const day = '2026-12-31';
  const tomorrow = '2027-01-01';
  const ds: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'W1', fullName: 'Lê Thị Anh', birthYear: 1984, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'W2', fullName: 'Trần Văn Bình', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [],
    sessions: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // 1. Unapproved future range MUST throw
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: day, startMinute: 450, endMinute: 690, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: false, now: t0006 }),
    DomainValidationError
  );
  // Invalid range (11:30 -> 07:30) MUST throw
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: day, startMinute: 690, endMinute: 450, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true, now: t0006 }),
    DomainValidationError
  );
  // Future calendar date MUST throw
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: tomorrow, startMinute: 450, endMinute: 690, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true, now: t0006 }),
    DomainValidationError
  );
  // Missing equipment MUST throw
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: day, startMinute: 450, endMinute: 690, equipmentId: null, siteId: 'S1', allowFutureStartToday: true, now: t0006 }),
    DomainValidationError
  );

  // 2. Approved 07:30-11:30 at 00:06 creates active+scheduled session + immediate open assignment + allowFutureStartToday: true
  const ops = buildRecordSessionOps(ds, { workerId: 'W1', workDate: day, startMinute: 450, endMinute: 690, equipmentId: 'E1', siteId: 'S1', allowFutureStartToday: true, allowLegacyUnclassified: true, now: t0006 });
  assert.equal(ops.length, 2);
  const sWire = (ops[0].payload as { session: AttendanceSession & { allowFutureStartToday?: boolean } }).session;
  const aWire = (ops[1].payload as { equipmentAssignment: { returnedAt: string | null; equipmentId: string; sessionId: string } }).equipmentAssignment;
  assert.equal(sWire.state, 'active');
  assert.equal(sWire.startMinute, 450);
  assert.equal(sWire.endMinute, null);
  assert.equal(sWire.scheduledEndMinute, 690);
  assert.equal(sWire.allowFutureStartToday, true);
  assert.equal(aWire.equipmentId, 'E1');
  assert.equal(aWire.returnedAt, null);

  // 3. Equipment picker context treats 07:30-11:30 at 00:06 as live custody (blocks selecting occupied without transfer!)
  const ctx = resolveEquipmentPickerContext({
    workDate: day,
    today: day,
    effectiveStartMinute: 450,
    effectiveEndMinute: 690,
    nowMinute: 6,
    supportsActiveTransfer: true
  });
  assert.equal(ctx.requiresLiveCustody, true);
  assert.equal(ctx.allowSelectingOccupied, false);

  // 4. Modify schedule 11:30 -> 12:00 before 07:30 works; cancel preserves active + custody; premature immediate checkout STILL fails!
  const dsWithSched: AppDataset = {
    ...ds,
    sessions: [{ ...sWire, revision: 1 }],
    equipmentAssignments: [{ id: 'A1', equipmentId: 'E1', workerId: 'W1', workDate: day, sessionId: sWire.id, assignedAt: t0006.toISOString(), returnedAt: null, siteId: 'S1', notes: '', updatedAt: t0006.toISOString(), revision: 1 }]
  };
  const modOps = buildCheckoutSessionOps(dsWithSched, dsWithSched.sessions[0], 720, t0006);
  assert.equal(modOps.length, 1);
  assert.equal((modOps[0].payload as { session: { state: string; scheduledEndMinute: number } }).session.scheduledEndMinute, 720);
  const cancelOps = buildCancelScheduledCheckoutOps(dsWithSched.sessions[0]);
  assert.equal((cancelOps[0].payload as { session: { state: string; scheduledEndMinute: number | null } }).session.state, 'active');
  assert.equal((cancelOps[0].payload as { session: { scheduledEndMinute: number | null } }).session.scheduledEndMinute, null);
  assert.throws(() => buildCheckoutSessionOps(dsWithSched, dsWithSched.sessions[0], 450, t0006), DomainValidationError);
  assert.throws(() => buildCheckoutSessionOps(dsWithSched, dsWithSched.sessions[0], 6, t0006), DomainValidationError);
});

test('v2.11.8 Case A: Quick Text preserves scheduled checkout, session identity, custody, no-op on unchanged/reordered, deliberate modify/cancel & ambiguity guard', () => {
  const t0108 = new Date('2026-12-31T01:08:00+07:00');
  const day = '2026-12-31';
  const s1: AttendanceSession = {
    id: 'S-COMP-1',
    workerId: 'W1',
    workDate: day,
    startMinute: 0,
    endMinute: 60,
    scheduledEndMinute: null,
    scheduledCheckoutAt: null,
    state: 'completed',
    equipmentId: 'E-IL09',
    siteId: 'S1',
    notes: 'Ca đêm',
    source: 'server',
    createdAt: t0108.toISOString(),
    updatedAt: t0108.toISOString(),
    revision: 1
  };
  const s2: AttendanceSession = {
    id: 'S-SCHED-2',
    workerId: 'W1',
    workDate: day,
    startMinute: 450,
    endMinute: null,
    scheduledEndMinute: 690,
    scheduledCheckoutAt: t0108.toISOString(),
    state: 'active',
    equipmentId: 'E-IL04',
    siteId: 'S1',
    notes: 'Ca sáng hẹn giờ',
    source: 'server',
    createdAt: t0108.toISOString(),
    updatedAt: t0108.toISOString(),
    revision: 2
  };
  const ds: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Lê Thị Anh', birthYear: 1984, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: [
      { id: 'E-IL09', code: 'IL09', normalizedCode: 'IL09', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'E-IL04', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: [
      { id: 'A2', equipmentId: 'E-IL04', workerId: 'W1', workDate: day, sessionId: 'S-SCHED-2', assignedAt: t0108.toISOString(), returnedAt: null, siteId: 'S1', notes: '', updatedAt: t0108.toISOString(), revision: 1 }
    ],
    sessions: [s1, s2],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 2
  };

  // 1. Opening Quick Text accurately represents scheduled end (`7h30-11h30`, NOT `7h30-`)!
  const formatted = formatSessionsForQuickEditing([s1, s2]);
  assert.equal(formatted, '0h-1h\n7h30-11h30');

  // 2. Saving unchanged text produces ZERO operations (true no-op!)
  const noOpOps = buildQuickTextSaveOps(ds, {
    workerId: 'W1', workDate: day, text: formatted,
    defaultEquipmentId: null, defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
    allowFutureStartToday: false, now: t0108
  });
  assert.equal(noOpOps.length, 0);

  // 3. Editing ONLY completed session (`0h-1h` -> `0h-1h05`) mutates ONLY S-COMP-1; S-SCHED-2 untouched!
  const edit1Ops = buildQuickTextSaveOps(ds, {
    workerId: 'W1', workDate: day, text: '0h-1h05\n7h30-11h30',
    defaultEquipmentId: null, defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
    allowFutureStartToday: false, now: t0108
  });
  assert.equal(edit1Ops.length, 1);
  assert.equal(edit1Ops[0].entityId, 'S-COMP-1');
  assert.equal((edit1Ops[0].payload as { session: AttendanceSession }).session.endMinute, 65);

  // 4. Reordering with equivalent notation (`07:30-11:30\n00:00-01:00`) produces ZERO operations!
  const reorderOps = buildQuickTextSaveOps(ds, {
    workerId: 'W1', workDate: day, text: '07:30-11:30\n00:00-01:00',
    defaultEquipmentId: null, defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
    allowFutureStartToday: false, now: t0108
  });
  assert.equal(reorderOps.length, 0);

  // 5. Deliberate schedule modification (`7h30-11h30` -> `7h30-12h`) updates ONLY S-SCHED-2 scheduledEndMinute = 720, keeps custody!
  const modSchedOps = buildQuickTextSaveOps(ds, {
    workerId: 'W1', workDate: day, text: '0h-1h\n7h30-12h',
    defaultEquipmentId: null, defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
    allowFutureStartToday: false, now: t0108
  });
  assert.equal(modSchedOps.length, 1);
  assert.equal(modSchedOps[0].entityId, 'S-SCHED-2');
  const modSess = (modSchedOps[0].payload as { session: AttendanceSession }).session;
  assert.equal(modSess.state, 'active');
  assert.equal(modSess.endMinute, null);
  assert.equal(modSess.scheduledEndMinute, 720);
  assert.equal(modSess.equipmentId, 'E-IL04');

  // 6. Deliberate schedule cancellation (`7h30-11h30` -> `7h30-`) clears scheduledEndMinute = null while keeping active + custody!
  const cancelSchedOps = buildQuickTextSaveOps(ds, {
    workerId: 'W1', workDate: day, text: '0h-1h\n7h30-',
    defaultEquipmentId: null, defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
    allowFutureStartToday: false, now: t0108
  });
  assert.equal(cancelSchedOps.length, 1);
  assert.equal(cancelSchedOps[0].entityId, 'S-SCHED-2');
  const cancelSess = (cancelSchedOps[0].payload as { session: AttendanceSession }).session;
  assert.equal(cancelSess.state, 'active');
  assert.equal(cancelSess.endMinute, null);
  assert.equal(cancelSess.scheduledEndMinute, null);

  // 7. Ambiguous simultaneous multi-session edits MUST be rejected!
  assert.throws(
    () =>
      buildQuickTextSaveOps(ds, {
        workerId: 'W1', workDate: day, text: '0h10-0h50\n8h-12h',
        defaultEquipmentId: null, defaultSiteId: 'S1',
        expectedBaselineRevisions: { 'S-COMP-1': 1, 'S-SCHED-2': 2 },
        allowFutureStartToday: true, now: t0108
      }),
    DomainValidationError
  );
});

test('v2.11.9 Web Quick Text safety parity: rejects non-empty session-count changes when active scheduled checkout exists (homogeneous & heterogeneous), preserves whole-day clear & ordinary workflows', () => {
  const t0108 = new Date('2026-12-31T01:08:00+07:00');
  const day = '2026-12-31';

  const makeDataset = (sessions: AttendanceSession[], assignments: EquipmentAssignment[]): AppDataset => ({
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn Bình', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    equipment: [
      { id: 'E-IL04', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipmentAssignments: assignments,
    sessions,
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 5
  });

  const singleSched: AttendanceSession = {
    id: 'S-SCHED-ONLY',
    workerId: 'W1',
    workDate: day,
    startMinute: 450,
    endMinute: null,
    scheduledEndMinute: 690,
    scheduledCheckoutAt: t0108.toISOString(),
    state: 'active',
    equipmentId: 'E-IL04',
    siteId: 'S1',
    notes: 'Lịch hẹn sáng',
    source: 'server',
    createdAt: t0108.toISOString(),
    updatedAt: t0108.toISOString(),
    revision: 3
  };
  const schedAssign: EquipmentAssignment = {
    id: 'A-SCHED-ONLY',
    equipmentId: 'E-IL04',
    workerId: 'W1',
    workDate: day,
    sessionId: 'S-SCHED-ONLY',
    assignedAt: t0108.toISOString(),
    returnedAt: null,
    siteId: 'S1',
    notes: '',
    updatedAt: t0108.toISOString(),
    revision: 1
  };
  const dsSingle = makeDataset([singleSched], [schedAssign]);

  // 1. Exact reproduction: 1 scheduled session (7h30-11h30, IL04) -> "0h-1h\n7h30-12h"
  // MUST throw DomainValidationError instead of deleting S-SCHED-ONLY + A-SCHED-ONLY and recreating!
  assert.throws(
    () =>
      buildQuickTextSaveOps(dsSingle, {
        workerId: 'W1',
        workDate: day,
        text: '0h-1h\n7h30-12h',
        defaultEquipmentId: 'E-IL04',
        defaultSiteId: 'S1',
        expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
        allowFutureStartToday: true,
        now: t0108
      }),
    (err: unknown) =>
      err instanceof DomainValidationError &&
      err.message.includes('đặt lịch tự ra ca') &&
      err.message.includes('Thêm phiên mới')
  );

  // 2. Adding a session while keeping scheduled text identical ("7h30-11h30" -> "0h-1h\n7h30-11h30")
  // with homogeneous equipment/Site MUST also be rejected safely (Swift parity).
  assert.throws(
    () =>
      buildQuickTextSaveOps(dsSingle, {
        workerId: 'W1',
        workDate: day,
        text: '0h-1h\n7h30-11h30',
        defaultEquipmentId: 'E-IL04',
        defaultSiteId: 'S1',
        expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
        allowFutureStartToday: true,
        now: t0108
      }),
    DomainValidationError
  );

  // 3. Removing a session while an active scheduled checkout exists (homogeneous equipment IL04 + Site S1!)
  const compSameEq: AttendanceSession = {
    id: 'S-COMP-HOMO',
    workerId: 'W1',
    workDate: day,
    startMinute: 0,
    endMinute: 60,
    scheduledEndMinute: null,
    scheduledCheckoutAt: null,
    state: 'completed',
    equipmentId: 'E-IL04',
    siteId: 'S1',
    notes: 'Ca đêm cùng máy',
    source: 'server',
    createdAt: t0108.toISOString(),
    updatedAt: t0108.toISOString(),
    revision: 1
  };
  const dsTwoHomo = makeDataset([compSameEq, singleSched], [schedAssign]);

  // Removing completed session while scheduled exists (2 -> 1) -> rejected
  assert.throws(
    () =>
      buildQuickTextSaveOps(dsTwoHomo, {
        workerId: 'W1',
        workDate: day,
        text: '7h30-11h30',
        defaultEquipmentId: 'E-IL04',
        defaultSiteId: 'S1',
        expectedBaselineRevisions: { 'S-COMP-HOMO': 1, 'S-SCHED-ONLY': 3 },
        allowFutureStartToday: true,
        now: t0108
      }),
    DomainValidationError
  );

  // Removing scheduled session while completed remains (2 -> 1) -> rejected
  assert.throws(
    () =>
      buildQuickTextSaveOps(dsTwoHomo, {
        workerId: 'W1',
        workDate: day,
        text: '0h-1h',
        defaultEquipmentId: 'E-IL04',
        defaultSiteId: 'S1',
        expectedBaselineRevisions: { 'S-COMP-HOMO': 1, 'S-SCHED-ONLY': 3 },
        allowFutureStartToday: true,
        now: t0108
      }),
    DomainValidationError
  );

  // 4. Explicit whole-day clearing (empty text "") preserves explicit deletion semantics!
  const clearOps = buildQuickTextSaveOps(dsSingle, {
    workerId: 'W1',
    workDate: day,
    text: '   ',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.ok(clearOps.some((op) => op.entity === 'session' && op.entityId === 'S-SCHED-ONLY' && (op.payload as { session: AttendanceSession }).session.deletedAt != null));
  assert.ok(clearOps.some((op) => op.entity === 'equipmentAssignment' && op.entityId === 'A-SCHED-ONLY'));

  // 5. Unchanged text & reordered equivalent notation remain true no-ops (0 ops)
  assert.equal(
    buildQuickTextSaveOps(dsSingle, {
      workerId: 'W1',
      workDate: day,
      text: '7h30-11h30',
      defaultEquipmentId: 'E-IL04',
      defaultSiteId: 'S1',
      expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
      allowFutureStartToday: false,
      now: t0108
    }).length,
    0
  );
  assert.equal(
    buildQuickTextSaveOps(dsTwoHomo, {
      workerId: 'W1',
      workDate: day,
      text: '07:30-11:30\n00:00-01:00',
      defaultEquipmentId: 'E-IL04',
      defaultSiteId: 'S1',
      expectedBaselineRevisions: { 'S-COMP-HOMO': 1, 'S-SCHED-ONLY': 3 },
      allowFutureStartToday: false,
      now: t0108
    }).length,
    0
  );

  // 6. Editing unrelated existing session preserves S-SCHED-ONLY UUID, scheduledEndMinute, notes, revision & open custody!
  const unrelatedEditOps = buildQuickTextSaveOps(dsTwoHomo, {
    workerId: 'W1',
    workDate: day,
    text: '0h-1h05\n7h30-11h30',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-COMP-HOMO': 1, 'S-SCHED-ONLY': 3 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.equal(unrelatedEditOps.length, 1);
  assert.equal(unrelatedEditOps[0].entityId, 'S-COMP-HOMO');
  assert.equal((unrelatedEditOps[0].payload as { session: AttendanceSession }).session.endMinute, 65);

  // 7. Deliberate unambiguous schedule modification (7h30-11h30 -> 7h30-12h) & cancellation (7h30-) stay in-place!
  const modOps = buildQuickTextSaveOps(dsSingle, {
    workerId: 'W1',
    workDate: day,
    text: '7h30-12h',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.equal(modOps.length, 1);
  assert.equal(modOps[0].entity, 'session');
  assert.equal(modOps[0].entityId, 'S-SCHED-ONLY');
  assert.equal(modOps[0].baseRevision, 3);
  const modSess = (modOps[0].payload as { session: AttendanceSession }).session;
  assert.equal(modSess.state, 'active');
  assert.equal(modSess.scheduledEndMinute, 720);
  assert.equal(modSess.notes, 'Lịch hẹn sáng');
  assert.equal(modSess.deletedAt ?? null, null);

  const cancelOps = buildQuickTextSaveOps(dsSingle, {
    workerId: 'W1',
    workDate: day,
    text: '7h30-',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-SCHED-ONLY': 3 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.equal(cancelOps.length, 1);
  assert.equal(cancelOps[0].entityId, 'S-SCHED-ONLY');
  const cancelSess = (cancelOps[0].payload as { session: AttendanceSession }).session;
  assert.equal(cancelSess.state, 'active');
  assert.equal(cancelSess.scheduledEndMinute, null);
  assert.equal(cancelSess.notes, 'Lịch hẹn sáng');

  // 8. Ordinary Quick Text workflows WITHOUT scheduled sessions remain completely unaffected!
  const histDay = '2026-12-30';
  const ordinary1: AttendanceSession = {
    id: 'S-ORD-1',
    workerId: 'W1',
    workDate: histDay,
    startMinute: 450,
    endMinute: 690,
    scheduledEndMinute: null,
    scheduledCheckoutAt: null,
    state: 'completed',
    equipmentId: 'E-IL04',
    siteId: 'S1',
    notes: '',
    source: 'server',
    createdAt: t0108.toISOString(),
    updatedAt: t0108.toISOString(),
    revision: 1
  };
  const dsOrd = makeDataset([ordinary1], []);
  const addOrdOps = buildQuickTextSaveOps(dsOrd, {
    workerId: 'W1',
    workDate: histDay,
    text: '7h30-11h30\n13h-17h',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-ORD-1': 1 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.ok(addOrdOps.some((op) => op.entity === 'session' && op.baseRevision === 0));
  assert.equal(addOrdOps.some((op) => op.entityId === 'S-ORD-1'), false, 'Existing unchanged session preserved');

  const ordinary2: AttendanceSession = {
    ...ordinary1,
    id: 'S-ORD-2',
    startMinute: 780,
    endMinute: 1020
  };
  const dsOrdTwo = makeDataset([ordinary1, ordinary2], []);
  const removeOrdOps = buildQuickTextSaveOps(dsOrdTwo, {
    workerId: 'W1',
    workDate: histDay,
    text: '7h30-11h30',
    defaultEquipmentId: 'E-IL04',
    defaultSiteId: 'S1',
    expectedBaselineRevisions: { 'S-ORD-1': 1, 'S-ORD-2': 1 },
    allowFutureStartToday: false,
    now: t0108
  });
  assert.equal(removeOrdOps.length, 1);
  assert.equal(removeOrdOps[0].entityId, 'S-ORD-2');
  assert.ok((removeOrdOps[0].payload as { session: AttendanceSession }).session.deletedAt != null);
});

test('v2.11.10 Cases A & B: 128->138->128 draft reassignment immediately releases 128 while preserving genuine active/scheduled custody, unresolved submissions & scheduled draft revalidation', () => {
  const day = '2027-01-02';
  const now0745 = new Date('2027-01-02T07:45:00+07:00');
  const nowMin = 7 * 60 + 45;
  const eq128 = { id: 'EQ-128', code: 'IL128', normalizedCode: 'IL128', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 };
  const eq138 = { id: 'EQ-138', code: 'IL138', normalizedCode: 'IL138', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 };
  const eq148 = { id: 'EQ-148', code: 'IL148', normalizedCode: 'IL148', siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 };
  const siteEquipment = [eq128, eq138, eq148];
  const names: Record<string, string> = { WA: 'Nguyễn Thị A', WB: 'Trần Thị B', WC: 'Lê Văn C' };
  const nameOf = (wid: string) => names[wid] || 'Nhân công khác';

  // --- CASE A: Exact 128 -> 138 -> 128 reassignment + deselection + removal + open inline new worker ---
  let selectedMap: Record<string, string> = { WA: 'EQ-128', WB: '' };

  // 1. Initially 128 is reserved in draft for WA, unavailable to WB
  const draftMapForB1 = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WB',
    targetRequiresLiveCustody: true,
    workDate: day,
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: 660, // 7h00-11h00 scheduled checkout
    selectedMap,
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf
  });
  const evalB1 = evaluateSmartEquipmentPicker({
    query: '128',
    siteEquipment,
    occupiedTodayByEqId: new Map(),
    draftSelectedByEqId: draftMapForB1,
    currentWorkerId: 'WB',
    currentEquipmentId: null
  });
  assert.deepEqual(evalB1.matches[0].state, {
    kind: 'selected_in_draft_other',
    workerId: 'WA',
    workerName: 'Nguyễn Thị A',
    isUnresolved: undefined
  });

  // 2. Reassign WA from 128 -> 138: 128 MUST IMMEDIATELY become available to WB, and 138 reserved for WA!
  selectedMap = { ...selectedMap, WA: 'EQ-138' };
  const draftMapForB2 = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WB',
    targetRequiresLiveCustody: true,
    workDate: day,
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: 660,
    selectedMap,
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf
  });
  assert.equal(draftMapForB2.has('EQ-128'), false, '128 must immediately be released when WA switches to 138');
  assert.equal(draftMapForB2.get('EQ-138')?.workerId, 'WA', '138 must be reserved for WA');
  const evalB2 = evaluateSmartEquipmentPicker({
    query: '128',
    siteEquipment,
    occupiedTodayByEqId: new Map(),
    draftSelectedByEqId: draftMapForB2,
    currentWorkerId: 'WB',
    currentEquipmentId: null
  });
  assert.deepEqual(evalB2.matches[0].state, { kind: 'available' });

  // 3. WB selects 128 -> WA picker now sees 128 reserved for WB & 138 selected_for_current
  selectedMap = { ...selectedMap, WB: 'EQ-128' };
  const draftMapForA = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WA',
    targetRequiresLiveCustody: true,
    workDate: day,
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: 660,
    selectedMap,
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf
  });
  const evalA = evaluateSmartEquipmentPicker({
    query: '',
    siteEquipment,
    occupiedTodayByEqId: new Map(),
    draftSelectedByEqId: draftMapForA,
    currentWorkerId: 'WA',
    currentEquipmentId: 'EQ-138'
  });
  assert.deepEqual(evalA.matches.find((m) => m.equipment.id === 'EQ-138')?.state, { kind: 'selected_for_current' });
  assert.deepEqual(evalA.matches.find((m) => m.equipment.id === 'EQ-128')?.state, {
    kind: 'selected_in_draft_other',
    workerId: 'WB',
    workerName: 'Trần Thị B',
    isUnresolved: undefined
  });

  // 4. Equipment removal (WB -> '') and deselection immediately release 128; open inline new worker reserves 148 & releases when closed
  selectedMap = { WA: 'EQ-138', WB: '' };
  const draftWithNested = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WB',
    targetRequiresLiveCustody: true,
    workDate: day,
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: null,
    selectedMap,
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf,
    nestedNewWorker: { isOpen: true, fullName: 'Phạm Văn Mới', equipmentId: 'EQ-148', requiresLiveCustody: true }
  });
  assert.equal(draftWithNested.has('EQ-128'), false);
  assert.equal(draftWithNested.get('EQ-148')?.workerName, 'Phạm Văn Mới');

  // --- CASE B: Genuine committed custody (active / scheduled / future-start) & unresolved operations remain strictly protected ---
  const occMap = new Map([
    ['EQ-128', { holderName: 'Nguyễn Thị A', sessionId: 'S-COMMITTED-SCHED', holderWorkerId: 'WA' }]
  ]);
  const evalBCommitted = evaluateSmartEquipmentPicker({
    query: '128',
    siteEquipment,
    occupiedTodayByEqId: occMap,
    draftSelectedByEqId: new Map(), // even if WA is NOT in draft or changed draft to 138!
    currentWorkerId: 'WB',
    currentEquipmentId: 'EQ-128' // even if WB had stale draft pointing to 128, authoritative custody wins!
  });
  assert.deepEqual(evalBCommitted.matches[0].state, {
    kind: 'occupied_today',
    holderName: 'Nguyễn Thị A',
    sessionId: 'S-COMMITTED-SCHED'
  });

  // Unresolved submitted operation for WA holding EQ-128 remains reserved even if WA edits local selectedMap to EQ-138!
  const draftWithUnresolved = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WB',
    targetRequiresLiveCustody: true,
    workDate: day,
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: 660,
    selectedMap: { WA: 'EQ-138', WB: '' },
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf,
    unresolvedByWorkerId: {
      WA: {
        workerId: 'WA',
        label: 'Nguyễn Thị A',
        workDate: day,
        startMinute: 420,
        endMinute: 660,
        equipmentId: 'EQ-128'
      }
    }
  });
  const evalBUnresolved = evaluateSmartEquipmentPicker({
    query: '128',
    siteEquipment,
    occupiedTodayByEqId: new Map(),
    draftSelectedByEqId: draftWithUnresolved,
    currentWorkerId: 'WB',
    currentEquipmentId: null
  });
  assert.deepEqual(evalBUnresolved.matches[0].state, {
    kind: 'selected_in_draft_other',
    workerId: 'WA',
    workerName: 'Nguyễn Thị A',
    isUnresolved: true
  });

  // Historical / completed target context clears draft reservations cleanly without disturbing live custody
  const draftHistorical = buildEffectiveDraftEquipmentMap({
    excludingWorkerId: 'WB',
    targetRequiresLiveCustody: false,
    workDate: '2027-01-01',
    today: day,
    sharedStartMinute: 420,
    sharedEndMinute: 660,
    selectedMap: { WA: 'EQ-128', WB: '' },
    customStartMap: {},
    customEndMap: {},
    nowMinute: nowMin,
    workerNameById: nameOf
  });
  assert.equal(draftHistorical.size, 0);

  // Scheduled-checkout draft revalidation detects BOTH already-active worker AND genuinely occupied equipment!
  const dsCommitted: AppDataset = {
    sites: [{ id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, createdAt: '', updatedAt: '', revision: 1 }],
    workers: [
      { id: 'WA', fullName: 'Nguyễn Thị A', birthYear: 1985, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 },
      { id: 'WB', fullName: 'Trần Thị B', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1 }
    ],
    equipment: siteEquipment,
    equipmentAssignments: [],
    sessions: [
      {
        id: 'S-COMMITTED-SCHED',
        workerId: 'WA',
        workDate: day,
        startMinute: 420,
        endMinute: null,
        scheduledEndMinute: 660,
        scheduledCheckoutAt: now0745.toISOString(),
        state: 'active',
        equipmentId: 'EQ-128',
        siteId: 'S1',
        notes: '',
        source: 'server',
        createdAt: now0745.toISOString(),
        updatedAt: now0745.toISOString(),
        revision: 1
      }
    ],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 10
  };
  const schedDraft: WebCheckInDraft = {
    version: 1,
    draftId: 'D-SCHED',
    siteId: 'S1',
    workDate: day,
    startMinute: 420,
    endMinute: 660, // scheduled future checkout (11h00 > 07h45)
    didManuallyEditStart: false,
    didManuallyEditEnd: true,
    selectedMap: { WA: 'EQ-138', WB: 'EQ-128' },
    customStartMap: {},
    customEndMap: {},
    recentlyCreatedIds: [],
    query: '',
    nestedNewWorker: emptyNestedNewWorkerDraft(),
    nestedEquipment: emptyNestedEquipmentDraft(),
    approvedFutureStartWorkerIds: [],
    unresolvedMap: {},
    unresolvedDirectoryOps: [],
    validationMessage: null,
    createdAt: now0745.toISOString(),
    updatedAt: now0745.toISOString()
  };
  const reval = revalidateWebCheckInDraft(schedDraft, dsCommitted, now0745);
  assert.ok(reval.conflicts.some((c) => c.id === 'already_active_WA'), 'Scheduled draft must flag already-active WA');
  assert.ok(reval.conflicts.some((c) => c.id === 'occupied_eq_WB'), 'Scheduled draft must flag WB picking WA committed EQ-128');
});

test('v2.12.0 Build 57: Three-shift config validation, shift-bounded check-in/early-checkout, Section 11 wage examples & 8-day transitional payroll', async () => {
  const {
    DEFAULT_SITE_SHIFT_CONFIG,
    validateSiteShiftConfig,
    validateShiftBounds,
    suggestedShiftForNow,
    clampedSuggestedCheckoutMinute,
    previousPayrollCycleStartISO,
    nextPayrollCycleStartISO
  } = await import('./time.ts');
  const { buildUpdateSiteShiftConfigOps } = await import('./operations.ts');

  // 1. Default 3 shifts & validation
  assert.equal(validateSiteShiftConfig(DEFAULT_SITE_SHIFT_CONFIG), null);
  assert.ok(
    validateSiteShiftConfig({
      morning: { startMinute: 420, endMinute: 800 },
      afternoon: { startMinute: 780, endMinute: 1020 },
      evening: { startMinute: 1080, endMinute: 1320 }
    }) !== null,
    'Overlapping morning/afternoon must be rejected'
  );
  assert.equal(suggestedShiftForNow(DEFAULT_SITE_SHIFT_CONFIG, new Date('2027-01-03T09:00:00+07:00')), 'morning');
  assert.equal(suggestedShiftForNow(DEFAULT_SITE_SHIFT_CONFIG, new Date('2027-01-03T12:30:00+07:00')), 'afternoon');
  assert.equal(suggestedShiftForNow(DEFAULT_SITE_SHIFT_CONFIG, new Date('2027-01-03T18:10:00+07:00')), 'evening');

  // 2. Shift-boundary validation for 07:00–11:00
  const mRange = DEFAULT_SITE_SHIFT_CONFIG.morning;
  assert.equal(validateShiftBounds(420, 660, 'morning', mRange), null); // 07:00–11:00
  assert.equal(validateShiftBounds(435, 660, 'morning', mRange), null); // 07:15–11:00
  assert.equal(validateShiftBounds(420, 630, 'morning', mRange), null); // 07:00–10:30
  assert.equal(validateShiftBounds(435, 630, 'morning', mRange), null); // 07:15–10:30
  assert.ok(validateShiftBounds(390, 660, 'morning', mRange) !== null); // 06:30–11:00 invalid
  assert.ok(validateShiftBounds(420, 690, 'morning', mRange) !== null); // 07:00–11:30 invalid
  assert.ok(validateShiftBounds(630, 600, 'morning', mRange) !== null); // 10:30–10:00 invalid
  assert.equal(clampedSuggestedCheckoutMinute(12 * 60 + 5, 420, 660), 660); // never defaults past shift end

  // 3. All 7 Section 11 wage examples
  assert.equal(dailyWageVND(240), 100000);
  assert.equal(dailyWageVND(225), 94000);
  assert.equal(dailyWageVND(210), 88000);
  assert.equal(dailyWageVND(195), 82000);
  assert.equal(dailyWageVND(480), 240000);
  assert.equal(dailyWageVND(465), 194000);
  assert.equal(dailyWageVND(720), 360000);

  // 4. Transitional cycle navigation without gaps or double counting
  assert.equal(previousPayrollCycleStartISO('2027-01-04'), '2026-12-27');
  assert.equal(nextPayrollCycleStartISO('2026-12-27'), '2027-01-04');
  assert.equal(previousPayrollCycleStartISO('2026-12-27'), '2026-12-20');
  assert.equal(nextPayrollCycleStartISO('2026-12-20'), '2026-12-27');

  // 5. Shift-based session creation + config update + historical preservation
  const now0900 = new Date('2027-01-03T09:00:00+07:00');
  const site: WorkSite = {
    id: 'S1', name: 'Trịnh Xá', normalizedName: 'trinh xa', isActive: true, isLegacyDefault: true,
    createdAt: now0900.toISOString(), updatedAt: now0900.toISOString(), revision: 1
  };
  const ds: AppDataset = {
    workers: [{ id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1990, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: now0900.toISOString(), updatedAt: now0900.toISOString(), revision: 1 }],
    equipment: [{ id: 'E1', code: 'IL04', normalizedCode: 'IL04', siteId: 'S1', notes: '', isActive: true, createdAt: now0900.toISOString(), updatedAt: now0900.toISOString(), revision: 1 }],
    equipmentAssignments: [],
    sites: [site],
    sessions: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: '2027-01-03', startMinute: 390, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'morning', now: now0900 }),
    /7h00–11h00/
  );
  const createdOps = buildRecordSessionOps(ds, { workerId: 'W1', workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'morning', now: now0900 });
  const createdSess = createdOps[0].payload.session as AttendanceSession;
  assert.equal(createdSess.state, 'active');
  assert.equal(createdSess.scheduledEndMinute, 660);
  assert.equal(createdSess.shift, 'morning');
  assert.equal(createdSess.shiftWindowStartMinute, 420);
  assert.equal(createdSess.shiftWindowEndMinute, 660);

  // Update Site shift config to 07:30–11:30
  const cfgOps = buildUpdateSiteShiftConfigOps(ds, site, {
    morning: { startMinute: 450, endMinute: 690 },
    afternoon: { startMinute: 780, endMinute: 1020 },
    evening: { startMinute: 1080, endMinute: 1320 }
  });
  const updatedSite = cfgOps[0].payload.workSite as WorkSite;
  assert.equal(updatedSite.shiftConfig?.morning.startMinute, 450);

  // Early checkout of existing 07:00–11:00 session at 10:30 still succeeds using its preserved original bounds!
  const dsAfter: AppDataset = { ...ds, sites: [updatedSite], sessions: [createdSess] };
  const earlyOps = buildCheckoutSessionOps(dsAfter, createdSess, 630, new Date('2027-01-03T10:30:00+07:00'));
  const doneSess = earlyOps[0].payload.session as AttendanceSession;
  assert.equal(doneSess.state, 'completed');
  assert.equal(doneSess.endMinute, 630);
});

test('v2.12.1 Build 58: Universal fixed-shift enforcement, shift-aware intent fingerprints & legacy Dec 27 7-day payment compatibility', () => {
  const now0900 = new Date('2027-01-03T09:00:00+07:00');
  const ds: AppDataset = {
    sites: [
      { id: 'S1', name: 'Hưng Yên', normalizedName: 'hung yen', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    workers: [
      { id: 'W1', fullName: 'Nguyễn Văn An', birthYear: 1984, cccd: null, siteId: 'S1', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    equipment: [
      { id: 'E1', code: 'IL01', normalizedCode: 'IL01', siteId: 'S1', notes: '', isActive: true, createdAt: '2026-12-20T00:00:00Z', updatedAt: '2026-12-20T00:00:00Z', revision: 1 }
    ],
    sessions: [],
    equipmentAssignments: [],
    payments: [],
    payrollRules: [V1_PAYROLL_RULE, V2_PAYROLL_RULE],
    latestSeq: 1
  };

  // 1. Omitting shift or passing shift: null on buildRecordSessionOps MUST throw
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', now: now0900 }),
    /ba ca cố định/
  );
  assert.throws(
    () => buildRecordSessionOps(ds, { workerId: 'W1', workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: null, now: now0900 }),
    /ba ca cố định/
  );

  // 2. Fixed-shift active session CANNOT cancel scheduledEndMinute to open-ended active
  const createdOps = buildRecordSessionOps(ds, { workerId: 'W1', workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'morning', now: now0900 });
  const createdSession = (createdOps[0].payload as { session: AttendanceSession }).session;
  assert.throws(() => buildCancelScheduledCheckoutOps(createdSession, now0900), /giờ kết thúc dự kiến/);

  // 3. Quick Text new session MUST fit inside a configured shift window (rejects 07:00-12:00, accepts 07:00-11:00 -> shift: 'morning')
  assert.throws(
    () => buildQuickTextSaveOps(ds, { workerId: 'W1', workDate: '2027-01-02', text: '7h-12h', defaultEquipmentId: 'E1', defaultSiteId: 'S1', expectedBaselineRevisions: {}, now: now0900 }),
    /khung Ca sáng/
  );
  const qtOps = buildQuickTextSaveOps(ds, { workerId: 'W1', workDate: '2027-01-02', text: '7h-11h', defaultEquipmentId: 'E1', defaultSiteId: 'S1', expectedBaselineRevisions: {}, now: now0900 });
  const qtSess = (qtOps.find((o) => o.entity === 'session')?.payload as { session: AttendanceSession }).session;
  assert.equal(qtSess.shift, 'morning');
  assert.equal(qtSess.shiftWindowStartMinute, 420);
  assert.equal(qtSess.shiftWindowEndMinute, 660);

  // 4. Intent fingerprint MUST change when shift OR shift-window snapshot changes!
  const fp1 = buildCheckInIntentFingerprint({ workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660 });
  const fpDiffShift = buildCheckInIntentFingerprint({ workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'afternoon', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660 });
  const fpDiffWin = buildCheckInIntentFingerprint({ workDate: '2027-01-03', startMinute: 420, endMinute: 660, equipmentId: 'E1', siteId: 'S1', shift: 'morning', shiftWindowStartMinute: 450, shiftWindowEndMinute: 690 });
  assert.notEqual(fp1, fpDiffShift);
  assert.notEqual(fp1, fpDiffWin);

  // 5. Legacy Dec 27 payment lacking explicit cycleEnd retains 7-day period (2026-12-27..2027-01-02) without silently absorbing Jan 3!
  const legacyDec27Pay: PaymentRecord = {
    id: 'P-LEG-DEC27',
    workerId: 'W1',
    weekStart: '2026-12-27',
    amountVND: 100000,
    paidAt: '2027-01-02T10:00:00Z',
    note: 'Legacy 7d',
    idempotencyKey: 'P-LEG-DEC27',
    isVoided: false,
    updatedAt: '2027-01-02T10:00:00Z',
    revision: 1
  };
  const sDec27: AttendanceSession = { id: 'SD27', workerId: 'W1', workDate: '2026-12-27', startMinute: 420, endMinute: 660, state: 'completed', shift: 'morning', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server', createdAt: '2026-12-27T00:00:00Z', updatedAt: '2026-12-27T04:00:00Z', revision: 1 };
  const sJan03: AttendanceSession = { id: 'SJ03', workerId: 'W1', workDate: '2027-01-03', startMinute: 420, endMinute: 660, state: 'completed', shift: 'morning', equipmentId: 'E1', siteId: 'S1', notes: '', source: 'server', createdAt: '2027-01-03T00:00:00Z', updatedAt: '2027-01-03T04:00:00Z', revision: 1 };
  const jan3CustomPayroll = weeklyPayrollForWorker(ds.workers[0], '2027-01-03', [sDec27, sJan03], [legacyDec27Pay], ds.payrollRules, 'S1', 'S1');
  assert.equal(jan3CustomPayroll.totalPaidVND, 0);
  assert.equal(jan3CustomPayroll.outstandingVND, 100000);
});


test('v2.12.3 Build 60 — Case E & Case H.1: Separate birthYear/CCCD, legacy nested draft migration & mixed unresolved/unsubmitted shift-window consistency', async () => {
  const { parseBirthYear, parseCCCD } = await import('./vietnamese.ts');
  const { normalizeNestedNewWorkerDraft } = await import('./checkInDraft.ts');

  // Case E: Separate validation & independent updates
  assert.deepEqual(parseBirthYear(''), { ok: true, value: null });
  assert.deepEqual(parseBirthYear('1968'), { ok: true, value: 1968 });
  assert.equal(parseBirthYear('68').ok, false);
  assert.equal(parseBirthYear('19a8').ok, false);

  assert.deepEqual(parseCCCD(''), { ok: true, value: null });
  assert.deepEqual(parseCCCD('001068012345'), { ok: true, value: '001068012345' });
  assert.equal(parseCCCD('00106801234').ok, false);
  assert.equal(parseCCCD('00106801234a').ok, false);

  const site: WorkSite = {
    id: 'SITE-E',
    name: 'Site E',
    normalizedName: 'site e',
    isActive: true,
    shiftConfig: {
      morning: { startMinute: 420, endMinute: 720 }, // expanded 07:00-12:00
      afternoon: { startMinute: 780, endMinute: 1020 },
      evening: { startMinute: 1080, endMinute: 1320 }
    },
    createdAt: '2027-01-01T00:00:00.000Z',
    updatedAt: '2027-01-01T00:00:00.000Z',
    revision: 1
  };
  const ds: AppDataset = {
    workers: [],
    equipment: [
      { id: 'EQ-A', code: 'IL01', normalizedCode: 'IL01', siteId: 'SITE-E', notes: '', isActive: true, createdAt: '2027-01-01T00:00:00.000Z', updatedAt: '2027-01-01T00:00:00.000Z', revision: 1 },
      { id: 'EQ-B', code: 'IL02', normalizedCode: 'IL02', siteId: 'SITE-E', notes: '', isActive: true, createdAt: '2027-01-01T00:00:00.000Z', updatedAt: '2027-01-01T00:00:00.000Z', revision: 1 }
    ],
    sites: [site],
    sessions: [],
    equipmentAssignments: [],
    payments: [],
    payrollRules: [],
    latestSeq: 1
  };

  // Create worker with BOTH birthYear and leading-zero CCCD simultaneously
  const createdBoth = buildCreateWorkerOps(ds, {
    fullName: 'Nguyễn Văn A',
    birthYearText: '1968',
    cccdText: '001068012345',
    siteId: 'SITE-E'
  });
  assert.equal(createdBoth.worker.birthYear, 1968);
  assert.equal(createdBoth.worker.cccd, '001068012345');
  ds.workers.push(createdBoth.worker);

  // Clear CCCD independently -> birthYear stays 1968
  const clearedCccd = buildUpdateWorkerOps(ds, createdBoth.worker, {
    fullName: createdBoth.worker.fullName,
    birthYearText: '1968',
    cccdText: '',
    notes: '',
    isActive: true
  });
  assert.equal(clearedCccd.worker.birthYear, 1968);
  assert.equal(clearedCccd.worker.cccd, null);

  // Restore CCCD & clear birthYear independently -> cccd stays 001068012345
  const clearedYear = buildUpdateWorkerOps(ds, createdBoth.worker, {
    fullName: createdBoth.worker.fullName,
    birthYearText: '',
    cccdText: '001068012345',
    notes: '',
    isActive: true
  });
  assert.equal(clearedYear.worker.birthYear, null);
  assert.equal(clearedYear.worker.cccd, '001068012345');

  // Legacy nested new-worker draft migration from combined identifierText
  const migratedYear = normalizeNestedNewWorkerDraft({ isOpen: true, fullName: 'Trần Cũ', identifierText: '1975' });
  assert.equal(migratedYear.birthYearText, '1975');
  assert.equal(migratedYear.cccdText, '');
  const migratedCccd = normalizeNestedNewWorkerDraft({ isOpen: true, fullName: 'Lê Cũ', identifierText: '001090012345' });
  assert.equal(migratedCccd.birthYearText, '');
  assert.equal(migratedCccd.cccdText, '001090012345');

  // Case H.1 (10.1): Mixed unresolved (Worker A, 420..660) + unsubmitted (Worker B, reviewed 420..720)
  const wB = buildCreateWorkerOps(ds, { fullName: 'Trần Văn B', birthYearText: '1972', cccdText: '', siteId: 'SITE-E' }).worker;
  ds.workers.push(wB);

  const origFpA = buildCheckInIntentFingerprint({
    workDate: '2027-01-02',
    startMinute: 420,
    endMinute: 660,
    equipmentId: 'EQ-A',
    siteId: 'SITE-E',
    shift: 'morning',
    shiftWindowStartMinute: 420,
    shiftWindowEndMinute: 660
  });
  const unresA: UnresolvedCheckInGroup = {
    workerId: createdBoth.worker.id,
    label: createdBoth.worker.fullName,
    sessionId: 'S-UNRES-A',
    intentFingerprint: origFpA,
    approvedFutureStartToday: false,
    workDate: '2027-01-02',
    shift: 'morning',
    shiftWindowStartMinute: 420,
    shiftWindowEndMinute: 660,
    startMinute: 420,
    endMinute: 660,
    equipmentId: 'EQ-A',
    operations: [
      {
        operationId: 'OP-UNRES-A',
        entity: 'session',
        entityId: 'S-UNRES-A',
        baseRevision: 0,
        payload: { session: { id: 'S-UNRES-A', workerId: createdBoth.worker.id, workDate: '2027-01-02', startMinute: 420, endMinute: 660, shift: 'morning', shiftWindowStartMinute: 420, shiftWindowEndMinute: 660 } }
      }
    ]
  };

  // Replaying Worker A using Worker A's own original window MUST match exact original operation
  const replayFpA = buildCheckInIntentFingerprint({
    workDate: '2027-01-02',
    startMinute: 420,
    endMinute: 660,
    equipmentId: 'EQ-A',
    siteId: 'SITE-E',
    shift: 'morning',
    shiftWindowStartMinute: unresA.shiftWindowStartMinute,
    shiftWindowEndMinute: unresA.shiftWindowEndMinute
  });
  const planA = planBulkCheckInGroupRetry({
    workerId: createdBoth.worker.id,
    currentIntentFingerprint: replayFpA,
    unresolved: unresA,
    freshDataset: ds
  });
  assert.equal(planA.mode, 'replay_unresolved');
  assert.equal(planA.group.operations[0].operationId, 'OP-UNRES-A');

  // Generating Worker B with reviewed window (420..720) -> fingerprint, metadata & wire payload all agree!
  const reviewedWindow = { startMinute: 420, endMinute: 720 };
  const opsB = buildRecordSessionOps(ds, {
    workerId: wB.id,
    workDate: '2027-01-02',
    startMinute: 420,
    endMinute: 720,
    equipmentId: 'EQ-B',
    siteId: 'SITE-E',
    shift: 'morning',
    shiftWindowOverride: reviewedWindow,
    now: new Date('2027-01-02T01:30:00.000Z')
  });
  const sessPayloadB = (opsB.find((o) => o.entity === 'session')?.payload as { session: AttendanceSession }).session;
  assert.equal(sessPayloadB.shiftWindowStartMinute, 420);
  assert.equal(sessPayloadB.shiftWindowEndMinute, 720);
  assert.equal(sessPayloadB.scheduledEndMinute, 720);
});

test('v2.12.4 — Web pull entity guard detects non-canonical entity and preserves full-snapshot reconciliation', () => {
  assert.equal(
    hasUnrecognizedPullEntity({
      fullSnapshot: false,
      snapshot: null,
      changes: [{ seq: 2691, entity: 'attendance_session' as unknown as 'session', entityId: 'S1', revision: 2, payload: { session: {} } }],
      latestSeq: 2691,
      serverTime: '2027-01-02T08:00:00.000Z'
    }),
    true
  );

  assert.equal(
    hasUnrecognizedPullEntity({
      fullSnapshot: false,
      snapshot: null,
      changes: [
        { seq: 2691, entity: 'session', entityId: 'S1', revision: 2, payload: { session: {} } },
        { seq: 3107, entity: 'worker', entityId: 'W1', revision: 2, payload: { worker: {} } }
      ],
      latestSeq: 3107,
      serverTime: '2027-01-02T08:00:00.000Z'
    }),
    false
  );

  const staleDataset: AppDataset = {
    workers: [],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [
      {
        id: '1581B9B3-A816-4A31-9107-BF1AC9179D50',
        workerId: 'W1',
        workDate: '2026-12-28',
        startMinute: 1035,
        endMinute: 1095,
        state: 'completed',
        equipmentId: 'EQ1',
        siteId: 'SITE1',
        notes: '',
        source: 'ios_app',
        revision: 2,
        createdAt: '2026-12-28T10:00:00.000Z',
        updatedAt: '2026-12-28T10:00:00.000Z'
      }
    ],
    payments: [],
    payrollRules: [],
    latestSeq: 3117
  };

  const reconciled = applyPullToDataset(staleDataset, {
    fullSnapshot: true,
    snapshot: {
      workers: [],
      equipment: [],
      equipmentAssignments: [],
      sites: [],
      sessions: [
        {
          ...staleDataset.sessions[0],
          shift: 'afternoon',
          revision: 3
        }
      ],
      payments: [],
      payrollRules: []
    },
    changes: [],
    latestSeq: 3118,
    serverTime: '2027-01-02T08:30:00.000Z'
  });

  assert.equal(reconciled.latestSeq, 3118);
  assert.equal(reconciled.sessions[0].shift, 'afternoon');
  assert.equal(reconciled.sessions[0].startMinute, 1035);
  assert.equal(reconciled.sessions[0].endMinute, 1095);
});

test('v2.12.5 — WebSyncTabController: retryable lost/failed reconciliation, independent multi-tab state & overlapping request ordering', async () => {
  const makeSession = (shift?: 'morning' | 'afternoon' | 'evening', rev = 1): AttendanceSession => ({
    id: '1581B9B3-A816-4A31-9107-BF1AC9179D50',
    workerId: 'W1',
    workDate: '2026-12-28',
    startMinute: 1035,
    endMinute: 1095,
    state: 'completed',
    equipmentId: 'EQ1',
    siteId: 'SITE1',
    notes: '',
    source: 'ios_app',
    ...(shift ? { shift } : {}),
    revision: rev,
    createdAt: '2026-12-28T10:00:00.000Z',
    updatedAt: '2026-12-28T10:00:00.000Z'
  });

  const staleDataset: AppDataset = {
    workers: [],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [makeSession(undefined, 2)],
    payments: [],
    payrollRules: [],
    latestSeq: 3119
  };

  // 1. Failed / truncated fullSnapshot MUST throw BEFORE advancing cursor or syncEpoch!
  const tabA = new WebSyncTabController({ dataset: staleDataset, latestSeq: 3119, syncEpoch: null });
  await assert.rejects(
    () =>
      tabA.pullAndApply(async () => ({
        fullSnapshot: true,
        snapshot: null,
        changes: [],
        latestSeq: 3120,
        serverTime: '2027-01-02T09:00:00.000Z',
        syncEpoch: 'repair:2691:3106:3119:416'
      })),
    /thiếu dữ liệu/
  );
  assert.equal(tabA.latestSeq, 3119);
  assert.equal(tabA.syncEpoch, null);
  assert.equal(tabA.dataset?.sessions[0].shift, undefined);

  // 2. Network drop preserves recoverable state; retry succeeds and echoes epoch on next pull
  await assert.rejects(
    () =>
      tabA.pullAndApply(async () => {
        throw new Error('Network dropped');
      }),
    /Network dropped/
  );
  assert.equal(tabA.latestSeq, 3119);
  assert.equal(tabA.syncEpoch, null);

  const observedCalls: Array<{ since: number; epoch: string | null }> = [];
  const resA1 = await tabA.pullAndApply(async (since, epoch) => {
    observedCalls.push({ since, epoch });
    return {
      fullSnapshot: true,
      snapshot: {
        workers: [],
        equipment: [],
        equipmentAssignments: [],
        sites: [],
        sessions: [makeSession('afternoon', 3)],
        payments: [],
        payrollRules: []
      },
      changes: [],
      latestSeq: 3120,
      serverTime: '2027-01-02T09:00:00.000Z',
      syncEpoch: 'repair:2691:3106:3119:416'
    };
  });
  assert.equal(resA1.applied, true);
  assert.equal(tabA.latestSeq, 3120);
  assert.equal(tabA.syncEpoch, 'repair:2691:3106:3119:416');
  assert.equal(tabA.dataset?.sessions[0].shift, 'afternoon');
  assert.deepEqual(observedCalls[0], { since: 3119, epoch: null });

  // Next poll echoes applied syncEpoch
  await tabA.pullAndApply(async (since, epoch) => {
    observedCalls.push({ since, epoch });
    return {
      fullSnapshot: false,
      snapshot: null,
      changes: [],
      latestSeq: 3120,
      serverTime: '2027-01-02T09:01:00.000Z',
      syncEpoch: 'repair:2691:3106:3119:416'
    };
  });
  assert.deepEqual(observedCalls[1], { since: 3120, epoch: 'repair:2691:3106:3119:416' });

  // 3. Single-flight serialization + authoritative sequence monotonicity:
  // Overlapping pull waits cleanly until in-flight pull completes, and older server responses never regress state!
  let resolveSlow!: (v: SyncPullResponse) => void;
  const slowPromise = tabA.pullAndApply(
    () =>
      new Promise<SyncPullResponse>((resolve) => {
        resolveSlow = resolve;
      })
  );
  const queuedPromise = tabA.pullAndApply(async (since) => ({
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3122, entity: 'session', entityId: '1581B9B3-A816-4A31-9107-BF1AC9179D50', revision: 4, payload: { session: makeSession('afternoon', 4) } }],
    latestSeq: Math.max(since, 3122),
    serverTime: '2027-01-02T09:02:00.000Z',
    syncEpoch: 'repair:2691:3106:3119:416'
  }));
  resolveSlow({
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3121, entity: 'session', entityId: '1581B9B3-A816-4A31-9107-BF1AC9179D50', revision: 3, payload: { session: makeSession('afternoon', 3) } }],
    latestSeq: 3121,
    serverTime: '2027-01-02T09:01:30.000Z',
    syncEpoch: 'repair:2691:3106:3119:416'
  });
  const [slowResult, queuedResult] = await Promise.all([slowPromise, queuedPromise]);
  assert.equal(slowResult.applied, true);
  assert.equal(queuedResult.applied, true);
  assert.equal(tabA.latestSeq, 3122);
  assert.equal(tabA.dataset?.sessions[0].revision, 4);

  // Even if a subsequent response returns a strictly older latestSeq (3120 < 3122), it is rejected as superseded!
  const staleRes = await tabA.pullAndApply(async () => ({
    fullSnapshot: true,
    snapshot: {
      workers: [],
      equipment: [],
      equipmentAssignments: [],
      sites: [],
      sessions: [makeSession(undefined, 2)],
      payments: [],
      payrollRules: []
    },
    changes: [],
    latestSeq: 3120,
    serverTime: '2027-01-02T09:01:00.000Z',
    syncEpoch: 'repair:2691:3106:3119:416'
  }));
  assert.equal(staleRes.applied, false);
  assert.equal(staleRes.superseded, true);
  assert.equal(tabA.latestSeq, 3122);
  assert.equal(tabA.syncEpoch, 'repair:2691:3106:3119:416');
  assert.equal(tabA.dataset?.sessions[0].revision, 4);
  assert.equal(tabA.dataset?.sessions[0].shift, 'afternoon');

  // 4. Defensive unknown-entity fallback triggers authoritative full pull without advancing cursor past skipped rows
  const tabB = new WebSyncTabController({ dataset: staleDataset, latestSeq: 2690, syncEpoch: null });
  let fallbackCalls = 0;
  await tabB.pullAndApply(async (since) => {
    fallbackCalls++;
    if (since > 0) {
      return {
        fullSnapshot: false,
        snapshot: null,
        changes: [{ seq: 2691, entity: 'attendance_session' as unknown as 'session', entityId: 'S1', revision: 2, payload: { session: {} } }],
        latestSeq: 2691,
        serverTime: '2027-01-02T09:00:00.000Z'
      };
    }
    return {
      fullSnapshot: true,
      snapshot: {
        workers: [],
        equipment: [],
        equipmentAssignments: [],
        sites: [],
        sessions: [makeSession('afternoon', 3)],
        payments: [],
        payrollRules: []
      },
      changes: [],
      latestSeq: 3120,
      serverTime: '2027-01-02T09:00:00.000Z',
      syncEpoch: 'repair:2691:3106:3119:416'
    };
  });
  assert.equal(fallbackCalls, 2);
  assert.equal(tabB.latestSeq, 3120);
  assert.equal(tabB.dataset?.sessions[0].shift, 'afternoon');
});

test('v2.12.6 — Case C (Reverse Server-Processing Order & Revision Monotonicity) & Case D (Concurrent Refresh, Post-Mutation, Failure & Logout Lifecycle)', async () => {
  const epoch = 'repair:2691:3106:3119:416';
  const makeSess = (rev: number, notes: string): AttendanceSession => ({
    id: 'S-RACE',
    workerId: 'W1',
    workDate: '2027-01-02',
    startMinute: 420,
    endMinute: 660,
    state: 'completed',
    equipmentId: 'EQ1',
    siteId: 'SITE1',
    notes,
    source: 'ios_app',
    shift: 'morning',
    revision: rev,
    createdAt: '2027-01-02T09:00:00.000Z',
    updatedAt: '2027-01-02T09:00:00.000Z'
  });

  const baseDataset: AppDataset = {
    workers: [],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [makeSess(2, 'initial-rev-2')],
    payments: [],
    payrollRules: [],
    latestSeq: 3120
  };

  // CASE C.1 — Exact Request A / Request B reverse server-processing order on WebSyncTabController:
  // Request A dispatched first (returns seq 3122, rev 4); Request B dispatched second while A is in flight.
  // Single-flight serialization ensures B starts AFTER A finishes (receiving since=3122),
  // AND even if B's response still carries older seq 3121 / rev 3, state MUST NOT regress!
  const ctrlC = new WebSyncTabController({ dataset: baseDataset, latestSeq: 3120, syncEpoch: epoch });
  let resolveA!: (v: SyncPullResponse) => void;
  const observedSince: number[] = [];
  const reqA = ctrlC.pullAndApply((since) => {
    observedSince.push(since);
    return new Promise<SyncPullResponse>((resolve) => {
      resolveA = resolve;
    });
  });
  const reqB = ctrlC.pullAndApply(async (since) => {
    observedSince.push(since);
    return {
      fullSnapshot: false,
      snapshot: null,
      changes: [{ seq: 3121, entity: 'session', entityId: 'S-RACE', revision: 3, payload: { session: makeSess(3, 'older-rev-3') } }],
      latestSeq: 3121,
      serverTime: '2027-01-02T09:01:00.000Z',
      syncEpoch: epoch
    };
  });

  // Request B has NOT even hit the network yet while A is in flight!
  assert.deepEqual(observedSince, [3120]);

  resolveA({
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3122, entity: 'session', entityId: 'S-RACE', revision: 4, payload: { session: makeSess(4, 'newest-rev-4') } }],
    latestSeq: 3122,
    serverTime: '2027-01-02T09:02:00.000Z',
    syncEpoch: epoch
  });

  const [resA, resB] = await Promise.all([reqA, reqB]);
  assert.deepEqual(observedSince, [3120, 3122]); // Request B sent updated cursor 3122!
  assert.equal(resA.applied, true);
  assert.equal(resB.applied, false);
  assert.equal(resB.superseded, true);
  assert.equal(ctrlC.latestSeq, 3122);
  assert.equal(ctrlC.dataset?.sessions[0].revision, 4);
  assert.equal(ctrlC.dataset?.sessions[0].notes, 'newest-rev-4');

  // CASE C.2 — Direct applyPullToDataset revision & sequence monotonicity (incremental & full snapshot, normal & reversed)
  const afterRev4 = applyPullToDataset(baseDataset, {
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3122, entity: 'session', entityId: 'S-RACE', revision: 4, payload: { session: makeSess(4, 'rev-4') } }],
    latestSeq: 3122,
    serverTime: '2027-01-02T09:02:00.000Z',
    syncEpoch: epoch
  });
  // Older incremental seq (3121 < 3122) MUST NOT regress rev 4 -> rev 3
  const afterOlderInc = applyPullToDataset(afterRev4, {
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3121, entity: 'session', entityId: 'S-RACE', revision: 3, payload: { session: makeSess(3, 'rev-3') } }],
    latestSeq: 3121,
    serverTime: '2027-01-02T09:01:00.000Z',
    syncEpoch: epoch
  });
  assert.equal(afterOlderInc.sessions[0].revision, 4);
  assert.equal(afterOlderInc.latestSeq, 3122);

  // Even same/higher latestSeq with an older record revision MUST NOT regress rev 4 -> rev 3!
  const afterLowerRevSameSeq = applyPullToDataset(afterRev4, {
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3122, entity: 'session', entityId: 'S-RACE', revision: 3, payload: { session: makeSess(3, 'rev-3') } }],
    latestSeq: 3122,
    serverTime: '2027-01-02T09:02:00.000Z',
    syncEpoch: epoch
  });
  assert.equal(afterLowerRevSameSeq.sessions[0].revision, 4);

  // Older full snapshot (3121 < 3122) MUST NOT replace newer dataset!
  const afterOlderSnap = applyPullToDataset(afterRev4, {
    fullSnapshot: true,
    snapshot: { workers: [], equipment: [], equipmentAssignments: [], sites: [], sessions: [makeSess(3, 'snap-rev-3')], payments: [], payrollRules: [] },
    changes: [],
    latestSeq: 3121,
    serverTime: '2027-01-02T09:01:00.000Z',
    syncEpoch: epoch
  });
  assert.equal(afterOlderSnap.sessions[0].revision, 4);
  assert.equal(afterOlderSnap.latestSeq, 3122);

  // Newer full snapshot (3123 > 3122) replaces cleanly!
  const afterNewerSnap = applyPullToDataset(afterRev4, {
    fullSnapshot: true,
    snapshot: { workers: [], equipment: [], equipmentAssignments: [], sites: [], sessions: [makeSess(5, 'snap-rev-5')], payments: [], payrollRules: [] },
    changes: [],
    latestSeq: 3123,
    serverTime: '2027-01-02T09:03:00.000Z',
    syncEpoch: epoch
  });
  assert.equal(afterNewerSnap.sessions[0].revision, 5);
  assert.equal(afterNewerSnap.latestSeq, 3123);

  // CASE D.1 — Post-mutation refresh while an older pre-mutation background pull is in flight:
  // Plus multiple overlapping visibility/scheduled refreshes coalesce into ONE fresh follow-up pull!
  const ctrlD = new WebSyncTabController({ dataset: baseDataset, latestSeq: 3120, syncEpoch: epoch });
  let resolveBgPoll!: (v: SyncPullResponse) => void;
  let serverCalls = 0;
  const bgPoll = ctrlD.pullAndApply(() => {
    serverCalls++;
    return new Promise<SyncPullResponse>((resolve) => {
      resolveBgPoll = resolve;
    });
  });

  // While bgPoll (pre-mutation!) is in flight, attendance mutation commits rev 5 at seq 3125,
  // and BOTH post-mutation refresh AND visibility refresh fire!
  const postMutRefresh = ctrlD.pullAndApply(async (since) => {
    serverCalls++;
    assert.equal(since, 3120); // bgPoll returned no changes (3120), post-mutation pull runs AFTER bgPoll
    return {
      fullSnapshot: false,
      snapshot: null,
      changes: [{ seq: 3125, entity: 'session', entityId: 'S-RACE', revision: 5, payload: { session: makeSess(5, 'post-mutation-rev-5') } }],
      latestSeq: 3125,
      serverTime: '2027-01-02T09:05:00.000Z',
      syncEpoch: epoch
    };
  });
  const visibilityRefresh = ctrlD.pullAndApply(async (since) => {
    serverCalls++;
    return {
      fullSnapshot: false,
      snapshot: null,
      changes: [{ seq: 3125, entity: 'session', entityId: 'S-RACE', revision: 5, payload: { session: makeSess(5, 'post-mutation-rev-5') } }],
      latestSeq: 3125,
      serverTime: '2027-01-02T09:05:00.000Z',
      syncEpoch: epoch
    };
  });

  // Background poll finishes with stale pre-mutation state (seq 3120)
  resolveBgPoll({
    fullSnapshot: false,
    snapshot: null,
    changes: [],
    latestSeq: 3120,
    serverTime: '2027-01-02T09:04:00.000Z',
    syncEpoch: epoch
  });

  const [bgRes, postMutRes, visRes] = await Promise.all([bgPoll, postMutRefresh, visibilityRefresh]);
  assert.equal(bgRes.applied, true);
  assert.equal(postMutRes.applied, true);
  assert.equal(visRes.applied, true);
  assert.equal(serverCalls, 2); // Coalesced: 1 bgPoll + 1 single fresh follow-up (NOT 3 calls, and NOT stale bgPoll!)
  assert.equal(ctrlD.latestSeq, 3125);
  assert.equal(ctrlD.dataset?.sessions[0].revision, 5);
  assert.equal(ctrlD.dataset?.sessions[0].notes, 'post-mutation-rev-5');

  // CASE D.2 — Failed in-flight pull does NOT deadlock queued follow-up refresh & preserves state on error
  let rejectFail!: (e: Error) => void;
  const failingPull = ctrlD.pullAndApply(
    () =>
      new Promise<SyncPullResponse>((_resolve, reject) => {
        rejectFail = reject;
      })
  );
  const recoveryPull = ctrlD.pullAndApply(async () => ({
    fullSnapshot: false,
    snapshot: null,
    changes: [{ seq: 3126, entity: 'session', entityId: 'S-RACE', revision: 6, payload: { session: makeSess(6, 'after-failure-rev-6') } }],
    latestSeq: 3126,
    serverTime: '2027-01-02T09:06:00.000Z',
    syncEpoch: epoch
  }));
  rejectFail(new Error('Transient network failure'));
  await assert.rejects(() => failingPull, /Transient network failure/);
  const recRes = await recoveryPull;
  assert.equal(recRes.applied, true);
  assert.equal(ctrlD.latestSeq, 3126);
  assert.equal(ctrlD.dataset?.sessions[0].revision, 6);

  // CASE D.3 — Logout / session expiry (`reset()`) while pull is in flight AND another is queued invalidates BOTH!
  let resolvePreLogout!: (v: SyncPullResponse) => void;
  let queuedCalledAfterReset = false;
  const preLogoutPull = ctrlD.pullAndApply(
    () =>
      new Promise<SyncPullResponse>((resolve) => {
        resolvePreLogout = resolve;
      })
  );
  const queuedDuringLogout = ctrlD.pullAndApply(async () => {
    queuedCalledAfterReset = true;
    return { fullSnapshot: false, snapshot: null, changes: [], latestSeq: 3127, serverTime: '2027-01-02T09:07:00.000Z', syncEpoch: epoch };
  });

  ctrlD.reset(); // Logout / 401 expiry!
  const queuedOut = await queuedDuringLogout;
  assert.equal(queuedOut.applied, false);
  assert.equal(queuedOut.superseded, true);
  assert.equal(queuedCalledAfterReset, false);

  resolvePreLogout({
    fullSnapshot: true,
    snapshot: { workers: [], equipment: [], equipmentAssignments: [], sites: [], sessions: [makeSess(7, 'resurrected-stale')], payments: [], payrollRules: [] },
    changes: [],
    latestSeq: 3127,
    serverTime: '2027-01-02T09:07:00.000Z',
    syncEpoch: epoch
  });
  const preLogoutOut = await preLogoutPull;
  assert.equal(preLogoutOut.applied, false);
  assert.equal(preLogoutOut.superseded, true);
  assert.equal(ctrlD.dataset, null);
  assert.equal(ctrlD.latestSeq, 0);
  assert.equal(ctrlD.syncEpoch, null);
});

test('v2.12.7 — Case C (CCCD Display Privacy), Case D (Contextual Ra ca Search) & Case E (Strict Snapshot Collection Validation)', async () => {
  // Case C: Ordinary display hides CCCD completely; Payroll retains masked CCCD
  const w1: Worker = {
    id: 'W1', fullName: 'Nguyễn Thị Hồng Nhung', birthYear: 1988, cccd: '001088001234',
    siteId: 'SITE1', notes: 'Ghi chú IL99', isActive: true, createdAt: '', updatedAt: '', revision: 1
  };
  const w2: Worker = {
    id: 'W2', fullName: 'Lê Văn An', birthYear: null, cccd: '001092005678',
    siteId: 'SITE1', notes: '', isActive: true, createdAt: '', updatedAt: '', revision: 1
  };
  assert.equal(workerDisplayName(w1), 'Nguyễn Thị Hồng Nhung · 1988');
  assert.equal(workerDisplayIdentifier(w1), '1988');
  assert.equal(workerDisplayName(w2), 'Lê Văn An');
  assert.equal(workerDisplayIdentifier(w2), null);
  assert.equal(workerPayrollDisplayName(w1), 'Nguyễn Thị Hồng Nhung · 1988 · CCCD ••••••••1234');
  assert.equal(workerPayrollDisplayName(w2), 'Lê Văn An · CCCD ••••••••5678');

  // Case D: Contextual Ra ca search modes + placeholders
  assert.equal(checkOutSearchPlaceholder('name'), 'Tìm tên, năm sinh, CCCD...');
  assert.equal(checkOutSearchPlaceholder('equipment'), 'Tìm mã máy...');

  const items = [
    { sessionId: 'S1', worker: w1, label: workerDisplayName(w1), equipmentCode: 'IL128' },
    { sessionId: 'S2', worker: w2, label: workerDisplayName(w2), equipmentCode: 'IL09' },
    { sessionId: 'S3', worker: null, label: 'Trần Văn B · 1991', equipmentCode: null }
  ];
  assert.deepEqual(filterCheckOutItems(items, 'hong nhung', 'name').map((x) => x.sessionId), ['S1']);
  assert.deepEqual(filterCheckOutItems(items, '1988', 'name').map((x) => x.sessionId), ['S1']);
  assert.deepEqual(filterCheckOutItems(items, '001092005678', 'name').map((x) => x.sessionId), ['S2']);
  assert.deepEqual(filterCheckOutItems(items, 'IL128', 'name'), []);
  assert.deepEqual(filterCheckOutItems(items, 'IL99', 'name'), []); // notes excluded

  assert.deepEqual(filterCheckOutItems(items, '128', 'equipment').map((x) => x.sessionId), ['S1']);
  assert.deepEqual(sortCheckOutItems(filterCheckOutItems(items, 'IL', 'equipment'), 'equipment').map((x) => x.sessionId), ['S2', 'S1']);
  assert.deepEqual(filterCheckOutItems(items, 'Hồng Nhung', 'equipment'), []);
  assert.deepEqual(filterCheckOutItems(items, '1988', 'equipment'), []);
  assert.deepEqual(filterCheckOutItems(items, '001088001234', 'equipment'), []);
  assert.deepEqual(filterCheckOutItems(items, 'IL99', 'equipment'), []);

  // Case E: Strict fullSnapshot collection validation in WebSyncTabController
  const validDataset: AppDataset = {
    workers: [w1],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [],
    payments: [],
    payrollRules: [],
    latestSeq: 3124
  };
  const ctrl = new WebSyncTabController({
    dataset: validDataset,
    latestSeq: 3124,
    syncEpoch: 'repair:2691:3106:3119:416'
  });

  // 1. Purported fullSnapshot missing required `sessions` collection -> MUST reject without mutating state!
  await assert.rejects(
    () =>
      ctrl.pullAndApply(
        async () =>
          ({
            fullSnapshot: true,
            snapshot: {
              workers: [w1, w2],
              equipment: [],
              equipmentAssignments: [],
              sites: [],
              // sessions intentionally omitted!
              payments: [],
              payrollRules: []
            },
            changes: [],
            latestSeq: 3130,
            serverTime: '2027-01-02T10:00:00.000Z',
            syncEpoch: 'repair:new-epoch'
          }) as unknown as SyncPullResponse,
        { full: true }
      ),
    /sessions/
  );
  assert.equal(ctrl.latestSeq, 3124);
  assert.equal(ctrl.syncEpoch, 'repair:2691:3106:3119:416');
  assert.equal(ctrl.dataset?.workers.length, 1);

  // 2. Full sync request receiving `fullSnapshot: false` -> MUST reject without mutating state!
  await assert.rejects(
    () =>
      ctrl.pullAndApply(
        async () => ({
          fullSnapshot: false,
          snapshot: null,
          changes: [],
          latestSeq: 3130,
          serverTime: '2027-01-02T10:00:00.000Z',
          syncEpoch: 'repair:new-epoch'
        }),
        { full: true }
      ),
    /bản chụp đầy đủ/
  );
  assert.equal(ctrl.latestSeq, 3124);
  assert.equal(ctrl.syncEpoch, 'repair:2691:3106:3119:416');

  // 3. Subsequent complete valid full snapshot (including legitimate empty arrays) succeeds cleanly!
  const recovered = await ctrl.pullAndApply(
    async () => ({
      fullSnapshot: true,
      snapshot: {
        workers: [w1, w2],
        equipment: [],
        equipmentAssignments: [],
        sites: [],
        sessions: [],
        payments: [],
        payrollRules: []
      },
      changes: [],
      latestSeq: 3130,
      serverTime: '2027-01-02T10:01:00.000Z',
      syncEpoch: 'repair:new-epoch'
    }),
    { full: true }
  );
  assert.equal(recovered.applied, true);
  assert.equal(ctrl.latestSeq, 3130);
  assert.equal(ctrl.syncEpoch, 'repair:new-epoch');
  assert.equal(ctrl.dataset?.workers.length, 2);

  // 4. Subsequent incremental sync continues normally
  const inc = await ctrl.pullAndApply(async (since, ep) => {
    assert.equal(since, 3130);
    assert.equal(ep, 'repair:new-epoch');
    return {
      fullSnapshot: false,
      snapshot: null,
      changes: [],
      latestSeq: 3131,
      serverTime: '2027-01-02T10:02:00.000Z',
      syncEpoch: 'repair:new-epoch'
    };
  });
  assert.equal(inc.applied, true);
  assert.equal(ctrl.latestSeq, 3131);
});
