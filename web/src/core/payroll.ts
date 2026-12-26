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

export function allocateDailyWageBySite(
  daySessions: AttendanceSession[],
  fullDayWageVND: number,
  legacyDefaultSiteId: string | null = null
): Map<string, number> {
  const minsBySite = new Map<string, number>();
  let totalMinutes = 0;
  for (const s of daySessions) {
    const dur = sessionCompletedMinutes(s);
    if (dur <= 0) continue;
    const key = s.siteId || legacyDefaultSiteId || '__none__';
    minsBySite.set(key, (minsBySite.get(key) || 0) + dur);
    totalMinutes += dur;
  }
  const result = new Map<string, number>();
  if (totalMinutes <= 0 || fullDayWageVND <= 0) return result;

  const keys = [...minsBySite.keys()].sort();
  const remainders: Array<{ key: string; rem: bigint }> = [];
  let allocated = 0;
  for (const key of keys) {
    const numer = BigInt(fullDayWageVND) * BigInt(minsBySite.get(key) || 0);
    const denom = BigInt(totalMinutes);
    const share = Number(numer / denom);
    const rem = numer % denom;
    result.set(key, share);
    allocated += share;
    remainders.push({ key, rem });
  }
  let leftover = fullDayWageVND - allocated;
  remainders.sort((a, b) => (a.rem !== b.rem ? (b.rem > a.rem ? 1 : -1) : a.key.localeCompare(b.key)));
  for (let i = 0; i < remainders.length && leftover > 0; i++, leftover--) {
    result.set(remainders[i].key, (result.get(remainders[i].key) || 0) + 1);
  }
  return result;
}

export function dailySiteSummaryForWorker(
  workerId: string,
  workDate: string,
  siteId: string,
  legacyDefaultSiteId: string | null,
  allSessions: AttendanceSession[],
  rules: PayrollRule[]
): DailyAttendanceSummary {
  const fullDay = dailySummaryForWorker(workerId, workDate, allSessions, rules);
  const siteSessions = fullDay.sessions.filter((s) =>
    s.siteId ? s.siteId === siteId : Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId
  );
  if (siteSessions.length === 0) {
    return {
      workerId,
      workDate,
      sessions: [],
      totalCompletedMinutes: 0,
      hourlyRateVND: fullDay.hourlyRateVND,
      dailyWageVND: 0,
      status: 'empty'
    };
  }
  const allocation = allocateDailyWageBySite(fullDay.sessions, fullDay.dailyWageVND, legacyDefaultSiteId);
  const siteMinutes = siteSessions.reduce((acc, s) => acc + sessionCompletedMinutes(s), 0);
  const siteWage = allocation.get(siteId) || 0;
  let status: DailyAttendanceSummary['status'] = 'completed';
  if (siteSessions.some((s) => s.state === 'active')) status = 'active';
  else if (siteSessions.some((s) => s.state === 'incomplete')) status = 'incomplete';

  return {
    workerId,
    workDate,
    sessions: siteSessions,
    totalCompletedMinutes: siteMinutes,
    hourlyRateVND: fullDay.hourlyRateVND,
    dailyWageVND: siteWage,
    status
  };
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

  const fullDaySummaries = days.map((d) => dailySummaryForWorker(worker.id, d, allSessions, rules));
  const dailySummaries = siteId
    ? days.map((d) => dailySiteSummaryForWorker(worker.id, d, siteId, legacyDefaultSiteId, allSessions, rules))
    : fullDaySummaries;

  const attendanceDayCount = fullDaySummaries.filter((d) => d.sessions.length > 0).length;
  const totalMinutes = fullDaySummaries.reduce((acc, d) => acc + d.totalCompletedMinutes, 0);
  const totalWageVND = fullDaySummaries.reduce((acc, d) => acc + d.dailyWageVND, 0);

  const scopedAttendanceDayCount = dailySummaries.filter((d) => d.sessions.length > 0).length;
  const scopedMinutes = dailySummaries.reduce((acc, d) => acc + d.totalCompletedMinutes, 0);
  const scopedWageVND = dailySummaries.reduce((acc, d) => acc + d.dailyWageVND, 0);
  const isMultiSiteWeek = Boolean(siteId) && (scopedWageVND !== totalWageVND || scopedMinutes !== totalMinutes);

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
    scopedAttendanceDayCount,
    scopedMinutes,
    scopedWageVND,
    isMultiSiteWeek,
    payments,
    totalPaidVND,
    outstandingVND,
    overpaidVND,
    status,
    hasIncompleteOrActive
  };
}
