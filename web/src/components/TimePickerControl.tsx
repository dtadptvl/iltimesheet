import React, { useState } from 'react';
import { Clock } from 'lucide-react';
import { formatClockColon } from '../core/time';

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
 * Compact two-column Hour (00–23) + Minute (00..55 or exact minute) selector
 * with optional "Đang làm", "Gợi ý", and "Hiện tại" shortcuts matching iOS Build 16/17.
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
  const isNonFive = value !== null && value % 5 !== 0;
  const [exactMode, setExactMode] = useState(isNonFive);

  const activeMode = allowActive && value === null;
  const currentMinute = value ?? quickSuggestedMinute ?? 7 * 60 + 30;
  const selectedHour = Math.floor(Math.max(0, Math.min(1439, currentMinute)) / 60);
  const selectedMin = Math.max(0, Math.min(1439, currentMinute)) % 60;
  const minuteOptions = exactMode || selectedMin % 5 !== 0 ? MINUTES_EXACT : MINUTES_FIVE;

  const setHour = (h: number) => {
    onChange(h * 60 + selectedMin);
  };

  const setMinute = (m: number) => {
    onChange(selectedHour * 60 + m);
  };

  return (
    <div className="space-y-1.5">
      <div className="flex items-center justify-between gap-2 flex-wrap">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300 flex items-center gap-1.5">
          <Clock className="w-3.5 h-3.5 text-blue-600 dark:text-blue-400" />
          <span>{label}</span>
        </label>
        <div className="flex items-center gap-1 flex-wrap">
          {allowActive && (
            <button
              type="button"
              onClick={() => onChange(null)}
              className={`px-2 py-1 rounded-md text-xs font-medium transition-colors cursor-pointer ${
                activeMode
                  ? 'bg-emerald-600 text-white'
                  : 'bg-slate-100 text-slate-700 hover:bg-slate-200 dark:bg-slate-800 dark:text-slate-300'
              }`}
            >
              Đang làm
            </button>
          )}
          {quickSuggestedMinute != null && (
            <button
              type="button"
              onClick={() => onChange(quickSuggestedMinute)}
              className={`px-2 py-1 rounded-md text-xs font-medium tabular-nums transition-colors cursor-pointer ${
                value === quickSuggestedMinute
                  ? 'bg-blue-600 text-white'
                  : 'bg-blue-50 text-blue-700 hover:bg-blue-100 dark:bg-blue-950/60 dark:text-blue-300'
              }`}
            >
              {suggestedLabel} {formatClockColon(quickSuggestedMinute)}
            </button>
          )}
          {quickCurrentMinute != null && quickCurrentMinute !== quickSuggestedMinute && (
            <button
              type="button"
              onClick={() => {
                if (quickCurrentMinute % 5 !== 0) setExactMode(true);
                onChange(quickCurrentMinute);
              }}
              className={`px-2 py-1 rounded-md text-xs font-medium tabular-nums transition-colors cursor-pointer ${
                value === quickCurrentMinute
                  ? 'bg-blue-600 text-white'
                  : 'bg-slate-100 text-slate-700 hover:bg-slate-200 dark:bg-slate-800 dark:text-slate-300'
              }`}
            >
              Hiện tại {formatClockColon(quickCurrentMinute)}
            </button>
          )}
        </div>
      </div>

      {activeMode ? (
        <div className="flex items-center justify-between gap-2 px-3 py-2.5 rounded-xl border border-emerald-200 dark:border-emerald-900 bg-emerald-50/70 dark:bg-emerald-950/40">
          <span className="text-sm font-semibold text-emerald-700 dark:text-emerald-300">Đang làm (chưa kết thúc)</span>
          <button
            type="button"
            onClick={() => onChange(quickSuggestedMinute ?? quickCurrentMinute ?? 17 * 60)}
            className="text-xs font-semibold text-blue-600 dark:text-blue-400 hover:underline cursor-pointer"
          >
            Chọn giờ ra
          </button>
        </div>
      ) : (
        <div className="flex items-center gap-2">
          <div className="grid grid-cols-2 gap-2 flex-1">
            <div className="relative">
              <select
                aria-label={`${label} - Giờ`}
                value={selectedHour}
                onChange={(e) => setHour(Number(e.target.value))}
                className="w-full min-h-11 px-3 py-2 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm font-semibold tabular-nums text-slate-900 dark:text-slate-100 focus:outline-none focus:ring-2 focus:ring-blue-500"
              >
                {HOURS.map((h) => (
                  <option key={h} value={h}>
                    {String(h).padStart(2, '0')} giờ
                  </option>
                ))}
              </select>
            </div>
            <div className="relative">
              <select
                aria-label={`${label} - Phút`}
                value={selectedMin}
                onChange={(e) => setMinute(Number(e.target.value))}
                className="w-full min-h-11 px-3 py-2 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm font-semibold tabular-nums text-slate-900 dark:text-slate-100 focus:outline-none focus:ring-2 focus:ring-blue-500"
              >
                {minuteOptions.map((m) => (
                  <option key={m} value={m}>
                    {String(m).padStart(2, '0')} phút
                  </option>
                ))}
              </select>
            </div>
          </div>
          <button
            type="button"
            onClick={() => setExactMode((v) => !v)}
            title="Bật/tắt chọn từng phút lẻ"
            className={`min-h-11 px-2.5 rounded-xl border text-xs font-medium shrink-0 transition-colors cursor-pointer ${
              exactMode
                ? 'border-blue-600 bg-blue-50 text-blue-700 dark:bg-blue-950/60 dark:text-blue-300'
                : 'border-slate-300 dark:border-slate-700 text-slate-600 dark:text-slate-400 hover:bg-slate-100 dark:hover:bg-slate-800'
            }`}
          >
            Phút lẻ
          </button>
        </div>
      )}
    </div>
  );
};
