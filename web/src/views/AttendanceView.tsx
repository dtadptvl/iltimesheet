import React, { useMemo, useState } from 'react';
import {
  Camera,
  ChevronLeft,
  ChevronRight,
  Pencil,
  Plus,
  Search,
  Square,
  Users
} from 'lucide-react';
import type { AppDataset, AttendanceSession, SyncOperationGroup, SyncPushOperation, Worker, WorkerDayBaseline } from '../core/types';
import {
  compareSites,
  compareWorkers,
  matchesSearch,
  workerDisplayName,
  workerSearchableText
} from '../core/vietnamese';
import {
  addDaysISO,
  displayDDMMYYYY,
  formatDurationShortVietnamese,
  formatSessionRangeVietnamese,
  formatVND,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import { dailySummaryForWorker } from '../core/payroll';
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
  onChangeDate: (iso: string) => void;
  onCommit: (
    ops: SyncPushOperation[],
    toastMessage?: string,
    options?: { workerDayBaseline?: WorkerDayBaseline; groups?: SyncOperationGroup[] }
  ) => Promise<boolean>;
}

type StatusFilter = 'all' | 'active' | 'completed' | 'incomplete';

export const AttendanceView: React.FC<AttendanceViewProps> = ({
  dataset,
  selectedDate,
  onChangeDate,
  onCommit
}) => {
  const today = todayVN();
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState<StatusFilter>('all');
  const [siteFilter, setSiteFilter] = useState<string>('');

  const [showCheckIn, setShowCheckIn] = useState(false);
  const [showBulkIn, setShowBulkIn] = useState(false);
  const [showBulkOut, setShowBulkOut] = useState(false);
  const [quickAddWorker, setQuickAddWorker] = useState<Worker | null>(null);
  const [checkoutTarget, setCheckoutTarget] = useState<{ worker: Worker; session: AttendanceSession } | null>(null);
  const [detailWorker, setDetailWorker] = useState<Worker | null>(null);

  const eqById = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);
  const siteById = useMemo(() => new Map(dataset.sites.map((s) => [s.id, s.name])), [dataset.sites]);
  const activeSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

  const dayRows = useMemo(() => {
    const daySessions = dataset.sessions.filter((s) => !s.deletedAt && s.workDate === selectedDate);
    const workerIds = new Set(daySessions.map((s) => s.workerId));
    const workers = dataset.workers.filter((w) => workerIds.has(w.id)).sort(compareWorkers);

    return workers
      .map((worker) => {
        const summary = dailySummaryForWorker(worker.id, selectedDate, daySessions, dataset.payrollRules);
        const activeSession = summary.sessions.find((s) => s.state === 'active') || null;
        const siteNames = Array.from(
          new Set(summary.sessions.map((s) => (s.siteId ? siteById.get(s.siteId) : null)).filter(Boolean) as string[])
        );
        return { worker, summary, activeSession, siteNames };
      })
      .filter((row) => {
        if (siteFilter && !row.summary.sessions.some((s) => s.siteId === siteFilter)) return false;
        if (search.trim() && !matchesSearch(search, workerSearchableText(row.worker))) return false;
        return true;
      });
  }, [dataset, selectedDate, siteFilter, search, siteById]);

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

  const renderStatusPill = (status: 'active' | 'completed' | 'incomplete' | 'empty') => {
    if (status === 'active') {
      return (
        <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full text-xs font-semibold bg-emerald-100 text-emerald-800 dark:bg-emerald-950/70 dark:text-emerald-300 whitespace-nowrap">
          <span className="w-1.5 h-1.5 rounded-full bg-emerald-500" />
          Đang làm
        </span>
      );
    }
    if (status === 'completed') {
      return (
        <span className="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-semibold bg-blue-100 text-blue-800 dark:bg-blue-950/70 dark:text-blue-300 whitespace-nowrap">
          Hoàn tất
        </span>
      );
    }
    return (
      <span className="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-semibold bg-amber-100 text-amber-800 dark:bg-amber-950/70 dark:text-amber-300 whitespace-nowrap">
        Chưa chốt giờ
      </span>
    );
  };

  return (
    <div className="space-y-4 pb-24 md:pb-6">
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
        <div className="flex items-center gap-2 flex-1">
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
          <select
            value={siteFilter}
            onChange={(e) => setSiteFilter(e.target.value)}
            aria-label="Lọc theo Site"
            className="min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 text-xs font-medium"
          >
            <option value="">Tất cả Site</option>
            {activeSites.map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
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
          {/* DESKTOP: Compact Table */}
          <div className="hidden md:block bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 overflow-hidden shadow-xs">
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse">
                <thead>
                  <tr className="border-b border-slate-200 dark:border-slate-800 bg-slate-50/80 dark:bg-slate-950/60 text-[11px] font-semibold uppercase tracking-wider text-slate-500">
                    <th className="py-2.5 px-4">Nhân công</th>
                    <th className="py-2.5 px-3">Trạng thái</th>
                    <th className="py-2.5 px-3">Các phiên & Mã máy</th>
                    <th className="py-2.5 px-3">Site</th>
                    <th className="py-2.5 px-3 text-right">Tổng giờ</th>
                    <th className="py-2.5 px-3 text-right">Tiền công</th>
                    <th className="py-2.5 px-4 text-right">Thao tác</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 dark:divide-slate-800/80 text-sm">
                  {visibleRows.map(({ worker, summary, activeSession, siteNames }) => (
                    <tr key={`${selectedDate}-${worker.id}`} className="hover:bg-slate-50/80 dark:hover:bg-slate-800/40">
                      <td className="py-2.5 px-4 font-semibold text-slate-900 dark:text-slate-100">
                        {workerDisplayName(worker)}
                      </td>
                      <td className="py-2.5 px-3">{renderStatusPill(summary.status)}</td>
                      <td className="py-2.5 px-3">
                        <div className="flex flex-col gap-1">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="flex items-center gap-1.5 text-xs tabular-nums">
                              <span className="font-medium text-slate-800 dark:text-slate-200">
                                {formatSessionRangeVietnamese(s)}
                              </span>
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
                      <td className="py-2.5 px-3 text-xs text-slate-600 dark:text-slate-400">
                        {siteNames.join(', ') || '—'}
                      </td>
                      <td className="py-2.5 px-3 text-right font-semibold tabular-nums text-slate-900 dark:text-slate-100">
                        {formatDurationShortVietnamese(summary.totalCompletedMinutes)}
                      </td>
                      <td className="py-2.5 px-3 text-right font-semibold tabular-nums text-blue-600 dark:text-blue-400">
                        {formatVND(summary.dailyWageVND)}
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
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          {/* SMARTPHONE: Compact Worker Cards (matching iOS Build 16 layout!) */}
          <div className="md:hidden space-y-2.5">
            {visibleRows.map(({ worker, summary, activeSession, siteNames }) => (
              <div
                key={`${selectedDate}-${worker.id}`}
                className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 space-y-2.5 shadow-xs"
              >
                {/* Dedicated full-width wrapping name row — never truncated */}
                <p className="text-[15px] font-bold text-slate-900 dark:text-slate-100 leading-snug break-words">
                  {workerDisplayName(worker)}
                </p>

                {/* Status + Site row below identity */}
                <div className="flex items-center gap-2 flex-wrap">
                  {renderStatusPill(summary.status)}
                  {siteNames.length > 0 && (
                    <span className="text-xs text-slate-500 dark:text-slate-400">{siteNames.join(', ')}</span>
                  )}
                </div>

                {/* Chronological intervals with per-session equipment */}
                <div className="space-y-1">
                  {summary.sessions.map((s) => (
                    <div key={s.id} className="flex items-center justify-between gap-2 text-xs tabular-nums">
                      <span className="font-semibold text-slate-800 dark:text-slate-200">
                        {formatSessionRangeVietnamese(s)}
                      </span>
                      {s.equipmentId && eqById.get(s.equipmentId) ? (
                        <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-blue-50 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 font-semibold">
                          <Camera className="w-3 h-3" />
                          {eqById.get(s.equipmentId)}
                        </span>
                      ) : (
                        <span className="px-2 py-0.5 rounded-full bg-amber-50 dark:bg-amber-950/50 text-amber-700 dark:text-amber-300">
                          Thiếu mã máy
                        </span>
                      )}
                    </div>
                  ))}
                </div>

                {/* Footer: Totals + 44px touch-target action buttons */}
                <div className="pt-2 border-t border-slate-100 dark:border-slate-800 flex items-center justify-between gap-2">
                  <div className="tabular-nums">
                    <span className="text-xs text-slate-500">Tổng: </span>
                    <span className="text-sm font-bold text-slate-900 dark:text-slate-100">
                      {formatDurationShortVietnamese(summary.totalCompletedMinutes)}
                    </span>
                    <span className="text-slate-300 dark:text-slate-700 mx-1.5">·</span>
                    <span className="text-sm font-bold text-blue-600 dark:text-blue-400">
                      {formatVND(summary.dailyWageVND)}
                    </span>
                  </div>
                  <div className="flex items-center gap-1.5 shrink-0">
                    {activeSession ? (
                      <button
                        type="button"
                        onClick={() => setCheckoutTarget({ worker, session: activeSession })}
                        aria-label={`Trả máy và ra ca cho ${worker.fullName}`}
                        className="min-h-11 min-w-11 rounded-xl bg-red-600 active:bg-red-700 text-white inline-flex items-center justify-center cursor-pointer"
                      >
                        <Square className="w-4 h-4 fill-current" />
                      </button>
                    ) : (
                      <button
                        type="button"
                        onClick={() => setQuickAddWorker(worker)}
                        aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                        className="min-h-11 min-w-11 rounded-xl bg-blue-50 active:bg-blue-100 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 inline-flex items-center justify-center cursor-pointer"
                      >
                        <Plus className="w-5 h-5" />
                      </button>
                    )}
                    <button
                      type="button"
                      onClick={() => setDetailWorker(worker)}
                      aria-label={`Sửa chấm công của ${worker.fullName}`}
                      className="min-h-11 min-w-11 rounded-xl bg-slate-100 active:bg-slate-200 dark:bg-slate-800 text-slate-700 dark:text-slate-200 inline-flex items-center justify-center cursor-pointer"
                    >
                      <Pencil className="w-4 h-4" />
                    </button>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </>
      )}

      {/* Mobile Floating Actions (Bottom-right above bottom nav) */}
      <div className="md:hidden fixed right-4 bottom-20 z-30 flex flex-col items-end gap-2">
        {counts.active > 0 && (
          <button
            type="button"
            onClick={() => setShowBulkOut(true)}
            aria-label="Ra hàng loạt"
            className="min-h-11 px-3.5 rounded-full bg-red-600 text-white text-xs font-semibold shadow-lg inline-flex items-center gap-1.5 cursor-pointer"
          >
            <Square className="w-3.5 h-3.5 fill-current" />
            Ra ({counts.active})
          </button>
        )}
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={() => setShowBulkIn(true)}
            aria-label="Vào hàng loạt"
            className="w-12 h-12 rounded-full bg-white dark:bg-slate-800 border border-slate-200 dark:border-slate-700 text-slate-800 dark:text-slate-100 shadow-lg inline-flex items-center justify-center cursor-pointer"
          >
            <Users className="w-5 h-5" />
          </button>
          <button
            type="button"
            onClick={() => setShowCheckIn(true)}
            aria-label="Vào ca"
            className="w-14 h-14 rounded-full bg-blue-600 active:bg-blue-700 text-white shadow-xl inline-flex items-center justify-center cursor-pointer"
          >
            <Plus className="w-7 h-7" />
          </button>
        </div>
      </div>

      {/* Modals */}
      {showCheckIn && (
        <CheckInModal
          open={showCheckIn}
          dataset={dataset}
          initialDate={selectedDate}
          onClose={() => setShowCheckIn(false)}
          onCommit={onCommit}
        />
      )}
      {showBulkIn && (
        <BulkCheckInModal
          open={showBulkIn}
          dataset={dataset}
          initialDate={selectedDate}
          onClose={() => setShowBulkIn(false)}
          onCommit={onCommit}
        />
      )}
      {showBulkOut && (
        <BulkCheckoutModal
          open={showBulkOut}
          dataset={dataset}
          workDate={selectedDate}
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
