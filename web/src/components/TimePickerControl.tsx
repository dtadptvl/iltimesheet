import React, { useMemo } from 'react';

const HOURS = Array.from({ length: 24 }, (_, i) => i);
const MINUTES_FIVE = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55];

function buildMinuteOptions(value: number | null, selectedMin: number): number[] {
  if (value !== null && selectedMin % 5 !== 0) {
    return [...MINUTES_FIVE, selectedMin].sort((a, b) => a - b);
  }
  return MINUTES_FIVE;
}

interface TimePickerControlProps {
  label: string;
  value: number | null; // null represents "Đang làm" when allowActive is true
  onChange: (minute: number | null) => void;
  allowActive?: boolean;
  /** Non-visible initial concrete minute fallback (never silently overrides explicit hour choice). */
  defaultConcreteMinute?: number | null;
  isInvalid?: boolean;
  hourTestId?: string;
  minuteTestId?: string;
}

/**
 * Gemini Mineral & Marine compact single-row Hour (00h–23h) + Minute (00..55) direct selector (v2.11.6).
 * - Genuinely one-tap: selecting an hour or minute applies immediately with zero intermediate modal,
 *   zero `Chọn giờ` button, and zero `Chọn giờ ra` activation step (when `allowActive`, picking any
 *   hour directly from the `Đang làm` dropdown transitions straight to concrete `HHh00`!).
 * - Preserves existing historical exact-minute timestamps (e.g. 08:03) verbatim without rounding.
 * - Zero `Gợi ý` / `Hiện tại` / `Phút lẻ` shortcut clutter; keeps `Đang làm` when `allowActive` is true.
 */
export const TimePickerControl: React.FC<TimePickerControlProps> = ({
  label,
  value,
  onChange,
  allowActive = false,
  defaultConcreteMinute = null,
  isInvalid = false,
  hourTestId,
  minuteTestId
}) => {
  const activeMode = allowActive && value === null;
  const fallbackMinute = useMemo(() => {
    if (defaultConcreteMinute != null) return defaultConcreteMinute;
    return 7 * 60 + 30;
  }, [defaultConcreteMinute]);

  const currentMinute = value ?? fallbackMinute;
  const selectedHour = Math.floor(Math.max(0, Math.min(1439, currentMinute)) / 60);
  const selectedMin = Math.max(0, Math.min(1439, currentMinute)) % 60;
  const minuteOptions = useMemo(() => buildMinuteOptions(value, selectedMin), [value, selectedMin]);

  const handleHourChange = (raw: string) => {
    if (raw === 'active') {
      onChange(null);
      return;
    }
    const h = Number(raw);
    if (Number.isNaN(h)) return;
    if (activeMode) {
      // Switching directly from `Đang làm` to an explicit hour starts cleanly at `:00`
      // (predictable, zero surprise minutes, and the minute dropdown immediately opens beside it).
      onChange(h * 60);
      return;
    }
    const nextMin = selectedMin % 5 !== 0 ? Math.floor(selectedMin / 5) * 5 : selectedMin;
    onChange(h * 60 + nextMin);
  };

  const handleMinuteChange = (raw: string) => {
    const m = Number(raw);
    if (Number.isNaN(m)) return;
    onChange(selectedHour * 60 + m);
  };

  const selectToneClass = isInvalid
    ? 'border-[var(--color-destructive)] bg-[var(--color-destructive-bg)]/45 text-[var(--color-destructive)]'
    : 'border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[var(--color-ink-primary)]';

  return (
    <div className="flex items-center justify-between gap-2 min-h-9 min-w-0">
      <span className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)] whitespace-nowrap shrink-0">
        {label}
      </span>

      <div className="flex items-center gap-1.5 shrink-0">
        {activeMode ? (
          <select
            data-testid={hourTestId}
            aria-label={`${label} - Giờ`}
            value="active"
            onChange={(e) => handleHourChange(e.target.value)}
            className="h-9 min-w-[114px] px-2.5 rounded-[8px] border border-[var(--color-active)]/45 bg-[var(--color-active-bg)] text-[0.8125rem] font-semibold text-[var(--color-active)] tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer"
          >
            <option value="active">Đang làm</option>
            {HOURS.map((h) => (
              <option key={h} value={String(h)}>
                {String(h).padStart(2, '0')}h
              </option>
            ))}
          </select>
        ) : (
          <>
            <select
              data-testid={hourTestId}
              aria-label={`${label} - Giờ`}
              value={String(selectedHour)}
              onChange={(e) => handleHourChange(e.target.value)}
              className={`h-9 w-[68px] px-2 rounded-[8px] border text-[0.8125rem] font-semibold tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer ${selectToneClass}`}
            >
              {HOURS.map((h) => (
                <option key={h} value={String(h)}>
                  {String(h).padStart(2, '0')}h
                </option>
              ))}
            </select>

            <span className="text-xs font-semibold text-[var(--color-ink-muted)] select-none" aria-hidden="true">
              :
            </span>

            <select
              data-testid={minuteTestId}
              aria-label={`${label} - Phút`}
              value={String(selectedMin)}
              onChange={(e) => handleMinuteChange(e.target.value)}
              className={`h-9 w-[58px] px-2 rounded-[8px] border text-[0.8125rem] font-semibold tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer ${selectToneClass}`}
            >
              {minuteOptions.map((m) => (
                <option key={m} value={String(m)}>
                  {String(m).padStart(2, '0')}
                </option>
              ))}
            </select>

            {allowActive && (
              <button
                type="button"
                onClick={() => onChange(null)}
                className="h-9 px-2.5 rounded-[8px] border border-[var(--color-border)] bg-[var(--color-surface-muted)] text-[0.75rem] font-semibold text-[var(--color-ink-secondary)] hover:text-[var(--color-active)] hover:border-[var(--color-active)]/40 whitespace-nowrap il-transition cursor-pointer"
              >
                Đang làm
              </button>
            )}
          </>
        )}
      </div>
    </div>
  );
};

interface CompactInlineTimeSelectProps {
  /** Short row label (`Vào` / `Ra`), kept compact and fixed-width for aligned two-row density. */
  rowLabel?: string;
  /** Optional responsive utility classes for rowLabel (e.g. `sm:hidden`). */
  rowLabelClassName?: string;
  ariaLabelPrefix: string;
  value: number | null;
  onChange: (minute: number | null) => void;
  allowActive?: boolean;
  isOverridden?: boolean;
  overrideTone?: 'warning' | 'primary';
  isInvalid?: boolean;
  hourTestId?: string;
  minuteTestId?: string;
  activeTestId?: string;
  trailingAction?: React.ReactNode;
}

/**
 * Ultra-compact direct one-tap inline Hour + Minute control for dense worker rows (`Vào ca`, `Ra ca`,
 * and inline `Thêm người`). Eliminates intermediate modals, `Chọn giờ`, and card-in-card chrome while
 * maintaining clean touch targets and zero horizontal overflow on 390px mobile Safari.
 */
export const CompactInlineTimeSelect: React.FC<CompactInlineTimeSelectProps> = ({
  rowLabel,
  rowLabelClassName = '',
  ariaLabelPrefix,
  value,
  onChange,
  allowActive = false,
  isOverridden = false,
  overrideTone = 'warning',
  isInvalid = false,
  hourTestId,
  minuteTestId,
  activeTestId,
  trailingAction
}) => {
  const activeMode = allowActive && value === null;
  const currentMinute = value ?? 7 * 60 + 30;
  const selectedHour = Math.floor(Math.max(0, Math.min(1439, currentMinute)) / 60);
  const selectedMin = Math.max(0, Math.min(1439, currentMinute)) % 60;
  const minuteOptions = useMemo(() => buildMinuteOptions(value, selectedMin), [value, selectedMin]);

  const handleHourChange = (raw: string) => {
    if (raw === 'active') {
      onChange(null);
      return;
    }
    const h = Number(raw);
    if (Number.isNaN(h)) return;
    if (activeMode) {
      onChange(h * 60);
      return;
    }
    const nextMin = selectedMin % 5 !== 0 ? Math.floor(selectedMin / 5) * 5 : selectedMin;
    onChange(h * 60 + nextMin);
  };

  const handleMinuteChange = (raw: string) => {
    const m = Number(raw);
    if (Number.isNaN(m)) return;
    onChange(selectedHour * 60 + m);
  };

  const concreteToneClass = isInvalid
    ? 'border-[var(--color-destructive)] bg-[var(--color-destructive-bg)]/50 text-[var(--color-destructive)]'
    : isOverridden
      ? overrideTone === 'primary'
        ? 'border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)]'
        : 'border-[var(--color-warning-border)] bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
      : 'border-[var(--color-border)] bg-[var(--color-surface-muted)] text-[var(--color-ink-primary)] hover:border-[var(--color-primary-border)]';

  return (
    <div className="flex items-center justify-between gap-1.5 min-w-0">
      <div className="flex items-center gap-1 min-w-0">
        {rowLabel && (
          <span
            className={`w-6 shrink-0 text-[0.6875rem] font-semibold text-[var(--color-ink-muted)] select-none ${rowLabelClassName}`}
          >
            {rowLabel}
          </span>
        )}

        {activeMode ? (
          <select
            data-testid={hourTestId}
            aria-label={`${ariaLabelPrefix} - Giờ`}
            value="active"
            onChange={(e) => handleHourChange(e.target.value)}
            className={`h-8 min-w-[104px] px-2 rounded-[7px] border text-[0.8125rem] font-semibold tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer ${
              isOverridden
                ? 'border-[var(--color-active)]/60 bg-[var(--color-active-bg)] text-[var(--color-active)]'
                : 'border-[var(--color-active)]/40 bg-[var(--color-active-bg)]/85 text-[var(--color-active)]'
            }`}
          >
            <option value="active">Đang làm</option>
            {HOURS.map((h) => (
              <option key={h} value={String(h)}>
                {String(h).padStart(2, '0')}h
              </option>
            ))}
          </select>
        ) : (
          <>
            <select
              data-testid={hourTestId}
              aria-label={`${ariaLabelPrefix} - Giờ`}
              value={String(selectedHour)}
              onChange={(e) => handleHourChange(e.target.value)}
              className={`h-8 w-[64px] px-1.5 rounded-[7px] border text-[0.8125rem] font-semibold tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer ${concreteToneClass}`}
            >
              {HOURS.map((h) => (
                <option key={h} value={String(h)}>
                  {String(h).padStart(2, '0')}h
                </option>
              ))}
            </select>

            <span className="text-[0.75rem] font-semibold text-[var(--color-ink-muted)] select-none" aria-hidden="true">
              :
            </span>

            <select
              data-testid={minuteTestId}
              aria-label={`${ariaLabelPrefix} - Phút`}
              value={String(selectedMin)}
              onChange={(e) => handleMinuteChange(e.target.value)}
              className={`h-8 w-[54px] px-1.5 rounded-[7px] border text-[0.8125rem] font-semibold tabular-nums focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] cursor-pointer ${concreteToneClass}`}
            >
              {minuteOptions.map((m) => (
                <option key={m} value={String(m)}>
                  {String(m).padStart(2, '0')}
                </option>
              ))}
            </select>

            {allowActive && (
              <button
                type="button"
                data-testid={activeTestId}
                onClick={() => onChange(null)}
                className="h-8 px-2 rounded-[7px] border border-[var(--color-border)] bg-[var(--color-surface)] text-[0.75rem] font-semibold text-[var(--color-ink-secondary)] hover:text-[var(--color-active)] hover:border-[var(--color-active)]/40 whitespace-nowrap il-transition cursor-pointer"
              >
                Đang làm
              </button>
            )}
          </>
        )}
      </div>

      {trailingAction && <div className="shrink-0">{trailingAction}</div>}
    </div>
  );
};
