import type { AttendanceSession, PaymentDayAllocation, PaymentRecord, PayrollRule, Worker } from './types';
import { addDaysISO, cycleDaysISO, liveElapsedMinutes, suggestedPaydayISO, todayVN } from './time.ts';

export const UNIVERSAL_ROUNDING_STEP_VND = 1000;

export const V1_PAYROLL_RULE: PayrollRule = {
  id: '00000000-0000-0000-0000-000000000001',
  effectiveFrom: '2020-01-01',
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND,
  revision: 1,
  updatedAt: '2023-11-14T22:13:20.000Z'
};

export const V2_PAYROLL_RULE: PayrollRule = {
  id: '00000000-0000-0000-0000-000000000002',
  effectiveFrom: '2026-12-20',
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: 1000,
  revision: 1,
  updatedAt: '2026-12-20T00:00:00.000Z'
};

export const DEFAULT_PAYROLL_RULES: PayrollRule[] = [V1_PAYROLL_RULE, V2_PAYROLL_RULE];
export const DEFAULT_PAYROLL_RULE: PayrollRule = V2_PAYROLL_RULE;

export function ensuringDefaultPayrollRules(rules: PayrollRule[] | undefined | null): PayrollRule[] {
  if (!rules || rules.length === 0) return [...DEFAULT_PAYROLL_RULES];
  const normalized = rules.map((r) => {
    if (Number(r.roundingStepVND) !== UNIVERSAL_ROUNDING_STEP_VND) {
      return { ...r, roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND };
    }
    return r;
  });
  if (normalized.length === 1 && normalized[0].id === V1_PAYROLL_RULE.id) {
    return [normalized[0], V2_PAYROLL_RULE];
  }
  return normalized;
}

export function ruleForDate(isoDate: string, rules: PayrollRule[]): PayrollRule {
  const effective = ensuringDefaultPayrollRules(rules);
  const sorted = [...effective].sort((a, b) => {
    const cmp = b.effectiveFrom.localeCompare(a.effectiveFrom);
    if (cmp !== 0) return cmp;
    return String(b.updatedAt || '').localeCompare(String(a.updatedAt || ''));
  });
  for (const r of sorted) {
    if (r.effectiveFrom <= isoDate) {
      return { ...r, roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND };
    }
  }
  return V2_PAYROLL_RULE;
}

export function hourlyRateVND(totalMinutes: number, rule: PayrollRule = V2_PAYROLL_RULE): number {
  return totalMinutes >= rule.thresholdMinutes ? rule.rateAtOrAboveThresholdVND : rule.rateBelowThresholdVND;
}

/**
 * Exact integer-minute daily wage matching Swift PayrollEngine & Node backend/server/src/payroll.mjs:
 * universal invariant (v2.7.6) strictly rounds upward to nearest 1,000 VND for all rules & all dates
 * using exact integer ceil(exactNumerator / (60 * 1000)) * 1000.
 */
export function dailyWageVND(totalMinutes: number, rule: PayrollRule = V2_PAYROLL_RULE): number {
  if (totalMinutes <= 0) return 0;
  const rate = hourlyRateVND(totalMinutes, rule);
  const step = UNIVERSAL_ROUNDING_STEP_VND;
  const numerator = BigInt(Math.round(totalMinutes)) * BigInt(rate);
  const denominator = 60n * BigInt(step);
  const roundedSteps = (numerator + denominator - 1n) / denominator;
  return Number(roundedSteps * BigInt(step));
}

export interface LiveDailyEstimate {
  activeElapsedMinutes: number;
  cumulativeMinutes: number;
  reachedThreshold: boolean;
  estimatedWageVND: number;
}

/**
 * Presentation-only live cumulative duration & estimated daily wage for an active worker.
 * Reuses exact integer-minute effective-date payroll rules without ever mutating or persisting official payroll.
 * Safely clamps invalid, future, or stale historical active timestamps to the selected calendar day (`<= 1440 - startMinute`).
 */
export function computeLiveDailyEstimate(
  completedMinutes: number,
  activeStartMinute: number | null | undefined,
  workDateIso: string,
  rule: PayrollRule,
  now: Date = new Date(),
  scheduledEndMinute?: number | null
): LiveDailyEstimate {
  const safeCompleted = Math.max(0, Math.floor(completedMinutes || 0));
  let activeElapsed = 0;
  if (
    activeStartMinute != null &&
    Number.isFinite(activeStartMinute) &&
    activeStartMinute >= 0 &&
    activeStartMinute < 1440
  ) {
    const raw = liveElapsedMinutes(activeStartMinute, workDateIso, now);
    const today = todayVN(now);
    activeElapsed = workDateIso < today ? Math.min(raw, Math.max(0, 1440 - activeStartMinute)) : raw;
    if (
      scheduledEndMinute != null &&
      Number.isFinite(scheduledEndMinute) &&
      scheduledEndMinute > activeStartMinute
    ) {
      activeElapsed = Math.min(activeElapsed, scheduledEndMinute - activeStartMinute);
    }
  }
  const cumulativeMinutes = safeCompleted + activeElapsed;
  const estimatedWageVND = dailyWageVND(cumulativeMinutes, rule);
  return {
    activeElapsedMinutes: activeElapsed,
    cumulativeMinutes,
    reachedThreshold: cumulativeMinutes >= rule.thresholdMinutes,
    estimatedWageVND
  };
}

export function sessionCompletedMinutes(session: AttendanceSession): number {
  if (session.deletedAt || session.state !== 'completed' || session.startMinute == null || session.endMinute == null) {
    return 0;
  }
  return Math.max(0, session.endMinute - session.startMinute);
}

export interface DailyAttendanceSummary {
  workerId: string;
  workDate: string;
  sessions: AttendanceSession[];
  totalCompletedMinutes: number;
  hourlyRateVND: number;
  dailyWageVND: number;
  roundingStepVND: number;
  status: 'active' | 'completed' | 'incomplete' | 'empty';
  hasActiveSession: boolean;
  hasIncompleteSession: boolean;
}

export function dailySummaryForWorker(
  workerId: string,
  workDate: string,
  allSessions: AttendanceSession[],
  rules: PayrollRule[]
): DailyAttendanceSummary {
  const sessions = allSessions
    .filter((s) => !s.deletedAt && s.workerId === workerId && s.workDate === workDate)
    .sort((a, b) => (a.startMinute ?? 9999) - (b.startMinute ?? 9999));

  const totalCompletedMinutes = sessions.reduce((acc, s) => acc + sessionCompletedMinutes(s), 0);
  const rule = ruleForDate(workDate, rules);
  const rate = hourlyRateVND(totalCompletedMinutes, rule);
  const wage = dailyWageVND(totalCompletedMinutes, rule);

  const hasActiveSession = sessions.some((s) => s.state === 'active');
  let hasIncompleteSession = sessions.some(
    (s) =>
      s.state === 'incomplete' ||
      (s.state === 'completed' && (s.startMinute == null || s.endMinute == null || s.endMinute <= s.startMinute))
  );

  // Match Swift PayrollEngine.dailySummary: detect overlapping completed intervals on the same day
  if (!hasIncompleteSession) {
    const completed = sessions
      .filter((s) => s.state === 'completed' && s.startMinute != null && s.endMinute != null && s.endMinute > s.startMinute)
      .sort((a, b) => (a.startMinute ?? 0) - (b.startMinute ?? 0));
    for (let i = 1; i < completed.length; i++) {
      if ((completed[i].startMinute ?? 0) < (completed[i - 1].endMinute ?? 0)) {
        hasIncompleteSession = true;
        break;
      }
    }
  }

  let status: DailyAttendanceSummary['status'] = 'empty';
  if (sessions.length === 0) {
    status = 'empty';
  } else if (hasIncompleteSession) {
    status = 'incomplete';
  } else if (hasActiveSession) {
    status = 'active';
  } else {
    status = 'completed';
  }

  return {
    workerId,
    workDate,
    sessions,
    totalCompletedMinutes,
    hourlyRateVND: rate,
    dailyWageVND: wage,
    roundingStepVND: rule.roundingStepVND,
    status,
    hasActiveSession,
    hasIncompleteSession
  };
}

export type AttendanceStatusFilter = 'all' | 'active' | 'completed' | 'incomplete';

/**
 * Canonical filter partitioning matching iOS AttendanceTabView (D048):
 * Filtering changes visibility ONLY — never a worker's rendered state or available actions.
 * Workers with BOTH active and incomplete sessions stay in `activeRows` (preserving live timer,
 * ~wage, and direct Stop checkout) while ALSO appearing under the `incomplete` (`Thiếu giờ`) filter.
 */
export function partitionAttendanceRows<T extends { summary: DailyAttendanceSummary }>(
  rows: T[],
  filter: AttendanceStatusFilter
): { activeRows: T[]; incompleteRows: T[]; completedRows: T[] } {
  const allActive = rows.filter((r) => r.summary.hasActiveSession);
  const allIncompleteOnly = rows.filter((r) => !r.summary.hasActiveSession && r.summary.hasIncompleteSession);
  const allCompleted = rows.filter((r) => !r.summary.hasActiveSession && !r.summary.hasIncompleteSession && r.summary.status === 'completed');

  switch (filter) {
    case 'all':
      return { activeRows: allActive, incompleteRows: allIncompleteOnly, completedRows: allCompleted };
    case 'active':
      return { activeRows: allActive, incompleteRows: [], completedRows: [] };
    case 'completed':
      return { activeRows: [], incompleteRows: [], completedRows: allCompleted };
    case 'incomplete':
      return {
        activeRows: allActive.filter((r) => r.summary.hasIncompleteSession),
        incompleteRows: allIncompleteOnly,
        completedRows: []
      };
  }
}

/**
 * Independent Site daily summary (D031): calculates the 8-hour threshold and active rounding rule
 * strictly from sessions belonging to `siteId` without combining hours across Sites.
 */
export function dailySiteSummaryForWorker(
  workerId: string,
  workDate: string,
  siteId: string,
  legacyDefaultSiteId: string | null,
  allSessions: AttendanceSession[],
  rules: PayrollRule[]
): DailyAttendanceSummary {
  const siteSessions = allSessions.filter(
    (s) =>
      !s.deletedAt &&
      s.workerId === workerId &&
      s.workDate === workDate &&
      (s.siteId ? s.siteId === siteId : Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId)
  );
  return dailySummaryForWorker(workerId, workDate, siteSessions, rules);
}

export function computeIndependentDayWage(
  daySessions: AttendanceSession[],
  workDate: string,
  rules: PayrollRule[],
  legacyDefaultSiteId: string | null = null
): number {
  const minsBySite = new Map<string, number>();
  for (const s of daySessions) {
    const dur = sessionCompletedMinutes(s);
    if (dur <= 0) continue;
    const key = s.siteId || legacyDefaultSiteId || '__none__';
    minsBySite.set(key, (minsBySite.get(key) || 0) + dur);
  }
  const rule = ruleForDate(workDate, rules);
  let total = 0;
  for (const mins of minsBySite.values()) {
    total += dailyWageVND(mins, rule);
  }
  return total;
}

function computeIndependentDailyWageMap(
  workerId: string,
  startDate: string,
  endDate: string,
  allSessions: AttendanceSession[],
  rules: PayrollRule[],
  siteId: string | null,
  legacyDefaultSiteId: string | null
): Map<string, number> {
  const byDate = new Map<string, AttendanceSession[]>();
  for (const s of allSessions) {
    if (s.deletedAt || s.workerId !== workerId) continue;
    if (s.workDate < startDate || s.workDate > endDate) continue;
    if (siteId) {
      const matches = s.siteId ? s.siteId === siteId : Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId;
      if (!matches) continue;
    }
    const list = byDate.get(s.workDate) || [];
    list.push(s);
    byDate.set(s.workDate, list);
  }
  const result = new Map<string, number>();
  for (const [d, list] of byDate.entries()) {
    result.set(d, computeIndependentDayWage(list, d, rules, legacyDefaultSiteId));
  }
  return result;
}

export interface PeriodPaidAttribution {
  paidByDay: Map<string, number>;
  legacyPaidVND: number;
  totalPaidVND: number;
  activePayments: PaymentRecord[];
  voidedPayments: PaymentRecord[];
}

export function computePaidAttribution(
  workerId: string,
  startDate: string,
  endDate: string,
  allSessions: AttendanceSession[],
  allPayments: PaymentRecord[],
  rules: PayrollRule[],
  siteId: string | null = null,
  legacyDefaultSiteId: string | null = null
): PeriodPaidAttribution {
  const workerPayments = allPayments
    .filter((p) => p.workerId === workerId)
    .sort((a, b) => a.paidAt.localeCompare(b.paidAt));

  const paidByDay = new Map<string, number>();
  let allocatedPaidTotal = 0;
  let legacyPaidTotal = 0;
  const activePayments: PaymentRecord[] = [];
  const voidedPayments: PaymentRecord[] = [];

  for (const p of workerPayments) {
    const pStart = p.weekStart;
    // Legacy payments without explicit `cycleEnd` represent the original 7-day period (weekStart + 6).
    // New 8-day transitional payments always persist explicit `cycleEnd = '2027-01-03'`.
    const pEnd = p.cycleEnd || addDaysISO(pStart, 6);
    const periodOverlaps = pStart <= endDate && pEnd >= startDate;
    const allocs = Array.isArray(p.allocations) && p.allocations.length > 0 ? p.allocations : null;

    if (allocs) {
      const inRange = allocs.filter((a) => a.workDate >= startDate && a.workDate <= endDate);
      if (inRange.length === 0 && !periodOverlaps) continue;
      if (p.isVoided) {
        voidedPayments.push(p);
      } else {
        activePayments.push(p);
        for (const a of inRange) {
          paidByDay.set(a.workDate, (paidByDay.get(a.workDate) || 0) + a.amountVND);
          allocatedPaidTotal += a.amountVND;
        }
      }
    } else {
      if (!periodOverlaps) continue;
      if (p.isVoided) {
        voidedPayments.push(p);
      } else {
        activePayments.push(p);
        if (pStart >= startDate && pEnd <= endDate) {
          legacyPaidTotal += p.amountVND;
        } else {
          const wageMap = computeIndependentDailyWageMap(workerId, pStart, pEnd, allSessions, rules, siteId, legacyDefaultSiteId);
          let fullPeriodWage = 0;
          let overlapWage = 0;
          const overlapStart = pStart > startDate ? pStart : startDate;
          const overlapEnd = pEnd < endDate ? pEnd : endDate;
          for (const [d, w] of wageMap.entries()) {
            fullPeriodWage += w;
            if (d >= overlapStart && d <= overlapEnd) overlapWage += w;
          }
          if (fullPeriodWage > 0 && overlapWage > 0) {
            // Conservative attribution for ambiguous legacy unallocated payments across partial overlaps:
            // prevents duplicate payment without inventing fake day allocations on historical records.
            const attributed = Math.min(Math.round(p.amountVND), overlapWage);
            legacyPaidTotal += attributed;
          }
        }
      }
    }
  }

  return {
    paidByDay,
    legacyPaidVND: legacyPaidTotal,
    totalPaidVND: allocatedPaidTotal + legacyPaidTotal,
    activePayments,
    voidedPayments
  };
}

export function computeOldestDayFirstAllocations(
  workerId: string,
  cycleStart: string,
  amountVND: number,
  allSessions: AttendanceSession[],
  allPayments: PaymentRecord[],
  rules: PayrollRule[],
  siteId: string | null = null,
  legacyDefaultSiteId: string | null = null
): { allocations: PaymentDayAllocation[]; currentOutstandingVND: number } {
  const days = cycleDaysISO(cycleStart);
  const cycleEnd = days[days.length - 1];
  const wageMap = computeIndependentDailyWageMap(workerId, cycleStart, cycleEnd, allSessions, rules, siteId, legacyDefaultSiteId);
  const attr = computePaidAttribution(workerId, cycleStart, cycleEnd, allSessions, allPayments, rules, siteId, legacyDefaultSiteId);

  let totalWage = 0;
  for (const d of days) totalWage += wageMap.get(d) || 0;
  const currentOutstandingVND = totalWage - attr.totalPaidVND;

  let legacyToConsume = attr.legacyPaidVND;
  const remainingByDay: Array<{ workDate: string; remaining: number }> = [];
  for (const d of days) {
    const wage = wageMap.get(d) || 0;
    let rem = Math.max(0, wage - (attr.paidByDay.get(d) || 0));
    if (legacyToConsume > 0 && rem > 0) {
      const used = Math.min(rem, legacyToConsume);
      rem -= used;
      legacyToConsume -= used;
    }
    remainingByDay.push({ workDate: d, remaining: rem });
  }

  let left = Math.max(0, Math.round(amountVND));
  const allocations: PaymentDayAllocation[] = [];
  for (const entry of remainingByDay) {
    if (left <= 0) break;
    if (entry.remaining <= 0) continue;
    const alloc = Math.min(left, entry.remaining);
    allocations.push({ workDate: entry.workDate, amountVND: alloc });
    left -= alloc;
  }

  return { allocations, currentOutstandingVND };
}

export interface WeeklyWorkerPayroll {
  worker: Worker;
  weekStart: string;
  weekEnd: string;
  payday: string;
  dailySummaries: DailyAttendanceSummary[];
  attendanceDayCount: number;
  totalMinutes: number;
  totalWageVND: number;
  scopedAttendanceDayCount: number;
  scopedMinutes: number;
  scopedWageVND: number;
  isMultiSiteWeek: boolean;
  payments: PaymentRecord[];
  voidedPayments: PaymentRecord[];
  totalPaidVND: number;
  outstandingVND: number;
  overpaidVND: number;
  status: 'unpaid' | 'partial' | 'paid' | 'overpaid' | 'empty';
  hasIncompleteOrActive: boolean;
}

export function weeklyPayrollForWorker(
  worker: Worker,
  cycleStartIso: string,
  allSessions: AttendanceSession[],
  allPayments: PaymentRecord[],
  rules: PayrollRule[],
  siteId: string | null = null,
  legacyDefaultSiteId: string | null = null
): WeeklyWorkerPayroll {
  const days = cycleDaysISO(cycleStartIso);
  const cycleEnd = days[days.length - 1];
  const payday = suggestedPaydayISO(cycleStartIso);

  const dailySummaries = siteId
    ? days.map((d) => dailySiteSummaryForWorker(worker.id, d, siteId, legacyDefaultSiteId, allSessions, rules))
    : days.map((d) => {
        const base = dailySummaryForWorker(worker.id, d, allSessions, rules);
        const independentWage = computeIndependentDayWage(base.sessions, d, rules, legacyDefaultSiteId);
        return { ...base, dailyWageVND: independentWage };
      });

  const attendanceDayCount = dailySummaries.filter((d) => d.sessions.length > 0).length;
  const totalMinutes = dailySummaries.reduce((acc, d) => acc + d.totalCompletedMinutes, 0);
  const totalWageVND = dailySummaries.reduce((acc, d) => acc + d.dailyWageVND, 0);

  const hasIncompleteOrActive = dailySummaries.some((d) => d.status === 'active' || d.status === 'incomplete');

  const attribution = computePaidAttribution(
    worker.id,
    cycleStartIso,
    cycleEnd,
    allSessions,
    allPayments,
    rules,
    siteId,
    legacyDefaultSiteId
  );

  const payments = [...attribution.activePayments, ...attribution.voidedPayments].sort((a, b) =>
    b.paidAt.localeCompare(a.paidAt)
  );
  const totalPaidVND = attribution.totalPaidVND;
  const outstandingVND = Math.max(0, totalWageVND - totalPaidVND);
  const overpaidVND = Math.max(0, totalPaidVND - totalWageVND);

  let status: WeeklyWorkerPayroll['status'] = 'empty';
  if (totalWageVND === 0 && totalPaidVND === 0) {
    status = 'empty';
  } else if (overpaidVND > 0) {
    status = 'overpaid';
  } else if (totalPaidVND >= totalWageVND && totalWageVND > 0) {
    status = 'paid';
  } else if (totalPaidVND > 0) {
    status = 'partial';
  } else {
    status = 'unpaid';
  }

  return {
    worker,
    weekStart: cycleStartIso,
    weekEnd: cycleEnd,
    payday,
    dailySummaries,
    attendanceDayCount,
    totalMinutes,
    totalWageVND,
    scopedAttendanceDayCount: attendanceDayCount,
    scopedMinutes: totalMinutes,
    scopedWageVND: totalWageVND,
    isMultiSiteWeek: false,
    payments,
    voidedPayments: attribution.voidedPayments,
    totalPaidVND,
    outstandingVND,
    overpaidVND,
    status,
    hasIncompleteOrActive
  };
}
