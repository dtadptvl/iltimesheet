import type { AttendanceSession, ShiftTimeRange, SiteShiftConfig, WorkShiftId, WorkSite } from './types';

export const TRANSITIONAL_CYCLE_START = '2026-12-27';
export const TRANSITIONAL_CYCLE_END = '2027-01-03';
export const TRANSITIONAL_PAYDAY = '2027-01-04';

export const WORK_SHIFT_ORDER: readonly WorkShiftId[] = ['morning', 'afternoon', 'evening'];

export const SHIFT_LABELS_VN: Record<WorkShiftId, string> = {
  morning: 'Ca sáng',
  afternoon: 'Ca chiều',
  evening: 'Ca tối'
};

export const SHIFT_SHORT_LABELS_VN: Record<WorkShiftId, string> = {
  morning: 'Sáng',
  afternoon: 'Chiều',
  evening: 'Tối'
};

export const DEFAULT_SITE_SHIFT_CONFIG: SiteShiftConfig = {
  morning: { startMinute: 420, endMinute: 660 },    // 07:00–11:00
  afternoon: { startMinute: 780, endMinute: 1020 }, // 13:00–17:00
  evening: { startMinute: 1080, endMinute: 1320 }   // 18:00–22:00
};

export function isValidWorkShiftId(v: unknown): v is WorkShiftId {
  return v === 'morning' || v === 'afternoon' || v === 'evening';
}

export function validateSiteShiftConfig(cfg: SiteShiftConfig | null | undefined): string | null {
  if (!cfg) return 'Cấu hình giờ làm việc theo ca không hợp lệ';
  for (const key of WORK_SHIFT_ORDER) {
    const r = cfg[key];
    if (!r) return `Thiếu khung giờ cho ${SHIFT_LABELS_VN[key]}`;
    if (
      !Number.isInteger(r.startMinute) || r.startMinute < 0 || r.startMinute > 1430 || r.startMinute % 5 !== 0 ||
      !Number.isInteger(r.endMinute) || r.endMinute < 5 || r.endMinute > 1435 || r.endMinute % 5 !== 0
    ) {
      return `Giờ ${SHIFT_LABELS_VN[key]} phải là bội số 5 phút trong cùng ngày (00:00–23:55)`;
    }
    if (r.endMinute <= r.startMinute) {
      return `Giờ kết thúc ${SHIFT_LABELS_VN[key]} phải lớn hơn giờ bắt đầu`;
    }
  }
  if (cfg.morning.endMinute > cfg.afternoon.startMinute) {
    return 'Khung giờ Ca sáng và Ca chiều không được chồng lấn nhau';
  }
  if (cfg.afternoon.endMinute > cfg.evening.startMinute) {
    return 'Khung giờ Ca chiều và Ca tối không được chồng lấn nhau';
  }
  return null;
}

export function resolveSiteShiftConfig(site: Pick<WorkSite, 'shiftConfig'> | null | undefined): SiteShiftConfig {
  if (site?.shiftConfig && validateSiteShiftConfig(site.shiftConfig) === null) {
    return {
      morning: { ...site.shiftConfig.morning },
      afternoon: { ...site.shiftConfig.afternoon },
      evening: { ...site.shiftConfig.evening }
    };
  }
  return {
    morning: { ...DEFAULT_SITE_SHIFT_CONFIG.morning },
    afternoon: { ...DEFAULT_SITE_SHIFT_CONFIG.afternoon },
    evening: { ...DEFAULT_SITE_SHIFT_CONFIG.evening }
  };
}

export function suggestedShiftForNow(
  config: SiteShiftConfig = DEFAULT_SITE_SHIFT_CONFIG,
  now: Date = new Date()
): WorkShiftId {
  const nowMin = nowMinuteOfDayVN(now);
  if (nowMin < config.morning.endMinute) return 'morning';
  if (nowMin < config.afternoon.endMinute) return 'afternoon';
  return 'evening';
}

export function formatShiftRangeCompact(range: ShiftTimeRange): string {
  return `${formatClockVietnamese(range.startMinute)}–${formatClockVietnamese(range.endMinute)}`;
}

export function formatShiftRangeWallClock(range: ShiftTimeRange): string {
  return `${formatWallClockVietnamese(range.startMinute)}–${formatWallClockVietnamese(range.endMinute)}`;
}

export function validateShiftBounds(
  startMinute: number,
  endMinute: number | null,
  shift: WorkShiftId,
  range: ShiftTimeRange,
  requireConcreteEnd = true
): string | null {
  const rangeText = formatShiftRangeWallClock(range);
  if (startMinute < range.startMinute || startMinute >= range.endMinute) {
    return `Giờ vào ${SHIFT_LABELS_VN[shift]} phải nằm trong khung ${rangeText}`;
  }
  if (endMinute == null) {
    return requireConcreteEnd
      ? `Phiên ${SHIFT_LABELS_VN[shift]} cần giờ ra trong khung ${rangeText}`
      : null;
  }
  if (endMinute <= startMinute) {
    return 'Giờ ra phải lớn hơn giờ vào';
  }
  if (endMinute > range.endMinute) {
    return `Giờ ra ${SHIFT_LABELS_VN[shift]} không được vượt quá ${formatWallClockVietnamese(range.endMinute)} (khung ${rangeText})`;
  }
  return null;
}

export function clampedSuggestedCheckoutMinute(
  nowMinute: number,
  startMinute: number,
  shiftEndMinute?: number | null
): number {
  const raw = Math.min(suggestedAttendanceMinute(nowMinute), 23 * 60 + 55);
  const upper = shiftEndMinute != null ? Math.min(shiftEndMinute, 23 * 60 + 55) : 23 * 60 + 55;
  const lower = Math.min(upper, Math.max(startMinute + 5, 5));
  return Math.min(Math.max(raw, lower), upper);
}

const VN_TZ = 'Asia/Ho_Chi_Minh';

export function todayVN(date: Date = new Date()): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: VN_TZ }).format(date);
}

export function nowMinuteOfDayVN(date: Date = new Date()): number {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: VN_TZ,
    hour: '2-digit',
    minute: '2-digit',
    hour12: false
  }).formatToParts(date);
  const h = Number(parts.find((p) => p.type === 'hour')?.value ?? '0');
  const m = Number(parts.find((p) => p.type === 'minute')?.value ?? '0');
  return (h % 24) * 60 + m;
}

export function addDaysISO(iso: string, delta: number): string {
  const [y, m, d] = iso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + delta));
  return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-${String(dt.getUTCDate()).padStart(2, '0')}`;
}

export function weekStartMondayISO(iso: string): string {
  const [y, m, d] = iso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  const dow = dt.getUTCDay();
  const offset = dow === 0 ? -6 : 1 - dow;
  return addDaysISO(iso, offset);
}

export function weekDaysISO(mondayIso: string): string[] {
  const m = weekStartMondayISO(mondayIso);
  return Array.from({ length: 7 }, (_, i) => addDaysISO(m, i));
}

/** Returns the Sunday starting the legacy Sunday–Saturday payroll cycle containing `iso`. */
export function payrollCycleStartSundayISO(iso: string): string {
  const [y, m, d] = iso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  const dow = dt.getUTCDay(); // 0=Sun..6=Sat
  return addDaysISO(iso, -dow);
}

/** Returns the Monday starting the regular Monday–Sunday payroll cycle containing `iso`. */
export function payrollCycleStartMondayISO(iso: string): string {
  return weekStartMondayISO(iso);
}

/** Exact day count of the payroll cycle starting on `cycleStartIso` (8 for transitional `2026-12-27`, 7 otherwise). */
export function cycleDayCount(cycleStartIso: string): number {
  return cycleStartIso === TRANSITIONAL_CYCLE_START ? 8 : 7;
}

export function isTransitionalCycleStart(cycleStartIso: string): boolean {
  return cycleStartIso === TRANSITIONAL_CYCLE_START;
}

/**
 * Default payroll cycle start in Asia/Ho_Chi_Minh (v2.12.0):
 * - Dec 27, 2026 through Jan 4, 2027 (including Monday payday Jan 4): opens the 8-day transitional cycle `2026-12-27`.
 * - On Monday (payday): opens the completed preceding Monday–Sunday cycle (`today - 7 days`), ready for payment.
 * - On Tuesday–Sunday: opens the current Monday–Sunday cycle.
 */
export function defaultPayrollCycleStartISO(todayIso: string = todayVN()): string {
  if (todayIso >= TRANSITIONAL_CYCLE_START && todayIso <= TRANSITIONAL_PAYDAY) {
    return TRANSITIONAL_CYCLE_START;
  }
  const [y, m, d] = todayIso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCDay() === 1) {
    return addDaysISO(todayIso, -7);
  }
  return payrollCycleStartMondayISO(todayIso);
}

/** Exact consecutive calendar days starting at `cycleStartIso` (8 for transitional `2026-12-27`, 7 otherwise). */
export function cycleDaysISO(cycleStartIso: string): string[] {
  const count = cycleDayCount(cycleStartIso);
  return Array.from({ length: count }, (_, i) => addDaysISO(cycleStartIso, i));
}

export function cycleEndISO(cycleStartIso: string): string {
  return addDaysISO(cycleStartIso, cycleDayCount(cycleStartIso) - 1);
}

export function suggestedPaydayISO(cycleStartIso: string): string {
  return addDaysISO(cycleStartIso, cycleDayCount(cycleStartIso));
}

export function previousPayrollCycleStartISO(cycleStartIso: string): string {
  if (cycleStartIso === TRANSITIONAL_PAYDAY) return TRANSITIONAL_CYCLE_START;
  if (cycleStartIso === TRANSITIONAL_CYCLE_START) return '2026-12-20';
  return addDaysISO(cycleStartIso, -7);
}

export function nextPayrollCycleStartISO(cycleStartIso: string): string {
  if (cycleStartIso === '2026-12-20') return TRANSITIONAL_CYCLE_START;
  if (cycleStartIso === TRANSITIONAL_CYCLE_START) return TRANSITIONAL_PAYDAY;
  return addDaysISO(cycleStartIso, 7);
}

export function displayDDMM(iso: string): string {
  const [, m, d] = iso.split('-');
  return `${d}/${m}`;
}

export function displayDDMMYYYY(iso: string): string {
  const [y, m, d] = iso.split('-');
  return `${d}/${m}/${y}`;
}

const WEEKDAYS_FULL = ['Chủ nhật', 'Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7'];
const WEEKDAYS_SHORT = ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];

export function weekdayVietnamese(iso: string): string {
  const [y, m, d] = iso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  return WEEKDAYS_FULL[dt.getUTCDay()];
}

export function shortWeekdayVietnamese(iso: string): string {
  const [y, m, d] = iso.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  return WEEKDAYS_SHORT[dt.getUTCDay()];
}

/**
 * Unified compact Vietnamese duration formatter (matches iOS MinuteFormatter.formatDurationShortVietnamese):
 * 5m -> 5p | 30m -> 0.5h | 60m -> 1h | 80m -> 1h20p | 90m -> 1.5h | 485m -> 8h5p | 510m -> 8.5h
 */
export function formatDurationShortVietnamese(minutes: number): string {
  const mins = Math.max(0, Math.round(minutes));
  if (mins === 0) return '0p';
  const h = Math.floor(mins / 60);
  const m = mins % 60;
  if (m === 0) return `${h}h`;
  if (m === 30) return `${h}.5h`;
  if (h === 0) return `${m}p`;
  return `${h}h${m}p`;
}

export function formatClockColon(minuteOfDay: number): string {
  const clamped = Math.max(0, Math.min(1440, Math.round(minuteOfDay)));
  const h = Math.floor(clamped / 60);
  const m = clamped % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

export function formatClockVietnamese(minuteOfDay: number): string {
  const clamped = Math.max(0, Math.min(1440, Math.round(minuteOfDay)));
  const h = Math.floor(clamped / 60);
  const m = clamped % 60;
  return m === 0 ? `${h}h` : `${h}h${String(m).padStart(2, '0')}`;
}

/**
 * Presentation-only wall-clock timestamp formatter (v2.10.0) using explicit Vietnamese `HhMM`
 * with two-digit minutes (`7h30`, `11h45`, `12h00`, `13h00`, `17h00`) so wall-clock times
 * are unmistakably distinct from `H:MM` elapsed durations (`4:15`, `4:00`).
 * Never alters stored minutes, quick-text syntax, payroll math, or PDF/XLSX exports.
 */
export function formatWallClockVietnamese(minuteOfDay: number): string {
  const clamped = Math.max(0, Math.min(1440, Math.round(minuteOfDay)));
  const h = Math.floor(clamped / 60);
  const m = clamped % 60;
  return `${h}h${String(m).padStart(2, '0')}`;
}

export function formatWallClockRangeVietnamese(session: AttendanceSession): string {
  const start = session.startMinute != null ? formatWallClockVietnamese(session.startMinute) : '?';
  if (session.state === 'active') return start;
  if (session.endMinute == null) return `${start}–?`;
  return `${start}–${formatWallClockVietnamese(session.endMinute)}`;
}

export function formatSessionRangeVietnamese(session: AttendanceSession): string {
  const start = session.startMinute != null ? formatClockVietnamese(session.startMinute) : '?';
  if (session.state === 'active') return `${start}–Đang làm`;
  if (session.endMinute == null) return `${start}–?`;
  return `${start}–${formatClockVietnamese(session.endMinute)}`;
}

/**
 * Pure local live elapsed minutes for an active session relative to `now` in Asia/Ho_Chi_Minh (+07:00).
 * Safely clamps future/invalid timestamps to 0 without ever calling backend APIs or mutating state.
 */
export function liveElapsedMinutes(startMinute: number | null | undefined, workDateIso: string, now: Date = new Date()): number {
  if (startMinute == null || !Number.isFinite(startMinute) || startMinute < 0 || startMinute >= 1440) return 0;
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(workDateIso);
  if (!m) return 0;
  const h = Math.floor(startMinute / 60);
  const min = startMinute % 60;
  const startMs = Date.parse(`${m[1]}-${m[2]}-${m[3]}T${String(h).padStart(2, '0')}:${String(min).padStart(2, '0')}:00+07:00`);
  if (!Number.isFinite(startMs)) return 0;
  const diffMs = now.getTime() - startMs;
  if (diffMs <= 0) return 0;
  return Math.floor(diffMs / 60000);
}

/**
 * Compact elapsed duration in `H:MM` format (v2.9.0):
 * unbounded elapsed hours, two-digit zero-padded minutes, never wraps at 24h.
 * Examples: `0 -> "0:00"`, `35 -> "0:35"`, `240 -> "4:00"`, `255 -> "4:15"`, `485 -> "8:05"`, `10955 -> "182:35"`.
 */
export function formatDurationHMM(minutes: number): string {
  const safe = Math.max(0, Math.floor(minutes));
  const h = Math.floor(safe / 60);
  const m = safe % 60;
  return `${h}:${String(m).padStart(2, '0')}`;
}

export function formatDurationHMMParts(minutes: number): { hours: string; minutes: string } {
  const safe = Math.max(0, Math.floor(minutes));
  return {
    hours: String(Math.floor(safe / 60)),
    minutes: String(safe % 60).padStart(2, '0')
  };
}

/**
 * Compact live elapsed duration matching iOS (`0 -> 0p`, `45 -> 45p`, `180 -> 3h`, `185 -> 3h05p`).
 * Retained for backward compatibility and payment-sheet exports; UI screens use `formatDurationHMM`.
 */
export function formatLiveElapsed(minutes: number): string {
  const safe = Math.max(0, Math.floor(minutes));
  if (safe === 0) return '0p';
  const h = Math.floor(safe / 60);
  const m = safe % 60;
  if (h === 0) return `${m}p`;
  if (m === 0) return `${h}h`;
  return `${h}h${String(m).padStart(2, '0')}p`;
}

/**
 * Universal automatic attendance-time suggestion (v2.11.6) using 15-minute intervals with
 * 4-minute forward tolerance — shared identically by check-in and checkout:
 * - `:00–:10` -> current hour `:00`
 * - `:11–:25` -> current hour `:15`
 * - `:26–:40` -> current hour `:30`
 * - `:41–:55` -> current hour `:45`
 * - `:56–:59` -> next hour `:00` (clamped at 1440 / 24:00)
 *
 * Equivalent calculation: `Math.min(Math.floor((clamped + 4) / 15) * 15, 1440)`.
 * Parity-matched 1:1 with Swift `MinuteFormatter.suggestedAttendanceMinute`.
 */
export function suggestedAttendanceMinute(minuteOfDay: number): number {
  const clamped = Math.max(0, Math.min(1440, Math.floor(minuteOfDay)));
  if (clamped >= 1440) return 1440;
  return Math.min(Math.floor((clamped + 4) / 15) * 15, 1440);
}

/**
 * Automatic check-in start suggestion using the universal 15-minute (4-minute forward tolerance) rule,
 * capped at `23:55` (`1435`) so `23:56–23:59` never invents `24:00` or next-day attendance.
 */
export function suggestedRoundedStartMinute(minuteOfDay: number): number {
  const clamped = Math.max(0, Math.min(1439, Math.floor(minuteOfDay)));
  return Math.min(suggestedAttendanceMinute(clamped), 23 * 60 + 55);
}

/**
 * Maximum authorized payable checkout minute under the worker-friendly 15-minute ceiling,
 * with explicit rule HH:45 -> (HH+1):00.
 * Examples: 11:26 -> 11:30 | 16:42 -> 16:45 | 16:45 -> 17:00 | 16:53 -> 17:00 | 17:00 -> 17:00 | 17:15 -> 17:15.
 *
 * Separated from `suggestedCheckoutMinute` (v2.7.4): this defines the maximum permitted manual checkout,
 * not the automatic 30-minute window suggestion.
 */
export function maxAuthorizedEndMinute(minuteOfDay: number): number {
  const clamped = Math.max(0, Math.min(1440, Math.floor(minuteOfDay)));
  if (clamped >= 1440) return 1440;
  const rem = clamped % 15;
  let rounded = rem === 0 ? clamped : clamped + (15 - rem);
  if (rem === 0 && clamped % 60 === 45) {
    rounded = clamped + 15;
  }
  return Math.min(1440, rounded);
}

/** Compatibility alias preserving authorization callers. */
export function suggestedRoundedEndMinute(minuteOfDay: number): number {
  return maxAuthorizedEndMinute(minuteOfDay);
}

export function maxAuthorizedEndMinuteForToday(date: Date = new Date()): number {
  return Math.min(maxAuthorizedEndMinute(nowMinuteOfDayVN(date)), 1440);
}

/**
 * Universal automatic checkout suggestion delegating to `suggestedAttendanceMinute`.
 */
export function suggestedCheckoutMinute(minuteOfDay: number): number {
  return suggestedAttendanceMinute(minuteOfDay);
}

/**
 * Worker-safe checkout suggestion matching Swift `MinuteFormatter.safeSuggestedCheckoutMinute`:
 * never suggests `<= startMinute` and never invents future payable time for recently started workers.
 */
export function safeSuggestedCheckoutMinute(
  actualMinute: number,
  startMinute: number | null = null,
  maxAllowedMinute: number = 23 * 60 + 55
): number {
  const clampedActual = Math.max(0, Math.min(23 * 60 + 59, Math.floor(actualMinute)));
  const upper = Math.max(1, Math.min(23 * 60 + 59, Math.floor(maxAllowedMinute)));
  const raw = suggestedCheckoutMinute(clampedActual);

  if (startMinute == null) {
    if (raw >= 1 && raw <= upper) return raw;
    const floor5 = Math.floor(clampedActual / 5) * 5;
    if (floor5 >= 1 && floor5 <= upper) return floor5;
    return Math.min(Math.max(1, clampedActual), upper);
  }

  if (raw > startMinute && raw <= upper) return raw;

  const floor5 = Math.floor(clampedActual / 5) * 5;
  if (floor5 > startMinute && floor5 <= upper) return floor5;
  if (clampedActual > startMinute && clampedActual <= upper) return clampedActual;
  if (clampedActual > startMinute && clampedActual <= 23 * 60 + 59) return clampedActual;

  const nextFive = (Math.floor(startMinute / 5) + 1) * 5;
  if (nextFive <= upper) return nextFive;
  return Math.min(startMinute + 1, 23 * 60 + 59);
}

/**
 * Multi-line quick attendance parser matching iOS SessionTextParser:
 * accepts `h`, `g`, `:`, `-`, `–`, `,`, `;`, newlines.
 * Examples: "7h30-11h30\n13h-", "07:30–11:30, 13h", "13h-?"
 */
export interface ParsedSessionToken {
  raw: string;
  startMinute: number | null;
  endMinute: number | null;
  isExplicitIncomplete: boolean;
  isExplicitActive: boolean;
}

function parseClockToken(raw: string): number | null {
  const s = raw.trim().toLowerCase().replace(/p$/, '');
  const m = /^(\d{1,2})(?:[hg:](\d{1,2})?)?$/.exec(s);
  if (!m) return null;
  const h = Number(m[1]);
  const min = m[2] !== undefined && m[2] !== '' ? Number(m[2]) : 0;
  if (h === 24 && min === 0) return 1440;
  if (h < 0 || h > 23 || min < 0 || min > 59) return null;
  return h * 60 + min;
}

export function parseQuickSessionsText(text: string): { tokens: ParsedSessionToken[]; errors: string[] } {
  const normalized = String(text || '').replace(/\r\n/g, '\n').trim();
  if (!normalized) return { tokens: [], errors: [] };

  const rawParts = normalized
    .split(/[\n,;]+/)
    .map((p) => p.trim())
    .filter(Boolean);

  const tokens: ParsedSessionToken[] = [];
  const errors: string[] = [];

  for (const part of rawParts) {
    const cleaned = part.replace(/[–—]/g, '-');
    if (cleaned.includes('-')) {
      const idx = cleaned.indexOf('-');
      const left = cleaned.slice(0, idx).trim();
      const right = cleaned.slice(idx + 1).trim();

      if (!left) {
        const endM = parseClockToken(right);
        if (endM == null) {
          errors.push(`Không đọc được mốc giờ "${part}".`);
        } else {
          tokens.push({ raw: part, startMinute: null, endMinute: endM, isExplicitIncomplete: true, isExplicitActive: false });
        }
        continue;
      }

      const startM = parseClockToken(left);
      if (startM == null) {
        errors.push(`Giờ vào không hợp lệ trong "${part}".`);
        continue;
      }

      if (!right) {
        tokens.push({ raw: part, startMinute: startM, endMinute: null, isExplicitIncomplete: false, isExplicitActive: false });
        continue;
      }

      const rightLower = right.toLowerCase();
      if (right === '?') {
        tokens.push({ raw: part, startMinute: startM, endMinute: null, isExplicitIncomplete: true, isExplicitActive: false });
        continue;
      }
      if (rightLower === 'đang làm' || rightLower === 'dang lam' || rightLower === 'active') {
        tokens.push({ raw: part, startMinute: startM, endMinute: null, isExplicitIncomplete: false, isExplicitActive: true });
        continue;
      }

      const endM = parseClockToken(right);
      if (endM == null) {
        errors.push(`Giờ ra không hợp lệ trong "${part}".`);
        continue;
      }
      if (endM <= startM) {
        errors.push(`Giờ ra phải lớn hơn giờ vào trong "${part}".`);
        continue;
      }
      tokens.push({ raw: part, startMinute: startM, endMinute: endM, isExplicitIncomplete: false, isExplicitActive: false });
    } else {
      const startM = parseClockToken(cleaned);
      if (startM == null) {
        errors.push(`Không đọc được mốc giờ "${part}".`);
      } else {
        tokens.push({ raw: part, startMinute: startM, endMinute: null, isExplicitIncomplete: false, isExplicitActive: false });
      }
    }
  }

  // Validate non-overlapping completed tokens
  const completed = tokens
    .filter((t) => t.startMinute != null && t.endMinute != null)
    .sort((a, b) => a.startMinute! - b.startMinute!);
  for (let i = 1; i < completed.length; i++) {
    if (completed[i].startMinute! < completed[i - 1].endMinute!) {
      errors.push(`Phiên "${completed[i].raw}" bị chồng lấn với "${completed[i - 1].raw}".`);
    }
  }

  return { tokens, errors };
}

export function formatSessionsForQuickEditing(sessions: AttendanceSession[]): string {
  return [...sessions]
    .filter((s) => !s.deletedAt)
    .sort((a, b) => (a.startMinute ?? 9999) - (b.startMinute ?? 9999))
    .map((s) => {
      const st = s.startMinute != null ? formatClockVietnamese(s.startMinute) : '';
      if (s.state === 'active') {
        return s.scheduledEndMinute != null
          ? `${st}-${formatClockVietnamese(s.scheduledEndMinute)}`
          : `${st}-`;
      }
      if (s.endMinute == null) return `${st}-?`;
      return `${st}-${formatClockVietnamese(s.endMinute)}`;
    })
    .join('\n');
}

export function formatVND(amount: number): string {
  return `${Math.round(amount).toLocaleString('vi-VN')} đ`;
}
