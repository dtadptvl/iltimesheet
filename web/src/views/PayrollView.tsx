import React, { useMemo, useState } from 'react';
import {
  Calendar,
  CheckCircle2,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  CreditCard,
  FileSpreadsheet,
  FileText,
  Loader2,
  RotateCcw,
  Search,
  Users,
  XCircle
} from 'lucide-react';
import { downloadPaymentSheet } from '../core/api';
import type { AppDataset, CommitFn } from '../core/types';
import { compareWorkers, matchesSearch, workerPayrollDisplayName, workerSearchableText } from '../core/vietnamese';
import {
  addDaysISO,
  cycleDayCount,
  cycleEndISO,
  defaultPayrollCycleStartISO,
  displayDDMM,
  displayDDMMYYYY,
  formatDurationHMM,
  formatVND,
  isTransitionalCycleStart,
  nextPayrollCycleStartISO,
  previousPayrollCycleStartISO,
  shortWeekdayVietnamese,
  suggestedPaydayISO,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import { weeklyPayrollForWorker, type WeeklyWorkerPayroll } from '../core/payroll';
import {
  buildBulkPayGroups,
  buildRecordPaymentOps,
  buildVoidPaymentOps,
  canonicalLegacyDefaultSiteId
} from '../core/operations';
import { Modal } from '../components/Modal';

interface PayrollViewProps {
  dataset: AppDataset;
  selectedSiteId: string | null;
  onCommit: CommitFn;
  onToast?: (msg: string) => void;
}

type PayFilter = 'all' | 'unpaid' | 'partial' | 'paid';

export const PayrollView: React.FC<PayrollViewProps> = ({ dataset, selectedSiteId, onCommit, onToast }) => {
  const defaultCycleStart = useMemo(() => defaultPayrollCycleStartISO(todayVN()), []);
  const [cycleStart, setCycleStart] = useState(defaultCycleStart);
  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<PayFilter>('all');
  const [showExportMenu, setShowExportMenu] = useState(false);
  const [exportingFormat, setExportingFormat] = useState<'pdf' | 'xlsx' | null>(null);
  const [exportError, setExportError] = useState<string | null>(null);

  const [payTargetWorkerId, setPayTargetWorkerId] = useState<string | null>(null);
  const [payPresentedOutstanding, setPayPresentedOutstanding] = useState<number | null>(null);
  const [payAmount, setPayAmount] = useState('');
  const [payNote, setPayNote] = useState('');
  const [payError, setPayError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const [showBulkPay, setShowBulkPay] = useState(false);
  const [bulkSelected, setBulkSelected] = useState<Set<string>>(new Set());
  const [bulkPresentedAmounts, setBulkPresentedAmounts] = useState<Record<string, number>>({});
  const [bulkSkipIncomplete, setBulkSkipIncomplete] = useState(true);
  const [bulkNote, setBulkNote] = useState('Trả lương tiền mặt');
  const [bulkError, setBulkError] = useState<string | null>(null);

  const cycleEnd = cycleEndISO(cycleStart);
  const payday = suggestedPaydayISO(cycleStart);
  const cycleLengthDays = cycleDayCount(cycleStart);
  const isTransitional = isTransitionalCycleStart(cycleStart);
  const isCustomCycle = useMemo(() => {
    if (isTransitional || cycleStart === '2026-12-20') return false;
    const [y, m, d] = cycleStart.split('-').map(Number);
    return new Date(Date.UTC(y, m - 1, d)).getUTCDay() !== 1;
  }, [cycleStart, isTransitional]);

  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const allPayrolls = useMemo(() => {
    return dataset.workers
      .map((w) =>
        weeklyPayrollForWorker(
          w,
          cycleStart,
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
  }, [dataset, cycleStart, selectedSiteId, legacyDefaultSiteId]);

  const filtered = useMemo(() => {
    return allPayrolls.filter((p) => {
      if (search.trim() && !matchesSearch(search, workerSearchableText(p.worker))) return false;
      if (filter === 'all') return true;
      return p.status === filter;
    });
  }, [allPayrolls, search, filter]);

  const unpaidPayrolls = useMemo(() => allPayrolls.filter((p) => p.outstandingVND > 0), [allPayrolls]);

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

  const handleExportPaymentSheet = async (format: 'pdf' | 'xlsx') => {
    if (exportingFormat) return;
    setShowExportMenu(false);
    setExportError(null);
    setExportingFormat(format);
    try {
      const filename = await downloadPaymentSheet(format, cycleStart, selectedSiteId);
      onToast?.(`Đã xuất bảng ký nhận (${filename})`);
    } catch (err) {
      setExportError(err instanceof Error ? err.message : 'Không thể xuất bảng ký nhận.');
    } finally {
      setExportingFormat(null);
    }
  };

  const payTarget = useMemo(
    () => (payTargetWorkerId ? allPayrolls.find((p) => p.worker.id === payTargetWorkerId) ?? null : null),
    [allPayrolls, payTargetWorkerId]
  );

  const payBalanceChanged = Boolean(
    payTarget && payPresentedOutstanding != null && payTarget.outstandingVND !== payPresentedOutstanding
  );

  const openPayModal = (p: WeeklyWorkerPayroll) => {
    setPayTargetWorkerId(p.worker.id);
    setPayPresentedOutstanding(p.outstandingVND);
    setPayAmount(p.outstandingVND > 0 ? String(p.outstandingVND) : '');
    setPayNote('');
    setPayError(null);
  };

  const openBulkPayModal = () => {
    const snap: Record<string, number> = {};
    for (const p of unpaidPayrolls) snap[p.worker.id] = p.outstandingVND;
    setBulkPresentedAmounts(snap);
    setBulkSelected(new Set(unpaidPayrolls.filter((p) => !p.hasIncompleteOrActive).map((p) => p.worker.id)));
    setBulkSkipIncomplete(true);
    setBulkNote('Trả lương tiền mặt');
    setBulkError(null);
    setShowBulkPay(true);
  };

  const handleRecordPayment = async () => {
    if (!payTarget) return;
    setPayError(null);
    const digits = payAmount.replace(/[^\d]/g, '');
    const amount = Number(digits);
    const expectedOutstanding = payPresentedOutstanding ?? payTarget.outstandingVND;
    try {
      const ops = buildRecordPaymentOps({
        dataset,
        workerId: payTarget.worker.id,
        weekStart: cycleStart,
        amountVND: amount,
        note: payNote,
        siteId: selectedSiteId,
        expectedOutstandingVND: expectedOutstanding
      });
      setSaving(true);
      const ok = await onCommit(ops, `Đã ghi nhận thanh toán ${formatVND(amount)}`);
      if (ok) {
        setPayAmount('');
        setPayNote('');
        setPayTargetWorkerId(null);
        setPayPresentedOutstanding(null);
      }
    } catch (e) {
      setPayError(e instanceof Error ? e.message : 'Không thể ghi nhận thanh toán.');
    } finally {
      setSaving(false);
    }
  };

  const bulkEligibleSelected = useMemo(
    () =>
      unpaidPayrolls.filter(
        (p) => bulkSelected.has(p.worker.id) && (!bulkSkipIncomplete || !p.hasIncompleteOrActive)
      ),
    [unpaidPayrolls, bulkSelected, bulkSkipIncomplete]
  );

  const bulkChangedWorkers = useMemo(() => {
    const out: Array<{ workerId: string; name: string; oldAmount: number; newAmount: number }> = [];
    for (const workerId of bulkSelected) {
      const oldAmount = bulkPresentedAmounts[workerId];
      if (oldAmount == null) continue;
      const live = allPayrolls.find((p) => p.worker.id === workerId);
      if (live && bulkSkipIncomplete && live.hasIncompleteOrActive) continue;
      const newAmount = live ? live.outstandingVND : 0;
      if (newAmount !== oldAmount) {
        out.push({
          workerId,
          name: live ? workerPayrollDisplayName(live.worker) : workerId,
          oldAmount,
          newAmount
        });
      }
    }
    return out;
  }, [bulkSelected, bulkPresentedAmounts, allPayrolls, bulkSkipIncomplete]);

  const bulkTotalVND = useMemo(
    () =>
      bulkEligibleSelected.reduce(
        (acc, p) => acc + (bulkPresentedAmounts[p.worker.id] ?? p.outstandingVND),
        0
      ),
    [bulkEligibleSelected, bulkPresentedAmounts]
  );

  const handleConfirmBulkPay = async () => {
    if (bulkEligibleSelected.length === 0 || bulkChangedWorkers.length > 0) return;
    setBulkError(null);
    try {
      const groups = buildBulkPayGroups({
        dataset,
        weekStart: cycleStart,
        siteId: selectedSiteId,
        entries: bulkEligibleSelected.map((p) => ({
          workerId: p.worker.id,
          workerName: workerPayrollDisplayName(p.worker),
          expectedOutstandingVND: bulkPresentedAmounts[p.worker.id] ?? p.outstandingVND
        })),
        note: bulkNote
      });
      setSaving(true);
      const ok = await onCommit(
        [],
        `Đã xác nhận trả lương cho ${bulkEligibleSelected.length} nhân công (${formatVND(bulkTotalVND)})`,
        { groups }
      );
      if (ok) {
        setShowBulkPay(false);
      } else {
        setBulkError('Một số nhân công không thể ghi nhận do số dư trên máy chủ vừa thay đổi. Xem chi tiết thông báo phía trên và kiểm tra lại.');
      }
    } catch (e) {
      setBulkError(e instanceof Error ? e.message : 'Không thể xác nhận trả lương hàng loạt.');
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

  const paidRatio = totals.wage > 0 ? Math.min(100, Math.max(0, Math.round((totals.paid / totals.wage) * 100))) : 0;

  return (
    <div className="space-y-3.5 pb-24 md:pb-8">
      {/* Apple-Health Hero Payroll Summary Card */}
      <section className="il-hero-card px-4 py-3.5 sm:px-5 sm:py-4 space-y-3.5">
        <div className="flex flex-col lg:flex-row lg:items-center justify-between gap-3">
          <div className="flex items-center gap-2 flex-wrap">
            <div className="inline-flex items-center gap-1">
              <button
                type="button"
                onClick={() => setCycleStart(previousPayrollCycleStartISO(cycleStart))}
                aria-label="Kỳ lương trước"
                className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] hover:opacity-85 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer"
              >
                <ChevronLeft className="w-4 h-4" />
              </button>
              <span className="px-2 text-[0.9375rem] font-semibold tabular-nums text-[var(--color-ink-primary)]">
                {displayDDMM(cycleStart)} đến {displayDDMMYYYY(cycleEnd)}
              </span>
              <button
                type="button"
                onClick={() => setCycleStart(nextPayrollCycleStartISO(cycleStart))}
                aria-label="Kỳ lương sau"
                className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] hover:opacity-85 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer"
              >
                <ChevronRight className="w-4 h-4" />
              </button>
            </div>

            <label className="relative inline-flex items-center gap-1.5 px-3 h-8.5 rounded-full bg-[var(--color-surface-muted)] text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] cursor-pointer">
              <Calendar className="w-3.5 h-3.5 text-[var(--color-primary-text)] shrink-0" />
              <span className="tabular-nums">{displayDDMMYYYY(cycleStart)}</span>
              <input
                type="date"
                value={cycleStart}
                onChange={(e) => e.target.value && setCycleStart(e.target.value)}
                aria-label="Chọn ngày bắt đầu kỳ lương"
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
              />
            </label>

            {isTransitional && (
              <span className="px-2.5 py-0.5 rounded-full text-[0.75rem] font-semibold bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] border border-[var(--color-primary-border)]">
                Kỳ chuyển tiếp {cycleLengthDays} ngày
              </span>
            )}

            {cycleStart !== defaultCycleStart && (
              <button
                type="button"
                onClick={() => setCycleStart(defaultCycleStart)}
                className="h-8.5 px-3 rounded-full il-btn-soft-primary text-[0.8125rem] font-semibold inline-flex items-center gap-1.5 cursor-pointer"
              >
                <RotateCcw className="w-3.5 h-3.5" />
                Về kỳ mặc định
              </button>
            )}
          </div>

          <div className="flex items-center gap-2 flex-wrap">
            <div className="relative">
              <button
                type="button"
                disabled={allPayrolls.length === 0 || exportingFormat !== null}
                onClick={() => setShowExportMenu((v) => !v)}
                aria-expanded={showExportMenu}
                aria-haspopup="menu"
                className="h-10 px-4 rounded-full il-btn-contrast disabled:opacity-45 text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-2 il-transition cursor-pointer"
              >
                {exportingFormat ? (
                  <Loader2 className="w-4 h-4 animate-spin" />
                ) : (
                  <FileText className="w-4 h-4" />
                )}
                <span>{exportingFormat ? 'Đang xuất bảng...' : 'Xuất bảng ký nhận'}</span>
                <ChevronDown className="w-3.5 h-3.5 opacity-80" />
              </button>

              {showExportMenu && (
                <div
                  role="menu"
                  className="absolute right-0 mt-1.5 w-56 rounded-2xl il-surface-elevated shadow-xl p-1.5 z-40 space-y-1"
                >
                  <button
                    type="button"
                    role="menuitem"
                    onClick={() => handleExportPaymentSheet('pdf')}
                    className="w-full min-h-10 px-3 rounded-xl hover:bg-[var(--color-surface-muted)] text-left text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] inline-flex items-center gap-2 cursor-pointer"
                  >
                    <FileText className="w-4 h-4 text-[var(--color-primary-text)]" />
                    <span>Xuất PDF (In A4 ngang)</span>
                  </button>
                  <button
                    type="button"
                    role="menuitem"
                    onClick={() => handleExportPaymentSheet('xlsx')}
                    className="w-full min-h-10 px-3 rounded-xl hover:bg-[var(--color-surface-muted)] text-left text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] inline-flex items-center gap-2 cursor-pointer"
                  >
                    <FileSpreadsheet className="w-4 h-4 text-[var(--color-active)]" />
                    <span>Xuất Excel (.xlsx)</span>
                  </button>
                </div>
              )}
            </div>

            <button
              type="button"
              disabled={unpaidPayrolls.length === 0}
              onClick={openBulkPayModal}
              className="h-10 px-4 rounded-full il-btn-primary disabled:opacity-45 text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 il-transition cursor-pointer"
            >
              <Users className="w-4 h-4" />
              <span>Trả hàng loạt ({unpaidPayrolls.length})</span>
            </button>
          </div>
        </div>

        {/* Hero Metric + Cycle Progress */}
        <div className="flex items-end justify-between gap-3">
          <div>
            <p className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)]">
              {totals.outstanding > 0 ? 'Còn phải trả' : 'Tổng lương kỳ'}
            </p>
            <p
              className={`il-font-rounded text-[1.875rem] leading-[1.1] font-bold tracking-[-0.03em] mt-0.5 ${
                totals.outstanding > 0 ? 'text-[var(--color-warning)]' : 'text-[var(--color-ink-primary)]'
              }`}
            >
              {Math.round(totals.outstanding > 0 ? totals.outstanding : totals.wage).toLocaleString('vi-VN')}{' '}
              <span className="text-[1.0625rem] font-semibold text-[var(--color-ink-secondary)]">đ</span>
            </p>
          </div>

          <div className="text-right space-y-1">
            <p className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-active)]">
              {paidRatio}% đã trả
            </p>
            <p className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-secondary)]">
              {allPayrolls.length} người · {formatDurationHMM(totals.minutes)}
            </p>
          </div>
        </div>

        <div className="h-[5px] w-full rounded-full bg-[var(--color-surface-muted)] overflow-hidden">
          {paidRatio > 0 && (
            <div
              className="h-full rounded-full bg-[var(--color-active)]"
              style={{ width: `${paidRatio}%` }}
            />
          )}
        </div>

        <div className="pt-2.5 border-t border-[var(--color-hairline)] flex flex-wrap items-center justify-between gap-3 text-[0.8125rem]">
          <div className="flex items-center gap-5 tabular-nums">
            <span>
              <span className="text-[var(--color-ink-muted)]">Tổng lương kỳ: </span>
              <strong className="il-font-rounded text-[var(--color-primary-text)]">{formatVND(totals.wage)}</strong>
            </span>
            <span>
              <span className="text-[var(--color-ink-muted)]">Đã trả: </span>
              <strong className="il-font-rounded text-[var(--color-active)]">{formatVND(totals.paid)}</strong>
            </span>
          </div>
          <span className="text-[var(--color-ink-muted)]">
            {isTransitional ? 'CN–CN (8 ngày)' : isCustomCycle ? 'Kỳ tùy chọn 7 ngày' : cycleStart === '2026-12-20' ? 'CN–T7' : 'T2–CN'} · Chi dự kiến{' '}
            <strong className="text-[var(--color-ink-secondary)]">
              {weekdayVietnamese(payday)}, {displayDDMMYYYY(payday)}
            </strong>
          </span>
        </div>

        {exportError && (
          <div className="p-2.5 rounded-xl bg-[var(--color-destructive-bg)] border border-[var(--color-destructive-border)] text-[0.8125rem] text-[var(--color-destructive)] flex items-center justify-between gap-2">
            <span>{exportError}</span>
            <button type="button" onClick={() => setExportError(null)} className="font-semibold underline cursor-pointer">
              Đóng
            </button>
          </div>
        )}
      </section>

      {/* Search & Connected Segmented Filter */}
      <div className="flex flex-col sm:flex-row gap-2 items-stretch sm:items-center justify-between">
        <div className="relative flex-1 sm:max-w-sm">
          <Search className="w-4 h-4 text-[var(--color-ink-muted)] absolute left-3.5 top-1/2 -translate-y-1/2 pointer-events-none" />
          <input
            type="text"
            placeholder="Tìm tên, năm sinh hoặc CCCD…"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full h-10 pl-10 pr-3 rounded-[12px] border border-[var(--color-border)] bg-[var(--color-surface)] text-[0.875rem] text-[var(--color-ink-primary)] placeholder:text-[var(--color-ink-muted)]"
          />
        </div>
        <div className="il-segmented w-full sm:w-auto overflow-x-auto">
          {(
            [
              ['all', 'Tất cả'],
              ['unpaid', 'Chưa trả'],
              ['partial', '1 phần'],
              ['paid', 'Đã trả']
            ] as const
          ).map(([k, label]) => (
            <button
              key={k}
              type="button"
              onClick={() => setFilter(k)}
              className={`flex-1 sm:flex-initial min-h-8.5 px-3 rounded-[8px] text-[0.8125rem] font-semibold whitespace-nowrap il-transition cursor-pointer ${
                filter === k
                  ? 'il-segmented-active'
                  : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {filtered.length === 0 ? (
        <div className="il-card p-8 text-center text-[0.875rem] text-[var(--color-ink-secondary)]">
          Không có bảng lương nào trong kỳ {displayDDMM(cycleStart)} đến {displayDDMMYYYY(cycleEnd)}.
        </div>
      ) : (
        <>
          {/* Desktop Architectural Ledger Table */}
          <div className="hidden md:block il-card overflow-hidden">
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse">
                <thead>
                  <tr className="border-b border-[var(--color-border)] il-surface-subtle text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">
                    <th className="py-3 px-4">Nhân công</th>
                    <th className="py-3 px-2 text-center">Ngày công</th>
                    <th className="py-3 px-3 text-right">Tổng giờ</th>
                    <th className="py-3 px-3 text-right">Lương kỳ</th>
                    <th className="py-3 px-3 text-right">Đã trả</th>
                    <th className="py-3 px-3 text-right">Thực nhận</th>
                    <th className="py-3 px-3">Trạng thái</th>
                    <th className="py-3 px-4 text-right">Thanh toán</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 dark:divide-slate-800 text-sm">
                  {filtered.map((p) => (
                    <tr key={p.worker.id} className="hover:bg-slate-50/80 dark:hover:bg-slate-800/40">
                      <td className="py-2.5 px-4 font-semibold">
                        <div>{workerPayrollDisplayName(p.worker)}</div>
                      </td>
                      <td className="py-2.5 px-2 text-center tabular-nums text-xs text-slate-600 dark:text-slate-400">
                        {p.scopedAttendanceDayCount}
                      </td>
                      <td className="py-2.5 px-3 text-right tabular-nums font-medium">
                        {formatDurationHMM(p.scopedMinutes)}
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

          {/* Mobile Things-3 Grouped List */}
          <div className="md:hidden il-grouped-card divide-y divide-[var(--color-hairline)]">
            {filtered.map((p) => (
              <div
                key={p.worker.id}
                onClick={() => openPayModal(p)}
                className="px-4 py-3 hover:bg-[var(--color-surface-subtle)] il-transition cursor-pointer space-y-1.5"
              >
                <div className="flex items-baseline justify-between gap-2">
                  <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] break-words">
                    {workerPayrollDisplayName(p.worker)}
                  </p>
                  <span
                    className={`il-font-rounded text-[0.9375rem] font-bold shrink-0 ${
                      p.outstandingVND > 0 ? 'text-[var(--color-warning)]' : 'text-[var(--color-primary-text)]'
                    }`}
                  >
                    {formatVND(p.outstandingVND > 0 ? p.outstandingVND : p.totalWageVND)}
                  </span>
                </div>

                <div className="flex items-center justify-between gap-2 text-[0.8125rem]">
                  <span className="text-[var(--color-ink-secondary)] tabular-nums">
                    {p.scopedAttendanceDayCount} ngày · {formatDurationHMM(p.scopedMinutes)}
                    {p.totalPaidVND > 0 && p.outstandingVND > 0 ? ` · Đã trả ${formatVND(p.totalPaidVND)}` : ''}
                  </span>
                  <div className="flex items-center gap-1.5 shrink-0">
                    {statusBadge(p.status)}
                    <ChevronRight className="w-4 h-4 text-[var(--color-ink-muted)]" />
                  </div>
                </div>
              </div>
            ))}
          </div>
        </>
      )}

      {/* Single Worker Payment & Cycle Breakdown Modal */}
      <Modal
        open={Boolean(payTarget)}
        title="Bảng lương & Thanh toán kỳ"
        subtitle={payTarget ? `${workerPayrollDisplayName(payTarget.worker)} · ${displayDDMM(cycleStart)}–${displayDDMMYYYY(cycleEnd)}` : ''}
        onClose={() => {
          setPayTargetWorkerId(null);
          setPayPresentedOutstanding(null);
        }}
        maxWidthClass="max-w-lg"
      >
        {payTarget && (
          <div className="space-y-4">
            <div className="rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800 text-xs">
              {payTarget.dailySummaries.map((d) => (
                <div key={d.workDate} className="px-3 py-2 flex items-center justify-between gap-2 tabular-nums">
                  <span className="font-semibold text-slate-700 dark:text-slate-300">
                    {shortWeekdayVietnamese(d.workDate)} ({displayDDMM(d.workDate)})
                  </span>
                  <span className="text-slate-500">
                    {d.totalCompletedMinutes > 0 ? formatDurationHMM(d.totalCompletedMinutes) : '—'}
                  </span>
                  <span className="font-semibold text-slate-900 dark:text-slate-100">
                    {d.dailyWageVND > 0 ? formatVND(d.dailyWageVND) : '—'}
                  </span>
                </div>
              ))}
            </div>

            {(payTarget.outstandingVND > 0 || payBalanceChanged) && (
              <div className="p-3 rounded-xl bg-blue-50/70 dark:bg-blue-950/30 border border-blue-200 dark:border-blue-900 space-y-2.5">
                {payBalanceChanged && payPresentedOutstanding != null && (
                  <div className="p-2.5 rounded-lg bg-amber-50 dark:bg-amber-950/50 border border-amber-300 dark:border-amber-800 text-xs text-amber-800 dark:text-amber-200 space-y-1.5">
                    <p className="font-semibold">
                      Số tiền cần trả vừa thay đổi: {formatVND(Math.max(0, payPresentedOutstanding))} → {formatVND(Math.max(0, payTarget.outstandingVND))}. Vui lòng kiểm tra lại trước khi xác nhận.
                    </p>
                    <button
                      type="button"
                      onClick={() => {
                        setPayPresentedOutstanding(payTarget.outstandingVND);
                        setPayAmount(payTarget.outstandingVND > 0 ? String(payTarget.outstandingVND) : '');
                        setPayError(null);
                      }}
                      className="px-2.5 py-1 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold cursor-pointer"
                    >
                      Cập nhật số tiền mới
                    </button>
                  </div>
                )}
                {payTarget.outstandingVND > 0 && (
                  <>
                    <div className="flex items-center justify-between text-xs">
                      <span className="font-semibold text-blue-900 dark:text-blue-200">Ghi nhận thanh toán</span>
                      <span className="tabular-nums text-blue-700 dark:text-blue-300">
                        Thực nhận: <strong>{formatVND(payPresentedOutstanding ?? payTarget.outstandingVND)}</strong>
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
                      disabled={saving || !payAmount.trim() || payBalanceChanged}
                      onClick={handleRecordPayment}
                      className="w-full min-h-10 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold cursor-pointer"
                    >
                      {saving ? 'Đang lưu...' : 'Xác nhận trả lương'}
                    </button>
                  </>
                )}
              </div>
            )}

            {payTarget.payments.length > 0 && (
              <div className="space-y-1.5">
                <h4 className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">Lịch sử thanh toán liên quan</h4>
                <div className="divide-y divide-slate-100 dark:divide-slate-800 rounded-xl border border-slate-200 dark:border-slate-800">
                  {payTarget.payments.map((pm) => (
                    <div key={pm.id} className="p-2.5 flex items-center justify-between gap-2 text-xs">
                      <div className={pm.isVoided ? 'line-through text-slate-400' : ''}>
                        <p className="font-bold tabular-nums">{formatVND(pm.amountVND)}</p>
                        <p className="text-slate-500">
                          {pm.note || 'Thanh toán lương'} · Kỳ {displayDDMM(pm.weekStart)} đến {displayDDMM(pm.cycleEnd || addDaysISO(pm.weekStart, 6))}
                        </p>
                      </div>
                      {!pm.isVoided ? (
                        <button
                          type="button"
                          onClick={async () => {
                            if (!window.confirm(`Hủy khoản thanh toán ${formatVND(pm.amountVND)}?`)) return;
                            const ok = await onCommit(buildVoidPaymentOps(pm, 'Điều chỉnh trên web'), 'Đã hủy khoản thanh toán');
                            if (ok) {
                              setPayTargetWorkerId(null);
                              setPayPresentedOutstanding(null);
                            }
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

      {/* Bulk Cash Payment Confirmation Modal */}
      <Modal
        open={showBulkPay}
        title="Xác nhận trả lương hàng loạt"
        subtitle={`Kỳ ${displayDDMM(cycleStart)} – ${displayDDMMYYYY(cycleEnd)}`}
        onClose={() => setShowBulkPay(false)}
        maxWidthClass="max-w-lg"
      >
        <div className="space-y-3">
          <label className="flex items-center gap-2 text-xs font-medium text-slate-700 dark:text-slate-300 cursor-pointer">
            <input
              type="checkbox"
              checked={bulkSkipIncomplete}
              onChange={(e) => setBulkSkipIncomplete(e.target.checked)}
              className="rounded"
            />
            Bỏ qua nhân công còn ca đang mở / thiếu mốc giờ
          </label>

          <div className="flex items-center justify-between text-xs">
            <span className="font-semibold text-slate-600 dark:text-slate-400">
              Đã chọn {bulkEligibleSelected.length}/{unpaidPayrolls.length} người
            </span>
            <button
              type="button"
              onClick={() => {
                if (bulkSelected.size === unpaidPayrolls.length) setBulkSelected(new Set());
                else setBulkSelected(new Set(unpaidPayrolls.map((p) => p.worker.id)));
              }}
              className="text-blue-600 dark:text-blue-400 font-semibold cursor-pointer"
            >
              {bulkSelected.size === unpaidPayrolls.length ? 'Bỏ chọn hết' : 'Chọn tất cả'}
            </button>
          </div>

          <div className="max-h-64 overflow-y-auto divide-y divide-slate-100 dark:divide-slate-800 rounded-xl border border-slate-200 dark:border-slate-800">
            {unpaidPayrolls.map((p) => {
              const checked = bulkSelected.has(p.worker.id);
              const skipped = bulkSkipIncomplete && p.hasIncompleteOrActive;
              return (
                <label
                  key={p.worker.id}
                  className={`flex items-center justify-between gap-2 px-3 py-2 text-xs cursor-pointer ${
                    skipped ? 'opacity-50' : ''
                  }`}
                >
                  <div className="flex items-center gap-2 min-w-0">
                    <input
                      type="checkbox"
                      checked={checked}
                      disabled={skipped}
                      onChange={() => {
                        const next = new Set(bulkSelected);
                        if (next.has(p.worker.id)) next.delete(p.worker.id);
                        else next.add(p.worker.id);
                        setBulkSelected(next);
                      }}
                    />
                    <div className="min-w-0">
                      <p className="font-semibold text-slate-900 dark:text-slate-100 truncate">
                        {workerPayrollDisplayName(p.worker)}
                      </p>
                      {p.hasIncompleteOrActive && (
                        <p className="text-[11px] text-amber-600">Đang có ca mở hoặc thiếu giờ</p>
                      )}
                    </div>
                  </div>
                  <span className="font-bold tabular-nums text-amber-600 dark:text-amber-400 shrink-0">
                    {formatVND(p.outstandingVND)}
                  </span>
                </label>
              );
            })}
          </div>

          <input
            type="text"
            value={bulkNote}
            onChange={(e) => setBulkNote(e.target.value)}
            placeholder="Ghi chú thanh toán (VD: Trả lương tiền mặt)"
            className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-xs"
          />

          <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-800/60 flex items-center justify-between text-xs">
            <span className="font-medium text-slate-600 dark:text-slate-300">Tổng tiền mặt sẽ xác nhận</span>
            <span className="text-base font-bold tabular-nums text-blue-600 dark:text-blue-400">
              {formatVND(bulkTotalVND)}
            </span>
          </div>

          {bulkChangedWorkers.length > 0 && (
            <div className="p-2.5 rounded-xl bg-amber-50 dark:bg-amber-950/50 border border-amber-300 dark:border-amber-800 text-xs text-amber-800 dark:text-amber-200 space-y-1.5">
              <p className="font-semibold">
                Số tiền cần trả vừa thay đổi ({bulkChangedWorkers.length} người). Vui lòng xem lại trước khi xác nhận:
              </p>
              <ul className="space-y-0.5 tabular-nums">
                {bulkChangedWorkers.map((w) => (
                  <li key={w.workerId}>
                    • {w.name}: {formatVND(w.oldAmount)} → {formatVND(Math.max(0, w.newAmount))}
                  </li>
                ))}
              </ul>
              <button
                type="button"
                onClick={() => {
                  const snap: Record<string, number> = {};
                  for (const p of unpaidPayrolls) snap[p.worker.id] = p.outstandingVND;
                  setBulkPresentedAmounts(snap);
                  setBulkSelected((prev) => new Set([...prev].filter((id) => (snap[id] ?? 0) > 0)));
                  setBulkError(null);
                }}
                className="px-2.5 py-1 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold cursor-pointer"
              >
                Cập nhật bảng số dư mới
              </button>
            </div>
          )}

          {bulkError && <p className="text-xs text-red-600">{bulkError}</p>}

          <button
            type="button"
            disabled={saving || bulkEligibleSelected.length === 0 || bulkTotalVND <= 0 || bulkChangedWorkers.length > 0}
            onClick={handleConfirmBulkPay}
            className="w-full min-h-10 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
          >
            <CheckCircle2 className="w-4 h-4" />
            {saving
              ? 'Đang xác nhận...'
              : `Xác nhận trả lương (${bulkEligibleSelected.length} người · ${formatVND(bulkTotalVND)})`}
          </button>
        </div>
      </Modal>
    </div>
  );
};
