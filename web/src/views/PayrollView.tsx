import React, { useMemo, useState } from 'react';
import { ChevronLeft, ChevronRight, CreditCard, Search, XCircle } from 'lucide-react';
import type { AppDataset, SyncPushOperation } from '../core/types';
import { compareWorkers, matchesSearch, workerDisplayName, workerSearchableText } from '../core/vietnamese';
import {
  addDaysISO,
  displayDDMM,
  displayDDMMYYYY,
  formatDurationShortVietnamese,
  formatVND,
  shortWeekdayVietnamese,
  todayVN,
  weekStartMondayISO
} from '../core/time';
import { weeklyPayrollForWorker, type WeeklyWorkerPayroll } from '../core/payroll';
import { buildRecordPaymentOps, buildVoidPaymentOps, canonicalLegacyDefaultSiteId } from '../core/operations';
import { Modal } from '../components/Modal';

interface PayrollViewProps {
  dataset: AppDataset;
  selectedSiteId: string | null;
  onCommit: (ops: SyncPushOperation[], toastMessage?: string) => Promise<boolean>;
}

type PayFilter = 'all' | 'unpaid' | 'partial' | 'paid';

export const PayrollView: React.FC<PayrollViewProps> = ({ dataset, selectedSiteId, onCommit }) => {
  const thisMonday = weekStartMondayISO(todayVN());
  const [weekStart, setWeekStart] = useState(thisMonday);
  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<PayFilter>('all');

  const [payTarget, setPayTarget] = useState<WeeklyWorkerPayroll | null>(null);
  const [payAmount, setPayAmount] = useState('');
  const [payNote, setPayNote] = useState('');
  const [payError, setPayError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const weekEnd = addDaysISO(weekStart, 6);
  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const allPayrolls = useMemo(() => {
    return dataset.workers
      .map((w) =>
        weeklyPayrollForWorker(
          w,
          weekStart,
          dataset.sessions,
          dataset.payments,
          dataset.payrollRules,
          selectedSiteId,
          legacyDefaultSiteId
        )
      )
      .filter((p) =>
        selectedSiteId
          ? p.scopedAttendanceDayCount > 0 || (p.worker.siteId === selectedSiteId && p.totalPaidVND > 0)
          : p.attendanceDayCount > 0 || p.totalPaidVND > 0 || p.payments.length > 0
      )
      .sort((a, b) => {
        if (a.outstandingVND !== b.outstandingVND) return b.outstandingVND - a.outstandingVND;
        return compareWorkers(a.worker, b.worker);
      });
  }, [dataset, weekStart, selectedSiteId, legacyDefaultSiteId]);

  const filtered = useMemo(() => {
    return allPayrolls.filter((p) => {
      if (search.trim() && !matchesSearch(search, workerSearchableText(p.worker))) return false;
      if (filter === 'all') return true;
      return p.status === filter;
    });
  }, [allPayrolls, search, filter]);

  const totals = useMemo(() => {
    return allPayrolls.reduce(
      (acc, p) => ({
        minutes: acc.minutes + p.scopedMinutes,
        wage: acc.wage + p.scopedWageVND,
        paid: acc.paid + p.totalPaidVND,
        outstanding: acc.outstanding + p.outstandingVND
      }),
      { minutes: 0, wage: 0, paid: 0, outstanding: 0 }
    );
  }, [allPayrolls]);

  const openPayModal = (p: WeeklyWorkerPayroll) => {
    setPayTarget(p);
    setPayAmount(p.outstandingVND > 0 ? String(p.outstandingVND) : '');
    setPayNote('');
    setPayError(null);
  };

  const handleRecordPayment = async () => {
    if (!payTarget) return;
    setPayError(null);
    const digits = payAmount.replace(/[^\d]/g, '');
    const amount = Number(digits);
    try {
      const ops = buildRecordPaymentOps({
        workerId: payTarget.worker.id,
        weekStart,
        amountVND: amount,
        note: payNote
      });
      setSaving(true);
      const ok = await onCommit(ops, `Đã ghi nhận thanh toán ${formatVND(amount)}`);
      if (ok) {
        setPayAmount('');
        setPayNote('');
        setPayTarget(null);
      }
    } catch (e) {
      setPayError(e instanceof Error ? e.message : 'Không thể ghi nhận thanh toán.');
    } finally {
      setSaving(false);
    }
  };

  const statusBadge = (status: WeeklyWorkerPayroll['status']) => {
    switch (status) {
      case 'paid':
        return <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-emerald-100 text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-300">Đã trả</span>;
      case 'partial':
        return <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-amber-100 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300">Trả một phần</span>;
      case 'overpaid':
        return <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-purple-100 text-purple-800 dark:bg-purple-950/60 dark:text-purple-300">Trả dư</span>;
      default:
        return <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-slate-100 text-slate-700 dark:bg-slate-800 dark:text-slate-300">Chưa trả</span>;
    }
  };

  return (
    <div className="space-y-4 pb-20 md:pb-6">
      {/* Week selector */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3 bg-white dark:bg-slate-900 p-3.5 rounded-2xl border border-slate-200 dark:border-slate-800">
        <div className="flex items-center gap-2 flex-wrap">
          <div className="inline-flex items-center rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 p-0.5">
            <button
              type="button"
              onClick={() => setWeekStart(addDaysISO(weekStart, -7))}
              aria-label="Tuần trước"
              className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg hover:bg-white dark:hover:bg-slate-800 cursor-pointer"
            >
              <ChevronLeft className="w-4 h-4" />
            </button>
            <span className="px-3 text-sm font-semibold tabular-nums">
              {displayDDMM(weekStart)} – {displayDDMMYYYY(weekEnd)}
            </span>
            <button
              type="button"
              onClick={() => setWeekStart(addDaysISO(weekStart, 7))}
              aria-label="Tuần sau"
              className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg hover:bg-white dark:hover:bg-slate-800 cursor-pointer"
            >
              <ChevronRight className="w-4 h-4" />
            </button>
          </div>
          {weekStart !== thisMonday && (
            <button
              type="button"
              onClick={() => setWeekStart(thisMonday)}
              className="min-h-10 px-3 rounded-xl bg-blue-50 text-blue-700 dark:bg-blue-950/60 dark:text-blue-300 text-xs font-semibold cursor-pointer"
            >
              Tuần này
            </button>
          )}
        </div>
        <p className="text-xs text-slate-500">Chu kỳ tuần: Thứ 2 – Chủ nhật (Asia/Ho_Chi_Minh)</p>
      </div>

      {/* Summary KPIs */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-2.5">
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng giờ tuần</p>
          <p className="text-lg font-bold tabular-nums">{formatDurationShortVietnamese(totals.minutes)}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng lương tuần</p>
          <p className="text-lg font-bold tabular-nums text-blue-600 dark:text-blue-400">{formatVND(totals.wage)}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Đã thanh toán</p>
          <p className="text-lg font-bold tabular-nums text-emerald-600 dark:text-emerald-400">{formatVND(totals.paid)}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Còn phải trả</p>
          <p className="text-lg font-bold tabular-nums text-amber-600 dark:text-amber-400">{formatVND(totals.outstanding)}</p>
        </div>
      </div>

      {/* Search & status filter */}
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
        <div className="flex items-center gap-1.5 overflow-x-auto">
          {(
            [
              ['all', 'Tất cả'],
              ['unpaid', 'Chưa trả'],
              ['partial', 'Trả một phần'],
              ['paid', 'Đã trả']
            ] as const
          ).map(([k, label]) => (
            <button
              key={k}
              type="button"
              onClick={() => setFilter(k)}
              className={`min-h-9 px-3 rounded-full text-xs font-semibold whitespace-nowrap cursor-pointer ${
                filter === k
                  ? 'bg-blue-600 text-white'
                  : 'bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-800 text-slate-600 dark:text-slate-300'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {filtered.length === 0 ? (
        <div className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-8 text-center text-sm text-slate-500">
          Không có bảng lương nào trong tuần này.
        </div>
      ) : (
        <>
          {/* Desktop Table */}
          <div className="hidden md:block bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 overflow-hidden">
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse">
                <thead>
                  <tr className="border-b border-slate-200 dark:border-slate-800 bg-slate-50/80 dark:bg-slate-950/60 text-[11px] font-semibold uppercase tracking-wider text-slate-500">
                    <th className="py-2.5 px-4">Nhân công</th>
                    <th className="py-2.5 px-2 text-center">Ngày công</th>
                    <th className="py-2.5 px-3 text-right">Tổng giờ</th>
                    <th className="py-2.5 px-3 text-right">Lương tuần</th>
                    <th className="py-2.5 px-3 text-right">Đã trả</th>
                    <th className="py-2.5 px-3 text-right">Còn lại</th>
                    <th className="py-2.5 px-3">Trạng thái</th>
                    <th className="py-2.5 px-4 text-right">Thanh toán</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 dark:divide-slate-800 text-sm">
                  {filtered.map((p) => (
                    <tr key={p.worker.id} className="hover:bg-slate-50/80 dark:hover:bg-slate-800/40">
                      <td className="py-2.5 px-4 font-semibold">
                        <div>{workerDisplayName(p.worker)}</div>
                        {p.isMultiSiteWeek && (
                          <div className="text-[11px] font-normal text-slate-500">
                            Tổng cả tuần (nhiều Site): {formatVND(p.totalWageVND)}
                          </div>
                        )}
                      </td>
                      <td className="py-2.5 px-2 text-center tabular-nums text-xs text-slate-600 dark:text-slate-400">
                        {p.scopedAttendanceDayCount}
                      </td>
                      <td className="py-2.5 px-3 text-right tabular-nums font-medium">
                        {formatDurationShortVietnamese(p.scopedMinutes)}
                      </td>
                      <td className="py-2.5 px-3 text-right tabular-nums font-semibold text-blue-600 dark:text-blue-400">
                        {formatVND(p.scopedWageVND)}
                      </td>
                      <td className="py-2.5 px-3 text-right tabular-nums text-emerald-600 dark:text-emerald-400">
                        {formatVND(p.totalPaidVND)}
                      </td>
                      <td className="py-2.5 px-3 text-right tabular-nums font-semibold text-amber-600 dark:text-amber-400">
                        {formatVND(p.outstandingVND)}
                      </td>
                      <td className="py-2.5 px-3">{statusBadge(p.status)}</td>
                      <td className="py-2.5 px-4 text-right">
                        <button
                          type="button"
                          onClick={() => openPayModal(p)}
                          className="min-h-9 px-3 rounded-lg bg-blue-50 hover:bg-blue-100 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
                        >
                          <CreditCard className="w-3.5 h-3.5" />
                          Chi tiết / Trả
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          {/* Mobile Cards */}
          <div className="md:hidden space-y-2.5">
            {filtered.map((p) => (
              <div
                key={p.worker.id}
                className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 space-y-2.5"
              >
                <div className="space-y-1">
                  <p className="text-[15px] font-bold text-slate-900 dark:text-slate-100 break-words">
                    {workerDisplayName(p.worker)}
                  </p>
                  <div className="flex items-center gap-2">
                    {statusBadge(p.status)}
                    <span className="text-xs text-slate-500 tabular-nums">
                      {p.scopedAttendanceDayCount} ngày · {formatDurationShortVietnamese(p.scopedMinutes)}
                    </span>
                  </div>
                </div>

                <div className="grid grid-cols-3 gap-2 text-xs tabular-nums pt-1">
                  <div>
                    <p className="text-slate-500">{p.isMultiSiteWeek ? 'Tại Site này' : 'Lương tuần'}</p>
                    <p className="font-bold text-blue-600 dark:text-blue-400">{formatVND(p.scopedWageVND)}</p>
                    {p.isMultiSiteWeek && (
                      <p className="text-[10px] text-slate-500">Cả tuần: {formatVND(p.totalWageVND)}</p>
                    )}
                  </div>
                  <div>
                    <p className="text-slate-500">Đã trả</p>
                    <p className="font-bold text-emerald-600 dark:text-emerald-400">{formatVND(p.totalPaidVND)}</p>
                  </div>
                  <div>
                    <p className="text-slate-500">Còn lại</p>
                    <p className="font-bold text-amber-600 dark:text-amber-400">{formatVND(p.outstandingVND)}</p>
                  </div>
                </div>

                <button
                  type="button"
                  onClick={() => openPayModal(p)}
                  className="w-full min-h-10 rounded-xl bg-blue-50 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 text-xs font-semibold cursor-pointer"
                >
                  Xem chi tiết ngày & Thanh toán
                </button>
              </div>
            ))}
          </div>
        </>
      )}

      {/* Payment & Weekly Breakdown Modal */}
      <Modal
        open={Boolean(payTarget)}
        title="Bảng lương & Thanh toán tuần"
        subtitle={payTarget ? `${workerDisplayName(payTarget.worker)} · ${displayDDMM(weekStart)}–${displayDDMMYYYY(weekEnd)}` : ''}
        onClose={() => setPayTarget(null)}
        maxWidthClass="max-w-lg"
      >
        {payTarget && (
          <div className="space-y-4">
            {/* Daily breakdown */}
            <div className="rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800 text-xs">
              {payTarget.dailySummaries.map((d) => (
                <div key={d.workDate} className="px-3 py-2 flex items-center justify-between gap-2 tabular-nums">
                  <span className="font-semibold text-slate-700 dark:text-slate-300">
                    {shortWeekdayVietnamese(d.workDate)} ({displayDDMM(d.workDate)})
                  </span>
                  <span className="text-slate-500">
                    {d.totalCompletedMinutes > 0 ? formatDurationShortVietnamese(d.totalCompletedMinutes) : '—'}
                  </span>
                  <span className="font-semibold text-slate-900 dark:text-slate-100">
                    {d.dailyWageVND > 0 ? formatVND(d.dailyWageVND) : '—'}
                  </span>
                </div>
              ))}
            </div>

            {/* Record payment form */}
            <div className="p-3 rounded-xl bg-blue-50/70 dark:bg-blue-950/30 border border-blue-200 dark:border-blue-900 space-y-2.5">
              <div className="flex items-center justify-between text-xs">
                <span className="font-semibold text-blue-900 dark:text-blue-200">Ghi nhận thanh toán</span>
                <span className="tabular-nums text-blue-700 dark:text-blue-300">
                  Còn lại: <strong>{formatVND(payTarget.outstandingVND)}</strong>
                </span>
              </div>
              <input
                type="text"
                inputMode="numeric"
                placeholder="Số tiền (VD: 500000)"
                value={payAmount}
                onChange={(e) => setPayAmount(e.target.value)}
                className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm tabular-nums font-semibold"
              />
              <input
                type="text"
                placeholder="Ghi chú (tiền mặt / chuyển khoản...)"
                value={payNote}
                onChange={(e) => setPayNote(e.target.value)}
                className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
              />
              {payError && <p className="text-xs text-red-600">{payError}</p>}
              <button
                type="button"
                disabled={saving || !payAmount.trim()}
                onClick={handleRecordPayment}
                className="w-full min-h-10 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold cursor-pointer"
              >
                {saving ? 'Đang lưu...' : 'Xác nhận trả lương'}
              </button>
            </div>

            {/* Payment history with Void support */}
            {payTarget.payments.length > 0 && (
              <div className="space-y-1.5">
                <h4 className="text-xs font-semibold uppercase tracking-wider text-slate-500">Lịch sử thanh toán</h4>
                <div className="divide-y divide-slate-100 dark:divide-slate-800 rounded-xl border border-slate-200 dark:border-slate-800">
                  {payTarget.payments.map((pm) => (
                    <div key={pm.id} className="p-2.5 flex items-center justify-between gap-2 text-xs">
                      <div className={pm.isVoided ? 'line-through text-slate-400' : ''}>
                        <p className="font-bold tabular-nums">{formatVND(pm.amountVND)}</p>
                        <p className="text-slate-500">{pm.note || 'Thanh toán lương'}</p>
                      </div>
                      {!pm.isVoided ? (
                        <button
                          type="button"
                          onClick={async () => {
                            if (!window.confirm(`Hủy khoản thanh toán ${formatVND(pm.amountVND)}?`)) return;
                            const ok = await onCommit(buildVoidPaymentOps(pm, 'Điều chỉnh trên web'), 'Đã hủy khoản thanh toán');
                            if (ok) setPayTarget(null);
                          }}
                          className="text-red-600 hover:underline inline-flex items-center gap-1 cursor-pointer"
                        >
                          <XCircle className="w-3.5 h-3.5" />
                          Hủy khoản
                        </button>
                      ) : (
                        <span className="text-[11px] text-slate-400">Đã hủy</span>
                      )}
                    </div>
                  ))}
                </div>
              </div>
            )}
          </div>
        )}
      </Modal>
    </div>
  );
};
