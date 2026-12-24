/**
 * Exact integer-minute payroll calculations matching Swift `PayrollEngine` 100%.
 * Verified against `backend/shared/payroll_fixtures.json`.
 */

export const DEFAULT_PAYROLL_RULE = Object.freeze({
  thresholdMinutes: 480,
  rateBelowThresholdVND: 25000,
  rateAtOrAboveThresholdVND: 30000,
  roundingStepVND: 5000
});

export function hourlyRateVND(totalMinutes, rule = DEFAULT_PAYROLL_RULE) {
  if (!Number.isInteger(totalMinutes) || totalMinutes <= 0) {
    return rule.rateBelowThresholdVND;
  }
  return totalMinutes >= rule.thresholdMinutes
    ? rule.rateAtOrAboveThresholdVND
    : rule.rateBelowThresholdVND;
}

export function dailyWageVND(totalMinutes, rule = DEFAULT_PAYROLL_RULE) {
  if (!Number.isInteger(totalMinutes) || totalMinutes <= 0) {
    return 0;
  }
  const rate = hourlyRateVND(totalMinutes, rule);
  const step = Math.max(1, rule.roundingStepVND);
  const numerator = BigInt(totalMinutes) * BigInt(rate);
  const denominator = 60n * BigInt(step);
  const roundedSteps = (numerator + denominator - 1n) / denominator;
  return Number(roundedSteps * BigInt(step));
}

export function weeklyWageVND(dailyMinutesList, rule = DEFAULT_PAYROLL_RULE) {
  let totalMinutes = 0;
  let totalWage = 0;
  for (const mins of dailyMinutesList) {
    totalMinutes += mins;
    totalWage += dailyWageVND(mins, rule);
  }
  return { totalMinutes, totalWageVND: totalWage };
}
