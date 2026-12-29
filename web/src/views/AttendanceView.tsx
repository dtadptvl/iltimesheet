import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  ArrowRight,
  Camera,
  ChevronLeft,
  ChevronRight,
  Clock,
  FileText,
  LogOut,
  Pencil,
  Plus,
  Search,
  Square,
  Timer,
  Zap
} from 'lucide-react';
import type { AppDataset, AttendanceSession, CommitFn, Worker } from '../core/types';
import {
  compareWorkers,
  maskCCCD,
  matchesSearch,
  workerSearchableText
} from '../core/vietnamese';
import {
  addDaysISO,
  displayDDMM,
  displayDDMMYYYY,
  formatDurationHMM,
  formatDurationHMMParts,
  formatVND,
  formatWallClockRangeVietnamese,
  formatWallClockVietnamese,
  nowMinuteOfDayVN,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import {
  applyWebDraftRevalidation,
  clearWebCheckInDraft,
  draftSummaryCounts,
  hasMeaningfulWebDraftChanges,
  hasUnresolvedWebOperations,
  loadWebCheckInDraft,
  revalidateWebCheckInDraft,
  saveWebCheckInDraft,
  type WebCheckInDraft
} from '../core/checkInDraft';
import {
  applyWebCheckOutDraftRevalidation,
  checkoutDraftSummaryCounts,
  clearWebCheckOutDraft,
  hasMeaningfulWebCheckOutDraftChanges,
  hasUnresolvedWebCheckOutOperations,
  loadWebCheckOutDraft,
  revalidateWebCheckOutDraft,
  saveWebCheckOutDraft,
  type WebCheckOutDraft
} from '../core/checkoutDraft';
import {
  computeLiveDailyEstimate,
  dailySiteSummaryForWorker,
  dailySummaryForWorker,
  partitionAttendanceRows,
  ruleForDate,
  sessionCompletedMinutes,
  type AttendanceStatusFilter
} from '../core/payroll';
import { canonicalLegacyDefaultSiteId, sessionMatchesSite } from '../core/operations';
import {
  BulkCheckInModal,
  BulkCheckoutModal,
  CheckoutModal,
  DayDetailModal,
  QuickAddSessionModal
} from '../components/AttendanceModals';

interface AttendanceViewProps {
  dataset: AppDataset;
  selectedDate: string;
  selectedSiteId: string | null;
  operatorScopeId?: string | null;
  vaultReconcileRev?: number;
  onChangeDate: (iso: string) => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}

type StatusFilter = AttendanceStatusFilter;

function compactWorkerIdentity(w: Worker): string | null {
  const masked = w.cccd ? maskCCCD(w.cccd) : null;
  if (w.birthYear && masked) return `${w.birthYear} · ${masked}`;
  if (w.birthYear) return String(w.birthYear);
  if (masked) return masked;
  return null;
}

function formatNumberNoSymbol(vnd: number): string {
  return Math.round(vnd).toLocaleString('vi-VN');
}

/**
 * Casio LCD-style colon-only binary blinking (1,000 ms visible / 500 ms invisible = 1,500 ms cycle),
 * phase-aligned across all active durations via shared startTime = 0 and negative animationDelay.
 * Hour and minute digits remain continuously visible with zero layout shift; respects prefers-reduced-motion.
 */
const CasioColonDuration: React.FC<{ minutes: number; className?: string }> = ({ minutes, className = '' }) => {
  const colonRef = useRef<HTMLSpanElement | null>(null);
  const delayRef = useRef<string | null>(null);
  if (delayRef.current === null) {
    delayRef.current = `-${Math.floor(performance.now()) % 1500}ms`;
  }
  useEffect(() => {
    const el = colonRef.current;
    if (!el || typeof el.getAnimations !== 'function') return;
    for (const anim of el.getAnimations()) {
      anim.startTime = 0;
    }
  }, []);
  const { hours, minutes: mm } = formatDurationHMMParts(minutes);
  return (
    <span className={`tabular-nums inline-flex items-baseline ${className}`} aria-label={`${hours}:${mm}`}>
      <span>{hours}</span>
      <span
        ref={colonRef}
        className="animate-casio-colon-blink"
        style={{ animationDelay: delayRef.current }}
        aria-hidden="true"
      >
        :
      </span>
      <span>{mm}</span>
    </span>
  );
};

export const AttendanceView: React.FC<AttendanceViewProps> = ({
  dataset,
  selectedDate,
  selectedSiteId,
  operatorScopeId = null,
  vaultReconcileRev = 0,
  onChangeDate,
  onCommit,
  onRefresh
}) => {
  const today = todayVN();
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState<StatusFilter>('all');

  const [showCheckIn, setShowCheckIn] = useState(false);
  const [draftRev, setDraftRev] = useState(0);
  const [showDiscardConfirm, setShowDiscardConfirm] = useState(false);
  const [showBulkOut, setShowBulkOut] = useState(false);
  const [checkoutDraftRev, setCheckoutDraftRev] = useState(0);
  const [showDiscardCheckoutConfirm, setShowDiscardCheckoutConfirm] = useState(false);

  const handleDraftChanged = useCallback(() => {
    setDraftRev((v) => v + 1);
  }, []);

  const handleCloseCheckIn = useCallback(() => {
    setShowCheckIn(false);
    setDraftRev((v) => v + 1);
  }, []);

  const handleCheckoutDraftChanged = useCallback(() => {
    setCheckoutDraftRev((v) => v + 1);
  }, []);

  const handleCloseBulkOut = useCallback(() => {
    setShowBulkOut(false);
    setCheckoutDraftRev((v) => v + 1);
  }, []);

  const savedDraft: WebCheckInDraft | null = useMemo(() => {
    void draftRev;
    void vaultReconcileRev;
    const loaded = loadWebCheckInDraft(selectedSiteId, undefined, operatorScopeId);
    if (!loaded || !hasMeaningfulWebDraftChanges(loaded)) return null;
    if (!showCheckIn && hasUnresolvedWebOperations(loaded)) {
      const reval = revalidateWebCheckInDraft(loaded, dataset);
      const { nextDraft, didChange } = applyWebDraftRevalidation(loaded, reval);
      if (didChange) {
        if (!nextDraft) {
          clearWebCheckInDraft(selectedSiteId, undefined, operatorScopeId);
          return null;
        }
        saveWebCheckInDraft(nextDraft);
        return nextDraft;
      }
    }
    return loaded;
  }, [selectedSiteId, operatorScopeId, draftRev, vaultReconcileRev, showCheckIn, dataset]);

  const savedCheckoutDraft: WebCheckOutDraft | null = useMemo(() => {
    void checkoutDraftRev;
    void vaultReconcileRev;
    const loaded = loadWebCheckOutDraft(selectedSiteId, undefined, operatorScopeId);
    if (!loaded || (!hasMeaningfulWebCheckOutDraftChanges(loaded) && Object.keys(loaded.failedMessagesBySessionId || {}).length === 0)) {
      return null;
    }
    if (!showBulkOut && hasUnresolvedWebCheckOutOperations(loaded)) {
      const reval = revalidateWebCheckOutDraft(loaded, dataset);
      const { nextDraft, didChange } = applyWebCheckOutDraftRevalidation(loaded, reval);
      if (didChange) {
        if (!nextDraft) {
          clearWebCheckOutDraft(selectedSiteId, undefined, operatorScopeId);
          return null;
        }
        saveWebCheckOutDraft(nextDraft);
        return nextDraft;
      }
    }
    return loaded;
  }, [selectedSiteId, operatorScopeId, checkoutDraftRev, vaultReconcileRev, showBulkOut, dataset]);

  const activeSiteName = useMemo(() => {
    if (!selectedSiteId) return 'Mặc định';
    return dataset.sites.find((s) => s.id === selectedSiteId)?.name || 'Site hiện tại';
  }, [dataset.sites, selectedSiteId]);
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
    const q = search.trim();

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
        if (!q) return true;
        if (matchesSearch(q, workerSearchableText(row.worker))) return true;
        const eqCodes = row.summary.sessions
          .map((s) => (s.equipmentId ? eqById.get(s.equipmentId) : ''))
          .filter(Boolean)
          .join(' ');
        return Boolean(eqCodes && matchesSearch(q, eqCodes));
      });
  }, [dataset, selectedDate, selectedSiteId, legacyDefaultSiteId, search, eqById]);

  const counts = useMemo(() => {
    let active = 0;
    let completed = 0;
    let incomplete = 0;
    let incompleteOnly = 0;
    let totalCompletedMinutes = 0;
    let totalOfficialWage = 0;
    let completedOnlyWage = 0;
    let liveEstimatedMinutes = 0;
    let liveEstimatedWage = 0;

    for (const r of dayRows) {
      if (r.summary.hasActiveSession) active++;
      if (r.summary.hasIncompleteSession) incomplete++;
      if (!r.summary.hasActiveSession && r.summary.hasIncompleteSession) incompleteOnly++;
      if (!r.summary.hasActiveSession && !r.summary.hasIncompleteSession && r.summary.status === 'completed') {
        completed++;
        completedOnlyWage += r.summary.dailyWageVND;
      }

      totalCompletedMinutes += r.summary.totalCompletedMinutes;
      totalOfficialWage += r.summary.dailyWageVND;

      if (r.activeSession) {
        const est = computeLiveDailyEstimate(
          r.summary.totalCompletedMinutes,
          r.activeSession.startMinute,
          r.summary.workDate,
          dayRule,
          liveNow,
          r.activeSession.scheduledEndMinute
        );
        liveEstimatedMinutes += est.cumulativeMinutes;
        liveEstimatedWage += est.estimatedWageVND;
      } else {
        liveEstimatedMinutes += r.summary.totalCompletedMinutes;
        liveEstimatedWage += r.summary.dailyWageVND;
      }
    }

    return {
      total: dayRows.length,
      active,
      completed,
      incomplete,
      incompleteOnly,
      totalCompletedMinutes,
      totalOfficialWage,
      completedOnlyWage,
      liveEstimatedMinutes,
      liveEstimatedWage
    };
  }, [dayRows, dayRule, liveNow]);

  const groupedVisible = useMemo(
    () => partitionAttendanceRows(dayRows, statusFilter),
    [dayRows, statusFilter]
  );

  const hasAnyVisible =
    groupedVisible.activeRows.length > 0 ||
    groupedVisible.incompleteRows.length > 0 ||
    groupedVisible.completedRows.length > 0;

  const isToday = selectedDate === today;
  const headlineWageVND = counts.active > 0 ? counts.liveEstimatedWage : counts.totalOfficialWage;
  const headlineMinutes = counts.active > 0 ? counts.liveEstimatedMinutes : counts.totalCompletedMinutes;
  const headlineLabel = counts.active > 0 ? 'Lương ngày tạm tính' : 'Tổng lương ngày';

  const activePct = counts.total > 0 ? (counts.active / counts.total) * 100 : 0;
  const completedPct = counts.total > 0 ? (counts.completed / counts.total) * 100 : 0;
  const incompletePct = counts.total > 0 ? (counts.incompleteOnly / counts.total) * 100 : 0;

  return (
    <div className="space-y-3.5 pb-6 md:pb-8">
      {/* Mobile Sticky Top Attendance Command Bar (v2.10.1 — replaces floating bottom dock, zero overlap) */}
      <div
        data-testid="mobile-attendance-top-bar"
        className="md:hidden sticky top-[3.25rem] z-20 -mx-3 px-3 py-2 bg-[var(--color-canvas)]/95 backdrop-blur-xs border-b border-[var(--color-hairline)]"
      >
        <div className="grid grid-cols-2 gap-2.5">
          <button
            type="button"
            data-testid="mobile-top-checkin-btn"
            onClick={() => setShowCheckIn(true)}
            aria-label="Vào ca"
            className="h-11 px-3.5 rounded-[10px] il-btn-primary text-[0.9375rem] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
          >
            <Plus className="w-4 h-4 stroke-[2.5] shrink-0" />
            <span className="truncate">Vào ca</span>
          </button>
          <button
            type="button"
            data-testid="mobile-top-checkout-btn"
            disabled={counts.active === 0 && !savedCheckoutDraft}
            onClick={() => setShowBulkOut(true)}
            aria-label={`Ra ca (${counts.active} người đang làm)`}
            className={`h-11 px-3.5 rounded-[10px] text-[0.9375rem] font-semibold inline-flex items-center justify-center gap-1.5 tabular-nums border cursor-pointer disabled:cursor-not-allowed ${
              counts.active > 0 || savedCheckoutDraft
                ? 'il-btn-destructive-soft'
                : 'il-surface-muted border-[var(--color-border)] text-[var(--color-ink-muted)]'
            }`}
          >
            <Square className="w-3 h-3 fill-current shrink-0" />
            <span className="truncate">Ra ca ({counts.active})</span>
          </button>
        </div>
      </div>

      {/* 0. Unified Operational Recovery Dock — Supports Check-In & Check-Out Coexistence (Gemini Mineral & Marine v2.10.0) */}
      {(savedDraft || savedCheckoutDraft) && (
        <section
          data-testid="attendance-recovery-dock"
          className="il-grouped-card divide-y divide-[var(--color-hairline)]"
        >
          {savedDraft && (() => {
            const summary = draftSummaryCounts(savedDraft);
            const siteLabel =
              (savedDraft.siteId && dataset.sites.find((s) => s.id === savedDraft.siteId)?.name) || activeSiteName;
            const hasUnresolved = summary.unresolvedCount > 0;
            const hasNested = Boolean(savedDraft.nestedNewWorker.fullName.trim());
            return (
              <div
                data-testid="checkin-draft-recovery-banner"
                className="flex items-stretch bg-[var(--color-surface)]"
              >
                <div className={`w-1 shrink-0 ${hasUnresolved ? 'bg-[var(--color-warning)]' : 'bg-[var(--color-primary)]'}`} />
                <div className="flex-1 min-w-0 px-4 py-3 space-y-2">
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <p className="inline-flex items-center gap-1.5 text-[0.9375rem] font-bold text-[var(--color-ink-primary)]">
                        {hasUnresolved ? (
                          <AlertTriangle className="w-4 h-4 text-[var(--color-warning)] shrink-0" />
                        ) : (
                          <FileText className="w-4 h-4 text-[var(--color-primary-text)] shrink-0" />
                        )}
                        <span>{hasUnresolved ? 'Vào ca cần đối chiếu' : 'Vào ca đang nhập dở'}</span>
                      </p>
                      <p className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)] tabular-nums mt-0.5 flex items-center gap-2 flex-wrap">
                        <span>Ngày {displayDDMMYYYY(savedDraft.workDate)} · {siteLabel}</span>
                        <span className="inline-flex items-center gap-1 text-[var(--color-ink-primary)] font-semibold">
                          <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" />
                          {formatWallClockVietnamese(savedDraft.startMinute)}
                        </span>
                        <span>· {summary.selectedWorkers} nhân công · {summary.assignedEquipment} máy</span>
                        {hasNested && <span className="text-[var(--color-primary-text)] font-semibold">· Đang thêm người</span>}
                        {hasUnresolved && <span className="text-[var(--color-warning)] font-semibold">· {summary.unresolvedCount} chờ đối chiếu</span>}
                      </p>
                    </div>
                    {!hasUnresolved && !showDiscardConfirm && (
                      <button
                        type="button"
                        data-testid="discard-checkin-draft-btn"
                        onClick={() => setShowDiscardConfirm(true)}
                        className="h-8 px-2.5 rounded-[7px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.75rem] font-semibold text-[var(--color-ink-secondary)] hover:text-[var(--color-destructive)] il-transition cursor-pointer shrink-0"
                      >
                        Hủy nháp
                      </button>
                    )}
                  </div>

                  {showDiscardConfirm && !hasUnresolved ? (
                    <div
                      data-testid="discard-draft-inline-confirm"
                      className="p-2.5 rounded-[8px] bg-[var(--color-surface-subtle)] border border-[var(--color-destructive-border)] flex flex-col sm:flex-row sm:items-center justify-between gap-2 text-[0.8125rem]"
                    >
                      <span className="text-[var(--color-ink-secondary)]">
                        Bản nháp vào ca sẽ bị bỏ. Chấm công đã lưu và danh bạ không bị ảnh hưởng.
                      </span>
                      <div className="flex items-center gap-2 shrink-0">
                        <button
                          type="button"
                          onClick={() => setShowDiscardConfirm(false)}
                          className="h-8 px-3 rounded-[7px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.75rem] font-semibold text-[var(--color-ink-primary)] cursor-pointer"
                        >
                          Tiếp tục nhập
                        </button>
                        <button
                          type="button"
                          data-testid="confirm-discard-checkin-draft-btn"
                          onClick={() => {
                            if (!hasUnresolvedWebOperations(savedDraft)) {
                              clearWebCheckInDraft(savedDraft.siteId, undefined, operatorScopeId);
                              setShowDiscardConfirm(false);
                              setDraftRev((v) => v + 1);
                            }
                          }}
                          className="h-8 px-3 rounded-[7px] il-btn-destructive-solid text-[0.75rem] font-semibold cursor-pointer"
                        >
                          Xác nhận hủy
                        </button>
                      </div>
                    </div>
                  ) : (
                    <button
                      type="button"
                      data-testid="resume-checkin-draft-btn"
                      onClick={() => setShowCheckIn(true)}
                      className="w-full sm:w-auto min-h-9 px-3.5 rounded-[8px] il-btn-primary text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
                    >
                      <span>{hasUnresolved ? 'Mở Vào ca để đối chiếu' : 'Tiếp tục vào ca'}</span>
                      <ArrowRight className="w-3.5 h-3.5" />
                    </button>
                  )}
                </div>
              </div>
            );
          })()}

          {savedCheckoutDraft && (() => {
            const coSummary = checkoutDraftSummaryCounts(savedCheckoutDraft);
            const siteLabel =
              (savedCheckoutDraft.siteId && dataset.sites.find((s) => s.id === savedCheckoutDraft.siteId)?.name) || activeSiteName;
            const hasUnresolved = coSummary.unresolvedCount > 0;
            return (
              <div
                data-testid="checkout-draft-recovery-banner"
                className="flex items-stretch bg-[var(--color-surface)]"
              >
                <div className={`w-1 shrink-0 ${hasUnresolved ? 'bg-[var(--color-warning)]' : 'bg-[var(--color-destructive)]'}`} />
                <div className="flex-1 min-w-0 px-4 py-3 space-y-2">
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <p className="inline-flex items-center gap-1.5 text-[0.9375rem] font-bold text-[var(--color-ink-primary)]">
                        {hasUnresolved ? (
                          <AlertTriangle className="w-4 h-4 text-[var(--color-warning)] shrink-0" />
                        ) : (
                          <LogOut className="w-4 h-4 text-[var(--color-destructive)] shrink-0" />
                        )}
                        <span>{hasUnresolved ? 'Ra ca cần đối chiếu' : 'Ra ca đang nhập dở'}</span>
                      </p>
                      <p className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)] tabular-nums mt-0.5 flex items-center gap-2 flex-wrap">
                        <span>Ngày {displayDDMMYYYY(savedCheckoutDraft.workDate)} · {siteLabel}</span>
                        <span className="inline-flex items-center gap-1 text-[var(--color-ink-primary)] font-semibold">
                          <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" />
                          {formatWallClockVietnamese(savedCheckoutDraft.sharedEndMinute)}
                        </span>
                        <span>· {coSummary.selectedSessions} phiên</span>
                        {hasUnresolved && <span className="text-[var(--color-warning)] font-semibold">· {coSummary.unresolvedCount} chờ đối chiếu</span>}
                      </p>
                    </div>
                    {!hasUnresolved && !showDiscardCheckoutConfirm && (
                      <button
                        type="button"
                        data-testid="discard-checkout-draft-btn"
                        onClick={() => setShowDiscardCheckoutConfirm(true)}
                        className="h-8 px-2.5 rounded-[7px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.75rem] font-semibold text-[var(--color-ink-secondary)] hover:text-[var(--color-destructive)] il-transition cursor-pointer shrink-0"
                      >
                        Hủy nháp
                      </button>
                    )}
                  </div>

                  {showDiscardCheckoutConfirm && !hasUnresolved ? (
                    <div
                      data-testid="discard-checkout-draft-inline-confirm"
                      className="p-2.5 rounded-[8px] bg-[var(--color-surface-subtle)] border border-[var(--color-destructive-border)] flex flex-col sm:flex-row sm:items-center justify-between gap-2 text-[0.8125rem]"
                    >
                      <span className="text-[var(--color-ink-secondary)]">
                        Bản nháp ra ca sẽ bị bỏ. Các phiên đã chốt trước đó không bị hoàn tác.
                      </span>
                      <div className="flex items-center gap-2 shrink-0">
                        <button
                          type="button"
                          onClick={() => setShowDiscardCheckoutConfirm(false)}
                          className="h-8 px-3 rounded-[7px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.75rem] font-semibold text-[var(--color-ink-primary)] cursor-pointer"
                        >
                          Tiếp tục nhập
                        </button>
                        <button
                          type="button"
                          data-testid="confirm-discard-checkout-draft-btn"
                          onClick={() => {
                            if (!hasUnresolvedWebCheckOutOperations(savedCheckoutDraft)) {
                              clearWebCheckOutDraft(savedCheckoutDraft.siteId, undefined, operatorScopeId);
                              setShowDiscardCheckoutConfirm(false);
                              setCheckoutDraftRev((v) => v + 1);
                            }
                          }}
                          className="h-8 px-3 rounded-[7px] il-btn-destructive-solid text-[0.75rem] font-semibold cursor-pointer"
                        >
                          Xác nhận hủy
                        </button>
                      </div>
                    </div>
                  ) : (
                    <button
                      type="button"
                      data-testid="resume-checkout-draft-btn"
                      onClick={() => setShowBulkOut(true)}
                      className="w-full sm:w-auto min-h-9 px-3.5 rounded-[8px] il-btn-destructive-solid text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
                    >
                      <span>{hasUnresolved ? 'Mở Ra ca để đối chiếu' : 'Tiếp tục ra ca'}</span>
                      <ArrowRight className="w-3.5 h-3.5" />
                    </button>
                  )}
                </div>
              </div>
            );
          })()}
        </section>
      )}

      {/* 1. Hero Daily Summary Card */}
      <section className="il-hero-card px-4 py-3.5 sm:px-5 sm:py-4 space-y-3">
        {/* Top Row: Date Scrubber + Desktop Action Pills */}
        <div className="flex items-center justify-between gap-2 flex-wrap">
          <div className="flex items-center justify-between w-full md:w-auto gap-2">
            <button
              type="button"
              onClick={() => onChangeDate(addDaysISO(selectedDate, -1))}
              aria-label="Ngày trước"
              className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] hover:opacity-85 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer shrink-0"
            >
              <ChevronLeft className="w-4 h-4" />
            </button>

            <div className="flex items-center gap-2 min-w-0">
              <label className="inline-flex items-center gap-1.5 cursor-pointer">
                <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] whitespace-nowrap">
                  {weekdayVietnamese(selectedDate)}, {displayDDMM(selectedDate)}
                </span>
                <input
                  type="date"
                  max={today}
                  value={selectedDate}
                  onChange={(e) => e.target.value && onChangeDate(e.target.value)}
                  aria-label="Chọn ngày chấm công"
                  className="w-5 h-5 opacity-60 hover:opacity-100 cursor-pointer bg-transparent"
                />
              </label>
              {isToday ? (
                <span className="text-[0.8125rem] font-semibold text-[var(--color-primary-text)] whitespace-nowrap">
                  · Hôm nay
                </span>
              ) : (
                <button
                  type="button"
                  onClick={() => onChangeDate(today)}
                  className="px-2.5 py-0.5 rounded-full il-btn-soft-primary text-[0.75rem] font-semibold whitespace-nowrap cursor-pointer"
                >
                  Hôm nay
                </button>
              )}
            </div>

            <button
              type="button"
              disabled={selectedDate >= today}
              onClick={() => onChangeDate(addDaysISO(selectedDate, 1))}
              aria-label="Ngày sau"
              className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] hover:opacity-85 disabled:opacity-35 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer shrink-0"
            >
              <ChevronRight className="w-4 h-4" />
            </button>
          </div>

          {/* Desktop Primary Actions — Restrained Capsules */}
          <div className="hidden md:flex items-center gap-2">
            <button
              type="button"
              disabled={counts.active === 0 && !savedCheckoutDraft}
              onClick={() => setShowBulkOut(true)}
              className={`h-10 px-4 rounded-full text-[0.875rem] font-semibold inline-flex items-center gap-1.5 tabular-nums il-transition cursor-pointer disabled:opacity-40 ${
                counts.active > 0 || savedCheckoutDraft
                  ? 'il-btn-destructive-soft'
                  : 'il-surface-muted text-[var(--color-ink-muted)]'
              }`}
            >
              <Square className="w-3.5 h-3.5 fill-current" />
              <span>Ra ca ({counts.active})</span>
            </button>
            <button
              type="button"
              onClick={() => setShowCheckIn(true)}
              className="h-10 px-4 rounded-full il-btn-primary text-[0.875rem] font-semibold inline-flex items-center gap-1.5 il-transition cursor-pointer"
            >
              <Plus className="w-4 h-4 stroke-[2.5]" />
              <span>Vào ca</span>
            </button>
          </div>
        </div>

        {/* Hero Metric + Live Workforce Snapshot */}
        <div className="flex items-end justify-between gap-3">
          <div className="min-w-0">
            <p className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)] whitespace-nowrap">{headlineLabel}</p>
            <p className="il-font-rounded text-[1.625rem] sm:text-[1.875rem] leading-[1.1] font-bold tracking-[-0.03em] text-[var(--color-ink-primary)] mt-0.5 whitespace-nowrap">
              {formatNumberNoSymbol(headlineWageVND)}{' '}
              <span className="text-[1rem] sm:text-[1.0625rem] font-semibold text-[var(--color-ink-secondary)]">đ</span>
            </p>
          </div>

          <div className="text-right space-y-1 shrink-0">
            {counts.active > 0 ? (
              <p className="flex items-center justify-end gap-1.5 text-[0.8125rem] font-semibold tabular-nums text-[var(--color-active)] whitespace-nowrap">
                <span className="w-1.5 h-1.5 rounded-full bg-[var(--color-active)]" />
                <span>{counts.active} đang làm</span>
              </p>
            ) : counts.incomplete > 0 ? (
              <p className="flex items-center justify-end gap-1.5 text-[0.8125rem] font-semibold tabular-nums text-[var(--color-warning)] whitespace-nowrap">
                <span className="w-1.5 h-1.5 rounded-full bg-[var(--color-warning)]" />
                <span>{counts.incomplete} thiếu giờ</span>
              </p>
            ) : (
              <p className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-ink-primary)] whitespace-nowrap">
                {counts.total} người đi làm
              </p>
            )}
            <p className="flex items-center justify-end gap-1.5 text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-secondary)] whitespace-nowrap">
              <span>{counts.completed} đã xong ·</span>
              <span className="inline-flex items-center gap-1 text-[var(--color-ink-primary)] font-semibold" aria-label={`Tổng thời lượng ${formatDurationHMM(headlineMinutes)}`}>
                <Timer className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" aria-hidden="true" />
                {formatDurationHMM(headlineMinutes)}
              </span>
            </p>
          </div>
        </div>

        {/* Sleek Apple-Health Real-Data Proportion Capsule Bar */}
        <div className="h-[5px] w-full rounded-full bg-[var(--color-surface-muted)] overflow-hidden flex gap-[3px]">
          {activePct > 0 && (
            <div
              className="h-full rounded-full bg-[var(--color-active)]"
              style={{ width: `${activePct}%` }}
            />
          )}
          {completedPct > 0 && (
            <div
              className="h-full rounded-full bg-[var(--color-primary)]/75"
              style={{ width: `${completedPct}%` }}
            />
          )}
          {incompletePct > 0 && (
            <div
              className="h-full rounded-full bg-[var(--color-warning)]"
              style={{ width: `${incompletePct}%` }}
            />
          )}
        </div>
      </section>

      {/* 2. Search & Connected Segmented Filter (Linear + Things 3) */}
      <div className="flex flex-col sm:flex-row gap-2 items-stretch sm:items-center justify-between">
        <div className="relative flex-1 sm:max-w-sm">
          <Search className="w-4 h-4 text-[var(--color-ink-muted)] absolute left-3.5 top-1/2 -translate-y-1/2 pointer-events-none" />
          <input
            type="text"
            placeholder="Tìm tên, năm sinh, CCCD, mã máy…"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full h-10 pl-10 pr-3 rounded-[12px] border border-[var(--color-border)] bg-[var(--color-surface)] text-[0.875rem] text-[var(--color-ink-primary)] placeholder:text-[var(--color-ink-muted)] focus:outline-none focus:border-[var(--color-primary-border)]"
          />
        </div>

        <div className="il-segmented w-full sm:w-auto overflow-x-auto">
          {(
            [
              ['all', `Tất cả · ${counts.total}`],
              ['active', `Đang làm · ${counts.active}`],
              ['completed', `Đã xong · ${counts.completed}`],
              ...(counts.incomplete > 0 ? ([['incomplete', `Thiếu giờ · ${counts.incomplete}`]] as const) : [])
            ] as ReadonlyArray<readonly [StatusFilter, string]>
          ).map(([key, label]) => (
            <button
              key={key}
              type="button"
              onClick={() => setStatusFilter(key)}
              className={`flex-1 sm:flex-initial min-h-8.5 px-3 rounded-[8px] text-[0.8125rem] font-semibold tabular-nums whitespace-nowrap il-transition cursor-pointer ${
                statusFilter === key
                  ? 'il-segmented-active'
                  : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
              }`}
            >
              {label}
            </button>
          ))}
        </div>
      </div>

      {/* 3. Empty State */}
      {!hasAnyVisible ? (
        <div className="il-card p-6 text-center space-y-1.5">
          <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
            Chưa có chấm công hoàn tất ngày {displayDDMMYYYY(selectedDate)}
          </p>
          <p className="text-[0.8125rem] text-[var(--color-ink-secondary)]">
            {savedDraft
              ? 'Tiếp tục bản nháp ở trên để hoàn tất vào ca.'
              : 'Nhấn Vào ca để bắt đầu ghi nhận chấm công.'}
          </p>
        </div>
      ) : (
        <div className="space-y-4">
          {/* 3A. Active Workers — Timery + Copilot Money Individual Cards (Responsive 1-col Mobile / 2-col Desktop) */}
          {groupedVisible.activeRows.length > 0 && (
            <section className="space-y-2">
              <div className="flex items-baseline justify-between px-1">
                <h2 className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-ink-secondary)]">
                  {statusFilter === 'incomplete'
                    ? `Đang làm · cần bổ sung giờ (${groupedVisible.activeRows.length})`
                    : `Đang làm · ${groupedVisible.activeRows.length}`}
                </h2>
                <span className="text-[0.75rem] font-medium text-[var(--color-ink-muted)]">
                  Cập nhật từng phút
                </span>
              </div>

              <div className="grid grid-cols-1 md:grid-cols-2 gap-2.5">
                {groupedVisible.activeRows.map(({ worker, summary, activeSession }) => {
                  const liveEst = computeLiveDailyEstimate(
                    summary.totalCompletedMinutes,
                    activeSession?.startMinute,
                    summary.workDate,
                    dayRule,
                    liveNow,
                    activeSession?.scheduledEndMinute
                  );
                  const idText = compactWorkerIdentity(worker);
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="il-card flex items-stretch cursor-pointer hover:border-[var(--color-border-strong)] il-transition"
                    >
                      {/* Timery Leading Emerald Bar */}
                      <div className="pl-2.5 py-3 flex items-stretch shrink-0">
                        <div className="w-[3.5px] rounded-full bg-[var(--color-active)]" />
                      </div>

                      <div className="flex-1 min-w-0 pl-3 pr-3.5 py-3 space-y-2">
                        {/* Identity + Soft Circular Stop Button */}
                        <div className="flex items-center justify-between gap-2">
                          <div className="min-w-0 flex items-baseline gap-1.5 flex-wrap">
                            <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] leading-snug">
                              {worker.fullName}
                            </span>
                            {idText && (
                              <span className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-muted)]">
                                {idText}
                              </span>
                            )}
                          </div>

                          <div className="flex items-center gap-1 shrink-0">
                            {activeSession && (
                              <button
                                type="button"
                                onClick={(e) => {
                                  e.stopPropagation();
                                  setCheckoutTarget({ worker, session: activeSession });
                                }}
                                aria-label={`Trả máy và ra ca cho ${worker.fullName}`}
                                title="Ra ca"
                                className="w-8.5 h-8.5 rounded-full il-btn-destructive-soft inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                              >
                                <Square className="w-3 h-3 fill-current" />
                              </button>
                            )}
                            <button
                              type="button"
                              onClick={(e) => {
                                e.stopPropagation();
                                setDetailWorker(worker);
                              }}
                              aria-label={`Sửa chấm công của ${worker.fullName}`}
                              title="Chi tiết & sửa"
                              className="hidden md:inline-flex w-8.5 h-8.5 rounded-full bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                            >
                              <Pencil className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        </div>

                        {/* Clean Session Lines — Clock icon + Vietnamese wall-clock vs Timer icon + H:MM duration */}
                        <div className="space-y-1">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="space-y-1">
                              <div className="flex items-center justify-between gap-2 text-[0.8125rem] tabular-nums">
                                {s.state === 'active' ? (
                                  <span className="inline-flex items-center gap-2 flex-wrap">
                                    <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)]" aria-label={`Giờ vào ${formatWallClockVietnamese(s.startMinute ?? 0)}`}>
                                      <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                      {formatWallClockVietnamese(s.startMinute ?? 0)}
                                    </span>
                                    {summary.workDate === today && (s.startMinute ?? 0) > nowMinuteOfDayVN(liveNow) && (
                                      <span className="text-[0.75rem] font-semibold text-[var(--color-warning)]">Sắp vào</span>
                                    )}
                                    <span className="inline-flex items-center gap-1 text-[var(--color-active)]">
                                      <Timer className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                      <CasioColonDuration
                                        minutes={computeLiveDailyEstimate(0, s.startMinute, summary.workDate, dayRule, liveNow, s.scheduledEndMinute).activeElapsedMinutes}
                                        className="il-font-rounded font-bold"
                                      />
                                    </span>
                                  </span>
                                ) : s.state === 'completed' ? (
                                  <span className="inline-flex items-center gap-2 flex-wrap">
                                    <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)]" aria-label={`Khung giờ ${formatWallClockRangeVietnamese(s)}`}>
                                      <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                      {formatWallClockRangeVietnamese(s)}
                                    </span>
                                    <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)]" aria-label={`Thời lượng ${formatDurationHMM(sessionCompletedMinutes(s))}`}>
                                      <Timer className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                      {formatDurationHMM(sessionCompletedMinutes(s))}
                                    </span>
                                  </span>
                                ) : (
                                  <span className="inline-flex items-center gap-1.5 font-semibold text-[var(--color-warning)]">
                                    <Clock className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                    <span>{formatWallClockRangeVietnamese(s)}</span>
                                    <span className="text-[0.75rem] font-semibold">· Thiếu giờ</span>
                                  </span>
                                )}

                                {s.equipmentId && eqById.get(s.equipmentId) ? (
                                  <span className="inline-flex items-center gap-1 text-[var(--color-ink-secondary)] il-font-rounded font-semibold shrink-0">
                                    <Camera className="w-3 h-3 text-[var(--color-ink-muted)]" />
                                    {eqById.get(s.equipmentId)}
                                  </span>
                                ) : (
                                  <span className="text-[0.75rem] font-semibold text-[var(--color-warning)] shrink-0">
                                    Thiếu máy
                                  </span>
                                )}
                              </div>
                              {s.state === 'active' && s.scheduledEndMinute != null && (
                                <div
                                  data-testid={`scheduled-checkout-badge-${s.id}`}
                                  className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] text-[0.71875rem] font-semibold tabular-nums"
                                >
                                  <Clock className="w-3 h-3 shrink-0" aria-hidden="true" />
                                  <span>Tự ra ca lúc {formatWallClockVietnamese(s.scheduledEndMinute)}</span>
                                </div>
                              )}
                            </div>
                          ))}
                        </div>

                        <div className="h-[1px] bg-[var(--color-hairline)]" />

                        {/* Balanced Footer: Timer icon + colon-blinking cumulative duration + continuously visible ~wage */}
                        <div className="flex items-center justify-between gap-2">
                          <div className="inline-flex items-center gap-1.5 text-[0.8125rem]">
                            <span className="font-medium text-[var(--color-ink-secondary)]">Tổng</span>
                            <span className="inline-flex items-center gap-1 text-[var(--color-active)]">
                              <Timer className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                              <CasioColonDuration
                                minutes={liveEst.cumulativeMinutes}
                                className="il-font-rounded text-[0.875rem] font-bold"
                              />
                            </span>
                            {liveEst.reachedThreshold && (
                              <Zap className="w-3.5 h-3.5 text-[var(--color-warning)] fill-[var(--color-warning)] shrink-0" aria-label="Đã đạt 8 giờ" />
                            )}
                          </div>

                          <span
                            className="il-font-rounded text-[0.9375rem] font-bold text-[var(--color-primary-text)] tabular-nums"
                            aria-label={`Ước tính ${formatVND(liveEst.estimatedWageVND)}`}
                          >
                            <span className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)]">~</span>
                            <span>{formatVND(liveEst.estimatedWageVND)}</span>
                          </span>
                        </div>
                      </div>
                    </div>
                  );
                })}
              </div>
            </section>
          )}

          {/* 3B. Incomplete Workers — Amber Leading Bar */}
          {groupedVisible.incompleteRows.length > 0 && (
            <section className="space-y-2">
              <div className="flex items-baseline justify-between px-1">
                <h2 className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-warning)]">
                  Chưa chốt giờ · {groupedVisible.incompleteRows.length}
                </h2>
                <span className="text-[0.75rem] font-medium text-[var(--color-ink-muted)]">
                  Chạm để bổ sung
                </span>
              </div>

              <div className="grid grid-cols-1 md:grid-cols-2 gap-2.5">
                {groupedVisible.incompleteRows.map(({ worker, summary }) => {
                  const idText = compactWorkerIdentity(worker);
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="il-card flex items-stretch cursor-pointer border-[var(--color-warning)]/35"
                    >
                      <div className="pl-2.5 py-3 flex items-stretch shrink-0">
                        <div className="w-[3.5px] rounded-full bg-[var(--color-warning)]" />
                      </div>
                      <div className="flex-1 min-w-0 pl-3 pr-3.5 py-3 space-y-1.5">
                        <div className="flex items-center justify-between gap-2">
                          <div className="min-w-0 flex items-baseline gap-1.5 flex-wrap">
                            <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
                              {worker.fullName}
                            </span>
                            {idText && (
                              <span className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-muted)]">
                                {idText}
                              </span>
                            )}
                          </div>
                          <div className="flex items-center gap-1.5 shrink-0">
                            {!worker.deletedAt && (
                              <button
                                type="button"
                                onClick={(e) => {
                                  e.stopPropagation();
                                  setQuickAddWorker(worker);
                                }}
                                aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                                title="Thêm phiên mới"
                                className="w-8 h-8 rounded-full il-btn-soft-primary inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                              >
                                <Plus className="w-3.5 h-3.5 stroke-[2.5]" />
                              </button>
                            )}
                            <button
                              type="button"
                              onClick={(e) => {
                                e.stopPropagation();
                                setDetailWorker(worker);
                              }}
                              aria-label={`Sửa chấm công của ${worker.fullName}`}
                              title="Chi tiết & sửa"
                              className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                            >
                              <Pencil className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        </div>
                        <div className="space-y-1 text-[0.8125rem] tabular-nums">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="flex items-center justify-between gap-2">
                              {s.state === 'completed' ? (
                                <span className="inline-flex items-center gap-2 flex-wrap">
                                  <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)]">
                                    <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                    {formatWallClockRangeVietnamese(s)}
                                  </span>
                                  <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)]">
                                    <Timer className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                    {formatDurationHMM(sessionCompletedMinutes(s))}
                                  </span>
                                </span>
                              ) : (
                                <span className="inline-flex items-center gap-1 font-semibold text-[var(--color-warning)]">
                                  <Clock className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                  {formatWallClockRangeVietnamese(s)}
                                </span>
                              )}
                              {s.equipmentId && eqById.get(s.equipmentId) ? (
                                <span className="inline-flex items-center gap-1 text-[var(--color-ink-secondary)] il-font-rounded font-semibold shrink-0">
                                  <Camera className="w-3 h-3 text-[var(--color-ink-muted)]" />
                                  {eqById.get(s.equipmentId)}
                                </span>
                              ) : (
                                <span className="text-[0.75rem] font-semibold text-[var(--color-warning)] shrink-0">
                                  Thiếu máy
                                </span>
                              )}
                            </div>
                          ))}
                        </div>
                        <div className="h-[1px] bg-[var(--color-hairline)]" />
                        <div className="flex items-center justify-between gap-2 text-[0.8125rem]">
                          <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-ink-secondary)]">
                            <Timer className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" aria-hidden="true" />
                            <span>Tổng {formatDurationHMM(summary.totalCompletedMinutes)}</span>
                          </span>
                          <span className="il-font-rounded text-[0.9375rem] font-bold text-[var(--color-primary-text)]">
                            {formatVND(summary.dailyWageVND)}
                          </span>
                        </div>
                      </div>
                    </div>
                  );
                })}
              </div>
            </section>
          )}

          {/* 3C. Completed Workers — Things 3 Calm Grouped Container (v2.8.2 3-Area Hierarchy) */}
          {groupedVisible.completedRows.length > 0 && (
            <section className="space-y-2">
              <div className="flex items-baseline justify-between px-1">
                <h2 className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-ink-secondary)]">
                  Đã hoàn tất · {groupedVisible.completedRows.length}
                </h2>
                <span className="il-font-rounded text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">
                  {formatVND(counts.completedOnlyWage)}
                </span>
              </div>

              <div className="il-grouped-card divide-y divide-[var(--color-hairline)]">
                {groupedVisible.completedRows.map(({ worker, summary }) => {
                  const idText = compactWorkerIdentity(worker);
                  const reachedEight = summary.totalCompletedMinutes >= 480;
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="px-4 py-3 hover:bg-[var(--color-surface-subtle)] il-transition cursor-pointer flex items-center gap-3"
                    >
                      {/* 1. Left: Worker name, compact identity & session details */}
                      <div className="min-w-0 flex-1 space-y-1">
                        <div className="flex items-baseline gap-1.5 flex-wrap leading-snug">
                          <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
                            {worker.fullName}
                          </span>
                          {idText && (
                            <span className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-muted)]">
                              {idText}
                            </span>
                          )}
                        </div>

                        <div className="space-y-0.5 text-[0.8125rem] tabular-nums">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="flex items-center gap-2 flex-wrap">
                              <span className="inline-flex items-center gap-1 text-[var(--color-ink-secondary)]" aria-label={`Khung giờ ${formatWallClockRangeVietnamese(s)}`}>
                                <Clock className="w-3 h-3 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                {formatWallClockRangeVietnamese(s)}
                              </span>
                              <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)]" aria-label={`Thời lượng ${formatDurationHMM(sessionCompletedMinutes(s))}`}>
                                <Timer className="w-3 h-3 shrink-0" aria-hidden="true" />
                                {formatDurationHMM(sessionCompletedMinutes(s))}
                              </span>
                              <span className="inline-flex items-center gap-1 il-font-rounded text-[0.75rem] font-medium text-[var(--color-ink-muted)]">
                                <Camera className="w-3 h-3 shrink-0" aria-hidden="true" />
                                {s.equipmentId && eqById.get(s.equipmentId) ? eqById.get(s.equipmentId) : 'Thiếu máy'}
                              </span>
                            </div>
                          ))}
                        </div>
                      </div>

                      {/* 2. Right: Official daily wage paired with Timer icon + total duration & 8h indicator */}
                      <div className="shrink-0 text-right space-y-0.5">
                        <div className="il-font-rounded text-[0.9375rem] font-bold text-[var(--color-primary-text)] leading-tight">
                          {formatVND(summary.dailyWageVND)}
                        </div>
                        <div className="inline-flex items-center justify-end gap-1 il-font-rounded text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">
                          <Timer className="w-3 h-3 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                          <span>{formatDurationHMM(summary.totalCompletedMinutes)}</span>
                          {reachedEight && (
                            <Zap className="w-3 h-3 text-[var(--color-warning)] fill-[var(--color-warning)] shrink-0" aria-label="Đã đạt 8 giờ" />
                          )}
                        </div>
                      </div>

                      {/* 3. Far right: Independent quick-add session button */}
                      {!worker.deletedAt && (
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            setQuickAddWorker(worker);
                          }}
                          aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                          title="Thêm phiên mới"
                          className="shrink-0 -mr-1.5 w-10 h-10 inline-flex items-center justify-center rounded-full group cursor-pointer"
                        >
                          <span className="w-7 h-7 rounded-full il-btn-soft-primary inline-flex items-center justify-center group-hover:opacity-85 il-transition">
                            <Plus className="w-3.5 h-3.5 stroke-[2.5]" />
                          </span>
                        </button>
                      )}
                    </div>
                  );
                })}
              </div>
            </section>
          )}
        </div>
      )}

      {/* Modals */}
      {showCheckIn && (
        <BulkCheckInModal
          open={showCheckIn}
          dataset={dataset}
          initialDate={selectedDate}
          selectedSiteId={selectedSiteId}
          operatorScopeId={operatorScopeId}
          restoredDraft={savedDraft}
          onDraftChanged={handleDraftChanged}
          onClose={handleCloseCheckIn}
          onCommit={onCommit}
          onRefresh={onRefresh}
        />
      )}
      {showBulkOut && (
        <BulkCheckoutModal
          open={showBulkOut}
          dataset={dataset}
          workDate={selectedDate}
          selectedSiteId={selectedSiteId}
          operatorScopeId={operatorScopeId}
          restoredDraft={savedCheckoutDraft}
          onDraftChanged={handleCheckoutDraftChanged}
          onClose={handleCloseBulkOut}
          onCommit={onCommit}
          onRefresh={onRefresh}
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
