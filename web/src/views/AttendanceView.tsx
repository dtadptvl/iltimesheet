import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Camera,
  ChevronLeft,
  ChevronRight,
  Pencil,
  Plus,
  Search,
  Square,
  Users,
  Zap
} from 'lucide-react';
import type { AppDataset, AttendanceSession, SyncOperationGroup, SyncPushOperation, Worker, WorkerDayBaseline } from '../core/types';
import {
  compareWorkers,
  matchesSearch,
  workerDisplayName,
  workerSearchableText
} from '../core/vietnamese';
import {
  addDaysISO,
  displayDDMMYYYY,
  formatClockVietnamese,
  formatDurationShortVietnamese,
  formatLiveElapsed,
  formatSessionRangeVietnamese,
  formatVND,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import {
  computeLiveDailyEstimate,
  dailySiteSummaryForWorker,
  dailySummaryForWorker,
  ruleForDate,
  sessionCompletedMinutes
} from '../core/payroll';
import { canonicalLegacyDefaultSiteId, sessionMatchesSite } from '../core/operations';
import {
  BulkCheckInModal,
  BulkCheckoutModal,
  CheckInModal,
  CheckoutModal,
  DayDetailModal,
  QuickAddSessionModal
} from '../components/AttendanceModals';

interface AttendanceViewProps {
  dataset: AppDataset;
  selectedDate: string;
  selectedSiteId: string | null;
  onChangeDate: (iso: string) => void;
  onCommit: (
    ops: SyncPushOperation[],
    toastMessage?: string,
    options?: { workerDayBaseline?: WorkerDayBaseline; groups?: SyncOperationGroup[] }
  ) => Promise<boolean>;
}

type StatusFilter = 'all' | 'active' | 'completed' | 'incomplete';

/**
 * Casio LCD-style 500 ms binary blinking span synchronized to the UTC 1-second grid via negative CSS animationDelay.
 * Zero JS interval ticks, zero fading/easing/layout shift, respects prefers-reduced-motion.
 */
const CasioBlinkSpan: React.FC<{ className?: string; children: React.ReactNode }> = ({ className = '', children }) => {
  const delayRef = useRef<string | null>(null);
  if (delayRef.current === null) {
    delayRef.current = `-${Date.now() % 1000}ms`;
  }
  return (
    <span className={`animate-casio-blink ${className}`} style={{ animationDelay: delayRef.current }}>
      {children}
    </span>
  );
};

export const AttendanceView: React.FC<AttendanceViewProps> = ({
  dataset,
  selectedDate,
  selectedSiteId,
  onChangeDate,
  onCommit
}) => {
  const today = todayVN();
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState<StatusFilter>('all');

  const [showCheckIn, setShowCheckIn] = useState(false);
  const [showBulkIn, setShowBulkIn] = useState(false);
  const [showBulkOut, setShowBulkOut] = useState(false);
  const [quickAddWorker, setQuickAddWorker] = useState<Worker | null>(null);
  const [checkoutTarget, setCheckoutTarget] = useState<{ worker: Worker; session: AttendanceSession } | null>(null);
  const [detailWorker, setDetailWorker] = useState<Worker | null>(null);
  const [liveNow, setLiveNow] = useState<Date>(() => new Date());

  // Local-only 1-minute timer + foreground resume refresh (zero API/DB/sync calls)
  useEffect(() => {
    const tick = () => setLiveNow(new Date());
    const id = window.setInterval(tick, 60_000);
    const onVis = () => {
      if (document.visibilityState === 'visible') tick();
    };
    document.addEventListener('visibilitychange', onVis);
    return () => {
      window.clearInterval(id);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, []);

  const dayRule = useMemo(
    () => ruleForDate(selectedDate, dataset.payrollRules),
    [selectedDate, dataset.payrollRules]
  );

  const eqById = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);
  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const dayRows = useMemo(() => {
    const allDaySessions = dataset.sessions.filter((s) => !s.deletedAt && s.workDate === selectedDate);
    const scopedSessions = selectedSiteId
      ? allDaySessions.filter((s) => sessionMatchesSite(s, selectedSiteId, legacyDefaultSiteId))
      : allDaySessions;
    const workerIds = new Set(scopedSessions.map((s) => s.workerId));
    const workers = dataset.workers.filter((w) => workerIds.has(w.id)).sort(compareWorkers);

    return workers
      .map((worker) => {
        const summary = selectedSiteId
          ? dailySiteSummaryForWorker(worker.id, selectedDate, selectedSiteId, legacyDefaultSiteId, allDaySessions, dataset.payrollRules)
          : dailySummaryForWorker(worker.id, selectedDate, allDaySessions, dataset.payrollRules);
        const activeSession = summary.sessions.find((s) => s.state === 'active') || null;
        return { worker, summary, activeSession };
      })
      .filter((row) => {
        if (row.summary.sessions.length === 0) return false;
        if (search.trim() && !matchesSearch(search, workerSearchableText(row.worker))) return false;
        return true;
      });
  }, [dataset, selectedDate, selectedSiteId, legacyDefaultSiteId, search]);

  const counts = useMemo(() => {
    let active = 0;
    let completed = 0;
    let incomplete = 0;
    let totalMinutes = 0;
    let totalWage = 0;
    for (const r of dayRows) {
      if (r.summary.status === 'active') active++;
      else if (r.summary.status === 'completed') completed++;
      else if (r.summary.status === 'incomplete') incomplete++;
      totalMinutes += r.summary.totalCompletedMinutes;
      totalWage += r.summary.dailyWageVND;
    }
    return { total: dayRows.length, active, completed, incomplete, totalMinutes, totalWage };
  }, [dayRows]);

  const visibleRows = useMemo(() => {
    if (statusFilter === 'all') return dayRows;
    return dayRows.filter((r) => r.summary.status === statusFilter);
  }, [dayRows, statusFilter]);

  const renderStatusDot = (status: 'active' | 'completed' | 'incomplete' | 'empty') => {
    if (status === 'active') {
      return <span className="w-2 h-2 rounded-full bg-emerald-500 shrink-0 mt-1.5" title="Đang làm" aria-label="Đang làm" />;
    }
    if (status === 'completed') {
      return <span className="w-2 h-2 rounded-full bg-blue-600 shrink-0 mt-1.5" title="Hoàn tất" aria-label="Hoàn tất" />;
    }
    if (status === 'incomplete') {
      return <span className="w-2 h-2 rounded-full bg-amber-500 shrink-0 mt-1.5" title="Chưa chốt giờ" aria-label="Chưa chốt giờ" />;
    }
    return <span className="w-2 h-2 rounded-full bg-slate-400 shrink-0 mt-1.5" title="Chưa có phiên" aria-label="Chưa có phiên" />;
  };

  return (
    <div className="space-y-4 pb-36 md:pb-6">
      {/* Top Toolbar: Date Nav + Primary Actions */}
      <div className="flex flex-col lg:flex-row lg:items-center justify-between gap-3 bg-white dark:bg-slate-900 p-3.5 rounded-2xl border border-slate-200 dark:border-slate-800 shadow-xs">
        <div className="flex items-center gap-2 flex-wrap">
          <div className="inline-flex items-center rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 p-0.5">
            <button
              type="button"
              onClick={() => onChangeDate(addDaysISO(selectedDate, -1))}
              aria-label="Ngày trước"
              className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg hover:bg-white dark:hover:bg-slate-800 cursor-pointer"
            >
              <ChevronLeft className="w-4 h-4" />
            </button>
            <input
              type="date"
              max={today}
              value={selectedDate}
              onChange={(e) => e.target.value && onChangeDate(e.target.value)}
              aria-label="Chọn ngày chấm công"
              className="bg-transparent px-2 py-1.5 text-sm font-semibold tabular-nums text-slate-900 dark:text-slate-100 focus:outline-none"
            />
            <button
              type="button"
              disabled={selectedDate >= today}
              onClick={() => onChangeDate(addDaysISO(selectedDate, 1))}
              aria-label="Ngày sau"
              className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg hover:bg-white dark:hover:bg-slate-800 disabled:opacity-30 cursor-pointer"
            >
              <ChevronRight className="w-4 h-4" />
            </button>
          </div>
          {selectedDate !== today && (
            <button
              type="button"
              onClick={() => onChangeDate(today)}
              className="min-h-10 px-3 rounded-xl bg-blue-50 text-blue-700 dark:bg-blue-950/60 dark:text-blue-300 text-xs font-semibold hover:bg-blue-100 cursor-pointer"
            >
              Hôm nay
            </button>
          )}
          <span className="text-xs font-medium text-slate-500 hidden sm:inline">
            {weekdayVietnamese(selectedDate)}, {displayDDMMYYYY(selectedDate)}
          </span>
        </div>

        {/* Desktop primary actions */}
        <div className="hidden md:flex items-center gap-2 flex-wrap">
          <button
            type="button"
            onClick={() => setShowBulkIn(true)}
            className="min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-900 hover:bg-slate-50 dark:hover:bg-slate-800 text-xs font-semibold inline-flex items-center gap-1.5 cursor-pointer"
          >
            <Users className="w-4 h-4 text-blue-600" />
            Vào hàng loạt
          </button>
          {counts.active > 0 && (
            <button
              type="button"
              onClick={() => setShowBulkOut(true)}
              className="min-h-10 px-3 rounded-xl border border-red-200 dark:border-red-900 bg-red-50 dark:bg-red-950/40 hover:bg-red-100 text-red-700 dark:text-red-300 text-xs font-semibold inline-flex items-center gap-1.5 cursor-pointer"
            >
              <Square className="w-3.5 h-3.5 fill-current" />
              Ra hàng loạt ({counts.active})
            </button>
          )}
          <button
            type="button"
            onClick={() => setShowCheckIn(true)}
            className="min-h-10 px-4 rounded-xl bg-blue-600 hover:bg-blue-700 text-white text-xs font-semibold inline-flex items-center gap-1.5 shadow-xs cursor-pointer"
          >
            <Plus className="w-4 h-4" />
            Vào ca
          </button>
        </div>
      </div>

      {/* Compact Summary Strip */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-2.5">
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Nhân công trong ngày</p>
          <p className="text-lg font-bold tabular-nums text-slate-900 dark:text-slate-100">{counts.total}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Đang làm / Hoàn tất</p>
          <p className="text-lg font-bold tabular-nums">
            <span className="text-emerald-600 dark:text-emerald-400">{counts.active}</span>
            <span className="text-slate-400 mx-1">/</span>
            <span className="text-blue-600 dark:text-blue-400">{counts.completed}</span>
          </p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng giờ đã chốt</p>
          <p className="text-lg font-bold tabular-nums text-slate-900 dark:text-slate-100">
            {formatDurationShortVietnamese(counts.totalMinutes)}
          </p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng tiền công ngày</p>
          <p className="text-lg font-bold tabular-nums text-blue-600 dark:text-blue-400">{formatVND(counts.totalWage)}</p>
        </div>
      </div>

      {/* Search + Filters */}
      <div className="flex flex-col sm:flex-row gap-2.5 items-stretch sm:items-center justify-between">
        <div className="relative flex-1 max-w-sm">
          <Search className="w-4 h-4 text-slate-400 absolute left-3 top-1/2 -translate-y-1/2" />
          <input
            type="text"
            placeholder="Tìm tên, năm sinh hoặc CCCD..."
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full min-h-10 pl-9 pr-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 text-sm"
          />
        </div>

        <div className="flex items-center gap-1.5 overflow-x-auto pb-0.5">
          {(
            [
              ['all', `Tất cả (${counts.total})`],
              ['active', `Đang làm (${counts.active})`],
              ['completed', `Hoàn tất (${counts.completed})`],
              ['incomplete', `Chưa chốt (${counts.incomplete})`]
            ] as const
          ).map(([key, label]) => (
            <button
              key={key}
              type="button"
              onClick={() => setStatusFilter(key)}
              className={`min-h-9 px-3 rounded-full text-xs font-semibold whitespace-nowrap transition-colors cursor-pointer ${
                statusFilter === key
                  ? 'bg-blue-600 text-white'
                  : 'bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-800 text-slate-600 dark:text-slate-300 hover:bg-slate-100 dark:hover:bg-slate-800'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {/* Empty State */}
      {visibleRows.length === 0 ? (
        <div className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-8 text-center space-y-2">
          <p className="text-sm font-semibold text-slate-800 dark:text-slate-200">Chưa có dữ liệu chấm công</p>
          <p className="text-xs text-slate-500">Nhấn Vào ca để bắt đầu ghi nhận chấm công ngày {displayDDMMYYYY(selectedDate)}.</p>
        </div>
      ) : (
        <>
          {/* DESKTOP: Compact Table (Site scope established at app level; Site shown in DayDetailModal) */}
          <div className="hidden md:block bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 overflow-hidden shadow-xs">
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse">
                <thead>
                  <tr className="border-b border-slate-200 dark:border-slate-800 bg-slate-50/80 dark:bg-slate-950/60 text-[11px] font-semibold uppercase tracking-wider text-slate-500">
                    <th className="py-2.5 px-4">Nhân công</th>
                    <th className="py-2.5 px-3">Các phiên & Mã máy</th>
                    <th className="py-2.5 px-3 text-right">Tổng giờ</th>
                    <th className="py-2.5 px-3 text-right">Tiền công</th>
                    <th className="py-2.5 px-4 text-right">Thao tác</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 dark:divide-slate-800/80 text-sm">
                  {visibleRows.map(({ worker, summary, activeSession }) => {
                    const liveEst = computeLiveDailyEstimate(
                      summary.totalCompletedMinutes,
                      activeSession?.startMinute,
                      summary.workDate,
                      dayRule,
                      liveNow
                    );
                    const reachedEightHours = liveEst.reachedThreshold;
                    return (
                    <tr key={`${selectedDate}-${worker.id}`} className="hover:bg-slate-50/80 dark:hover:bg-slate-800/40">
                      <td className="py-2.5 px-4 font-semibold text-slate-900 dark:text-slate-100">
                        <div className="flex items-start gap-2">
                          {renderStatusDot(summary.status)}
                          <span>{workerDisplayName(worker)}</span>
                        </div>
                      </td>
                      <td className="py-2.5 px-3">
                        <div className="flex flex-col gap-1">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="flex items-center gap-2 text-xs tabular-nums">
                              {s.state === 'active' ? (
                                <span className="inline-flex items-center gap-1">
                                  <span className="font-medium text-slate-800 dark:text-slate-200">
                                    {formatClockVietnamese(s.startMinute ?? 0)}
                                  </span>
                                  <span className="text-slate-400 dark:text-slate-500">•</span>
                                  <CasioBlinkSpan className="font-semibold text-emerald-600 dark:text-emerald-400">
                                    {formatLiveElapsed(
                                      computeLiveDailyEstimate(0, s.startMinute, summary.workDate, dayRule, liveNow).activeElapsedMinutes
                                    )}
                                  </CasioBlinkSpan>
                                </span>
                              ) : s.state === 'completed' ? (
                                <span className="inline-flex items-center gap-1">
                                  <span className="font-medium text-slate-800 dark:text-slate-200">
                                    {formatSessionRangeVietnamese(s)}
                                  </span>
                                  <span className="text-slate-400 dark:text-slate-500">•</span>
                                  <span className="font-semibold text-[#C26A00] dark:text-amber-400">
                                    {formatLiveElapsed(sessionCompletedMinutes(s))}
                                  </span>
                                </span>
                              ) : (
                                <span className="font-medium text-amber-600 dark:text-amber-400">
                                  {formatSessionRangeVietnamese(s)}
                                </span>
                              )}
                              {s.equipmentId && eqById.get(s.equipmentId) ? (
                                <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded bg-blue-50 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 font-semibold text-[11px]">
                                  <Camera className="w-3 h-3" />
                                  {eqById.get(s.equipmentId)}
                                </span>
                              ) : (
                                <span className="px-1.5 py-0.5 rounded bg-amber-50 dark:bg-amber-950/50 text-amber-700 dark:text-amber-300 text-[11px]">
                                  Thiếu máy
                                </span>
                              )}
                            </div>
                          ))}
                        </div>
                      </td>
                      <td className="py-2.5 px-3 text-right font-semibold tabular-nums text-slate-900 dark:text-slate-100">
                        <div className="inline-flex items-center justify-end gap-1">
                          {activeSession ? (
                            <CasioBlinkSpan className="text-emerald-600 dark:text-emerald-400">
                              {formatLiveElapsed(liveEst.cumulativeMinutes)}
                            </CasioBlinkSpan>
                          ) : (
                            <span>{formatDurationShortVietnamese(summary.totalCompletedMinutes)}</span>
                          )}
                          {reachedEightHours && (
                            <Zap className="w-3.5 h-3.5 text-amber-500 fill-amber-500 shrink-0" aria-label="Đã đạt 8 giờ" />
                          )}
                        </div>
                      </td>
                      <td className="py-2.5 px-3 text-right font-semibold tabular-nums text-blue-600 dark:text-blue-400">
                        {activeSession ? (
                          liveEst.estimatedWageVND > 0 ? (
                            <span aria-label={`Ước tính ${formatVND(liveEst.estimatedWageVND)}`}>
                              <span>~</span>
                              <CasioBlinkSpan>{formatVND(liveEst.estimatedWageVND)}</CasioBlinkSpan>
                            </span>
                          ) : (
                            '—'
                          )
                        ) : summary.dailyWageVND > 0 ? (
                          formatVND(summary.dailyWageVND)
                        ) : (
                          '—'
                        )}
                      </td>
                      <td className="py-2.5 px-4">
                        <div className="flex items-center justify-end gap-1.5">
                          {activeSession ? (
                            <button
                              type="button"
                              onClick={() => setCheckoutTarget({ worker, session: activeSession })}
                              title="Trả máy & kết thúc phiên"
                              aria-label={`Trả máy và ra ca cho ${worker.fullName}`}
                              className="w-9 h-9 rounded-lg bg-red-600 hover:bg-red-700 text-white inline-flex items-center justify-center cursor-pointer"
                            >
                              <Square className="w-3.5 h-3.5 fill-current" />
                            </button>
                          ) : (
                            <button
                              type="button"
                              onClick={() => setQuickAddWorker(worker)}
                              title="Vào lại / thêm phiên mới"
                              aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                              className="w-9 h-9 rounded-lg bg-blue-50 hover:bg-blue-100 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 inline-flex items-center justify-center cursor-pointer"
                            >
                              <Plus className="w-4 h-4" />
                            </button>
                          )}
                          <button
                            type="button"
                            onClick={() => setDetailWorker(worker)}
                            title="Chi tiết & sửa chấm công"
                            aria-label={`Sửa chấm công của ${worker.fullName}`}
                            className="w-9 h-9 rounded-lg bg-slate-100 hover:bg-slate-200 dark:bg-slate-800 dark:hover:bg-slate-700 text-slate-700 dark:text-slate-200 inline-flex items-center justify-center cursor-pointer"
                          >
                            <Pencil className="w-4 h-4" />
                          </button>
                        </div>
                      </td>
                    </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </div>

          {/* SMARTPHONE: Adaptive Compact Daily Cards (1-session horizontal actions, multi-session vertical actions, live timer, 8h lightning) */}
          <div className="md:hidden space-y-2">
            {visibleRows.map(({ worker, summary, activeSession }) => {
              const isSingleSession = summary.sessions.length <= 1;
              const liveEst = computeLiveDailyEstimate(
                summary.totalCompletedMinutes,
                activeSession?.startMinute,
                summary.workDate,
                dayRule,
                liveNow
              );
              const reachedEightHours = liveEst.reachedThreshold;
              const showDurationInTotals = summary.totalCompletedMinutes > 0 || summary.sessions.length > 1;
              return (
              <div
                key={`${selectedDate}-${worker.id}`}
                className={`bg-white dark:bg-slate-900 rounded-2xl border p-2.5 shadow-xs flex ${isSingleSession ? 'items-center' : 'items-start'} justify-between gap-2 ${
                  summary.status === 'active'
                    ? 'border-emerald-300/70 dark:border-emerald-800/70'
                    : summary.status === 'incomplete'
                      ? 'border-amber-300/70 dark:border-amber-800/70'
                      : 'border-slate-200 dark:border-slate-800'
                }`}
              >
                {/* Left column: status dot + wrapping identity, compact sessions + camera, clear totals */}
                <div className="min-w-0 flex-1 space-y-1">
                  <div className="flex items-start gap-2">
                    {renderStatusDot(summary.status)}
                    <p className="text-[14px] font-bold text-slate-900 dark:text-slate-100 leading-snug break-words">
                      {workerDisplayName(worker)}
                    </p>
                  </div>

                  <div className="pl-4 space-y-0.5">
                    {summary.sessions.map((s) => (
                      <div key={s.id} className="flex items-center gap-2 text-xs tabular-nums flex-wrap">
                        {s.state === 'active' ? (
                          <span className="inline-flex items-center gap-1">
                            <span className="font-medium text-slate-800 dark:text-slate-200">
                              {formatClockVietnamese(s.startMinute ?? 0)}
                            </span>
                            <span className="text-slate-400 dark:text-slate-500">•</span>
                            <CasioBlinkSpan className="font-semibold text-emerald-600 dark:text-emerald-400">
                              {formatLiveElapsed(
                                computeLiveDailyEstimate(0, s.startMinute, summary.workDate, dayRule, liveNow).activeElapsedMinutes
                              )}
                            </CasioBlinkSpan>
                          </span>
                        ) : s.state === 'completed' ? (
                          <span className="inline-flex items-center gap-1">
                            <span className="font-medium text-slate-800 dark:text-slate-200">
                              {formatSessionRangeVietnamese(s)}
                            </span>
                            <span className="text-slate-400 dark:text-slate-500">•</span>
                            <span className="font-semibold text-[#C26A00] dark:text-amber-400">
                              {formatLiveElapsed(sessionCompletedMinutes(s))}
                            </span>
                          </span>
                        ) : (
                          <span className="font-medium text-amber-600 dark:text-amber-400">
                            {formatSessionRangeVietnamese(s)}
                          </span>
                        )}
                        {s.equipmentId && eqById.get(s.equipmentId) ? (
                          <span className="inline-flex items-center gap-1 text-blue-700 dark:text-blue-300 font-semibold">
                            <Camera className="w-3 h-3 shrink-0" />
                            {eqById.get(s.equipmentId)}
                          </span>
                        ) : (
                          <span className="text-amber-600 dark:text-amber-400 font-medium">Thiếu máy</span>
                        )}
                      </div>
                    ))}
                  </div>

                  {activeSession ? (
                    showDurationInTotals || liveEst.estimatedWageVND > 0 || reachedEightHours ? (
                      <div className="pl-4 pt-0.5 flex items-center gap-1.5 text-xs tabular-nums flex-wrap">
                        {showDurationInTotals && (
                          <>
                            <span className="font-semibold text-slate-600 dark:text-slate-400">Tổng</span>
                            <CasioBlinkSpan className="font-semibold text-emerald-600 dark:text-emerald-400">
                              {formatLiveElapsed(liveEst.cumulativeMinutes)}
                            </CasioBlinkSpan>
                          </>
                        )}
                        {reachedEightHours && (
                          <Zap className="w-3.5 h-3.5 text-amber-500 fill-amber-500 shrink-0" aria-label="Đã đạt 8 giờ" />
                        )}
                        {liveEst.estimatedWageVND > 0 && (
                          <>
                            {showDurationInTotals && <span className="text-slate-300 dark:text-slate-700">·</span>}
                            <span
                              className="font-bold text-blue-600 dark:text-blue-400"
                              aria-label={`Ước tính ${formatVND(liveEst.estimatedWageVND)}`}
                            >
                              <span>~</span>
                              <CasioBlinkSpan>{formatVND(liveEst.estimatedWageVND)}</CasioBlinkSpan>
                            </span>
                          </>
                        )}
                      </div>
                    ) : null
                  ) : (
                    <div className="pl-4 pt-0.5 flex items-center gap-1.5 text-xs tabular-nums flex-wrap">
                      <span className="font-semibold text-slate-600 dark:text-slate-400">
                        Tổng {formatDurationShortVietnamese(summary.totalCompletedMinutes)}
                      </span>
                      {reachedEightHours && (
                        <Zap className="w-3.5 h-3.5 text-amber-500 fill-amber-500 shrink-0" aria-label="Đã đạt 8 giờ" />
                      )}
                      {summary.dailyWageVND > 0 && (
                        <>
                          <span className="text-slate-300 dark:text-slate-700">·</span>
                          <span className="font-bold text-blue-600 dark:text-blue-400">
                            {formatVND(summary.dailyWageVND)}
                          </span>
                        </>
                      )}
                    </div>
                  )}
                </div>

                {/* Right column: adaptive compact actions (horizontal for 1-session, vertical for multi-session) */}
                <div className={`flex ${isSingleSession ? 'flex-row' : 'flex-col'} items-center gap-1.5 shrink-0`}>
                  {activeSession ? (
                    <button
                      type="button"
                      onClick={() => setCheckoutTarget({ worker, session: activeSession })}
                      aria-label={`Trả máy và ra ca cho ${worker.fullName}`}
                      className="min-h-11 min-w-11 rounded-xl bg-red-600 active:bg-red-700 text-white inline-flex items-center justify-center cursor-pointer"
                    >
                      <Square className="w-3.5 h-3.5 fill-current" />
                    </button>
                  ) : (
                    <button
                      type="button"
                      onClick={() => setQuickAddWorker(worker)}
                      aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                      className="min-h-11 min-w-11 rounded-xl bg-blue-50 active:bg-blue-100 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 inline-flex items-center justify-center cursor-pointer"
                    >
                      <Plus className="w-4 h-4" />
                    </button>
                  )}
                  <button
                    type="button"
                    onClick={() => setDetailWorker(worker)}
                    aria-label={`Sửa chấm công của ${worker.fullName}`}
                    className="min-h-11 min-w-11 rounded-xl bg-slate-100 active:bg-slate-200 dark:bg-slate-800 text-slate-700 dark:text-slate-200 inline-flex items-center justify-center cursor-pointer"
                  >
                    <Pencil className="w-3.5 h-3.5" />
                  </button>
                </div>
              </div>
              );
            })}
          </div>
        </>
      )}

      {/* Non-Overlapping Docked Mobile Action Bar (Sits cleanly above mobile bottom tab nav; zero card obstruction) */}
      <div className="md:hidden fixed inset-x-0 bottom-16 z-30 bg-white/95 dark:bg-slate-900/95 backdrop-blur border-t border-slate-200 dark:border-slate-800 px-3 py-2 flex items-center gap-2">
        <button
          type="button"
          onClick={() => setShowCheckIn(true)}
          aria-label="Vào ca"
          className="flex-1 min-h-11 px-3 rounded-xl bg-blue-600 active:bg-blue-700 text-white text-xs font-bold inline-flex items-center justify-center gap-1.5 cursor-pointer"
        >
          <Plus className="w-4 h-4" />
          Vào ca
        </button>
        <button
          type="button"
          onClick={() => setShowBulkIn(true)}
          aria-label="Vào hàng loạt"
          className="min-h-11 px-3 rounded-xl bg-blue-50 dark:bg-blue-950/60 border border-blue-200 dark:border-blue-900 text-blue-700 dark:text-blue-300 text-xs font-bold inline-flex items-center justify-center gap-1.5 cursor-pointer"
        >
          <Users className="w-4 h-4" />
          Vào loạt
        </button>
        <button
          type="button"
          disabled={counts.active === 0}
          onClick={() => setShowBulkOut(true)}
          aria-label="Ra hàng loạt"
          className="min-h-11 px-3 rounded-xl bg-red-50 dark:bg-red-950/50 border border-red-200 dark:border-red-900 text-red-700 dark:text-red-300 disabled:opacity-40 text-xs font-bold inline-flex items-center justify-center gap-1.5 tabular-nums cursor-pointer"
        >
          <Square className="w-3.5 h-3.5 fill-current" />
          Ra ({counts.active})
        </button>
      </div>

      {/* Modals */}
      {showCheckIn && (
        <CheckInModal
          open={showCheckIn}
          dataset={dataset}
          initialDate={selectedDate}
          selectedSiteId={selectedSiteId}
          onClose={() => setShowCheckIn(false)}
          onCommit={onCommit}
        />
      )}
      {showBulkIn && (
        <BulkCheckInModal
          open={showBulkIn}
          dataset={dataset}
          initialDate={selectedDate}
          selectedSiteId={selectedSiteId}
          onClose={() => setShowBulkIn(false)}
          onCommit={onCommit}
        />
      )}
      {showBulkOut && (
        <BulkCheckoutModal
          open={showBulkOut}
          dataset={dataset}
          workDate={selectedDate}
          selectedSiteId={selectedSiteId}
          onClose={() => setShowBulkOut(false)}
          onCommit={onCommit}
        />
      )}
      {quickAddWorker && (
        <QuickAddSessionModal
          open={Boolean(quickAddWorker)}
          dataset={dataset}
          worker={quickAddWorker}
          workDate={selectedDate}
          selectedSiteId={selectedSiteId}
          onClose={() => setQuickAddWorker(null)}
          onCommit={onCommit}
        />
      )}
      {checkoutTarget && (
        <CheckoutModal
          open={Boolean(checkoutTarget)}
          dataset={dataset}
          worker={checkoutTarget.worker}
          session={checkoutTarget.session}
          onClose={() => setCheckoutTarget(null)}
          onCommit={onCommit}
        />
      )}
      {detailWorker && (
        <DayDetailModal
          open={Boolean(detailWorker)}
          dataset={dataset}
          worker={detailWorker}
          workDate={selectedDate}
          onClose={() => setDetailWorker(null)}
          onCommit={onCommit}
        />
      )}
    </div>
  );
};
