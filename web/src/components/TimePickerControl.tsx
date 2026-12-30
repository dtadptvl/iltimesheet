import React, { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { formatWallClockVietnamese } from '../core/time';

const HOURS = Array.from({ length: 24 }, (_, i) => i);
const MINUTES_FIVE = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55];

export interface CombinedTimePickerProps {
  /** Accessible description of the timestamp (e.g. "Giờ vào của Lê Thị Anh"). */
  ariaLabel: string;
  value: number | null;
  onChange: (minute: number | null) => void;
  allowActive?: boolean;
  /** Non-visible fallback hour/minute when switching from `Đang làm` without choosing an hour first. */
  defaultConcreteMinute?: number | null;
  isOverridden?: boolean;
  overrideTone?: 'warning' | 'primary';
  isInvalid?: boolean;
  size?: 'sm' | 'md';
  testId?: string;
}

/**
 * Gemini Mineral & Marine combined one-tap Hour + Minute picker (v2.11.7).
 * - Renders ONE compact pill trigger per timestamp (`[7h30]`, `[11h30]`, `[Đang làm]`).
 * - Single tap opens a lightweight portal-anchored dual-grid popover (all 24 hours + all 12 five-minute
 *   increments visible simultaneously with zero scrolling, plus optional `Đang làm` state button).
 * - Zero intermediate confirmation modal, zero `Chọn giờ` button, zero `Giờ gợi ý`/`Hiện tại`/`Phút lẻ`.
 * - Every tap on an hour or minute applies immediately to the authoritative form/draft state; clicking
 *   outside (e.g. directly onto another worker) dismisses the popover cleanly without blocking the click.
 * - Preserves existing historical non-5-minute timestamps (e.g. `08:03`) verbatim when opened and closed.
 */
export const CombinedTimePicker: React.FC<CombinedTimePickerProps> = ({
  ariaLabel,
  value,
  onChange,
  allowActive = false,
  defaultConcreteMinute = null,
  isOverridden = false,
  overrideTone = 'warning',
  isInvalid = false,
  size = 'sm',
  testId
}) => {
  const [open, setOpen] = useState(false);
  const triggerRef = useRef<HTMLButtonElement | null>(null);
  const popoverRef = useRef<HTMLDivElement | null>(null);
  const [pos, setPos] = useState<{ top: number; left: number; width: number }>({
    top: 0,
    left: 8,
    width: 288
  });

  const activeMode = allowActive && value === null;
  const fallbackMin = defaultConcreteMinute != null ? defaultConcreteMinute : 7 * 60 + 30;
  const effectiveMinute = value ?? fallbackMin;
  const clamped = Math.max(0, Math.min(1439, effectiveMinute));
  const selectedHour = Math.floor(clamped / 60);
  const selectedMin = clamped % 60;
  const hasPreservedExactMinute = value !== null && selectedMin % 5 !== 0;

  const minuteChoices = useMemo(() => {
    if (hasPreservedExactMinute) {
      return [...MINUTES_FIVE, selectedMin].sort((a, b) => a - b);
    }
    return MINUTES_FIVE;
  }, [hasPreservedExactMinute, selectedMin]);

  const computePosition = () => {
    const el = triggerRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const popWidth = Math.min(292, vw - 16);
    const estHeight = allowActive ? 268 : 232;

    // Align popover right edge with trigger right edge when possible, clamped safely inside viewport
    let left = rect.right - popWidth;
    if (left < 8) left = 8;
    if (left + popWidth > vw - 8) left = Math.max(8, vw - popWidth - 8);

    // Prefer opening below; flip above if insufficient space below
    let top = rect.bottom + 6;
    if (top + estHeight > vh - 8 && rect.top - estHeight - 6 >= 8) {
      top = rect.top - estHeight - 6;
    } else if (top + estHeight > vh - 8) {
      top = Math.max(8, vh - estHeight - 8);
    }

    setPos({ top: Math.round(top), left: Math.round(left), width: Math.round(popWidth) });
  };

  useLayoutEffect(() => {
    if (!open) return;
    computePosition();
    const onReposition = () => computePosition();
    window.addEventListener('resize', onReposition);
    window.addEventListener('scroll', onReposition, true);
    return () => {
      window.removeEventListener('resize', onReposition);
      window.removeEventListener('scroll', onReposition, true);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, allowActive]);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (e: PointerEvent) => {
      const target = e.target as Node | null;
      if (!target) return;
      if (triggerRef.current?.contains(target) || popoverRef.current?.contains(target)) {
        return;
      }
      setOpen(false);
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation();
        setOpen(false);
        triggerRef.current?.focus();
      }
    };
    document.addEventListener('pointerdown', onPointerDown, true);
    document.addEventListener('keydown', onKeyDown, true);
    return () => {
      document.removeEventListener('pointerdown', onPointerDown, true);
      document.removeEventListener('keydown', onKeyDown, true);
    };
  }, [open]);

  const handlePickHour = (hour: number) => {
    if (activeMode) {
      // Switching directly from `Đang làm` to a chosen hour starts cleanly at `:00`
      onChange(hour * 60);
      return;
    }
    const nextMin = selectedMin % 5 !== 0 ? Math.floor(selectedMin / 5) * 5 : selectedMin;
    onChange(hour * 60 + nextMin);
  };

  const handlePickMinute = (minute: number) => {
    const baseHour = activeMode ? Math.floor(fallbackMin / 60) : selectedHour;
    onChange(baseHour * 60 + minute);
  };

  const handlePickActive = () => {
    onChange(null);
    setOpen(false);
  };

  const displayText = activeMode ? 'Đang làm' : formatWallClockVietnamese(clamped);

  const pillToneClass = isInvalid
    ? 'border-[var(--color-destructive)] bg-[var(--color-destructive-bg)] text-[var(--color-destructive)]'
    : activeMode
      ? isOverridden
        ? 'border-[var(--color-active)]/65 bg-[var(--color-active-bg)] text-[var(--color-active)]'
        : 'border-[var(--color-active)]/40 bg-[var(--color-active-bg)]/85 text-[var(--color-active)]'
      : isOverridden
        ? overrideTone === 'primary'
          ? 'border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)]'
          : 'border-[var(--color-warning-border)] bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
        : 'border-[var(--color-border)] bg-[var(--color-surface-muted)] text-[var(--color-ink-primary)] hover:border-[var(--color-primary-border)]';

  const sizeClass =
    size === 'md'
      ? 'h-9 min-w-[88px] px-3 text-[0.8125rem] rounded-[8px]'
      : 'h-8 min-w-[78px] px-2.5 text-[0.8125rem] rounded-[8px]';

  const popoverNode =
    open && typeof document !== 'undefined'
      ? createPortal(
          <div
            ref={popoverRef}
            role="dialog"
            aria-label={ariaLabel}
            data-testid={testId ? `${testId}-popover` : 'combined-time-popover'}
            style={{ top: pos.top, left: pos.left, width: pos.width }}
            className="fixed z-[90] rounded-[12px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] p-2.5 shadow-xl space-y-2 select-none"
          >
            {allowActive && (
              <div className="flex items-center justify-between gap-2 pb-1.5 border-b border-[var(--color-hairline)]">
                <span className="text-[0.75rem] font-semibold tabular-nums text-[var(--color-ink-secondary)]">
                  {activeMode ? 'Đang làm' : formatWallClockVietnamese(clamped)}
                </span>
                <button
                  type="button"
                  data-testid={testId ? `${testId}-pick-active` : 'combined-time-pick-active'}
                  onClick={handlePickActive}
                  className={`h-7 px-2.5 rounded-[7px] text-[0.75rem] font-semibold il-transition cursor-pointer ${
                    activeMode
                      ? 'bg-[var(--color-active)] text-white'
                      : 'border border-[var(--color-border)] bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] hover:text-[var(--color-active)] hover:border-[var(--color-active)]/40'
                  }`}
                >
                  Đang làm
                </button>
              </div>
            )}

            <div className="grid grid-cols-[1.65fr_1px_1fr] gap-2 items-start">
              {/* Left: All 24 Hours (4x6 grid — zero scrolling for 00h -> 23h!) */}
              <div className="space-y-1">
                <p className="text-[0.6875rem] font-semibold text-[var(--color-ink-muted)] px-0.5">Giờ</p>
                <div className="grid grid-cols-4 gap-1">
                  {HOURS.map((h) => {
                    const selected = !activeMode && selectedHour === h;
                    return (
                      <button
                        key={h}
                        type="button"
                        data-testid={testId ? `${testId}-hour-${h}` : `combined-time-hour-${h}`}
                        aria-pressed={selected}
                        onClick={() => handlePickHour(h)}
                        className={`h-7 rounded-[6px] text-[0.75rem] font-semibold tabular-nums il-transition cursor-pointer ${
                          selected
                            ? 'il-btn-primary'
                            : 'bg-[var(--color-surface-muted)] text-[var(--color-ink-primary)] hover:bg-[var(--color-primary-soft)] hover:text-[var(--color-primary-text)]'
                        }`}
                      >
                        {String(h).padStart(2, '0')}
                      </button>
                    );
                  })}
                </div>
              </div>

              <div className="self-stretch bg-[var(--color-hairline)]" aria-hidden="true" />

              {/* Right: All 12 Five-Minute Increments (2x6 grid — zero scrolling!) */}
              <div className="space-y-1">
                <p className="text-[0.6875rem] font-semibold text-[var(--color-ink-muted)] px-0.5">Phút</p>
                <div className="grid grid-cols-2 gap-1">
                  {minuteChoices.map((m) => {
                    const selected = !activeMode && selectedMin === m;
                    return (
                      <button
                        key={m}
                        type="button"
                        data-testid={testId ? `${testId}-min-${m}` : `combined-time-min-${m}`}
                        aria-pressed={selected}
                        onClick={() => handlePickMinute(m)}
                        className={`h-7 rounded-[6px] text-[0.75rem] font-semibold tabular-nums il-transition cursor-pointer ${
                          selected
                            ? 'il-btn-primary'
                            : 'bg-[var(--color-surface-muted)] text-[var(--color-ink-primary)] hover:bg-[var(--color-primary-soft)] hover:text-[var(--color-primary-text)]'
                        }`}
                      >
                        {String(m).padStart(2, '0')}
                      </button>
                    );
                  })}
                </div>
              </div>
            </div>
          </div>,
          document.body
        )
      : null;

  return (
    <>
      <button
        ref={triggerRef}
        type="button"
        data-testid={testId}
        aria-label={`${ariaLabel}: ${displayText}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        onClick={() => setOpen((v) => !v)}
        className={`inline-flex items-center justify-center border font-semibold tabular-nums whitespace-nowrap shrink-0 il-transition cursor-pointer focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] ${sizeClass} ${pillToneClass} ${
          open ? 'ring-2 ring-[var(--color-primary)]' : ''
        }`}
      >
        {displayText}
      </button>
      {popoverNode}
    </>
  );
};

interface TimePickerControlProps {
  label: string;
  value: number | null; // null represents "Đang làm" when allowActive is true
  onChange: (minute: number | null) => void;
  allowActive?: boolean;
  /** Non-visible initial concrete minute fallback when switching from `Đang làm`. */
  defaultConcreteMinute?: number | null;
  isInvalid?: boolean;
  testId?: string;
}

/**
 * Compact labeled single-row wrapper around `CombinedTimePicker` for shared hours and standalone modals
 * (`Giờ vào chung`, `Giờ ra chung`, `Giờ vào`, `Giờ ra`).
 */
export const TimePickerControl: React.FC<TimePickerControlProps> = ({
  label,
  value,
  onChange,
  allowActive = false,
  defaultConcreteMinute = null,
  isInvalid = false,
  testId
}) => {
  return (
    <div className="flex items-center justify-between gap-2 min-h-9 min-w-0">
      <span className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)] whitespace-nowrap shrink-0">
        {label}
      </span>
      <CombinedTimePicker
        ariaLabel={label}
        value={value}
        onChange={onChange}
        allowActive={allowActive}
        defaultConcreteMinute={defaultConcreteMinute}
        isInvalid={isInvalid}
        size="md"
        testId={testId}
      />
    </div>
  );
};
