import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  ArrowRight,
  Calendar,
  Camera,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  Clock,
  FileText,
  LogOut,
  Moon,
  Pencil,
  Plus,
  Search,
  Square,
  Sun,
  Sunrise,
  Timer,
  Zap
} from 'lucide-react';
import type { AppDataset, AttendanceSession, CommitFn, Worker, WorkShiftId } from '../core/types';
import {
  compareWorkers,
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
  isValidWorkShiftId,
  nowMinuteOfDayVN,
  resolveSiteShiftConfig,
  SHIFT_LABELS_VN,
  SHIFT_SHORT_LABELS_VN,
  suggestedShiftForNow,
  todayVN,
  weekdayVietnamese,
  WORK_SHIFT_ORDER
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

/** Attendance card identity (v2.12.3 Section 8): birth year ONLY — never substitute or display CCCD. */
function compactWorkerBirthYear(w: Worker): string | null {
  return w.birthYear != null ? String(w.birthYear) : null;
}

const ShiftSessionIcon: React.FC<{ shift?: string | null; className?: string }> = ({ shift, className = 'w-3.5 h-3.5' }) => {
  if (shift === 'morning') {
    return (
      <span className="inline-flex items-center justify-center shrink-0 text-[var(--color-warning)]" role="img" aria-label="Ca sáng" title="Ca sáng">
        <Sunrise className={className} aria-hidden="true" />
      </span>
    );
  }
  if (shift === 'afternoon') {
    return (
      <span className="inline-flex items-center justify-center shrink-0 text-[var(--color-primary-text)]" role="img" aria-label="Ca chiều" title="Ca chiều">
        <Sun className={className} aria-hidden="true" />
      </span>
    );
  }
  if (shift === 'evening') {
    return (
      <span className="inline-flex items-center justify-center shrink-0 text-[var(--color-ink-secondary)]" role="img" aria-label="Ca tối" title="Ca tối">
        <Moon className={className} aria-hidden="true" />
      </span>
    );
  }
  return (
    <span className="inline-flex items-center justify-center shrink-0 text-[var(--color-ink-muted)]" role="img" aria-label="Chưa phân ca" title="Chưa phân ca">
      <Clock className={className} aria-hidden="true" />
    </span>
  );
};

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

  const activeSiteObj = useMemo(
    () => (selectedSiteId ? dataset.sites.find((s) => s.id === selectedSiteId && !s.deletedAt) ?? null : null),
    [dataset.sites, selectedSiteId]
  );
  const siteShiftConfig = useMemo(() => resolveSiteShiftConfig(activeSiteObj), [activeSiteObj]);
  const defaultSuggestedShift = useMemo(() => suggestedShiftForNow(siteShiftConfig), [siteShiftConfig]);

  // Independent multi-select display filter (`Ca ▾`); defaults to all 3 shifts.
  const [appliedShiftFilter, setAppliedShiftFilter] = useState<WorkShiftId[]>([...WORK_SHIFT_ORDER]);
  const [pendingShiftFilter, setPendingShiftFilter] = useState<WorkShiftId[]>([...WORK_SHIFT_ORDER]);
  const [caDropdownOpen, setCaDropdownOpen] = useState(false);
  const caDropdownRef = useRef<HTMLDivElement | null>(null);

  const [checkInTargetShift, setCheckInTargetShift] = useState<WorkShiftId | null>(null);
  const [checkOutFilterShift, setCheckOutFilterShift] = useState<WorkShiftId | 'unclassified' | null>(null);

  const [showCheckIn, setShowCheckIn] = useState(false);
  const [draftRev, setDraftRev] = useState(0);
  const [showDiscardConfirm, setShowDiscardConfirm] = useState(false);
  const [showBulkOut, setShowBulkOut] = useState(false);
  const [checkoutDraftRev, setCheckoutDraftRev] = useState(0);
  const [showDiscardCheckoutConfirm, setShowDiscardCheckoutConfirm] = useState(false);

  // Close `Ca` dropdown on outside click or Escape without applying pending changes
  useEffect(() => {
    if (!caDropdownOpen) return;
    const onPointerDown = (e: MouseEvent) => {
      if (caDropdownRef.current && !caDropdownRef.current.contains(e.target as Node)) {
        setCaDropdownOpen(false);
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setCaDropdownOpen(false);
    };
    document.addEventListener('mousedown', onPointerDown);
    document.addEventListener('keydown', onKeyDown);
    return () => {
      document.removeEventListener('mousedown', onPointerDown);
      document.removeEventListener('keydown', onKeyDown);
    };
  }, [caDropdownOpen]);

  // Reset display filters when switching Site
  useEffect(() => {
    setSearch('');
    setStatusFilter('all');
    setAppliedShiftFilter([...WORK_SHIFT_ORDER]);
    setPendingShiftFilter([...WORK_SHIFT_ORDER]);
    setCaDropdownOpen(false);
  }, [selectedSiteId]);

  const handleDraftChanged = useCallback(() => {
    setDraftRev((v) => v + 1);
  }, []);

  const handleCloseCheckIn = useCallback(() => {
    setShowCheckIn(false);
    setCheckInTargetShift(null);
    setDraftRev((v) => v + 1);
  }, []);

  const handleCheckoutDraftChanged = useCallback(() => {
    setCheckoutDraftRev((v) => v + 1);
  }, []);

  const handleCloseBulkOut = useCallback(() => {
    setShowBulkOut(false);
    setCheckOutFilterShift(null);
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

  // 1. Authoritative Whole-Day Snapshot (unfiltered by search, status, or shift filter) for Hero Daily Summary & Bulk Ra ca
  const wholeDayRows = useMemo(() => {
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
      .filter((row) => row.summary.sessions.length > 0);
  }, [dataset, selectedDate, selectedSiteId, legacyDefaultSiteId]);

  // Hero Daily Summary totals: strictly whole-day & active-Site scope, NEVER altered by search, status, or Ca filter!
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

    for (const r of wholeDayRows) {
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
      total: wholeDayRows.length,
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
  }, [wholeDayRows, dayRule, liveNow]);

  const isShiftFilterActive = appliedShiftFilter.length < WORK_SHIFT_ORDER.length;

  // 2. Worker-level filtering with COMPLETE daily cards (v2.12.3 Sections 3 & 4):
  // - All 3 shifts selected -> include EVERY worker with attendance that day (including unclassified historical records).
  // - Strict subset selected -> worker qualifies if >=1 session belongs to ANY selected shift (OR semantics);
  //   once qualified, their COMPLETE daily card (all sessions, whole-day duration, whole-day wage) remains visible.
  const { filteredDailyRows, filteredCounts } = useMemo(() => {
    const selectedSet = new Set<WorkShiftId>(appliedShiftFilter.length > 0 ? appliedShiftFilter : WORK_SHIFT_ORDER);
    const allSelected = selectedSet.size === WORK_SHIFT_ORDER.length;
    const q = search.trim();

    const rows = wholeDayRows.filter((row) => {
      if (!allSelected) {
        const matchesShift = row.summary.sessions.some((s) => isValidWorkShiftId(s.shift) && selectedSet.has(s.shift));
        if (!matchesShift) return false;
      }
      if (!q) return true;
      if (matchesSearch(q, workerSearchableText(row.worker))) return true;
      const eqCodes = row.summary.sessions
        .map((s) => (s.equipmentId ? eqById.get(s.equipmentId) : ''))
        .filter(Boolean)
        .join(' ');
      return Boolean(eqCodes && matchesSearch(q, eqCodes));
    });

    let active = 0;
    let completed = 0;
    let incomplete = 0;
    let completedOnlyWage = 0;
    for (const r of rows) {
      if (r.summary.hasActiveSession) active++;
      if (r.summary.hasIncompleteSession) incomplete++;
      if (!r.summary.hasActiveSession && !r.summary.hasIncompleteSession && r.summary.status === 'completed') {
        completed++;
        completedOnlyWage += r.summary.dailyWageVND;
      }
    }

    return {
      filteredDailyRows: rows,
      filteredCounts: { total: rows.length, active, completed, incomplete, completedOnlyWage }
    };
  }, [wholeDayRows, appliedShiftFilter, search, eqById]);

  const groupedVisible = useMemo(
    () => partitionAttendanceRows(filteredDailyRows, statusFilter),
    [filteredDailyRows, statusFilter]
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
  const canOpenBulkCheckout = counts.active > 0 || Boolean(savedCheckoutDraft);

  return (
    <div className="space-y-3.5 pb-6 md:pb-8">
      {/* 0. Unified Operational Recovery Dock — Supports Check-In & Check-Out Coexistence (preserves original shift context!) */}
      {(savedDraft || savedCheckoutDraft) && (
        <section
          data-testid="attendance-recovery-dock"
          className="il-grouped-card divide-y divide-[var(--color-hairline)]"
        >
          {savedDraft && (() => {
            const summary = draftSummaryCounts(savedDraft);
            const siteLabel =
              (savedDraft.siteId && dataset.sites.find((s) => s.id === savedDraft.siteId)?.name) || activeSiteName;
            const draftShiftLabel = isValidWorkShiftId(savedDraft.shift) ? SHIFT_LABELS_VN[savedDraft.shift] : null;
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
                        <span>
                          Ngày {displayDDMMYYYY(savedDraft.workDate)}
                          {draftShiftLabel ? ` · ${draftShiftLabel}` : ''} · {siteLabel}
                        </span>
                        <span className="inline-flex items-center gap-1 text-[var(--color-ink-primary)] font-semibold">
                          <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" />
                          {formatWallClockVietnamese(savedDraft.startMinute)}
                          {savedDraft.endMinute != null ? `–${formatWallClockVietnamese(savedDraft.endMinute)}` : ''}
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
                      onClick={() => {
                        setCheckInTargetShift(isValidWorkShiftId(savedDraft.shift) ? savedDraft.shift : defaultSuggestedShift);
                        setShowCheckIn(true);
                      }}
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
            const coShiftLabel = isValidWorkShiftId(savedCheckoutDraft.shift) ? SHIFT_LABELS_VN[savedCheckoutDraft.shift] : null;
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
                        <span>
                          Ngày {displayDDMMYYYY(savedCheckoutDraft.workDate)}
                          {coShiftLabel ? ` · ${coShiftLabel}` : ''} · {siteLabel}
                        </span>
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
                      onClick={() => {
                        setCheckOutFilterShift(isValidWorkShiftId(savedCheckoutDraft.shift) ? savedCheckoutDraft.shift : null);
                        setShowBulkOut(true);
                      }}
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

      {/* 1A. Smartphone Hero Daily Summary Card — Approved Mobile Layout Preserved 100% */}
      <section className="md:hidden il-hero-card px-4 py-3 space-y-2.5">
        {/* Date Scrubber — Clean Vietnamese Formatting with Zero Native Safari English Month Bleed */}
        <div className="flex items-center justify-between gap-2">
          <button
            type="button"
            onClick={() => onChangeDate(addDaysISO(selectedDate, -1))}
            aria-label="Ngày trước"
            className="w-8 h-8 rounded-full bg-[var(--color-surface-muted)] hover:opacity-85 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer shrink-0"
          >
            <ChevronLeft className="w-4 h-4" />
          </button>

          <div className="flex items-center gap-1.5 min-w-0">
            <label
              data-testid="attendance-date-label"
              className="relative inline-flex items-center gap-1.5 px-2 py-1 rounded-[8px] hover:bg-[var(--color-surface-muted)] cursor-pointer"
            >
              <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] whitespace-nowrap">
                {weekdayVietnamese(selectedDate)}, {displayDDMM(selectedDate)}
              </span>
              <Calendar className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
              <input
                type="date"
                max={today}
                value={selectedDate}
                onChange={(e) => e.target.value && onChangeDate(e.target.value)}
                aria-label="Chọn ngày chấm công"
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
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

        {/* Whole-Day Hero Metric + Live Workforce Snapshot */}
        <div className="flex items-end justify-between gap-3">
          <div className="min-w-0">
            <p className="text-[0.75rem] font-medium text-[var(--color-ink-secondary)] whitespace-nowrap">
              {headlineLabel}
            </p>
            <p className="il-font-rounded text-[1.5rem] leading-[1.1] font-bold tracking-[-0.03em] text-[var(--color-ink-primary)] mt-0.5 whitespace-nowrap">
              {formatNumberNoSymbol(headlineWageVND)}{' '}
              <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-secondary)]">đ</span>
            </p>
          </div>

          <div className="text-right space-y-0.5 shrink-0">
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
            <p className="flex items-center justify-end gap-1.5 text-[0.75rem] font-medium tabular-nums text-[var(--color-ink-secondary)] whitespace-nowrap">
              <span>{counts.completed} đã xong ·</span>
              <span className="inline-flex items-center gap-1 text-[var(--color-ink-primary)] font-semibold" aria-label={`Tổng thời lượng ${formatDurationHMM(headlineMinutes)}`}>
                <Timer className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" aria-hidden="true" />
                {formatDurationHMM(headlineMinutes)}
              </span>
            </p>
          </div>
        </div>

        {/* Proportion Bar */}
        <div className="h-[4px] w-full rounded-full bg-[var(--color-surface-muted)] overflow-hidden flex gap-[3px]">
          {activePct > 0 && (
            <div className="h-full rounded-full bg-[var(--color-active)]" style={{ width: `${activePct}%` }} />
          )}
          {completedPct > 0 && (
            <div className="h-full rounded-full bg-[var(--color-primary)]/75" style={{ width: `${completedPct}%` }} />
          )}
          {incompletePct > 0 && (
            <div className="h-full rounded-full bg-[var(--color-warning)]" style={{ width: `${incompletePct}%` }} />
          )}
        </div>

        {/* Integrated Side-by-Side Whole-Day Attendance Actions (Smartphone) */}
        <div className="grid grid-cols-2 gap-2 pt-0.5">
          <button
            type="button"
            data-testid="hero-checkin-btn"
            onClick={() => {
              setCheckInTargetShift(defaultSuggestedShift);
              setShowCheckIn(true);
            }}
            aria-label="Vào ca"
            className="h-10 px-3.5 rounded-[10px] il-btn-primary text-[0.875rem] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
          >
            <Plus className="w-4 h-4 stroke-[2.5] shrink-0" />
            <span className="truncate">Vào ca</span>
          </button>
          <button
            type="button"
            data-testid="hero-checkout-btn"
            disabled={!canOpenBulkCheckout}
            onClick={() => {
              setCheckOutFilterShift(null);
              setShowBulkOut(true);
            }}
            aria-label={`Ra ca (${counts.active} người đang làm)`}
            className={`h-10 px-3.5 rounded-[10px] text-[0.875rem] font-semibold inline-flex items-center justify-center gap-1.5 tabular-nums border cursor-pointer disabled:cursor-not-allowed ${
              canOpenBulkCheckout
                ? 'il-btn-destructive-soft'
                : 'il-surface-muted border-[var(--color-border)] text-[var(--color-ink-muted)]'
            }`}
          >
            <Square className="w-3 h-3 fill-current shrink-0" />
            <span className="truncate">Ra ca ({counts.active})</span>
          </button>
        </div>
      </section>

      {/* 1B. Desktop Compact Operational Header: Independent Actions Toolbar + Single-Row Whole-Day Summary Strip (v2.12.7) */}
      <div className="hidden md:block space-y-2">
        {/* Independent Operational Toolbar: Date Scrubber Left, Content-Sized Actions Right */}
        <div data-testid="desktop-action-toolbar" className="flex items-center justify-between gap-3">
          <div className="inline-flex items-center gap-1.5">
            <button
              type="button"
              onClick={() => onChangeDate(addDaysISO(selectedDate, -1))}
              aria-label="Ngày trước"
              className="w-8 h-8 rounded-[9px] border border-[var(--color-border)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer shrink-0"
            >
              <ChevronLeft className="w-4 h-4" />
            </button>

            <label
              data-testid="desktop-attendance-date-label"
              className="relative inline-flex items-center gap-1.5 h-8 px-2.5 rounded-[9px] border border-[var(--color-border)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] cursor-pointer"
            >
              <Calendar className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
              <span className="text-[0.875rem] font-semibold text-[var(--color-ink-primary)] whitespace-nowrap">
                {weekdayVietnamese(selectedDate)}, {displayDDMM(selectedDate)}
              </span>
              <input
                type="date"
                max={today}
                value={selectedDate}
                onChange={(e) => e.target.value && onChangeDate(e.target.value)}
                aria-label="Chọn ngày chấm công"
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
              />
            </label>

            <button
              type="button"
              disabled={selectedDate >= today}
              onClick={() => onChangeDate(addDaysISO(selectedDate, 1))}
              aria-label="Ngày sau"
              className="w-8 h-8 rounded-[9px] border border-[var(--color-border)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] disabled:opacity-35 inline-flex items-center justify-center text-[var(--color-ink-secondary)] il-transition cursor-pointer shrink-0"
            >
              <ChevronRight className="w-4 h-4" />
            </button>

            {isToday ? (
              <span className="px-2 py-0.5 text-[0.8125rem] font-semibold text-[var(--color-primary-text)] whitespace-nowrap">
                Hôm nay
              </span>
            ) : (
              <button
                type="button"
                onClick={() => onChangeDate(today)}
                className="h-8 px-2.5 rounded-[9px] il-btn-soft-primary text-[0.8125rem] font-semibold whitespace-nowrap cursor-pointer"
              >
                Về hôm nay
              </button>
            )}
          </div>

          <div className="flex items-center gap-2 shrink-0">
            <button
              type="button"
              data-testid="desktop-checkin-btn"
              onClick={() => {
                setCheckInTargetShift(defaultSuggestedShift);
                setShowCheckIn(true);
              }}
              aria-label="Vào ca"
              className="h-9 px-4 rounded-[9px] il-btn-primary text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 whitespace-nowrap cursor-pointer"
            >
              <Plus className="w-4 h-4 stroke-[2.5] shrink-0" />
              <span>Vào ca</span>
            </button>
            <button
              type="button"
              data-testid="desktop-checkout-btn"
              disabled={!canOpenBulkCheckout}
              onClick={() => {
                setCheckOutFilterShift(null);
                setShowBulkOut(true);
              }}
              aria-label={`Ra ca (${counts.active} người đang làm)`}
              className={`h-9 px-4 rounded-[9px] text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 tabular-nums whitespace-nowrap border cursor-pointer disabled:cursor-not-allowed ${
                canOpenBulkCheckout
                  ? 'il-btn-destructive-soft'
                  : 'il-surface-muted border-[var(--color-border)] text-[var(--color-ink-muted)]'
              }`}
            >
              <Square className="w-3 h-3 fill-current shrink-0" />
              <span>Ra ca ({counts.active})</span>
            </button>
          </div>
        </div>

        {/* Compact Whole-Day Summary Strip (Unchanged Across Search, Status & Shift Filters) */}
        <section
          data-testid="desktop-summary-card"
          className="il-hero-card px-4 py-2 flex items-center justify-between gap-4"
        >
          <div className="flex items-baseline gap-2.5 min-w-0">
            <span className="text-[0.75rem] font-medium text-[var(--color-ink-secondary)] whitespace-nowrap">
              {headlineLabel}
            </span>
            <span className="il-font-rounded text-[1.25rem] leading-none font-bold tracking-[-0.025em] text-[var(--color-ink-primary)] whitespace-nowrap tabular-nums">
              {formatNumberNoSymbol(headlineWageVND)}{' '}
              <span className="text-[0.875rem] font-semibold text-[var(--color-ink-secondary)]">đ</span>
            </span>
          </div>

          <div className="h-5 w-[1px] bg-[var(--color-hairline)] shrink-0" aria-hidden="true" />

          <div className="flex items-center gap-4 text-[0.8125rem] tabular-nums shrink-0">
            <span className="inline-flex items-center gap-1.5 font-semibold text-[var(--color-active)] whitespace-nowrap">
              <span className="w-1.5 h-1.5 rounded-full bg-[var(--color-active)]" />
              <span>{counts.active} đang làm</span>
            </span>
            <span className="text-[var(--color-ink-secondary)] font-medium whitespace-nowrap">
              <strong className="font-semibold text-[var(--color-ink-primary)]">{counts.completed}</strong> đã xong
            </span>
            {counts.incomplete > 0 && (
              <span className="inline-flex items-center gap-1 font-semibold text-[var(--color-warning)] whitespace-nowrap">
                <span className="w-1.5 h-1.5 rounded-full bg-[var(--color-warning)]" />
                <span>{counts.incomplete} thiếu giờ</span>
              </span>
            )}
            <span
              className="inline-flex items-center gap-1 font-semibold text-[var(--color-ink-primary)] whitespace-nowrap"
              aria-label={`Tổng thời lượng ${formatDurationHMM(headlineMinutes)}`}
            >
              <Timer className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" aria-hidden="true" />
              <span>{formatDurationHMM(headlineMinutes)}</span>
            </span>
          </div>

          <div className="hidden lg:flex flex-1 max-w-[260px] min-w-[100px] items-center gap-2">
            <div className="h-[5px] w-full rounded-full bg-[var(--color-surface-muted)] overflow-hidden flex gap-[2px]">
              {activePct > 0 && (
                <div className="h-full rounded-full bg-[var(--color-active)]" style={{ width: `${activePct}%` }} />
              )}
              {completedPct > 0 && (
                <div className="h-full rounded-full bg-[var(--color-primary)]/75" style={{ width: `${completedPct}%` }} />
              )}
              {incompletePct > 0 && (
                <div className="h-full rounded-full bg-[var(--color-warning)]" style={{ width: `${incompletePct}%` }} />
              )}
            </div>
            <span className="text-[0.75rem] font-medium text-[var(--color-ink-muted)] tabular-nums whitespace-nowrap">
              {counts.total} người
            </span>
          </div>
        </section>
      </div>

      {/* 2. Search + Connected Status Filters & Independent Multi-Select `Ca` Filter (v2.12.3) */}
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

        <div className="flex items-center gap-1.5 w-full sm:w-auto">
          <div className="il-segmented flex-1 sm:flex-initial overflow-x-auto">
            {(
              [
                ['all', `Tất cả · ${filteredCounts.total}`],
                ['active', `Đang làm · ${filteredCounts.active}`],
                ['completed', `Đã xong · ${filteredCounts.completed}`],
                ...(filteredCounts.incomplete > 0 ? ([['incomplete', `Thiếu giờ · ${filteredCounts.incomplete}`]] as const) : [])
              ] as ReadonlyArray<readonly [StatusFilter, string]>
            ).map(([key, label]) => (
              <button
                key={key}
                type="button"
                data-testid={`status-filter-${key}`}
                onClick={() => setStatusFilter(key)}
                className={`flex-1 sm:flex-initial min-h-8.5 px-2.5 sm:px-3 rounded-[8px] text-[0.8125rem] font-semibold tabular-nums whitespace-nowrap il-transition cursor-pointer ${
                  statusFilter === key
                    ? 'il-segmented-active'
                    : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
                }`}
              >
                {label}
              </button>
            ))}
          </div>

          <div ref={caDropdownRef} className="relative shrink-0">
            <button
              type="button"
              data-testid="ca-filter-btn"
              aria-expanded={caDropdownOpen}
              aria-haspopup="dialog"
              onClick={() => {
                if (!caDropdownOpen) {
                  setPendingShiftFilter([...appliedShiftFilter]);
                }
                setCaDropdownOpen((v) => !v);
              }}
              className={`h-[39px] px-2.5 rounded-[11px] border text-[0.8125rem] font-semibold tabular-nums inline-flex items-center gap-1 whitespace-nowrap il-transition cursor-pointer ${
                isShiftFilterActive
                  ? 'bg-[var(--color-primary-soft)] border-[var(--color-primary-border)] text-[var(--color-primary-text)]'
                  : 'bg-[var(--color-surface-muted)] border-[var(--color-border)] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
              }`}
            >
              <span>{isShiftFilterActive ? `Ca (${appliedShiftFilter.length})` : 'Ca'}</span>
              <ChevronDown className="w-3.5 h-3.5 shrink-0" />
            </button>

            {caDropdownOpen && (
              <div
                role="dialog"
                aria-label="Lọc theo ca"
                data-testid="ca-filter-popover"
                className="absolute right-0 mt-1.5 w-56 rounded-[12px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] p-3 space-y-2.5 z-40"
              >
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[0.8125rem] font-bold text-[var(--color-ink-primary)]">Lọc theo ca</span>
                  <button
                    type="button"
                    data-testid="ca-filter-select-all-btn"
                    disabled={pendingShiftFilter.length === WORK_SHIFT_ORDER.length}
                    onClick={() => setPendingShiftFilter([...WORK_SHIFT_ORDER])}
                    className="text-[0.75rem] font-semibold text-[var(--color-primary-text)] disabled:text-[var(--color-ink-muted)] cursor-pointer disabled:cursor-default"
                  >
                    Chọn tất cả
                  </button>
                </div>

                <div className="space-y-1">
                  {WORK_SHIFT_ORDER.map((sh) => {
                    const checked = pendingShiftFilter.includes(sh);
                    const isLastRemaining = checked && pendingShiftFilter.length === 1;
                    return (
                      <button
                        key={sh}
                        type="button"
                        data-testid={`ca-filter-option-${sh}`}
                        aria-pressed={checked}
                        disabled={isLastRemaining}
                        onClick={() => {
                          if (isLastRemaining) return;
                          setPendingShiftFilter((prev) =>
                            prev.includes(sh) ? prev.filter((x) => x !== sh) : [...prev, sh]
                          );
                        }}
                        className={`w-full h-9 px-2.5 rounded-[8px] flex items-center gap-2.5 text-[0.875rem] font-medium il-transition cursor-pointer disabled:cursor-not-allowed ${
                          checked
                            ? 'bg-[var(--color-primary-soft)]/55 text-[var(--color-ink-primary)]'
                            : 'text-[var(--color-ink-secondary)] hover:bg-[var(--color-surface-subtle)]'
                        }`}
                      >
                        <span
                          className={`w-4 h-4 rounded-[4px] border inline-flex items-center justify-center shrink-0 ${
                            checked
                              ? 'bg-[var(--color-primary)] border-[var(--color-primary)] text-[var(--color-primary-ink)]'
                              : 'border-[var(--color-border-strong)] bg-[var(--color-surface)]'
                          } ${isLastRemaining ? 'opacity-65' : ''}`}
                        >
                          {checked && <Check className="w-3 h-3 stroke-[3]" />}
                        </span>
                        <ShiftSessionIcon shift={sh} className="w-3.5 h-3.5" />
                        <span>{SHIFT_SHORT_LABELS_VN[sh]}</span>
                      </button>
                    );
                  })}
                </div>

                <button
                  type="button"
                  data-testid="ca-filter-apply-btn"
                  disabled={pendingShiftFilter.length === 0}
                  onClick={() => {
                    if (pendingShiftFilter.length === 0) return;
                    setAppliedShiftFilter([...pendingShiftFilter]);
                    setCaDropdownOpen(false);
                  }}
                  className="w-full h-9 rounded-[8px] il-btn-primary text-[0.8125rem] font-semibold cursor-pointer disabled:opacity-50"
                >
                  Áp dụng
                </button>
              </div>
            )}
          </div>
        </div>
      </div>

      {/* 3. Empty State */}
      {!hasAnyVisible ? (
        <div className="il-card p-6 text-center space-y-1.5">
          <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
            {isShiftFilterActive && counts.total > 0
              ? 'Không có nhân công trong ca đang lọc'
              : `Chưa có chấm công ngày ${displayDDMMYYYY(selectedDate)}`}
          </p>
          <p className="text-[0.8125rem] text-[var(--color-ink-secondary)]">
            {isShiftFilterActive && counts.total > 0
              ? 'Đổi bộ lọc Ca hoặc chọn tất cả để xem toàn bộ chấm công trong ngày.'
              : savedDraft
                ? 'Tiếp tục bản nháp ở trên để hoàn tất vào ca.'
                : 'Nhấn Vào ca để bắt đầu ghi nhận chấm công.'}
          </p>
        </div>
      ) : (
        <div className="space-y-4">
          {/* 3A. Active Workers — Unified Whole-Day Cards (1 card per worker, all daily sessions + shift icons) */}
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

              <div
                data-testid="active-workers-grid"
                className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-4 min-[2100px]:grid-cols-5 gap-2.5"
              >
                {groupedVisible.activeRows.map(({ worker, summary, activeSession }) => {
                  const liveEst = computeLiveDailyEstimate(
                    summary.totalCompletedMinutes,
                    activeSession?.startMinute,
                    summary.workDate,
                    dayRule,
                    liveNow,
                    activeSession?.scheduledEndMinute
                  );
                  const birthYearText = compactWorkerBirthYear(worker);
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      data-testid={`active-worker-card-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="il-card flex items-stretch cursor-pointer hover:border-[var(--color-border-strong)] il-transition"
                    >
                      {/* Timery Leading Emerald Bar */}
                      <div className="pl-2.5 md:pl-2 py-3 md:py-2 flex items-stretch shrink-0">
                        <div className="w-[3.5px] md:w-[3px] rounded-full bg-[var(--color-active)]" />
                      </div>

                      <div className="flex-1 min-w-0 pl-3 md:pl-2.5 pr-3.5 md:pr-2.5 py-3 md:py-2 space-y-2 md:space-y-1.5 flex flex-col justify-between">
                        <div className="space-y-1.5 md:space-y-1">
                          {/* Identity (Full name + birth year ONLY) + Soft Circular Stop & Edit Buttons */}
                          <div className="flex items-start justify-between gap-2">
                            <div className="min-w-0 flex items-baseline gap-1.5 flex-wrap">
                              <span className="text-[0.9375rem] md:text-[0.875rem] font-semibold text-[var(--color-ink-primary)] leading-snug break-words">
                                {worker.fullName}
                              </span>
                              {birthYearText && (
                                <span className="text-[0.8125rem] md:text-[0.75rem] font-medium tabular-nums text-[var(--color-ink-muted)] shrink-0">
                                  · {birthYearText}
                                </span>
                              )}
                            </div>

                            <div className="flex items-center gap-1 shrink-0">
                              {activeSession && (
                                <button
                                  type="button"
                                  data-testid={`stop-worker-btn-${worker.id}`}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    setCheckoutTarget({ worker, session: activeSession });
                                  }}
                                  aria-label={`Trả máy và ra ca cho ${worker.fullName}`}
                                  title="Ra ca"
                                  className="w-8.5 h-8.5 md:w-7 md:h-7 rounded-full il-btn-destructive-soft inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                                >
                                  <Square className="w-3 h-3 md:w-2.5 md:h-2.5 fill-current" />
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
                                className="hidden md:inline-flex w-7 h-7 rounded-full bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                              >
                                <Pencil className="w-3 h-3" />
                              </button>
                            </div>
                          </div>

                          {/* Clean Session Lines — Sunrise/Sun/Moon shift icon + wall-clock + Timer H:MM + Inline Desktop Scheduled Checkout */}
                          <div className="space-y-1 md:space-y-0.5">
                            {summary.sessions.map((s) => (
                              <div key={s.id} className="space-y-1 md:space-y-0">
                                <div className="flex items-center justify-between gap-1.5 text-[0.8125rem] md:text-[0.78125rem] tabular-nums">
                                  {s.state === 'active' ? (
                                    <span className="inline-flex items-center gap-1.5 flex-wrap min-w-0">
                                      <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)] whitespace-nowrap" aria-label={`Giờ vào ${formatWallClockVietnamese(s.startMinute ?? 0)}`}>
                                        <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
                                        {formatWallClockVietnamese(s.startMinute ?? 0)}
                                      </span>
                                      {summary.workDate === today && (s.startMinute ?? 0) > nowMinuteOfDayVN(liveNow) && (
                                        <span className="text-[0.71875rem] font-semibold text-[var(--color-warning)] whitespace-nowrap">Sắp vào</span>
                                      )}
                                      <span className="inline-flex items-center gap-1 text-[var(--color-active)] whitespace-nowrap">
                                        <Timer className="w-3.5 h-3.5 md:w-3 md:h-3 shrink-0" aria-hidden="true" />
                                        <CasioColonDuration
                                          minutes={computeLiveDailyEstimate(0, s.startMinute, summary.workDate, dayRule, liveNow, s.scheduledEndMinute).activeElapsedMinutes}
                                          className="il-font-rounded font-bold"
                                        />
                                      </span>
                                      {s.scheduledEndMinute != null && (
                                        <span
                                          data-testid={`desktop-scheduled-checkout-inline-${s.id}`}
                                          title={`Tự ra ca lúc ${formatWallClockVietnamese(s.scheduledEndMinute)}`}
                                          aria-label={`Tự ra ca lúc ${formatWallClockVietnamese(s.scheduledEndMinute)}`}
                                          className="hidden md:inline-flex items-center gap-0.5 px-1.5 py-0.25 rounded-full bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] text-[0.6875rem] font-semibold whitespace-nowrap"
                                        >
                                          <Clock className="w-2.5 h-2.5 shrink-0" aria-hidden="true" />
                                          <span>→{formatWallClockVietnamese(s.scheduledEndMinute)}</span>
                                        </span>
                                      )}
                                    </span>
                                  ) : s.state === 'completed' ? (
                                    <span className="inline-flex items-center gap-1.5 flex-wrap min-w-0">
                                      <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)] whitespace-nowrap" aria-label={`Khung giờ ${formatWallClockRangeVietnamese(s)}`}>
                                        <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
                                        {formatWallClockRangeVietnamese(s)}
                                      </span>
                                      <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)] whitespace-nowrap" aria-label={`Thời lượng ${formatDurationHMM(sessionCompletedMinutes(s))}`}>
                                        <Timer className="w-3.5 h-3.5 md:w-3 md:h-3 shrink-0" aria-hidden="true" />
                                        {formatDurationHMM(sessionCompletedMinutes(s))}
                                      </span>
                                    </span>
                                  ) : (
                                    <span className="inline-flex items-center gap-1 font-semibold text-[var(--color-warning)] min-w-0">
                                      <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
                                      <span>{formatWallClockRangeVietnamese(s)}</span>
                                      <span className="text-[0.71875rem] font-semibold">· Thiếu giờ</span>
                                    </span>
                                  )}

                                  {s.equipmentId && eqById.get(s.equipmentId) ? (
                                    <span className="inline-flex items-center gap-1 text-[var(--color-ink-secondary)] il-font-rounded font-semibold shrink-0 whitespace-nowrap">
                                      <Camera className="w-3 h-3 text-[var(--color-ink-muted)] shrink-0" />
                                      {eqById.get(s.equipmentId)}
                                    </span>
                                  ) : (
                                    <span className="text-[0.71875rem] font-semibold text-[var(--color-warning)] shrink-0 whitespace-nowrap">
                                      Thiếu máy
                                    </span>
                                  )}
                                </div>
                                {s.state === 'active' && s.scheduledEndMinute != null && (
                                  <div
                                    data-testid={`scheduled-checkout-badge-${s.id}`}
                                    className="md:hidden inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] text-[0.71875rem] font-semibold tabular-nums"
                                  >
                                    <Clock className="w-3 h-3 shrink-0" aria-hidden="true" />
                                    <span>Tự ra ca lúc {formatWallClockVietnamese(s.scheduledEndMinute)}</span>
                                  </div>
                                )}
                              </div>
                            ))}
                          </div>
                        </div>

                        <div className="space-y-1.5 md:space-y-1">
                          <div className="h-[1px] bg-[var(--color-hairline)]" />

                          {/* Balanced Footer: Timer icon + colon-blinking whole-day duration + continuously visible ~wage */}
                          <div className="flex items-center justify-between gap-2">
                            <div className="inline-flex items-center gap-1.5 text-[0.8125rem] md:text-[0.78125rem]">
                              <span className="font-medium text-[var(--color-ink-secondary)]">Tổng</span>
                              <span className="inline-flex items-center gap-1 text-[var(--color-active)]">
                                <Timer className="w-3.5 h-3.5 md:w-3 md:h-3 shrink-0" aria-hidden="true" />
                                <CasioColonDuration
                                  minutes={liveEst.cumulativeMinutes}
                                  className="il-font-rounded text-[0.875rem] md:text-[0.8125rem] font-bold"
                                />
                              </span>
                              {liveEst.reachedThreshold && (
                                <Zap className="w-3.5 h-3.5 md:w-3 md:h-3 text-[var(--color-warning)] fill-[var(--color-warning)] shrink-0" aria-label="Đã đạt 8 giờ" />
                              )}
                            </div>

                            <span
                              className="il-font-rounded text-[0.9375rem] md:text-[0.875rem] font-bold text-[var(--color-primary-text)] tabular-nums whitespace-nowrap"
                              aria-label={`Ước tính ${formatVND(liveEst.estimatedWageVND)}`}
                            >
                              <span className="text-[0.8125rem] md:text-[0.75rem] font-medium text-[var(--color-ink-secondary)]">~</span>
                              <span>{formatVND(liveEst.estimatedWageVND)}</span>
                            </span>
                          </div>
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

              <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-4 min-[2100px]:grid-cols-5 gap-2.5">
                {groupedVisible.incompleteRows.map(({ worker, summary }) => {
                  const birthYearText = compactWorkerBirthYear(worker);
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      data-testid={`incomplete-worker-card-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="il-card flex items-stretch cursor-pointer border-[var(--color-warning)]/35"
                    >
                      <div className="pl-2.5 md:pl-2 py-3 md:py-2 flex items-stretch shrink-0">
                        <div className="w-[3.5px] md:w-[3px] rounded-full bg-[var(--color-warning)]" />
                      </div>
                      <div className="flex-1 min-w-0 pl-3 md:pl-2.5 pr-3.5 md:pr-2.5 py-3 md:py-2 space-y-1.5 md:space-y-1 flex flex-col justify-between">
                        <div className="flex items-center justify-between gap-2">
                          <div className="min-w-0 flex items-baseline gap-1.5 flex-wrap">
                            <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
                              {worker.fullName}
                            </span>
                            {birthYearText && (
                              <span className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-muted)]">
                                · {birthYearText}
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
                                  <span className="inline-flex items-center gap-1.5 font-medium text-[var(--color-ink-primary)]">
                                    <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
                                    {formatWallClockRangeVietnamese(s)}
                                  </span>
                                  <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)]">
                                    <Timer className="w-3.5 h-3.5 shrink-0" aria-hidden="true" />
                                    {formatDurationHMM(sessionCompletedMinutes(s))}
                                  </span>
                                </span>
                              ) : (
                                <span className="inline-flex items-center gap-1.5 font-semibold text-[var(--color-warning)]">
                                  <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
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

          {/* 3C. Completed Workers — Unified Whole-Day Grouped Container (all daily sessions + shift icons) */}
          {groupedVisible.completedRows.length > 0 && (
            <section className="space-y-2">
              <div className="flex items-baseline justify-between px-1">
                <h2 className="text-[0.8125rem] font-semibold tabular-nums text-[var(--color-ink-secondary)]">
                  Đã hoàn tất · {groupedVisible.completedRows.length}
                </h2>
                <span className="il-font-rounded text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">
                  {formatVND(filteredCounts.completedOnlyWage)}
                </span>
              </div>

              {/* Desktop Adaptive Compact Grid for Completed Workers (v2.12.7) */}
              <div className="hidden md:grid md:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-4 min-[2100px]:grid-cols-5 gap-2.5">
                {groupedVisible.completedRows.map(({ worker, summary }) => {
                  const birthYearText = compactWorkerBirthYear(worker);
                  const reachedEight = summary.totalCompletedMinutes >= 480;
                  return (
                    <div
                      key={`desk-done-${selectedDate}-${worker.id}`}
                      data-testid={`completed-worker-card-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="il-card flex items-stretch cursor-pointer hover:border-[var(--color-border-strong)] il-transition"
                    >
                      <div className="pl-2 py-2 flex items-stretch shrink-0">
                        <div className="w-[3px] rounded-full bg-[var(--color-primary)]/70" />
                      </div>
                      <div className="flex-1 min-w-0 pl-2.5 pr-2.5 py-2 space-y-1.5 flex flex-col justify-between">
                        <div className="space-y-1">
                          <div className="flex items-start justify-between gap-2">
                            <div className="min-w-0 flex items-baseline gap-1.5 flex-wrap">
                              <span className="text-[0.875rem] font-semibold text-[var(--color-ink-primary)] leading-snug break-words">
                                {worker.fullName}
                              </span>
                              {birthYearText && (
                                <span className="text-[0.75rem] font-medium tabular-nums text-[var(--color-ink-muted)] shrink-0">
                                  · {birthYearText}
                                </span>
                              )}
                            </div>
                            <div className="flex items-center gap-1 shrink-0">
                              {!worker.deletedAt && (
                                <button
                                  type="button"
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    setQuickAddWorker(worker);
                                  }}
                                  aria-label={`Thêm phiên mới cho ${worker.fullName}`}
                                  title="Thêm phiên mới"
                                  className="w-7 h-7 rounded-full il-btn-soft-primary inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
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
                                className="w-7 h-7 rounded-full bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] inline-flex items-center justify-center hover:opacity-85 il-transition cursor-pointer"
                              >
                                <Pencil className="w-3 h-3" />
                              </button>
                            </div>
                          </div>

                          <div className="space-y-0.5 text-[0.78125rem] tabular-nums">
                            {summary.sessions.map((s) => (
                              <div key={s.id} className="flex items-center justify-between gap-1.5">
                                <span className="inline-flex items-center gap-1.5 flex-wrap min-w-0">
                                  <span className="inline-flex items-center gap-1 font-medium text-[var(--color-ink-primary)] whitespace-nowrap" aria-label={`Khung giờ ${formatWallClockRangeVietnamese(s)}`}>
                                    <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
                                    {formatWallClockRangeVietnamese(s)}
                                  </span>
                                  <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-duration)] whitespace-nowrap" aria-label={`Thời lượng ${formatDurationHMM(sessionCompletedMinutes(s))}`}>
                                    <Timer className="w-3 h-3 shrink-0" aria-hidden="true" />
                                    {formatDurationHMM(sessionCompletedMinutes(s))}
                                  </span>
                                </span>
                                <span className="inline-flex items-center gap-1 il-font-rounded font-semibold text-[var(--color-ink-secondary)] shrink-0 whitespace-nowrap">
                                  <Camera className="w-3 h-3 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                  {s.equipmentId && eqById.get(s.equipmentId) ? eqById.get(s.equipmentId) : 'Thiếu máy'}
                                </span>
                              </div>
                            ))}
                          </div>
                        </div>

                        <div className="space-y-1">
                          <div className="h-[1px] bg-[var(--color-hairline)]" />
                          <div className="flex items-center justify-between gap-2 text-[0.78125rem]">
                            <span className="inline-flex items-center gap-1.5">
                              <span className="font-medium text-[var(--color-ink-secondary)]">Tổng</span>
                              <span className="inline-flex items-center gap-1 il-font-rounded text-[0.8125rem] font-semibold text-[var(--color-ink-primary)]">
                                <Timer className="w-3 h-3 text-[var(--color-ink-muted)] shrink-0" aria-hidden="true" />
                                {formatDurationHMM(summary.totalCompletedMinutes)}
                              </span>
                              {reachedEight && (
                                <Zap className="w-3 h-3 text-[var(--color-warning)] fill-[var(--color-warning)] shrink-0" aria-label="Đã đạt 8 giờ" />
                              )}
                            </span>
                            <span className="il-font-rounded text-[0.875rem] font-bold text-[var(--color-primary-text)] tabular-nums whitespace-nowrap">
                              {formatVND(summary.dailyWageVND)}
                            </span>
                          </div>
                        </div>
                      </div>
                    </div>
                  );
                })}
              </div>

              {/* Smartphone Unified Grouped List (Approved Mobile Layout Preserved 100%) */}
              <div className="md:hidden il-grouped-card divide-y divide-[var(--color-hairline)]">
                {groupedVisible.completedRows.map(({ worker, summary }) => {
                  const birthYearText = compactWorkerBirthYear(worker);
                  const reachedEight = summary.totalCompletedMinutes >= 480;
                  return (
                    <div
                      key={`${selectedDate}-${worker.id}`}
                      data-testid={`completed-worker-row-${worker.id}`}
                      onClick={() => setDetailWorker(worker)}
                      className="px-4 py-3 hover:bg-[var(--color-surface-subtle)] il-transition cursor-pointer flex items-center gap-3"
                    >
                      {/* 1. Left: Worker name, birth year ONLY & all daily sessions chronologically */}
                      <div className="min-w-0 flex-1 space-y-1">
                        <div className="flex items-baseline gap-1.5 flex-wrap leading-snug">
                          <span className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
                            {worker.fullName}
                          </span>
                          {birthYearText && (
                            <span className="text-[0.8125rem] font-medium tabular-nums text-[var(--color-ink-muted)]">
                              · {birthYearText}
                            </span>
                          )}
                        </div>

                        <div className="space-y-0.5 text-[0.8125rem] tabular-nums">
                          {summary.sessions.map((s) => (
                            <div key={s.id} className="flex items-center gap-2 flex-wrap">
                              <span className="inline-flex items-center gap-1.5 text-[var(--color-ink-secondary)]" aria-label={`Khung giờ ${formatWallClockRangeVietnamese(s)}`}>
                                <ShiftSessionIcon shift={s.shift} className="w-3.5 h-3.5" />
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

                      {/* 2. Right: Official whole-day wage & cumulative daily duration */}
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
          initialShift={checkInTargetShift ?? defaultSuggestedShift}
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
          filterShift={checkOutFilterShift}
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
          initialShift={defaultSuggestedShift}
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
          initialShift={defaultSuggestedShift}
          onClose={() => setDetailWorker(null)}
          onCommit={onCommit}
        />
      )}
    </div>
  );
};
