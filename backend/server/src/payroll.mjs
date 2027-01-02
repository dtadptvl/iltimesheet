/**
 * Exact integer-minute payroll calculations & overlap-safe payment accounting
 * matching Swift `PayrollEngine` and Web `web/src/core/payroll.ts` 100%.
 * Verified against `backend/shared/payroll_fixtures.json`.
 */

export const UNIVERSAL_ROUNDING_STEP_VND = 1000;

/**
 * One-time eight-day transitional payroll cycle (v2.12.0):
 * bridges the final Sunday–Saturday cycle (Dec 20–26, 2026) into regular Monday–Sunday cycles (starting Jan 4, 2027).
 */
export const TRANSITIONAL_CYCLE_START = '2026-12-27';
export const TRANSITIONAL_CYCLE_END = '2027-01-03';
export const TRANSITIONAL_PAYDAY = '2027-01-04';

export const V1_PAYROLL_RULE = Object.freeze({
  id: '00000000-0000-0000-0000-000000000001',
  effectiveFrom: '2020-01-01',
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND,
  createdAt: '2023-11-14T22:13:20.000Z',
  updatedAt: '2023-11-14T22:13:20.000Z',
  revision: 1
});

export const V2_PAYROLL_RULE = Object.freeze({
  id: '00000000-0000-0000-0000-000000000002',
  effectiveFrom: '2026-12-20',
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: 1000,
  createdAt: '2026-12-20T00:00:00.000Z',
  updatedAt: '2026-12-20T00:00:00.000Z',
  revision: 1
});

export const DEFAULT_PAYROLL_RULES = Object.freeze([V1_PAYROLL_RULE, V2_PAYROLL_RULE]);

// Backward-compatible default rule export (1,000 VND rounding for v2.6.0+)
export const DEFAULT_PAYROLL_RULE = V2_PAYROLL_RULE;

export function ensuringDefaultPayrollRules(rules) {
  if (!Array.isArray(rules) || rules.length === 0) {
    return [...DEFAULT_PAYROLL_RULES];
  }
  const normalized = rules.map((r) => {
    if (r && Number(r.roundingStepVND ?? r.roundingIncrementVND) !== UNIVERSAL_ROUNDING_STEP_VND) {
      return { ...r, roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND };
    }
    return r;
  });
  if (normalized.length === 1 && normalized[0]?.id === V1_PAYROLL_RULE.id) {
    return [normalized[0], V2_PAYROLL_RULE];
  }
  return normalized;
}

export function ruleForDate(isoDate, rules) {
  const effective = ensuringDefaultPayrollRules(rules);
  const sorted = [...effective].sort((a, b) => {
    const cmp = String(b.effectiveFrom || '').localeCompare(String(a.effectiveFrom || ''));
    if (cmp !== 0) return cmp;
    return String(b.updatedAt || '').localeCompare(String(a.updatedAt || ''));
  });
  for (const r of sorted) {
    if (String(r.effectiveFrom || '') <= isoDate) {
      return {
        ...V2_PAYROLL_RULE,
        ...r,
        roundingStepVND: UNIVERSAL_ROUNDING_STEP_VND
      };
    }
  }
  return V2_PAYROLL_RULE;
}

export function addDaysISO(iso, delta) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  if (!m) return iso;
  const dt = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]) + delta));
  return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-${String(dt.getUTCDate()).padStart(2, '0')}`;
}

export function payrollCycleStartSundayISO(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  if (!m) return iso;
  const dt = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3])));
  const dow = dt.getUTCDay(); // 0=Sun..6=Sat
  return addDaysISO(iso, -dow);
}

/** Returns the Monday starting the regular Monday–Sunday payroll cycle containing `iso`. */
export function payrollCycleStartMondayISO(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  if (!m) return iso;
  const dt = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3])));
  const dow = dt.getUTCDay(); // 0=Sun..6=Sat
  const offset = dow === 0 ? -6 : 1 - dow;
  return addDaysISO(iso, offset);
}

/**
 * Exact calendar-day count of a payroll cycle starting on `cycleStartIso`:
 * - One-time transitional cycle `2026-12-27` -> 8 days (Dec 27, 2026 through Jan 3, 2027, payday Jan 4, 2027).
 * - All regular Monday–Sunday, historical Sunday–Saturday, and custom cycles -> 7 days.
 */
export function cycleDayCount(cycleStartIso) {
  return cycleStartIso === TRANSITIONAL_CYCLE_START ? 8 : 7;
}

export function isTransitionalCycleStart(cycleStartIso) {
  return cycleStartIso === TRANSITIONAL_CYCLE_START;
}

/**
 * Default payroll cycle start date in Asia/Ho_Chi_Minh (v2.12.0):
 * - Dec 27, 2026 through Jan 4, 2027 (including Monday payday Jan 4): opens the 8-day transitional cycle `2026-12-27`.
 * - On Monday (payday): opens the completed preceding Monday–Sunday cycle ready for payment (`today - 7`).
 * - On Tuesday–Sunday: opens the current Monday–Sunday cycle.
 */
export function defaultPayrollCycleStartISO(todayIso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(todayIso || ''));
  if (!m) return todayIso;
  if (todayIso >= TRANSITIONAL_CYCLE_START && todayIso <= TRANSITIONAL_PAYDAY) {
    return TRANSITIONAL_CYCLE_START;
  }
  const dt = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3])));
  if (dt.getUTCDay() === 1) {
    return addDaysISO(todayIso, -7);
  }
  return payrollCycleStartMondayISO(todayIso);
}

export function cycleDaysISO(cycleStartIso) {
  const count = cycleDayCount(cycleStartIso);
  return Array.from({ length: count }, (_, i) => addDaysISO(cycleStartIso, i));
}

export function cycleEndISO(cycleStartIso) {
  return addDaysISO(cycleStartIso, cycleDayCount(cycleStartIso) - 1);
}

export function suggestedPaydayISO(cycleStartIso) {
  return addDaysISO(cycleStartIso, cycleDayCount(cycleStartIso));
}

export function previousPayrollCycleStartISO(cycleStartIso) {
  if (cycleStartIso === TRANSITIONAL_PAYDAY) return TRANSITIONAL_CYCLE_START;
  if (cycleStartIso === TRANSITIONAL_CYCLE_START) return '2026-12-20';
  return addDaysISO(cycleStartIso, -7);
}

export function nextPayrollCycleStartISO(cycleStartIso) {
  if (cycleStartIso === '2026-12-20') return TRANSITIONAL_CYCLE_START;
  if (cycleStartIso === TRANSITIONAL_CYCLE_START) return TRANSITIONAL_PAYDAY;
  return addDaysISO(cycleStartIso, 7);
}

export function hourlyRateVND(totalMinutes, rule = V2_PAYROLL_RULE) {
  if (!Number.isInteger(totalMinutes) || totalMinutes <= 0) {
    return rule.rateBelowThresholdVND;
  }
  return totalMinutes >= rule.thresholdMinutes
    ? rule.rateAtOrAboveThresholdVND
    : rule.rateBelowThresholdVND;
}

export function dailyWageVND(totalMinutes, rule = V2_PAYROLL_RULE) {
  if (!Number.isInteger(totalMinutes) || totalMinutes <= 0) {
    return 0;
  }
  const rate = hourlyRateVND(totalMinutes, rule);
  // Universal invariant (v2.7.6): upward rounding is strictly fixed to 1,000 VND for all rules.
  const step = UNIVERSAL_ROUNDING_STEP_VND;
  const numerator = BigInt(totalMinutes) * BigInt(rate);
  const denominator = 60n * BigInt(step);
  const roundedSteps = (numerator + denominator - 1n) / denominator;
  return Number(roundedSteps * BigInt(step));
}

export function weeklyWageVND(dailyMinutesList, rule = V2_PAYROLL_RULE) {
  let totalMinutes = 0;
  let totalWage = 0;
  for (const mins of dailyMinutesList) {
    totalMinutes += mins;
    totalWage += dailyWageVND(mins, rule);
  }
  return { totalMinutes, totalWageVND: totalWage };
}

function sessionCompletedMinutes(s) {
  if (!s || s.deletedAt || s.state !== 'completed' || s.startMinute == null || s.endMinute == null) return 0;
  return Math.max(0, Number(s.endMinute) - Number(s.startMinute));
}

export function computeIndependentDailyWageMap({
  workerId,
  startDate,
  endDate,
  sessions,
  payrollRules,
  siteId = null,
  legacyDefaultSiteId = null
}) {
  const byDateSite = new Map();
  for (const s of sessions) {
    if (!s || s.deletedAt || s.workerId !== workerId) continue;
    if (s.workDate < startDate || s.workDate > endDate) continue;
    if (siteId) {
      const matches = s.siteId ? s.siteId === siteId : Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId;
      if (!matches) continue;
    }
    const mins = sessionCompletedMinutes(s);
    if (mins <= 0) continue;
    if (!byDateSite.has(s.workDate)) byDateSite.set(s.workDate, new Map());
    const siteKey = s.siteId || legacyDefaultSiteId || '__none__';
    const siteMap = byDateSite.get(s.workDate);
    siteMap.set(siteKey, (siteMap.get(siteKey) || 0) + mins);
  }

  const wageByDate = new Map();
  for (const [date, siteMap] of byDateSite.entries()) {
    const rule = ruleForDate(date, payrollRules);
    let total = 0;
    for (const mins of siteMap.values()) {
      total += dailyWageVND(mins, rule);
    }
    wageByDate.set(date, total);
  }
  return wageByDate;
}

/**
 * Overlap-safe payment attribution over [startDate, endDate] matching Swift `PayrollEngine.paidAttribution` 100%.
 */
export function computePaidAttribution({
  workerId,
  startDate,
  endDate,
  sessions,
  payments,
  payrollRules,
  siteId = null,
  legacyDefaultSiteId = null
}) {
  const workerPayments = payments
    .filter((p) => p && p.workerId === workerId)
    .sort((a, b) => String(a.paidAt || '').localeCompare(String(b.paidAt || '')));

  const paidByDay = new Map();
  let allocatedPaidTotal = 0;
  let legacyPaidTotal = 0;
  const activePayments = [];
  const voidedPayments = [];

  for (const p of workerPayments) {
    const pStart = String(p.weekStart || '');
    // Legacy payments lacking an explicit `cycleEnd` represent the original 7-day period (start + 6).
    // New 8-day transitional payments always persist explicit `cycleEnd = '2027-01-03'`.
    const pEnd = String(p.cycleEnd || addDaysISO(pStart, 6));
    const periodOverlaps = pStart <= endDate && pEnd >= startDate;
    const allocs = Array.isArray(p.allocations) && p.allocations.length > 0 ? p.allocations : null;

    if (allocs) {
      const inRange = allocs.filter((a) => a && a.workDate >= startDate && a.workDate <= endDate);
      if (inRange.length === 0 && !periodOverlaps) continue;
      if (p.isVoided) {
        voidedPayments.push(p);
      } else {
        activePayments.push(p);
        for (const a of inRange) {
          const amt = Number(a.amountVND || 0);
          paidByDay.set(a.workDate, (paidByDay.get(a.workDate) || 0) + amt);
          allocatedPaidTotal += amt;
        }
      }
    } else {
      if (!periodOverlaps) continue;
      if (p.isVoided) {
        voidedPayments.push(p);
      } else {
        activePayments.push(p);
        const pAmt = Number(p.amountVND || 0);
        if (pStart >= startDate && pEnd <= endDate) {
          legacyPaidTotal += pAmt;
        } else {
          const wageMap = computeIndependentDailyWageMap({
            workerId,
            startDate: pStart,
            endDate: pEnd,
            sessions,
            payrollRules,
            siteId,
            legacyDefaultSiteId
          });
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
            const attributed = Math.min(Math.round(pAmt), overlapWage);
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

export function computeOldestDayFirstAllocations({
  workerId,
  cycleStart,
  amountVND,
  sessions,
  payments,
  payrollRules,
  siteId = null,
  legacyDefaultSiteId = null
}) {
  const days = cycleDaysISO(cycleStart);
  const cycleEnd = days[days.length - 1];
  const wageMap = computeIndependentDailyWageMap({
    workerId,
    startDate: cycleStart,
    endDate: cycleEnd,
    sessions,
    payrollRules,
    siteId,
    legacyDefaultSiteId
  });
  const attr = computePaidAttribution({
    workerId,
    startDate: cycleStart,
    endDate: cycleEnd,
    sessions,
    payments,
    payrollRules,
    siteId,
    legacyDefaultSiteId
  });

  let totalWage = 0;
  for (const d of days) totalWage += wageMap.get(d) || 0;
  const currentOutstandingVND = totalWage - attr.totalPaidVND;

  let legacyToConsume = attr.legacyPaidVND;
  const remainingByDay = [];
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

  let left = Math.max(0, Math.round(Number(amountVND || 0)));
  const allocations = [];
  for (const entry of remainingByDay) {
    if (left <= 0) break;
    if (entry.remaining <= 0) continue;
    const alloc = Math.min(left, entry.remaining);
    allocations.push({ workDate: entry.workDate, amountVND: alloc });
    left -= alloc;
  }

  const remainingByDayMap = {};
  for (const entry of remainingByDay) {
    remainingByDayMap[entry.workDate] = entry.remaining;
  }

  return {
    allocations,
    remainingByDay: remainingByDayMap,
    cycleEnd,
    currentOutstandingVND,
    totalWageVND: totalWage,
    totalPaidVND: attr.totalPaidVND
  };
}
