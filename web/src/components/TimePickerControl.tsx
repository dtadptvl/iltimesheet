import React, { useMemo, useState } from 'react';
import { Clock } from 'lucide-react';
import { formatWallClockVietnamese } from '../core/time';

const HOURS = Array.from({ length: 24 }, (_, i) => i);
const MINUTES_FIVE = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55];
const MINUTES_EXACT = Array.from({ length: 60 }, (_, i) => i);

interface TimePickerControlProps {
  label: string;
  value: number | null; // null represents "Đang làm" when allowActive is true
  onChange: (minute: number | null) => void;
  allowActive?: boolean;
  quickSuggestedMinute?: number | null;
  quickCurrentMinute?: number | null;
  suggestedLabel?: string;
}

/**
 * Compact two-column Hour (00–23) + Minute (00..55 by default, explicit `Phút lẻ` for 00..59) selector.
 * - NEVER auto-enables `Phút lẻ` merely because the clock or value is not divisible by 5 (resolves 22:54 defect).
 * - Preserves existing historical exact-minute timestamps (e.g. 08:03) verbatim in the select without silent rounding.
 * - Switching from `Đang làm` (`null`) initializes strictly from the valid 5-minute suggestion (`quickSuggestedMinute`),
 *   never from an arbitrary non-5-minute current clock reading.
 */
export const TimePickerControl: React.FC<TimePickerControlProps> = ({
  label,
  value,
  onChange,
  allowActive = false,
  quickSuggestedMinute = null,
  quickCurrentMinute = null,
  suggestedLabel = 'Gợi ý'
}) => {
  // Exact-minute mode is strictly an explicit operator choice — always OFF by default.
  const [exactMode, setExactMode] = useState(false);

  const activeMode = allowActive && value === null;
  const fallbackFiveMinute = useMemo(() => {
    if (quickSuggestedMinute != null) return quickSuggestedMinute;
    if (quickCurrentMinute != null) return Math.floor(quickCurrentMinute / 5) * 5;
    return 7 * 60 + 30;
  }, [quickSuggestedMinute, quickCurrentMinute]);

  const currentMinute = value ?? fallbackFiveMinute;
  const selectedHour = Math.floor(Math.max(0, Math.min(1439, currentMinute)) / 60);
  const selectedMin = Math.max(0, Math.min(1439, currentMinute)) % 60;

  // In default 5-minute mode, show 00..55; if an existing historical exact minute or deliberate
  // `Hiện tại` value is currently selected, include only that single preserved minute so it is never silently rounded.
  const minuteOptions = useMemo(() => {
    if (exactMode) return MINUTES_EXACT;
    if (value !== null && selectedMin % 5 !== 0) {
      return [...MINUTES_FIVE, selectedMin].sort((a, b) => a - b);
    }
    return MINUTES_FIVE;
  }, [exactMode, value, selectedMin]);

  const setHour = (h: number) => {
    const nextMin = !exactMode && selectedMin % 5 !== 0 ? Math.floor(selectedMin / 5) * 5 : selectedMin;
    onChange(h * 60 + nextMin);
  };

  const setMinute = (m: number) => {
    onChange(selectedHour * 60 + m);
  };

  const hasShortcuts = allowActive || quickSuggestedMinute != null || quickCurrentMinute != null;

  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between gap-2 flex-wrap">
        <label className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)] flex items-center gap-1.5">
          <Clock className="w-3.5 h-3.5 text-[var(--color-primary-text)]" />
          <span>{label}</span>
        </label>

        {hasShortcuts && (
          <div className="il-segmented">
            {allowActive && (
              <button
                type="button"
                onClick={() => onChange(null)}
                className={`px-2.5 h-7 rounded-[7px] text-[0.75rem] font-semibold il-transition cursor-pointer ${
                  activeMode
                    ? 'bg-[var(--color-active)] text-white'
                    : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
                }`}
              >
                Đang làm
              </button>
            )}
            {quickSuggestedMinute != null && (
              <button
                type="button"
                onClick={() => onChange(quickSuggestedMinute)}
                className={`px-2.5 h-7 rounded-[7px] text-[0.75rem] font-semibold tabular-nums il-transition cursor-pointer ${
                  value === quickSuggestedMinute
                    ? 'bg-[var(--color-surface)] text-[var(--color-ink-primary)] shadow-xs'
                    : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
                }`}
              >
                {suggestedLabel} {formatWallClockVietnamese(quickSuggestedMinute)}
              </button>
            )}
            {quickCurrentMinute != null && quickCurrentMinute !== quickSuggestedMinute && (
              <button
                type="button"
                onClick={() => onChange(quickCurrentMinute)}
                className={`px-2.5 h-7 rounded-[7px] text-[0.75rem] font-semibold tabular-nums il-transition cursor-pointer ${
                  value === quickCurrentMinute
                    ? 'bg-[var(--color-surface)] text-[var(--color-primary-text)] shadow-xs'
                    : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
                }`}
              >
                Hiện tại {formatWallClockVietnamese(quickCurrentMinute)}
              </button>
            )}
          </div>
        )}
      </div>

      {activeMode ? (
        <div className="flex items-center justify-between gap-2 px-3.5 py-2.5 rounded-[10px] border border-[var(--color-border)] bg-[var(--color-active-bg)]">
          <span className="text-[0.875rem] font-semibold text-[var(--color-active)]">
            Đang làm (chưa kết thúc)
          </span>
          <button
            type="button"
            onClick={() => onChange(quickSuggestedMinute ?? fallbackFiveMinute)}
            className="text-[0.8125rem] font-semibold text-[var(--color-primary-text)] hover:underline cursor-pointer"
          >
            Chọn giờ ra
          </button>
        </div>
      ) : (
        <div className="flex items-center gap-2">
          <div className="grid grid-cols-2 gap-2 flex-1">
            <select
              aria-label={`${label} - Giờ`}
              value={selectedHour}
              onChange={(e) => setHour(Number(e.target.value))}
              className="w-full min-h-11 px-3 py-2 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[0.875rem] font-semibold tabular-nums text-[var(--color-ink-primary)] focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)]"
            >
              {HOURS.map((h) => (
                <option key={h} value={h}>
                  {String(h).padStart(2, '0')} giờ
                </option>
              ))}
            </select>
            <select
              aria-label={`${label} - Phút`}
              value={selectedMin}
              onChange={(e) => setMinute(Number(e.target.value))}
              className="w-full min-h-11 px-3 py-2 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[0.875rem] font-semibold tabular-nums text-[var(--color-ink-primary)] focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)]"
            >
              {minuteOptions.map((m) => (
                <option key={m} value={m}>
                  {String(m).padStart(2, '0')} phút
                </option>
              ))}
            </select>
          </div>
          <button
            type="button"
            aria-pressed={exactMode}
            onClick={() => setExactMode((v) => !v)}
            title="Bật/tắt chọn từng phút lẻ (00–59)"
            className={`min-h-11 px-3 rounded-[10px] border text-[0.8125rem] font-semibold shrink-0 il-transition cursor-pointer ${
              exactMode
                ? 'border-[var(--color-primary)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)]'
                : 'border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[var(--color-ink-secondary)] hover:bg-[var(--color-surface-muted)]'
            }`}
          >
            Phút lẻ
          </button>
        </div>
      )}
    </div>
  );
};
