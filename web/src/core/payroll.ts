import type { AttendanceSession, PaymentRecord, PayrollRule, Worker } from './types';
import { addDaysISO, weekDaysISO, weekStartMondayISO } from './time.ts';

export const DEFAULT_PAYROLL_RULE: PayrollRule = {
  id: '00000000-0000-0000-0000-000000000001',
  effectiveFrom: '2020-01-01',
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: 5000,
  revision: 1,
  updatedAt: '2020-01-01T00:00:00.000Z'
};

export function ruleForDate(isoDate: string, rules: PayrollRule[]): PayrollRule {
  if (!rules || rules.length === 0) return DEFAULT_PAYROLL_RULE;
  const sorted = [...rules].sort((a, b) => a.effectiveFrom.localeCompare(b.effectiveFrom));
  let picked = sorted[0];
  for (const r of sorted) {
    if (r.effectiveFrom <= isoDate) picked = r;
  }
  return picked;
}

export function hourlyRateVND(totalMinutes: number, rule: PayrollRule = DEFAULT_PAYROLL_RULE): number {
  return totalMinutes >= rule.thresholdMinutes ? rule.rateAtOrAboveThresholdVND : rule.rateBelowThresholdVND;
}

/**
 * Exact integer-minute daily wage matching Swift PayrollEngine & Node backend/server/src/payroll.mjs:
 * exactNumerator = totalMinutes * hourlyRate; rawFloor = floor(exactNumerator / 60);
 * rounded up to nearest 5,000 VND using exact integer ceil(exactNumerator / (60 * increment)) * increment.
 */
export function dailyWageVND(totalMinutes: number, rule: PayrollRule = DEFAULT_PAYROLL_RULE): number {
  if (totalMinutes <= 0) return 0;
  const rate = hourlyRateVND(totalMinutes, rule);
  const step = Math.max(1, Number(rule.roundingStepVND || 5000));
  const numerator = BigInt(Math.round(totalMinutes)) * BigInt(rate);
  const denominator = 60n * BigInt(step);
  const roundedSteps = (numerator + denominator - 1n) / denominator;
  return Number(roundedSteps * BigInt(step));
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
  status: 'active' | 'completed' | 'incomplete' | 'empty';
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

  let status: DailyAttendanceSummary['status'] = 'empty';
  if (sessions.some((s) => s.state === 'active')) {
    status = 'active';
  } else if (sessions.some((s) => s.state === 'incomplete')) {
    status = 'incomplete';
  } else if (sessions.length > 0) {
    status = 'completed';
  }

  return { workerId, workDate, sessions, totalCompletedMinutes, hourlyRateVND: rate, dailyWageVND: wage, status };
}

/**
 * Independent Site daily summary (D031): calculates the 8-hour threshold and 5,000 VND upward rounding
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

export interface WeeklyWorkerPayroll {
  worker: Worker;
  weekStart: string;
  weekEnd: string;
  dailySummaries: DailyAttendanceSummary[];
  attendanceDayCount: number;
  totalMinutes: number;
  totalWageVND: number;
  scopedAttendanceDayCount: number;
  scopedMinutes: number;
  scopedWageVND: number;
  isMultiSiteWeek: boolean;
  payments: PaymentRecord[];
  totalPaidVND: number;
  outstandingVND: number;
  overpaidVND: number;
  status: 'unpaid' | 'partial' | 'paid' | 'overpaid' | 'empty';
  hasIncompleteOrActive: boolean;
}

export function weeklyPayrollForWorker(
  worker: Worker,
  weekStartIso: string,
  allSessions: AttendanceSession[],
  allPayments: PaymentRecord[],
  rules: PayrollRule[],
  siteId: string | null = null,
  legacyDefaultSiteId: string | null = null
): WeeklyWorkerPayroll {
  const monday = weekStartMondayISO(weekStartIso);
  const days = weekDaysISO(monday);
  const sunday = addDaysISO(monday, 6);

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

  const payments = allPayments
    .filter((p) => p.workerId === worker.id && weekStartMondayISO(p.weekStart) === monday)
    .sort((a, b) => b.paidAt.localeCompare(a.paidAt));

  const totalPaidVND = payments.filter((p) => !p.isVoided).reduce((acc, p) => acc + p.amountVND, 0);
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
    weekStart: monday,
    weekEnd: sunday,
    dailySummaries,
    attendanceDayCount,
    totalMinutes,
    totalWageVND,
    scopedAttendanceDayCount: attendanceDayCount,
    scopedMinutes: totalMinutes,
    scopedWageVND: totalWageVND,
    isMultiSiteWeek: false,
    payments,
    totalPaidVND,
    outstandingVND,
    overpaidVND,
    status,
    hasIncompleteOrActive
  };
}
