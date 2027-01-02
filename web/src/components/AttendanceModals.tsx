import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  Camera,
  Check,
  ChevronDown,
  Clock,
  Pencil,
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  Square,
  Timer,
  Trash2,
  UserPlus,
  X
} from 'lucide-react';
import type {
  AppDataset,
  AttendanceSession,
  CommitFn,
  Equipment,
  GroupedCommitOutcome,
  SingleCommitOutcome,
  SyncOperationGroup,
  SyncPushOperation,
  Worker,
  WorkShiftId
} from '../core/types';
import { newUUID } from '../core/api';
import {
  applyWebDraftRevalidation,
  clearWebCheckInDraft,
  emptyNestedEquipmentDraft,
  emptyNestedNewWorkerDraft,
  hasMeaningfulWebDraftChanges,
  hasUnresolvedWebOperations,
  loadWebCheckInDraft,
  revalidateWebCheckInDraft,
  saveWebCheckInDraft,
  webDraftContentFingerprint,
  type CheckInDraftConflict,
  type NestedEquipmentDraft,
  type NestedNewWorkerDraft,
  type UnresolvedDirectoryOperation,
  type WebCheckInDraft
} from '../core/checkInDraft';
import {
  acknowledgeWebCheckOutMaterialChanges,
  applyWebCheckOutDraftRevalidation,
  buildWebCheckOutSessionContext,
  clearWebCheckOutDraft,
  detectWebCheckOutSessionContextMismatch,
  discardOrdinaryWebCheckOutWork,
  hasMeaningfulWebCheckOutDraftChanges,
  hasUnresolvedWebCheckOutOperations,
  loadWebCheckOutDraft,
  revalidateWebCheckOutDraft,
  saveWebCheckOutDraft,
  webCheckOutDraftContentFingerprint,
  type WebCheckOutDraft,
  type WebCheckOutDraftConflict,
  type WebCheckOutSessionContext
} from '../core/checkoutDraft';
import { SmartEquipmentPickerModal } from './SmartEquipmentPickerModal';
import {
  buildEffectiveDraftEquipmentMap,
  resolveDraftWorkerEquipmentPickerContext,
  resolveEquipmentPickerContext
} from '../core/equipmentSuggestions';
import {
  compareEquipment,
  compareSites,
  compareWorkers,
  loadCheckOutSortOption,
  matchesSearch,
  normalizeEquipmentCode,
  potentialDuplicateWorkers,
  saveCheckOutSortOption,
  sortCheckOutItems,
  workerDisplayName,
  workerSearchableText,
  type CheckOutSortOption
} from '../core/vietnamese';
import {
  clampedSuggestedCheckoutMinute,
  displayDDMM,
  displayDDMMYYYY,
  formatClockColon,
  formatDurationHMM,
  formatSessionRangeVietnamese,
  formatSessionsForQuickEditing,
  formatShiftRangeCompact,
  formatShiftRangeWallClock,
  formatVND,
  formatWallClockRangeVietnamese,
  formatWallClockVietnamese,
  isValidWorkShiftId,
  nowMinuteOfDayVN,
  parseQuickSessionsText,
  resolveSiteShiftConfig,
  safeSuggestedCheckoutMinute,
  SHIFT_LABELS_VN,
  SHIFT_SHORT_LABELS_VN,
  suggestedRoundedStartMinute,
  suggestedShiftForNow,
  todayVN,
  validateShiftBounds,
  weekdayVietnamese,
  WORK_SHIFT_ORDER
} from '../core/time';
import { dailySummaryForWorker, dailyWageVND, ruleForDate } from '../core/payroll';
import {
  activeSessionForEquipment,
  activeSessionForWorker,
  buildCancelScheduledCheckoutOps,
  buildCheckInIntentFingerprint,
  buildCheckoutSessionOps,
  buildCreateWorkerOps,
  buildDeleteSessionOps,
  buildFindOrCreateEquipmentOps,
  buildQuickTextSaveOps,
  buildRecordSessionOps,
  buildUpdateSessionOps,
  canonicalLegacyDefaultSiteId,
  DomainValidationError,
  findDefaultSiteId,
  isScheduledCheckoutTarget,
  planBulkCheckInGroupRetry,
  planBulkCheckoutGroupRetry,
  reconcileBulkCheckInDraft,
  reconcileBulkCheckoutDraft,
  sessionMatchesSite,
  type BulkGroupFailureItem,
  type UnresolvedCheckInGroup,
  type UnresolvedCheckoutGroup
} from '../core/operations';
import { Modal } from './Modal';
import { CombinedTimePicker, TimePickerControl } from './TimePickerControl';

interface FutureStartConfirmEntry {
  workerName?: string | null;
  startMinute: number;
  scheduledEndMinute?: number | null;
}

function buildFutureStartDialogMessage(
  entries: FutureStartConfirmEntry[],
  nowMinute: number,
  isEditing = false
): string {
  const nowStr = formatWallClockVietnamese(nowMinute);
  const hasScheduledEnd = entries.some((e) => e.scheduledEndMinute != null);
  const verb = isEditing ? 'lưu' : 'thêm';

  if (entries.length === 1) {
    const single = entries[0];
    const startStr = formatWallClockVietnamese(single.startMinute);
    if (single.scheduledEndMinute != null) {
      const endStr = formatWallClockVietnamese(single.scheduledEndMinute);
      return `Giờ vào: ${startStr} – Giờ ra: ${endStr} — Hiện tại: ${nowStr}.\nPhiên sẽ giữ mã máy ngay và tự động ra ca lúc ${endStr}.\n\nBạn có muốn tiếp tục ${verb} ca làm này không?`;
    }
    return `Giờ vào: ${startStr} — Hiện tại: ${nowStr}.\n\nBạn có muốn tiếp tục ${verb} ca làm này không?`;
  }

  const previewLimit = 3;
  const previewParts = entries.slice(0, previewLimit).map((e) => {
    const timeStr =
      e.scheduledEndMinute != null
        ? `${formatWallClockVietnamese(e.startMinute)}–${formatWallClockVietnamese(e.scheduledEndMinute)}`
        : formatWallClockVietnamese(e.startMinute);
    return e.workerName ? `${e.workerName} (${timeStr})` : timeStr;
  });
  const remainder = Math.max(0, entries.length - previewLimit);
  const summaryList =
    remainder > 0
      ? `${previewParts.join(', ')} và ${remainder} người khác`
      : previewParts.join(', ');
  const schedNote = hasScheduledEnd
    ? '\nCác phiên có giờ ra trong tương lai sẽ giữ mã máy ngay và tự động ra ca đúng giờ hẹn.'
    : '';
  return `Có ${entries.length} nhân công có giờ vào sau giờ hiện tại (${nowStr}): ${summaryList}.${schedNote}\n\nBạn có muốn tiếp tục ${verb} các ca làm này không?`;
}

const FutureStartConfirmDialog: React.FC<{
  open: boolean;
  message: string;
  confirmTitle: string;
  busy?: boolean;
  onConfirm: () => void;
  onCancel: () => void;
}> = ({ open, message, confirmTitle, busy = false, onConfirm, onCancel }) => (
  <Modal
    open={open}
    title="Giờ vào lớn hơn giờ hiện tại"
    onClose={onCancel}
    maxWidthClass="max-w-sm"
    hideCloseIcon
  >
    <div data-testid="future-start-confirm-dialog" className="space-y-4">
      <div className="flex items-start gap-2.5">
        <Clock className="w-5 h-5 shrink-0 mt-0.5 text-[var(--color-warning)]" aria-hidden="true" />
        <p
          data-testid="future-start-confirm-message"
          className="text-[0.875rem] leading-relaxed text-[var(--color-ink-primary)] whitespace-pre-line tabular-nums"
        >
          {message}
        </p>
      </div>
      <div className="space-y-2 pt-1">
        <button
          type="button"
          data-testid="future-start-confirm-proceed"
          disabled={busy}
          onClick={onConfirm}
          className="w-full min-h-11 px-4 rounded-[9px] il-btn-primary disabled:opacity-45 text-[0.9375rem] font-semibold cursor-pointer"
        >
          {busy ? 'Đang lưu...' : confirmTitle}
        </button>
        <button
          type="button"
          data-testid="future-start-confirm-cancel"
          disabled={busy}
          onClick={onCancel}
          className="w-full min-h-11 px-4 rounded-[9px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] il-transition cursor-pointer"
        >
          Quay lại sửa giờ
        </button>
      </div>
    </div>
  </Modal>
);

// ============================================================
// 1. Unified Check-In Modal (`Vào ca` — retired standalone CheckInModal in v2.7.2)
// ============================================================

// ============================================================
// 2. Direct Returning-Worker Popup ("Thêm phiên mới" from + button)
// ============================================================

export const QuickAddSessionModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  worker: Worker;
  workDate: string;
  initialShift?: WorkShiftId;
  selectedSiteId: string | null;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, worker, workDate, initialShift, selectedSiteId, onClose, onCommit }) => {
  const today = todayVN();
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();
  const daySessions = dataset.sessions.filter((s) => !s.deletedAt && s.workerId === worker.id && s.workDate === workDate);
  const effectiveSiteId = selectedSiteId || worker.siteId || daySessions[0]?.siteId || findDefaultSiteId(dataset) || null;
  const siteShiftConfig = useMemo(() => {
    const siteObj = effectiveSiteId ? dataset.sites.find((s) => s.id === effectiveSiteId && !s.deletedAt) : null;
    return resolveSiteShiftConfig(siteObj);
  }, [dataset.sites, effectiveSiteId]);

  const resolvedInitShift: WorkShiftId = initialShift && isValidWorkShiftId(initialShift)
    ? initialShift
    : suggestedShiftForNow(siteShiftConfig);
  const [selectedShift, setSelectedShift] = useState<WorkShiftId>(resolvedInitShift);
  const activeShiftRange = siteShiftConfig[selectedShift];

  const [startMinute, setStartMinute] = useState(siteShiftConfig[resolvedInitShift].startMinute);
  const [endMinute, setEndMinute] = useState<number | null>(siteShiftConfig[resolvedInitShift].endMinute);
  const [equipmentId, setEquipmentId] = useState<string>('');
  const [eqPickerOpen, setEqPickerOpen] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const submittingRef = useRef(false);
  const [transferConfirm, setTransferConfirm] = useState<{ equipmentId: string; code: string; holder: string; allowFutureStartToday: boolean } | null>(null);
  const [pendingFutureConfirm, setPendingFutureConfirm] = useState<{ message: string; fingerprint: string } | null>(null);

  const shiftBoundError = validateShiftBounds(startMinute, endMinute, selectedShift, activeShiftRange, true);
  const isScheduledFutureRange = isToday && endMinute !== null && endMinute > startMinute && endMinute > nowMin;
  const requiresLiveEquipment = isToday && (endMinute === null || isScheduledFutureRange);
  const isFutureStartWarning = isToday && startMinute > nowMin && (endMinute === null || endMinute > startMinute);
  const quickAddBlockingError =
    workDate > today
      ? 'Không thể chấm công cho ngày trong tương lai.'
      : shiftBoundError
        ? shiftBoundError
        : requiresLiveEquipment && !equipmentId
          ? 'Vui lòng chọn mã máy.'
          : null;

  const siteEquipmentAll = useMemo(
    () => dataset.equipment.filter((e) => !effectiveSiteId || e.siteId === effectiveSiteId),
    [dataset.equipment, effectiveSiteId]
  );

  const occupiedTodayByEqId = useMemo(() => {
    const map = new Map<string, { holderName: string; sessionId: string }>();
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    for (const eq of siteEquipmentAll) {
      if (eq.deletedAt || !eq.isActive) continue;
      const active = activeSessionForEquipment(dataset, eq.id);
      if (active) {
        const holder = workerById.get(active.workerId);
        map.set(eq.id, { holderName: holder?.fullName || 'Nhân công khác', sessionId: active.id });
      }
    }
    return map;
  }, [dataset, siteEquipmentAll]);

  const selectedEquipmentCode = useMemo(
    () => (equipmentId ? dataset.equipment.find((e) => e.id === equipmentId)?.code || null : null),
    [dataset.equipment, equipmentId]
  );

  const handleSave = async (allowTransfer = false, allowFutureStartToday = false, overrideEqId?: string) => {
    if (submittingRef.current || saving) return;
    setError(null);
    setTransferConfirm(null);
    if (allowTransfer && !requiresLiveEquipment) {
      setError('Không thể chuyển máy đang sử dụng khi phiên này đã hoàn tất hoặc thuộc ngày cũ. Hãy chọn mã máy trực tiếp.');
      return;
    }
    const targetEqId = overrideEqId ?? equipmentId;
    submittingRef.current = true;
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute,
        endMinute,
        equipmentId: targetEqId || null,
        siteId: effectiveSiteId,
        shift: selectedShift,
        transferOccupiedEquipment: allowTransfer,
        allowFutureStartToday
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã thêm phiên mới');
      if (ok) onClose();
    } catch (e) {
      if (e instanceof DomainValidationError && e.code === 'equipment_occupied' && e.meta) {
        setTransferConfirm({
          equipmentId: targetEqId,
          code: String(e.meta.equipmentCode || ''),
          holder: String(e.meta.holderName || ''),
          allowFutureStartToday
        });
      } else {
        setError(e instanceof Error ? e.message : 'Không thể lưu phiên mới.');
      }
    } finally {
      submittingRef.current = false;
      setSaving(false);
    }
  };

  const quickAddFingerprint = () =>
    `${workDate}|${selectedShift}|${activeShiftRange.startMinute}-${activeShiftRange.endMinute}|${startMinute}|${endMinute ?? 'active'}|${equipmentId || 'none'}`;

  const handleQuickAddConfirmTap = () => {
    if (submittingRef.current || saving || quickAddBlockingError) return;
    const liveNow = nowMinuteOfDayVN();
    const validRange = endMinute === null || endMinute > startMinute;
    if (isToday && startMinute > liveNow && validRange) {
      const schedEnd = endMinute !== null && endMinute > liveNow ? endMinute : null;
      setPendingFutureConfirm({
        message: buildFutureStartDialogMessage(
          [{ workerName: worker.fullName, startMinute, scheduledEndMinute: schedEnd }],
          liveNow,
          false
        ),
        fingerprint: quickAddFingerprint()
      });
      return;
    }
    void handleSave(false, false);
  };

  return (
    <>
    <Modal
      open={open}
      title="Thêm phiên mới"
      subtitle={`${workerDisplayName(worker)} · ${displayDDMMYYYY(workDate)}`}
      onClose={onClose}
      maxWidthClass="max-w-md"
      headerRight={
        <button
          type="button"
          data-testid="quick-add-submit-btn"
          disabled={saving || Boolean(quickAddBlockingError)}
          onClick={handleQuickAddConfirmTap}
          aria-label="Lưu phiên mới"
          className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-full bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white cursor-pointer"
        >
          <Check className="w-5 h-5" />
        </button>
      }
    >
      <div className="grid grid-cols-3 gap-1 p-1 rounded-[10px] bg-[var(--color-surface-muted)] border border-[var(--color-border)]">
        {WORK_SHIFT_ORDER.map((sh) => {
          const active = sh === selectedShift;
          return (
            <button
              key={sh}
              type="button"
              data-testid={`quick-add-shift-${sh}`}
              onClick={() => {
                setSelectedShift(sh);
                setStartMinute(siteShiftConfig[sh].startMinute);
                setEndMinute(siteShiftConfig[sh].endMinute);
                setTransferConfirm(null);
                setError(null);
              }}
              className={`py-1.5 px-1 rounded-[7px] text-xs font-semibold il-transition cursor-pointer ${
                active ? 'il-segmented-active text-[var(--color-ink-primary)]' : 'text-[var(--color-ink-secondary)]'
              }`}
            >
              {SHIFT_SHORT_LABELS_VN[sh]} ({formatShiftRangeCompact(siteShiftConfig[sh])})
            </button>
          );
        })}
      </div>

      <TimePickerControl
        label="Giờ vào"
        value={startMinute}
        isInvalid={Boolean(shiftBoundError)}
        onChange={(m) => {
          if (m !== null) {
            setStartMinute(m);
            setTransferConfirm(null);
            setError(null);
          }
        }}
      />

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        isInvalid={Boolean(shiftBoundError)}
        onChange={(m) => {
          if (m !== null) {
            setEndMinute(m);
            setTransferConfirm(null);
            setError(null);
          }
        }}
        allowActive={false}
        defaultConcreteMinute={activeShiftRange.endMinute}
      />

      {shiftBoundError && <p className="text-xs text-[var(--color-destructive)] font-medium">{shiftBoundError}</p>}

      <div className="space-y-1.5">
        <label className="text-xs font-semibold text-[var(--color-ink-secondary)]">
          {requiresLiveEquipment ? 'Mã máy (bắt buộc)' : 'Mã máy'}
        </label>
        <button
          type="button"
          data-testid="quick-add-pick-equipment"
          onClick={() => setEqPickerOpen(true)}
          className="w-full min-h-11 px-3 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-subtle)] flex items-center justify-between gap-2 text-sm il-transition cursor-pointer"
        >
          <span className="inline-flex items-center gap-2 font-semibold tabular-nums">
            <Camera className={`w-4 h-4 ${selectedEquipmentCode ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-muted)]'}`} />
            <span className={selectedEquipmentCode ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'}>
              {selectedEquipmentCode || (requiresLiveEquipment ? 'Chọn hoặc tạo mã máy' : 'Không chọn')}
            </span>
          </span>
          <ChevronDown className="w-4 h-4 text-[var(--color-ink-muted)]" />
        </button>
      </div>

      {isScheduledFutureRange && endMinute !== null && (
        <div className="p-2.5 rounded-xl bg-[var(--color-primary-soft)] text-xs text-[var(--color-ink-secondary)]">
          Giờ ra (<strong className="text-[var(--color-primary-text)] tabular-nums">{formatWallClockVietnamese(endMinute)}</strong>) sau hiện tại — phiên sẽ giữ trạng thái đang làm &amp; giữ mã máy, sau đó tự động ra ca đúng giờ hẹn.
        </div>
      )}

      {transferConfirm && (
        <div className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 text-xs space-y-2">
          <p>
            Mã máy <strong>{transferConfirm.code}</strong> đang được <strong>{transferConfirm.holder}</strong> giữ. Xác nhận chuyển máy?
          </p>
          <div className="flex gap-2">
            <button
              type="button"
              onClick={() => handleSave(true, transferConfirm.allowFutureStartToday, transferConfirm.equipmentId)}
              className="px-3 py-1.5 rounded-lg bg-amber-600 text-white font-semibold cursor-pointer"
            >
              Chuyển máy
            </button>
            <button
              type="button"
              onClick={() => setTransferConfirm(null)}
              className="px-3 py-1.5 rounded-lg border border-amber-300 bg-white dark:bg-slate-800 cursor-pointer"
            >
              Hủy
            </button>
          </div>
        </div>
      )}

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}

      {eqPickerOpen && (
        <SmartEquipmentPickerModal
          open={eqPickerOpen}
          workerName={worker.fullName}
          currentWorkerId={worker.id}
          currentEquipmentId={equipmentId || null}
          siteEquipment={siteEquipmentAll}
          occupiedTodayByEqId={occupiedTodayByEqId}
          draftSelectedByEqId={new Map()}
          allowTransferOccupied={requiresLiveEquipment}
          allowSelectingOccupied={!requiresLiveEquipment}
          onSelect={(chosenId) => {
            setEquipmentId(chosenId || '');
            setTransferConfirm(null);
            setError(null);
          }}
          onCreateOrRestoreCode={async (canonicalCode) => {
            try {
              const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, canonicalCode, effectiveSiteId);
              if (ops.length > 0) {
                const ok = await onCommit(ops);
                if (!ok) return { ok: false, error: 'Không thể lưu mã máy lên máy chủ.' };
              }
              return { ok: true, equipment };
            } catch (e) {
              return { ok: false, error: e instanceof Error ? e.message : 'Lỗi thêm mã máy.' };
            }
          }}
          onRequestTransfer={(eq, holderName) => {
            setEquipmentId(eq.id);
            setTransferConfirm({
              equipmentId: eq.id,
              code: eq.code,
              holder: holderName,
              allowFutureStartToday: isFutureStartWarning
            });
          }}
          onClose={() => setEqPickerOpen(false)}
        />
      )}
    </Modal>

    <FutureStartConfirmDialog
      open={Boolean(pendingFutureConfirm)}
      message={pendingFutureConfirm?.message || ''}
      confirmTitle="Vẫn thêm"
      busy={saving}
      onCancel={() => setPendingFutureConfirm(null)}
      onConfirm={() => {
        const confirm = pendingFutureConfirm;
        setPendingFutureConfirm(null);
        if (!confirm || submittingRef.current || saving) return;
        if (quickAddFingerprint() !== confirm.fingerprint) {
          handleQuickAddConfirmTap();
          return;
        }
        void handleSave(false, true);
      }}
    />
    </>
  );
};

// ============================================================
// 3. Checkout Modal (Stop button)
// ============================================================

export const CheckoutModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  worker: Worker;
  session: AttendanceSession;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, worker, session, onClose, onCommit }) => {
  const nowMin = nowMinuteOfDayVN();
  const today = todayVN();
  const isToday = session.workDate === today;
  const isBeforeStart =
    session.workDate > today || (isToday && session.startMinute != null && nowMin < session.startMinute);
  const suggested = isToday
    ? safeSuggestedCheckoutMinute(nowMin, session.startMinute ?? null)
    : Math.min((session.startMinute ?? 450) + 240, 23 * 60 + 55);
  const [endMinute, setEndMinute] = useState<number>(session.scheduledEndMinute ?? suggested);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const liveSession = dataset.sessions.find((s) => s.id === session.id && !s.deletedAt) || session;
  const eq = dataset.equipment.find((e) => e.id === liveSession.equipmentId);
  const durationPreview = liveSession.startMinute != null && endMinute > liveSession.startMinute ? endMinute - liveSession.startMinute : 0;
  const isScheduledFuture = isScheduledCheckoutTarget(liveSession.workDate, endMinute);
  const isInvalidEnd = liveSession.startMinute != null && endMinute <= liveSession.startMinute;
  const isPrematureImmediate = isBeforeStart && !isScheduledFuture;
  const prematureMessage =
    isPrematureImmediate && liveSession.startMinute != null
      ? `Chưa đến giờ vào ca (${formatClockColon(liveSession.startMinute)}). Không thể ra ca ngay trước giờ vào — hãy chọn giờ sau giờ vào để đặt lịch tự ra ca.`
      : null;

  const handleConfirm = async () => {
    setError(null);
    try {
      const ops = buildCheckoutSessionOps(dataset, liveSession, endMinute);
      setSaving(true);
      const toastMsg = isScheduledFuture
        ? `Đã đặt lịch tự ra ca lúc ${formatWallClockVietnamese(endMinute)} cho ${worker.fullName}`
        : `Đã trả máy & kết thúc phiên cho ${worker.fullName}`;
      const ok = await onCommit(ops, toastMsg);
      if (ok) onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể kết thúc phiên.');
    } finally {
      setSaving(false);
    }
  };

  const handleCancelSchedule = async () => {
    setError(null);
    try {
      const ops = buildCancelScheduledCheckoutOps(liveSession);
      setSaving(true);
      const ok = await onCommit(ops, `Đã hủy lịch tự ra ca cho ${worker.fullName}`);
      if (ok) onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể hủy lịch tự ra ca.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title={isScheduledFuture ? 'Đặt lịch tự ra ca' : 'Trả máy & kết thúc phiên'}
      subtitle={workerDisplayName(worker)}
      onClose={onClose}
      maxWidthClass="max-w-md"
      footer={
        <div className="flex justify-end gap-2">
          <button
            type="button"
            onClick={onClose}
            className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm font-medium cursor-pointer"
          >
            Hủy
          </button>
          <button
            type="button"
            data-testid="single-checkout-confirm-btn"
            disabled={saving || isInvalidEnd || isPrematureImmediate}
            onClick={handleConfirm}
            className={`min-h-11 px-4 rounded-xl disabled:opacity-50 text-sm font-semibold inline-flex items-center gap-1.5 cursor-pointer ${
              isScheduledFuture
                ? 'il-btn-primary'
                : 'bg-red-600 hover:bg-red-700 text-white'
            }`}
          >
            {isScheduledFuture ? <Clock className="w-4 h-4" /> : <Square className="w-3.5 h-3.5 fill-current" />}
            <span>
              {saving
                ? 'Đang lưu...'
                : isScheduledFuture
                  ? `Đặt lịch tự ra ca lúc ${formatWallClockVietnamese(endMinute)}`
                  : 'Xác nhận ra'}
            </span>
          </button>
        </div>
      }
    >
      <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800 text-sm flex items-center justify-between gap-2">
        <div>
          <p className="text-xs text-slate-500">Giờ vào</p>
          <p className="font-semibold tabular-nums">{liveSession.startMinute != null ? formatClockColon(liveSession.startMinute) : '?'}</p>
        </div>
        <div>
          <p className="text-xs text-slate-500">{isScheduledFuture ? 'Mã máy giữ đến giờ hẹn' : 'Mã máy trả'}</p>
          <p className="font-semibold">{eq ? eq.code : 'Không gắn máy'}</p>
        </div>
        <div className="text-right">
          <p className="text-xs text-slate-500">{isScheduledFuture ? 'Dự kiến phiên' : 'Thời lượng phiên'}</p>
          <p className="font-semibold text-blue-600 dark:text-blue-400 tabular-nums">
            {formatDurationHMM(durationPreview)}
          </p>
        </div>
      </div>

      {liveSession.scheduledEndMinute != null && (
        <div
          data-testid="single-checkout-existing-schedule"
          className="p-2.5 rounded-xl bg-[var(--color-primary-soft)] border border-[var(--color-primary-border)] text-xs flex items-center justify-between gap-2"
        >
          <span className="font-semibold text-[var(--color-primary-text)] tabular-nums inline-flex items-center gap-1.5">
            <Clock className="w-3.5 h-3.5 shrink-0" />
            <span>Đang hẹn tự ra ca lúc {formatWallClockVietnamese(liveSession.scheduledEndMinute)}</span>
          </span>
          {!(
            isValidWorkShiftId(liveSession.shift) &&
            typeof liveSession.shiftWindowStartMinute === 'number' &&
            typeof liveSession.shiftWindowEndMinute === 'number'
          ) && (
            <button
              type="button"
              data-testid="single-checkout-cancel-schedule-btn"
              disabled={saving}
              onClick={handleCancelSchedule}
              className="px-2.5 py-1 rounded-lg bg-[var(--color-surface)] border border-[var(--color-destructive-border)] text-[var(--color-destructive)] font-semibold hover:bg-[var(--color-destructive-bg)] cursor-pointer shrink-0"
            >
              Hủy lịch
            </button>
          )}
        </div>
      )}

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        isInvalid={isInvalidEnd}
        onChange={(m) => m !== null && setEndMinute(m)}
      />

      {isScheduledFuture && (
        <div
          data-testid="single-checkout-scheduled-hint"
          className="p-2.5 rounded-xl bg-[var(--color-primary-soft)] text-xs text-[var(--color-ink-secondary)]"
        >
          Phiên vẫn <strong className="text-[var(--color-ink-primary)]">đang làm</strong>
          {eq ? <> và giữ mã máy <strong className="text-[var(--color-ink-primary)]">{eq.code}</strong></> : null} cho đến{' '}
          <strong className="text-[var(--color-primary-text)] tabular-nums">{formatWallClockVietnamese(endMinute)}</strong>, sau đó hệ thống tự động ra ca và trả máy.
        </div>
      )}

      {prematureMessage && (
        <div className="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-700 dark:text-red-300 font-medium">
          {prematureMessage}
        </div>
      )}

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}
    </Modal>
  );
};

// ============================================================
// 4. Day Detail / Edit Modal ("Chi tiết chấm công" — Local X/Checkmark)
// ============================================================

export const DayDetailModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  worker: Worker;
  workDate: string;
  initialShift?: WorkShiftId;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, worker, workDate, initialShift, onClose, onCommit }) => {
  const today = todayVN();
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();

  const summary = dailySummaryForWorker(worker.id, workDate, dataset.sessions, dataset.payrollRules);
  const sessions = summary.sessions;
  const currentRevMap = useMemo(() => {
    const map: Record<string, number> = {};
    for (const s of sessions) map[s.id] = s.revision;
    return map;
  }, [sessions]);

  // Inline single session edit state
  const [editingSessionId, setEditingSessionId] = useState<string | null>(null);
  const [editStart, setEditStart] = useState(450);
  const [editEnd, setEditEnd] = useState<number | null>(690);
  const [editEqId, setEditEqId] = useState('');
  const [editSiteId, setEditSiteId] = useState('');
  const [editNotes, setEditNotes] = useState('');

  // Collapsible "Thêm phiên mới" (Local X / Checkmark — fixed-shift bound v2.12.1)
  const [showAdd, setShowAdd] = useState(false);
  const [addSiteId, setAddSiteId] = useState(() => worker.siteId || findDefaultSiteId(dataset) || '');
  const addSiteShiftConfig = useMemo(() => {
    const siteObj = addSiteId ? dataset.sites.find((s) => s.id === addSiteId && !s.deletedAt) : null;
    return resolveSiteShiftConfig(siteObj);
  }, [dataset.sites, addSiteId]);
  const defaultAddShift: WorkShiftId = initialShift && isValidWorkShiftId(initialShift)
    ? initialShift
    : suggestedShiftForNow(addSiteShiftConfig);
  const [addShift, setAddShift] = useState<WorkShiftId>(defaultAddShift);
  const addShiftRange = addSiteShiftConfig[addShift];
  const [addStart, setAddStart] = useState(addSiteShiftConfig[defaultAddShift].startMinute);
  const [addEnd, setAddEnd] = useState<number | null>(addSiteShiftConfig[defaultAddShift].endMinute);
  const [addEqId, setAddEqId] = useState('');
  const [addError, setAddError] = useState<string | null>(null);

  // Collapsible "Nhập nhanh" (Local X / Checkmark + Build 17 baseline revision guard!)
  const [showQuick, setShowQuick] = useState(false);
  const [quickText, setQuickText] = useState('');
  const [quickInitialText, setQuickInitialText] = useState('');
  const [quickBaselineRevs, setQuickBaselineRevs] = useState<Record<string, number>>({});
  const [quickEqId, setQuickEqId] = useState('');
  const [quickSiteId, setQuickSiteId] = useState('');
  const [quickError, setQuickError] = useState<string | null>(null);

  const [generalError, setGeneralError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const submittingDayRef = useRef(false);
  const [dayEqPickerMode, setDayEqPickerMode] = useState<'edit' | 'add' | null>(null);
  const [addTransferConfirm, setAddTransferConfirm] = useState<{ equipmentId: string; code: string; holder: string; allowFutureStartToday: boolean } | null>(null);
  const [pendingDayFutureConfirm, setPendingDayFutureConfirm] = useState<{
    mode: 'edit' | 'add' | 'quick';
    session?: AttendanceSession;
    message: string;
    confirmTitle: string;
    fingerprint: string;
  } | null>(null);

  const workerSiteId = worker.siteId || findDefaultSiteId(dataset) || null;
  const sortedSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

  const buildOccupiedMapForSite = (siteScopeId: string | null, excludeSessionId: string | null) => {
    const map = new Map<string, { holderName: string; sessionId: string }>();
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    for (const eq of dataset.equipment) {
      if (eq.deletedAt || !eq.isActive) continue;
      if (siteScopeId && eq.siteId !== siteScopeId) continue;
      const active = activeSessionForEquipment(dataset, eq.id);
      if (active && active.id !== excludeSessionId) {
        const holder = workerById.get(active.workerId);
        map.set(eq.id, { holderName: holder?.fullName || 'Nhân công khác', sessionId: active.id });
      }
    }
    return map;
  };

  const isQuickBaselineStale = useMemo(() => {
    if (!showQuick) return false;
    const keysA = Object.keys(quickBaselineRevs).sort();
    const keysB = Object.keys(currentRevMap).sort();
    return keysA.length !== keysB.length || keysA.some((k, i) => k !== keysB[i] || quickBaselineRevs[k] !== currentRevMap[k]);
  }, [showQuick, quickBaselineRevs, currentRevMap]);

  const openQuickText = () => {
    const formatted = formatSessionsForQuickEditing(sessions);
    setQuickText(formatted);
    setQuickInitialText(formatted);
    setQuickBaselineRevs(currentRevMap);
    const distinctEq = Array.from(new Set(sessions.map((s) => s.equipmentId || '')));
    const distinctSite = Array.from(new Set(sessions.map((s) => s.siteId || '')));
    setQuickEqId(distinctEq.length === 1 ? distinctEq[0] : '');
    setQuickSiteId(distinctSite.length === 1 && distinctSite[0] ? distinctSite[0] : findDefaultSiteId(dataset) || '');
    setQuickError(null);
    setShowQuick(true);
  };

  const quickPreview = useMemo(() => parseQuickSessionsText(quickText), [quickText]);

  const startEditingSingle = (s: AttendanceSession) => {
    setEditingSessionId(s.id);
    setEditStart(s.startMinute ?? 7 * 60 + 30);
    setEditEnd(
      s.state === 'active'
        ? (s.scheduledEndMinute ?? null)
        : (s.endMinute ?? Math.min((s.startMinute ?? 450) + 240, 23 * 60 + 55))
    );
    setEditEqId(s.equipmentId || '');
    setEditSiteId(s.siteId || '');
    setEditNotes(s.notes || '');
    setGeneralError(null);
  };

  const handleCancelScheduledCheckout = async (s: AttendanceSession) => {
    setGeneralError(null);
    try {
      const ops = buildCancelScheduledCheckoutOps(s);
      setSaving(true);
      const ok = await onCommit(ops, 'Đã hủy lịch tự ra ca');
      if (ok && editingSessionId === s.id) {
        setEditEnd(null);
      }
    } catch (e) {
      setGeneralError(e instanceof Error ? e.message : 'Không thể hủy lịch tự ra ca.');
    } finally {
      setSaving(false);
    }
  };

  const saveSingleEdit = async (s: AttendanceSession, allowFutureStartToday = false) => {
    if (submittingDayRef.current || saving) return;
    submittingDayRef.current = true;
    setGeneralError(null);
    try {
      const ops = buildUpdateSessionOps(dataset, s, {
        startMinute: editStart,
        endMinute: editEnd,
        equipmentId: editEqId || null,
        siteId: editSiteId || null,
        notes: editNotes,
        allowFutureStartToday
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã cập nhật phiên');
      if (ok) {
        setEditingSessionId(null);
        if (showQuick && quickText === quickInitialText) {
          // Only refresh if user has no unsaved quick-text edits
          setShowQuick(false);
        }
      }
    } catch (e) {
      setGeneralError(e instanceof Error ? e.message : 'Không thể cập nhật phiên.');
    } finally {
      submittingDayRef.current = false;
      setSaving(false);
    }
  };

  const editIntentFingerprint = (s: AttendanceSession) =>
    `${s.id}|${editStart}|${editEnd ?? 'active'}|${editEqId || 'none'}|${editSiteId || 'none'}`;

  const handleEditConfirmTap = (s: AttendanceSession) => {
    if (submittingDayRef.current || saving) return;
    if (editEnd !== null && editEnd <= editStart) return;
    const liveNow = nowMinuteOfDayVN();
    const needsConfirm =
      isToday &&
      editStart > liveNow &&
      (editEnd === null || editEnd > editStart) &&
      !(s.state === 'active' && s.startMinute === editStart);
    if (needsConfirm) {
      const schedEnd = editEnd !== null && editEnd > liveNow ? editEnd : null;
      setPendingDayFutureConfirm({
        mode: 'edit',
        session: s,
        message: buildFutureStartDialogMessage(
          [{ workerName: worker.fullName, startMinute: editStart, scheduledEndMinute: schedEnd }],
          liveNow,
          true
        ),
        confirmTitle: 'Vẫn lưu',
        fingerprint: editIntentFingerprint(s)
      });
      return;
    }
    void saveSingleEdit(s, false);
  };

  const handleDeleteSession = async (s: AttendanceSession) => {
    setGeneralError(null);
    try {
      setSaving(true);
      const ops = buildDeleteSessionOps(dataset, s);
      await onCommit(ops, 'Đã xóa phiên');
    } catch (e) {
      setGeneralError(e instanceof Error ? e.message : 'Không thể xóa phiên.');
    } finally {
      setSaving(false);
    }
  };

  const handleSaveNewSession = async (allowFutureStartToday = false, allowTransfer = false, overrideEqId?: string) => {
    if (submittingDayRef.current || saving) return;
    submittingDayRef.current = true;
    setAddError(null);
    setAddTransferConfirm(null);
    const targetEqId = overrideEqId ?? addEqId;
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute: addStart,
        endMinute: addEnd,
        equipmentId: targetEqId || null,
        siteId: addSiteId || null,
        shift: addShift,
        transferOccupiedEquipment: allowTransfer,
        allowFutureStartToday
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã thêm phiên mới');
      if (ok) setShowAdd(false);
    } catch (e) {
      if (e instanceof DomainValidationError && e.code === 'equipment_occupied' && e.meta) {
        setAddTransferConfirm({
          equipmentId: targetEqId,
          code: String(e.meta.equipmentCode || ''),
          holder: String(e.meta.holderName || ''),
          allowFutureStartToday
        });
      } else {
        setAddError(e instanceof Error ? e.message : 'Không thể lưu phiên mới.');
      }
    } finally {
      submittingDayRef.current = false;
      setSaving(false);
    }
  };

  const addIntentFingerprint = () =>
    `${workDate}|${addShift}|${addShiftRange.startMinute}-${addShiftRange.endMinute}|${addStart}|${addEnd ?? 'active'}|${addEqId || 'none'}|${addSiteId || 'none'}`;

  const handleAddConfirmTap = () => {
    if (submittingDayRef.current || saving || addInvalid || (addRequiresEquipment && !addEqId)) return;
    const liveNow = nowMinuteOfDayVN();
    if (isToday && addStart > liveNow && (addEnd === null || addEnd > addStart)) {
      const schedEnd = addEnd !== null && addEnd > liveNow ? addEnd : null;
      setPendingDayFutureConfirm({
        mode: 'add',
        message: buildFutureStartDialogMessage(
          [{ workerName: worker.fullName, startMinute: addStart, scheduledEndMinute: schedEnd }],
          liveNow,
          false
        ),
        confirmTitle: 'Vẫn thêm',
        fingerprint: addIntentFingerprint()
      });
      return;
    }
    void handleSaveNewSession(false);
  };

  const handleSaveQuickText = async (allowFutureStartToday = false) => {
    if (submittingDayRef.current || saving) return;
    submittingDayRef.current = true;
    setQuickError(null);
    try {
      const ops = buildQuickTextSaveOps(dataset, {
        workerId: worker.id,
        workDate,
        text: quickText,
        defaultEquipmentId: quickEqId || null,
        defaultSiteId: quickSiteId || null,
        expectedBaselineRevisions: quickBaselineRevs,
        allowFutureStartToday
      });
      if (ops.length === 0) {
        setShowQuick(false);
        return;
      }
      setSaving(true);
      const ok = await onCommit(ops, 'Đã lưu chấm công', {
        workerDayBaseline: {
          workerId: worker.id,
          workDate,
          expectedRevisions: quickBaselineRevs
        }
      });
      if (ok) {
        setShowQuick(false);
      } else {
        setQuickError(
          'Dữ liệu chấm công trên máy chủ vừa thay đổi hoặc xảy ra xung đột. Nội dung bạn đang nhập vẫn được giữ lại — vui lòng tải lại giờ mới nhất trước khi lưu.'
        );
      }
    } catch (e) {
      setQuickError(e instanceof Error ? e.message : 'Không thể lưu nhập nhanh.');
    } finally {
      submittingDayRef.current = false;
      setSaving(false);
    }
  };

  const quickIntentFingerprint = () => `${workDate}|${quickText}|${quickEqId || 'none'}|${quickSiteId || 'none'}`;

  const handleQuickTextConfirmTap = () => {
    if (submittingDayRef.current || saving || quickPreview.errors.length > 0 || isQuickBaselineStale) return;
    const hasScheduledActive = sessions.some((s) => s.state === 'active' && s.scheduledEndMinute != null);
    if (hasScheduledActive && quickPreview.tokens.length > 0 && quickPreview.tokens.length !== sessions.length) {
      void handleSaveQuickText(false);
      return;
    }
    const liveNow = nowMinuteOfDayVN();
    if (isToday) {
      for (const tok of quickPreview.tokens) {
        if (
          tok.startMinute != null &&
          !tok.isExplicitIncomplete &&
          tok.startMinute > liveNow &&
          (tok.endMinute == null || tok.endMinute > tok.startMinute)
        ) {
          const unchanged = sessions.some(
            (s) =>
              s.state === 'active' &&
              s.startMinute === tok.startMinute &&
              (tok.endMinute == null
                ? s.endMinute == null && s.scheduledEndMinute == null
                : s.scheduledEndMinute === tok.endMinute)
          );
          if (!unchanged) {
            const schedEnd = tok.endMinute != null && tok.endMinute > liveNow ? tok.endMinute : null;
            setPendingDayFutureConfirm({
              mode: 'quick',
              message: buildFutureStartDialogMessage(
                [{ workerName: worker.fullName, startMinute: tok.startMinute, scheduledEndMinute: schedEnd }],
                liveNow,
                true
              ),
              confirmTitle: 'Vẫn lưu',
              fingerprint: quickIntentFingerprint()
            });
            return;
          }
        }
      }
    }
    void handleSaveQuickText(false);
  };

  const eqMap = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);
  const siteMap = useMemo(() => new Map(dataset.sites.map((s) => [s.id, s.name])), [dataset.sites]);
  const dayRule = useMemo(() => ruleForDate(workDate, dataset.payrollRules), [workDate, dataset.payrollRules]);
  const addIsScheduledFuture = isToday && addEnd !== null && addEnd > addStart && addEnd > nowMin;
  const addRequiresEquipment = isToday && (addEnd === null || addIsScheduledFuture);
  const addInvalid = addEnd !== null && addEnd <= addStart;
  const addIsFutureStartWarning = isToday && addStart > nowMin && (addEnd === null || addEnd > addStart);
  const quickFutureStartToken = useMemo(() => {
    if (!isToday || quickPreview.errors.length > 0) return null;
    for (const tok of quickPreview.tokens) {
      if (
        tok.startMinute != null &&
        !tok.isExplicitIncomplete &&
        tok.startMinute > nowMin &&
        (tok.endMinute == null || tok.endMinute > tok.startMinute)
      ) {
        const unchanged = sessions.some(
          (s) =>
            s.state === 'active' &&
            s.startMinute === tok.startMinute &&
            (tok.endMinute == null
              ? s.endMinute == null && s.scheduledEndMinute == null
              : s.scheduledEndMinute === tok.endMinute)
        );
        if (!unchanged) return tok.startMinute;
      }
    }
    return null;
  }, [isToday, quickPreview, nowMin, sessions]);

  return (
    <>
    <Modal
      open={open}
      title="Chi tiết chấm công"
      subtitle={`${workerDisplayName(worker)} · ${weekdayVietnamese(workDate)}, ${displayDDMMYYYY(workDate)}`}
      onClose={onClose}
      maxWidthClass="max-w-xl"
      mobileFullScreen
      compactHeader
    >
      {/* Daily Totals */}
      <div className="grid grid-cols-2 gap-2.5">
        <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng giờ hoàn tất</p>
          <p className="text-lg font-bold text-slate-900 dark:text-slate-100 tabular-nums">
            {formatDurationHMM(summary.totalCompletedMinutes)}
          </p>
          <p className="text-[11px] text-slate-500">
            {summary.totalCompletedMinutes >= 480 ? 'Mức ≥8h (30.000đ/h)' : 'Mức <8h (25.000đ/h)'}
          </p>
        </div>
        <div className="p-3 rounded-xl bg-blue-50/70 dark:bg-blue-950/30 border border-blue-200/70 dark:border-blue-900">
          <p className="text-[11px] font-medium text-blue-700 dark:text-blue-300">Tiền công ngày</p>
          <p className="text-lg font-bold text-blue-700 dark:text-blue-300 tabular-nums">{formatVND(summary.dailyWageVND)}</p>
          <p className="text-[11px] text-blue-600/80 dark:text-blue-400">Làm tròn lên {formatVND(dayRule.roundingStepVND)}</p>
        </div>
      </div>

      {generalError && (
        <div className="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 text-xs text-red-700 dark:text-red-300">
          {generalError}
        </div>
      )}

      {/* Existing Sessions */}
      <div className="space-y-2">
        <div className="flex items-center justify-between">
          <h3 className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">Các phiên trong ngày ({sessions.length})</h3>
        </div>

        {sessions.length === 0 ? (
          <p className="text-xs text-slate-500 p-3 rounded-xl border border-dashed border-slate-300 dark:border-slate-700 text-center">
            Chưa có phiên nào. Mở Thêm phiên mới bên dưới.
          </p>
        ) : (
          <div className="divide-y divide-slate-200 dark:divide-slate-800 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900">
            {sessions.map((s) => {
              const isEditing = editingSessionId === s.id;
              const editInvalid = isEditing && editEnd !== null && editEnd <= editStart;
              const editIsFutureStartWarning =
                isEditing &&
                isToday &&
                editStart > nowMin &&
                (editEnd === null || editEnd > editStart) &&
                !(s.state === 'active' && s.startMinute === editStart);
              return (
                <div key={s.id} className="p-3 space-y-2.5">
                  {isEditing ? (
                    <div className="space-y-2.5">
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-semibold text-blue-600">Sửa phiên</span>
                        <div className="flex gap-1.5">
                          <button
                            type="button"
                            onClick={() => setEditingSessionId(null)}
                            aria-label="Hủy sửa phiên"
                            className="w-9 h-9 rounded-full bg-slate-100 dark:bg-slate-800 inline-flex items-center justify-center cursor-pointer"
                          >
                            <X className="w-4 h-4" />
                          </button>
                          <button
                            type="button"
                            disabled={saving || editInvalid}
                            onClick={() => handleEditConfirmTap(s)}
                            aria-label="Lưu sửa phiên"
                            className="w-9 h-9 rounded-full bg-blue-600 disabled:opacity-40 text-white inline-flex items-center justify-center cursor-pointer"
                          >
                            <Check className="w-4 h-4" />
                          </button>
                        </div>
                      </div>
                      <TimePickerControl label="Giờ vào" value={editStart} isInvalid={editInvalid} onChange={(m) => m !== null && setEditStart(m)} />
                      <TimePickerControl
                        label="Giờ ra"
                        value={editEnd}
                        isInvalid={editInvalid}
                        onChange={setEditEnd}
                        allowActive={
                          !(isValidWorkShiftId(s.shift) && typeof s.shiftWindowStartMinute === 'number' && typeof s.shiftWindowEndMinute === 'number') &&
                          (isToday || s.state === 'active')
                        }
                      />
                      {(s.state === 'active' || isToday) && editEnd != null && editEnd > editStart && isScheduledCheckoutTarget(workDate, editEnd) && (
                        <p className="text-xs text-[var(--color-primary-text)] font-medium">
                          Sẽ đặt lịch tự ra ca lúc {formatWallClockVietnamese(editEnd)} (vẫn đang làm &amp; giữ máy đến giờ hẹn).
                        </p>
                      )}
                      {s.state === 'active' &&
                        s.scheduledEndMinute != null &&
                        !(isValidWorkShiftId(s.shift) && typeof s.shiftWindowStartMinute === 'number' && typeof s.shiftWindowEndMinute === 'number') && (
                        <button
                          type="button"
                          disabled={saving}
                          onClick={() => handleCancelScheduledCheckout(s)}
                          className="text-xs font-semibold text-[var(--color-destructive)] hover:underline cursor-pointer"
                        >
                          Hủy lịch tự ra ca ({formatWallClockVietnamese(s.scheduledEndMinute)})
                        </button>
                      )}
                      <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                        <button
                          type="button"
                          data-testid="day-detail-edit-pick-equipment"
                          onClick={() => setDayEqPickerMode('edit')}
                          className="min-h-10 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-subtle)] flex items-center justify-between gap-2 text-sm il-transition cursor-pointer"
                        >
                          <span className="inline-flex items-center gap-1.5 font-semibold tabular-nums truncate">
                            <Camera className={`w-3.5 h-3.5 shrink-0 ${editEqId ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-muted)]'}`} />
                            <span className={editEqId ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'}>
                              {(editEqId && eqMap.get(editEqId)) || 'Chọn hoặc tạo mã máy'}
                            </span>
                          </span>
                          <ChevronDown className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" />
                        </button>
                        <select
                          value={editSiteId}
                          onChange={(e) => setEditSiteId(e.target.value)}
                          className="min-h-10 px-2.5 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
                        >
                          <option value="">Không chọn Site</option>
                          {sortedSites.map((st) => (
                            <option key={st.id} value={st.id}>
                              {st.name}
                            </option>
                          ))}
                        </select>
                      </div>
                      <input
                        type="text"
                        placeholder="Ghi chú (tùy chọn)"
                        value={editNotes}
                        onChange={(e) => setEditNotes(e.target.value)}
                        className="w-full min-h-10 px-3 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
                      />
                    </div>
                  ) : (
                    <div className="flex items-center justify-between gap-2">
                      <div className="min-w-0 space-y-1">
                        <p className="text-sm font-semibold tabular-nums text-[var(--color-ink-primary)] inline-flex items-center gap-1.5 flex-wrap">
                          <span className="inline-flex items-center gap-1">
                            <Clock className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" aria-hidden="true" />
                            <span>
                              {s.state === 'active'
                                ? `${formatWallClockVietnamese(s.startMinute ?? 0)} · Đang làm`
                                : formatWallClockRangeVietnamese(s)}
                            </span>
                          </span>
                          {s.state === 'completed' && s.startMinute != null && s.endMinute != null && (
                            <span className="inline-flex items-center gap-1 text-[var(--color-duration)]">
                              <Timer className="w-3.5 h-3.5" aria-hidden="true" />
                              {formatDurationHMM(s.endMinute - s.startMinute)}
                            </span>
                          )}
                        </p>
                        <div className="flex items-center gap-2 flex-wrap text-xs">
                          {s.equipmentId && eqMap.get(s.equipmentId) ? (
                            <span className="inline-flex items-center gap-1 text-[var(--color-primary-text)] font-semibold">
                              <Camera className="w-3 h-3" />
                              {eqMap.get(s.equipmentId)}
                            </span>
                          ) : (
                            <span className="text-[var(--color-warning)] font-semibold">
                              Thiếu mã máy
                            </span>
                          )}
                          {s.siteId && siteMap.get(s.siteId) && (
                            <span className="text-[var(--color-ink-muted)]">{siteMap.get(s.siteId)}</span>
                          )}
                          {s.state === 'active' && s.scheduledEndMinute != null && (
                            <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] font-semibold tabular-nums">
                              <Clock className="w-3 h-3" />
                              Tự ra ca lúc {formatWallClockVietnamese(s.scheduledEndMinute)}
                            </span>
                          )}
                        </div>
                      </div>
                      <div className="flex items-center gap-1 shrink-0">
                        <button
                          type="button"
                          onClick={() => startEditingSingle(s)}
                          aria-label="Sửa phiên"
                          className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg text-slate-600 hover:bg-slate-100 dark:text-slate-300 dark:hover:bg-slate-800 cursor-pointer"
                        >
                          <Pencil className="w-4 h-4" />
                        </button>
                        <button
                          type="button"
                          disabled={saving}
                          onClick={() => handleDeleteSession(s)}
                          aria-label="Xóa phiên"
                          className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-lg text-red-600 hover:bg-red-50 dark:hover:bg-red-950/40 cursor-pointer"
                        >
                          <Trash2 className="w-4 h-4" />
                        </button>
                      </div>
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </div>

      {/* Collapsible Local Save/Discard: Thêm phiên mới */}
      <div className="rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 p-3 space-y-3">
        {showAdd ? (
          <>
            <div className="flex items-center justify-between">
              <span className="text-sm font-semibold text-blue-600 dark:text-blue-400 inline-flex items-center gap-1.5">
                <Plus className="w-4 h-4" />
                Thêm phiên mới
              </span>
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  onClick={() => {
                    setAddError(null);
                    setShowAdd(false);
                  }}
                  aria-label="Hủy thêm phiên"
                  className="w-9 h-9 rounded-full bg-slate-100 dark:bg-slate-800 inline-flex items-center justify-center cursor-pointer"
                >
                  <X className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  disabled={saving || addInvalid || (addRequiresEquipment && !addEqId)}
                  onClick={handleAddConfirmTap}
                  aria-label="Lưu phiên mới"
                  className="w-9 h-9 rounded-full bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white inline-flex items-center justify-center cursor-pointer"
                >
                  <Check className="w-4 h-4" />
                </button>
              </div>
            </div>
            <div className="grid grid-cols-3 gap-1 p-1 rounded-[10px] bg-[var(--color-surface-muted)] border border-[var(--color-border)]">
              {WORK_SHIFT_ORDER.map((sh) => {
                const active = sh === addShift;
                return (
                  <button
                    key={sh}
                    type="button"
                    data-testid={`day-detail-add-shift-${sh}`}
                    onClick={() => {
                      setAddShift(sh);
                      setAddStart(addSiteShiftConfig[sh].startMinute);
                      setAddEnd(addSiteShiftConfig[sh].endMinute);
                      setAddError(null);
                    }}
                    className={`py-1.5 px-1 rounded-[7px] text-xs font-semibold il-transition cursor-pointer ${
                      active ? 'il-segmented-active text-[var(--color-ink-primary)]' : 'text-[var(--color-ink-secondary)]'
                    }`}
                  >
                    {SHIFT_SHORT_LABELS_VN[sh]} ({formatShiftRangeCompact(addSiteShiftConfig[sh])})
                  </button>
                );
              })}
            </div>
            <TimePickerControl
              label="Giờ vào"
              value={addStart}
              isInvalid={addInvalid || Boolean(validateShiftBounds(addStart, addEnd, addShift, addShiftRange, true))}
              onChange={(m) => m !== null && setAddStart(m)}
            />
            <TimePickerControl
              label="Giờ ra"
              value={addEnd}
              isInvalid={addInvalid || Boolean(validateShiftBounds(addStart, addEnd, addShift, addShiftRange, true))}
              onChange={(m) => m !== null && setAddEnd(m)}
              allowActive={false}
              defaultConcreteMinute={addShiftRange.endMinute}
            />
            {(() => {
              const boundErr = validateShiftBounds(addStart, addEnd, addShift, addShiftRange, true);
              return boundErr ? <p className="text-xs text-[var(--color-destructive)] font-medium">{boundErr}</p> : null;
            })()}
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <button
                type="button"
                data-testid="day-detail-add-pick-equipment"
                onClick={() => setDayEqPickerMode('add')}
                className="min-h-10 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-subtle)] flex items-center justify-between gap-2 text-sm il-transition cursor-pointer"
              >
                <span className="inline-flex items-center gap-1.5 font-semibold tabular-nums truncate">
                  <Camera className={`w-3.5 h-3.5 shrink-0 ${addEqId ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-muted)]'}`} />
                  <span className={addEqId ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'}>
                    {(addEqId && eqMap.get(addEqId)) || (addRequiresEquipment ? 'Chọn hoặc tạo mã máy' : 'Không chọn mã máy')}
                  </span>
                </span>
                <ChevronDown className="w-3.5 h-3.5 text-[var(--color-ink-muted)] shrink-0" />
              </button>
              <select
                value={addSiteId}
                onChange={(e) => setAddSiteId(e.target.value)}
                className="min-h-10 px-2.5 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
              >
                <option value="">Không chọn Site</option>
                {sortedSites.map((st) => (
                  <option key={st.id} value={st.id}>
                    {st.name}
                  </option>
                ))}
              </select>
            </div>
            {addTransferConfirm && (
              <div className="p-2.5 rounded-lg bg-amber-50 dark:bg-amber-950/40 border border-amber-300 text-xs space-y-2">
                <p>
                  Mã máy <strong>{addTransferConfirm.code}</strong> đang được <strong>{addTransferConfirm.holder}</strong> giữ. Xác nhận chuyển máy?
                </p>
                <div className="flex gap-2">
                  <button
                    type="button"
                    disabled={saving}
                    onClick={() => handleSaveNewSession(addTransferConfirm.allowFutureStartToday, true, addTransferConfirm.equipmentId)}
                    className="px-3 py-1.5 rounded-lg bg-amber-600 text-white font-semibold cursor-pointer"
                  >
                    Chuyển máy
                  </button>
                  <button
                    type="button"
                    onClick={() => setAddTransferConfirm(null)}
                    className="px-3 py-1.5 rounded-lg border border-amber-300 bg-white dark:bg-slate-800 cursor-pointer"
                  >
                    Hủy
                  </button>
                </div>
              </div>
            )}
            {addIsScheduledFuture && addEnd !== null && (
              <p className="text-xs text-[var(--color-primary-text)] font-medium">
                Sẽ đặt lịch tự ra ca lúc {formatWallClockVietnamese(addEnd)} (giữ trạng thái đang làm &amp; giữ máy đến giờ hẹn).
              </p>
            )}
            {addError && <p className="text-xs text-red-600 dark:text-red-400">{addError}</p>}
          </>
        ) : (
          <button
            type="button"
            onClick={() => {
              const lastEnd = Math.max(0, ...sessions.map((s) => s.endMinute ?? 0));
              const targetShift = addShift;
              const win = addSiteShiftConfig[targetShift];
              setAddStart(win.startMinute);
              setAddEnd(win.endMinute);
              setAddError(null);
              setShowAdd(true);
            }}
            className="w-full flex items-center justify-between text-sm font-semibold text-blue-600 dark:text-blue-400 cursor-pointer"
          >
            <span className="inline-flex items-center gap-1.5">
              <Plus className="w-4 h-4" />
              Thêm phiên mới
            </span>
            <ChevronDown className="w-4 h-4 text-slate-400" />
          </button>
        )}
      </div>

      {/* Collapsible Local Save/Discard: Nhập nhanh (with Build 17 Stale Revision Protection) */}
      <div className="rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 p-3 space-y-2.5">
        {showQuick ? (
          <>
            <div className="flex items-center justify-between">
              <span className="text-sm font-semibold text-slate-900 dark:text-slate-100">Nhập nhanh</span>
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  onClick={() => {
                    setQuickError(null);
                    setShowQuick(false);
                  }}
                  aria-label="Hủy nhập nhanh"
                  className="w-9 h-9 rounded-full bg-slate-100 dark:bg-slate-800 inline-flex items-center justify-center cursor-pointer"
                >
                  <X className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  data-testid="day-detail-quick-save-btn"
                  disabled={saving || quickPreview.errors.length > 0 || isQuickBaselineStale}
                  onClick={handleQuickTextConfirmTap}
                  aria-label="Lưu nhập nhanh"
                  className="w-9 h-9 rounded-full bg-blue-600 hover:bg-blue-700 disabled:opacity-40 text-white inline-flex items-center justify-center cursor-pointer"
                >
                  <Check className="w-4 h-4" />
                </button>
              </div>
            </div>

            <textarea
              rows={4}
              value={quickText}
              onChange={(e) => {
                setQuickText(e.target.value);
                if (quickError) setQuickError(null);
              }}
              placeholder={'Mỗi phiên một dòng, VD:\n7h30-11h30\n13h-'}
              className="w-full p-2.5 rounded-xl border border-slate-300 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 text-sm font-mono tabular-nums"
            />

            {quickPreview.errors.length > 0 ? (
              <p className="text-xs text-red-600 dark:text-red-400">{quickPreview.errors.join(' ')}</p>
            ) : (
              quickText.trim() && (() => {
                const completedPreviewMins = quickPreview.tokens.reduce((a, t) => {
                  const isFutureSched = isToday && t.startMinute != null && t.endMinute != null && t.endMinute > nowMin;
                  if (isFutureSched) return a;
                  return a + (t.startMinute != null && t.endMinute != null ? t.endMinute - t.startMinute : 0);
                }, 0);
                return (
                <div className="flex items-center justify-between text-xs text-slate-600 dark:text-slate-400 tabular-nums">
                  <span>
                    {quickPreview.tokens.length} phiên · {formatDurationHMM(completedPreviewMins)}
                  </span>
                  <span className="font-semibold text-blue-600 dark:text-blue-400">
                    {formatVND(dailyWageVND(completedPreviewMins, ruleForDate(workDate, dataset.payrollRules)))}
                  </span>
                </div>
                );
              })()
            )}

            {isQuickBaselineStale && (
              <div className="p-2.5 rounded-lg bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 text-xs text-amber-800 dark:text-amber-200 space-y-1.5">
                <p>Chấm công ngày này vừa thay đổi (từ đồng bộ hoặc chỉnh sửa khác). Nội dung bạn đang nhập được giữ lại để tránh ghi đè.</p>
                <button
                  type="button"
                  onClick={openQuickText}
                  className="inline-flex items-center gap-1 font-semibold text-blue-700 dark:text-blue-300 hover:underline cursor-pointer"
                >
                  <RefreshCw className="w-3.5 h-3.5" />
                  Tải lại giờ mới nhất
                </button>
              </div>
            )}

            {quickError && (
              <div className="p-2.5 rounded-lg bg-red-50 dark:bg-red-950/40 border border-red-200 text-xs text-red-700 dark:text-red-300 space-y-1">
                <p>{quickError}</p>
                {isQuickBaselineStale && (
                  <button type="button" onClick={openQuickText} className="font-semibold text-blue-700 underline cursor-pointer">
                    Tải lại giờ mới nhất
                  </button>
                )}
              </div>
            )}
          </>
        ) : (
          <button
            type="button"
            onClick={openQuickText}
            className="w-full flex items-center justify-between text-sm font-semibold text-slate-800 dark:text-slate-200 cursor-pointer"
          >
            <span>Nhập nhanh</span>
            <ChevronDown className="w-4 h-4 text-slate-400" />
          </button>
        )}
      </div>

      {dayEqPickerMode && (() => {
        const editingSess = dayEqPickerMode === 'edit' ? sessions.find((s) => s.id === editingSessionId) || null : null;
        const targetSiteScopeId =
          dayEqPickerMode === 'edit'
            ? (editSiteId || editingSess?.siteId || workerSiteId)
            : (addSiteId || workerSiteId);
        const targetSiteEq = dataset.equipment.filter((e) => !targetSiteScopeId || e.siteId === targetSiteScopeId);
        const occupiedMap = buildOccupiedMapForSite(targetSiteScopeId, editingSess?.id ?? null);
        const isEditActiveOrScheduled =
          dayEqPickerMode === 'edit'
            ? (isToday && (editEnd === null || (editEnd > editStart && editEnd > nowMin)))
            : (isToday && (addEnd === null || (addEnd > addStart && addEnd > nowMin)));
        return (
          <SmartEquipmentPickerModal
            open={true}
            workerName={worker.fullName}
            currentWorkerId={worker.id}
            currentEquipmentId={(dayEqPickerMode === 'edit' ? editEqId : addEqId) || null}
            siteEquipment={targetSiteEq}
            occupiedTodayByEqId={occupiedMap}
            draftSelectedByEqId={new Map()}
            allowTransferOccupied={dayEqPickerMode === 'add' && isToday && addEnd === null}
            allowSelectingOccupied={!isEditActiveOrScheduled}
            onSelect={(chosenId) => {
              if (dayEqPickerMode === 'edit') {
                setEditEqId(chosenId || '');
                setGeneralError(null);
              } else {
                setAddEqId(chosenId || '');
                setAddTransferConfirm(null);
                setAddError(null);
              }
            }}
            onCreateOrRestoreCode={async (canonicalCode) => {
              try {
                const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, canonicalCode, targetSiteScopeId);
                if (ops.length > 0) {
                  const ok = await onCommit(ops);
                  if (!ok) return { ok: false, error: 'Không thể lưu mã máy lên máy chủ.' };
                }
                return { ok: true, equipment };
              } catch (e) {
                return { ok: false, error: e instanceof Error ? e.message : 'Lỗi thêm mã máy.' };
              }
            }}
            onRequestTransfer={
              dayEqPickerMode === 'add'
                ? (eq, holderName) => {
                    setAddEqId(eq.id);
                    setAddTransferConfirm({
                      equipmentId: eq.id,
                      code: eq.code,
                      holder: holderName,
                      allowFutureStartToday: addIsFutureStartWarning
                    });
                  }
                : undefined
            }
            onClose={() => setDayEqPickerMode(null)}
          />
        );
      })()}
    </Modal>

    <FutureStartConfirmDialog
      open={Boolean(pendingDayFutureConfirm)}
      message={pendingDayFutureConfirm?.message || ''}
      confirmTitle={pendingDayFutureConfirm?.confirmTitle || 'Vẫn lưu'}
      busy={saving}
      onCancel={() => setPendingDayFutureConfirm(null)}
      onConfirm={() => {
        const confirm = pendingDayFutureConfirm;
        setPendingDayFutureConfirm(null);
        if (!confirm || submittingDayRef.current || saving) return;
        if (confirm.mode === 'edit' && confirm.session) {
          if (editIntentFingerprint(confirm.session) !== confirm.fingerprint) {
            handleEditConfirmTap(confirm.session);
            return;
          }
          void saveSingleEdit(confirm.session, true);
        } else if (confirm.mode === 'add') {
          if (addIntentFingerprint() !== confirm.fingerprint) {
            handleAddConfirmTap();
            return;
          }
          void handleSaveNewSession(true);
        } else if (confirm.mode === 'quick') {
          if (quickIntentFingerprint() !== confirm.fingerprint) {
            handleQuickTextConfirmTap();
            return;
          }
          void handleSaveQuickText(true);
        }
      }}
    />
    </>
  );
};

// ============================================================
// 5. Compact Bulk Check-In & Bulk Checkout Modals (v2.9.0 Durable Drafts + Smart Registration)
// ============================================================

export const BulkCheckInModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  initialDate: string;
  initialShift?: WorkShiftId;
  selectedSiteId: string | null;
  operatorScopeId?: string | null;
  preselectedWorkerId?: string | null;
  restoredDraft?: WebCheckInDraft | null;
  onDraftChanged?: () => void;
  onClose: () => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}> = ({
  open,
  dataset,
  initialDate,
  initialShift,
  selectedSiteId,
  operatorScopeId = null,
  preselectedWorkerId = null,
  restoredDraft = null,
  onDraftChanged,
  onClose,
  onCommit,
  onRefresh
}) => {
  const today = todayVN();
  const effectiveSiteId = selectedSiteId || findDefaultSiteId(dataset) || null;
  const effectiveSiteObj = useMemo(
    () => (effectiveSiteId ? dataset.sites.find((s) => s.id === effectiveSiteId && !s.deletedAt) ?? null : null),
    [dataset.sites, effectiveSiteId]
  );
  const siteShiftConfig = useMemo(() => resolveSiteShiftConfig(effectiveSiteObj), [effectiveSiteObj]);

  const initialSavedDraft = useMemo(
    () => restoredDraft || loadWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [open, effectiveSiteId, operatorScopeId]
  );
  const initialHasDraft = Boolean(initialSavedDraft && hasMeaningfulWebDraftChanges(initialSavedDraft));

  const [draftId] = useState<string>(() => (initialHasDraft && initialSavedDraft ? initialSavedDraft.draftId : newUUID()));
  const [draftCreatedAt] = useState<string>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.createdAt : new Date().toISOString()
  );
  const [workDate, setWorkDate] = useState<string>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.workDate : initialDate
  );
  const [selectedShift, setSelectedShift] = useState<WorkShiftId>(() => {
    if (initialHasDraft && initialSavedDraft && isValidWorkShiftId(initialSavedDraft.shift)) {
      return initialSavedDraft.shift;
    }
    return initialShift ?? suggestedShiftForNow(siteShiftConfig);
  });
  const currentShiftRange = siteShiftConfig[selectedShift];
  const [draftShiftWindow, setDraftShiftWindow] = useState<{ start: number; end: number }>(() => {
    if (
      initialHasDraft &&
      initialSavedDraft &&
      typeof initialSavedDraft.shiftWindowStartMinute === 'number' &&
      typeof initialSavedDraft.shiftWindowEndMinute === 'number'
    ) {
      return { start: initialSavedDraft.shiftWindowStartMinute, end: initialSavedDraft.shiftWindowEndMinute };
    }
    const initShiftKey: WorkShiftId =
      initialHasDraft && initialSavedDraft && isValidWorkShiftId(initialSavedDraft.shift)
        ? initialSavedDraft.shift
        : (initialShift ?? suggestedShiftForNow(siteShiftConfig));
    const initRange = siteShiftConfig[initShiftKey];
    return { start: initRange.startMinute, end: initRange.endMinute };
  });
  const [contextExpanded, setContextExpanded] = useState(false);

  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();

  const [startMinute, setStartMinute] = useState<number>(() => {
    if (initialHasDraft && initialSavedDraft) return initialSavedDraft.startMinute;
    const initShiftKey: WorkShiftId = initialShift ?? suggestedShiftForNow(siteShiftConfig);
    return siteShiftConfig[initShiftKey].startMinute;
  });
  const [endMinute, setEndMinute] = useState<number | null>(() => {
    if (initialHasDraft && initialSavedDraft) return initialSavedDraft.endMinute;
    const initShiftKey: WorkShiftId = initialShift ?? suggestedShiftForNow(siteShiftConfig);
    return siteShiftConfig[initShiftKey].endMinute;
  });
  const [didManuallyEditStart, setDidManuallyEditStart] = useState<boolean>(() =>
    Boolean(initialHasDraft && initialSavedDraft?.didManuallyEditStart)
  );
  const [didManuallyEditEnd, setDidManuallyEditEnd] = useState<boolean>(() =>
    Boolean(initialHasDraft && initialSavedDraft?.didManuallyEditEnd)
  );
  const [query, setQuery] = useState<string>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.query : ''
  );
  const [selectedMap, setSelectedMap] = useState<Record<string, string>>(() => {
    const base: Record<string, string> =
      initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.selectedMap } : {};
    if (preselectedWorkerId && !(preselectedWorkerId in base)) {
      const active = activeSessionForWorker(dataset, preselectedWorkerId);
      if (!(workDate === today && active?.workDate === today)) {
        base[preselectedWorkerId] = '';
      }
    }
    return base;
  });
  const [customStartMap, setCustomStartMap] = useState<Record<string, number>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.customStartMap } : {}
  );
  const [customEndMap, setCustomEndMap] = useState<Record<string, number | null>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.customEndMap } : {}
  );
  const [recentlyCreatedIds, setRecentlyCreatedIds] = useState<string[]>(() =>
    initialHasDraft && initialSavedDraft ? [...initialSavedDraft.recentlyCreatedIds] : []
  );
  const [nestedNewWorker, setNestedNewWorker] = useState<NestedNewWorkerDraft>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.nestedNewWorker } : emptyNestedNewWorkerDraft()
  );
  const [nestedEquipment, setNestedEquipment] = useState<NestedEquipmentDraft>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.nestedEquipment } : emptyNestedEquipmentDraft()
  );
  const [approvedFutureStartWorkerIds, setApprovedFutureStartWorkerIds] = useState<string[]>(() =>
    initialHasDraft && initialSavedDraft ? [...initialSavedDraft.approvedFutureStartWorkerIds] : []
  );
  const [unresolvedMap, setUnresolvedMap] = useState<Record<string, UnresolvedCheckInGroup>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.unresolvedMap } : {}
  );
  const unresolvedRef = useRef<Record<string, UnresolvedCheckInGroup>>(unresolvedMap);
  const syncUnresolved = (next: Record<string, UnresolvedCheckInGroup>) => {
    unresolvedRef.current = next;
    setUnresolvedMap(next);
  };

  const [unresolvedDirectoryOps, setUnresolvedDirectoryOps] = useState<UnresolvedDirectoryOperation[]>(() =>
    initialHasDraft && initialSavedDraft ? [...(initialSavedDraft.unresolvedDirectoryOps || [])] : []
  );
  const unresolvedDirectoryOpsRef = useRef<UnresolvedDirectoryOperation[]>(unresolvedDirectoryOps);
  const syncUnresolvedDirectoryOps = (next: UnresolvedDirectoryOperation[]) => {
    unresolvedDirectoryOpsRef.current = next;
    setUnresolvedDirectoryOps(next);
  };

  const onDraftChangedRef = useRef(onDraftChanged);
  onDraftChangedRef.current = onDraftChanged;
  const lastSavedFingerprintRef = useRef<string | null>(
    initialHasDraft && initialSavedDraft ? webDraftContentFingerprint(initialSavedDraft) : null
  );

  const workerListRef = useRef<HTMLDivElement | null>(null);
  const inlineAddWorkerPanelRef = useRef<HTMLDivElement | null>(null);
  const finishedOrDiscardedRef = useRef(false);

  const [showAddWorker, setShowAddWorker] = useState<boolean>(() =>
    Boolean(initialHasDraft && initialSavedDraft?.nestedNewWorker.isOpen)
  );
  const [addWorkerEqPickerOpen, setAddWorkerEqPickerOpen] = useState(false);
  const [createdWorkersInNestedSession, setCreatedWorkersInNestedSession] = useState(0);
  const [dupWorkerConfirm, setDupWorkerConfirm] = useState<Worker[] | null>(null);
  const [pendingKeepAdding, setPendingKeepAdding] = useState(false);
  const [addWorkerError, setAddWorkerError] = useState<string | null>(null);

  const [pickerTargetWorker, setPickerTargetWorker] = useState<Worker | null>(null);
  const [transferConfirm, setTransferConfirm] = useState<{
    equipmentId: string;
    code: string;
    holder: string;
    targetWorkerId: string;
    targetWorkerName: string;
  } | null>(null);
  const [showCancelConfirm, setShowCancelConfirm] = useState(false);
  const [draftStorageError, setDraftStorageError] = useState<string | null>(null);
  const [revalidationConflicts, setRevalidationConflicts] = useState<CheckInDraftConflict[]>([]);
  const [isPreviousDayRestoredDraft, setIsPreviousDayRestoredDraft] = useState<boolean>(() =>
    Boolean(initialHasDraft && initialSavedDraft && initialSavedDraft.workDate < today)
  );

  const [error, setError] = useState<string | null>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.validationMessage : null
  );
  const [groupFeedback, setGroupFeedback] = useState<{
    summary: string;
    succeededCount: number;
    failures: BulkGroupFailureItem[];
  } | null>(null);
  const [saving, setSaving] = useState(false);
  const submittingBulkRef = useRef(false);
  const [pendingBulkFutureConfirm, setPendingBulkFutureConfirm] = useState<{
    message: string;
    fingerprint: string;
    affectedWorkerIds: string[];
  } | null>(null);
  const [lastJumpedMissingId, setLastJumpedMissingId] = useState<string | null>(null);
  const [highlightedMissingId, setHighlightedMissingId] = useState<string | null>(null);
  const [missingJumpHint, setMissingJumpHint] = useState<string | null>(null);
  const highlightTimerRef = useRef<number | null>(null);

  // Revalidate restored draft on open AND whenever authoritative dataset updates while unresolved ops exist
  // (never silently drops unsubmitted work; automatically recovers server-committed workers/equipment/sessions!)
  const applyRevalidationFromDataset = (sourceDraft: WebCheckInDraft, targetDataset: AppDataset) => {
    const reval = revalidateWebCheckInDraft(sourceDraft, targetDataset);
    setIsPreviousDayRestoredDraft(reval.isPreviousDayDraft);
    setRevalidationConflicts(reval.conflicts);
    const { nextDraft, didChange } = applyWebDraftRevalidation(sourceDraft, reval);
    if (didChange) {
      if (!nextDraft) {
        setSelectedMap({});
        setCustomStartMap({});
        setCustomEndMap({});
        syncUnresolved({});
        syncUnresolvedDirectoryOps([]);
        clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
        lastSavedFingerprintRef.current = '__empty__';
        onDraftChangedRef.current?.();
      } else {
        setSelectedMap(nextDraft.selectedMap);
        setCustomStartMap(nextDraft.customStartMap);
        setCustomEndMap(nextDraft.customEndMap);
        setRecentlyCreatedIds(nextDraft.recentlyCreatedIds);
        setNestedNewWorker(nextDraft.nestedNewWorker);
        if (nextDraft.nestedNewWorker.isOpen !== showAddWorker && !nextDraft.nestedNewWorker.fullName) {
          setShowAddWorker(false);
        }
        syncUnresolved(nextDraft.unresolvedMap);
        syncUnresolvedDirectoryOps(nextDraft.unresolvedDirectoryOps);
        const savedRes = saveWebCheckInDraft(nextDraft);
        if (savedRes.ok) {
          lastSavedFingerprintRef.current = webDraftContentFingerprint(nextDraft);
        }
        onDraftChangedRef.current?.();
      }
    }
    return reval;
  };

  useEffect(() => {
    if (!open || !initialHasDraft || !initialSavedDraft) return;
    applyRevalidationFromDataset(initialSavedDraft, dataset);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  // Build canonical draft content (WITHOUT updatedAt so unchanged state has a stable fingerprint!)
  const currentDraftContent = useMemo(
    () => ({
      version: 1 as const,
      draftId,
      operatorScopeId,
      siteId: effectiveSiteId,
      workDate,
      shift: selectedShift,
      shiftWindowStartMinute: draftShiftWindow.start,
      shiftWindowEndMinute: draftShiftWindow.end,
      startMinute,
      endMinute,
      didManuallyEditStart,
      didManuallyEditEnd,
      selectedMap,
      customStartMap,
      customEndMap,
      recentlyCreatedIds,
      query,
      nestedNewWorker: { ...nestedNewWorker, isOpen: showAddWorker },
      nestedEquipment,
      approvedFutureStartWorkerIds,
      unresolvedMap,
      unresolvedDirectoryOps,
      validationMessage: error,
      createdAt: draftCreatedAt
    }),
    [
      draftId,
      operatorScopeId,
      effectiveSiteId,
      workDate,
      startMinute,
      endMinute,
      didManuallyEditStart,
      didManuallyEditEnd,
      selectedMap,
      customStartMap,
      customEndMap,
      recentlyCreatedIds,
      query,
      nestedNewWorker,
      showAddWorker,
      nestedEquipment,
      approvedFutureStartWorkerIds,
      unresolvedMap,
      unresolvedDirectoryOps,
      error,
      draftCreatedAt
    ]
  );

  const buildSnapshotNow = (overrides?: Partial<WebCheckInDraft>): WebCheckInDraft => ({
    ...currentDraftContent,
    ...(overrides || {}),
    updatedAt: new Date().toISOString()
  });

  const currentFingerprint = useMemo(
    () => JSON.stringify(currentDraftContent),
    [currentDraftContent]
  );

  const hasMeaningfulChanges = useMemo(
    () => hasMeaningfulWebDraftChanges({ ...currentDraftContent, updatedAt: draftCreatedAt }),
    [currentDraftContent, draftCreatedAt]
  );

  const hasUnresolvedOps = useMemo(
    () => hasUnresolvedWebOperations({ unresolvedMap, unresolvedDirectoryOps }),
    [unresolvedMap, unresolvedDirectoryOps]
  );

  // Continuous durable autosave WITHOUT render/write feedback loops:
  // - Never writes unchanged content (compares canonical content fingerprint excluding updatedAt)
  // - Never depends on parent callback identity (uses onDraftChangedRef)
  useEffect(() => {
    if (!open || finishedOrDiscardedRef.current) return;
    if (hasMeaningfulChanges) {
      if (lastSavedFingerprintRef.current === currentFingerprint) return;
      const snap = buildSnapshotNow();
      const res = saveWebCheckInDraft(snap);
      if (res.ok) {
        lastSavedFingerprintRef.current = currentFingerprint;
        setDraftStorageError(null);
        onDraftChangedRef.current?.();
      } else {
        setDraftStorageError(res.error);
      }
    } else {
      if (lastSavedFingerprintRef.current === '__empty__' || lastSavedFingerprintRef.current === null) return;
      clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
      lastSavedFingerprintRef.current = '__empty__';
      setDraftStorageError(null);
      onDraftChangedRef.current?.();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, hasMeaningfulChanges, currentFingerprint, effectiveSiteId]);

  const requestClose = () => {
    if (hasMeaningfulChanges) {
      setShowCancelConfirm(true);
    } else {
      finishedOrDiscardedRef.current = true;
      clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
      lastSavedFingerprintRef.current = '__empty__';
      onDraftChangedRef.current?.();
      onClose();
    }
  };

  const handleSaveDraftAndExit = () => {
    const snap = buildSnapshotNow();
    const res = saveWebCheckInDraft(snap);
    if (!res.ok) {
      setDraftStorageError(res.error);
      setShowCancelConfirm(false);
      return;
    }
    lastSavedFingerprintRef.current = currentFingerprint;
    setShowCancelConfirm(false);
    onDraftChangedRef.current?.();
    onClose();
  };

  const handleDiscardDraft = () => {
    if (hasUnresolvedWebOperations({ unresolvedMap: unresolvedRef.current, unresolvedDirectoryOps: unresolvedDirectoryOpsRef.current })) {
      setError('Đang có thao tác đã gửi chưa rõ kết quả nên không thể xóa bản nháp. Hãy lưu nháp để đối chiếu hoặc thử lại.');
      setShowCancelConfirm(false);
      return;
    }
    finishedOrDiscardedRef.current = true;
    clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
    lastSavedFingerprintRef.current = '__empty__';
    setShowCancelConfirm(false);
    onDraftChangedRef.current?.();
    onClose();
  };

  // Precompute active worker & equipment sets once per dataset change (ONLY current-day active sessions!)
  const activeSessionByWorkerId = useMemo(() => {
    const map = new Map<string, AttendanceSession>();
    for (const s of dataset.sessions) {
      if (!s.deletedAt && s.state === 'active' && s.workDate >= today) {
        map.set(s.workerId, s);
      }
    }
    return map;
  }, [dataset.sessions, today]);

  const activeTodayWorkerIds = useMemo(() => new Set(activeSessionByWorkerId.keys()), [activeSessionByWorkerId]);

  const occupiedTodayByEqId = useMemo(() => {
    const workersByIdLocal = new Map(dataset.workers.map((w) => [w.id, w]));
    const map = new Map<string, { holderName: string; sessionId: string; holderWorkerId: string }>();
    for (const s of dataset.sessions) {
      if (!s.deletedAt && s.state === 'active' && s.workDate >= today && s.equipmentId) {
        const w = workersByIdLocal.get(s.workerId);
        map.set(s.equipmentId, {
          holderName: w ? w.fullName : 'Nhân công khác',
          sessionId: s.id,
          holderWorkerId: s.workerId
        });
      }
    }
    return map;
  }, [dataset.sessions, dataset.workers, today]);

  // Live check-in entry covers BOTH `Đang làm` (`endMinute === null`) AND same-day future Scheduled Checkout
  // (`endMinute > startMinute && endMinute > nowMin`) because both create an `.active` session requiring live custody.
  const isSharedLiveEntry =
    isToday && (endMinute === null || (endMinute > startMinute && endMinute > nowMin));

  const siteEquipmentAll = useMemo(
    () => dataset.equipment.filter((e) => !effectiveSiteId || e.siteId === effectiveSiteId),
    [dataset.equipment, effectiveSiteId]
  );

  const equipmentById = useMemo(
    () => new Map(dataset.equipment.map((e) => [e.id, e])),
    [dataset.equipment]
  );

  const workersById = useMemo(
    () => new Map(dataset.workers.map((w) => [w.id, w])),
    [dataset.workers]
  );

  const resolveWorkerPickerCtx = (workerId: string, supportsActiveTransfer = true) =>
    resolveDraftWorkerEquipmentPickerContext({
      workerId,
      workDate,
      today,
      sharedStartMinute: startMinute,
      sharedEndMinute: endMinute,
      customStartMap,
      customEndMap,
      nowMinute: nowMin,
      supportsActiveTransfer
    });

  const buildDraftSelectedByEqId = (
    excludingWorkerId: string | null,
    targetRequiresLiveCustody = true,
    excludingNestedNewWorker = false
  ) => {
    const nestedStart = nestedNewWorker.useCustomTime ? (nestedNewWorker.customStartMinute ?? startMinute) : startMinute;
    const nestedEnd = nestedNewWorker.useCustomTime ? nestedNewWorker.customEndMinute : endMinute;
    const nestedCtx = resolveEquipmentPickerContext({
      workDate,
      today,
      effectiveStartMinute: nestedStart,
      effectiveEndMinute: nestedEnd,
      nowMinute: nowMin,
      supportsActiveTransfer: false
    });
    return buildEffectiveDraftEquipmentMap({
      excludingWorkerId,
      targetRequiresLiveCustody,
      workDate,
      today,
      sharedStartMinute: startMinute,
      sharedEndMinute: endMinute,
      selectedMap,
      customStartMap,
      customEndMap,
      nowMinute: nowMin,
      workerNameById: (wid) => workersById.get(wid)?.fullName || 'Nhân công khác',
      unresolvedByWorkerId: unresolvedMap,
      nestedNewWorker: {
        isOpen: showAddWorker,
        fullName: nestedNewWorker.fullName,
        equipmentId: nestedNewWorker.equipmentId,
        requiresLiveCustody: nestedCtx.requiresLiveCustody
      },
      excludingNestedNewWorker
    });
  };

  const { recentlyCreatedWorkers, regularWorkers, matchedActiveWorkers } = useMemo(() => {
    const siteWorkers = dataset.workers.filter(
      (w) => !w.deletedAt && w.isActive && (!effectiveSiteId || w.siteId === effectiveSiteId)
    );
    const searchMatched = siteWorkers.filter((w) => !query.trim() || matchesSearch(query, workerSearchableText(w)));
    const filtered = searchMatched
      .filter(
        (w) =>
          w.id in selectedMap ||
          !isSharedLiveEntry ||
          !activeTodayWorkerIds.has(w.id)
      )
      .sort(compareWorkers);

    const matchedActive = query.trim()
      ? searchMatched
          .filter((w) => !(w.id in selectedMap) && isSharedLiveEntry && activeTodayWorkerIds.has(w.id))
          .sort(compareWorkers)
          .map((w) => ({ worker: w, session: activeSessionByWorkerId.get(w.id)! }))
          .filter((x) => Boolean(x.session))
      : [];

    const byId = new Map(filtered.map((w) => [w.id, w]));
    const recent: Worker[] = [];
    const recentSet = new Set<string>();
    for (const id of recentlyCreatedIds) {
      const w = byId.get(id);
      if (w && !recentSet.has(w.id)) {
        recent.push(w);
        recentSet.add(w.id);
      }
    }

    const regular = filtered.filter((w) => !recentSet.has(w.id));
    if (!query.trim() && preselectedWorkerId) {
      const idx = regular.findIndex((w) => w.id === preselectedWorkerId);
      if (idx > 0) {
        const [item] = regular.splice(idx, 1);
        regular.unshift(item);
      }
    }
    return { recentlyCreatedWorkers: recent, regularWorkers: regular, matchedActiveWorkers: matchedActive };
  }, [dataset.workers, isSharedLiveEntry, query, effectiveSiteId, preselectedWorkerId, selectedMap, activeTodayWorkerIds, activeSessionByWorkerId, recentlyCreatedIds]);

  const selectedIds = Object.keys(selectedMap);
  const missingEquipmentCount = selectedIds.filter((id) => {
    return resolveWorkerPickerCtx(id, false).requiresLiveCustody && !selectedMap[id];
  }).length;

  const bulkFutureStartStarts = useMemo(() => {
    if (!isToday) return [] as number[];
    if (selectedIds.length === 0) {
      return startMinute > nowMin && (endMinute === null || endMinute > startMinute) ? [startMinute] : [];
    }
    const affected: number[] = [];
    for (const wid of selectedIds) {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      if (wStart > nowMin && (wEnd === null || wEnd > wStart)) {
        const unresolved = unresolvedMap[wid];
        const intentFp = buildCheckInIntentFingerprint({
          workDate,
          shift: selectedShift,
          shiftWindowStartMinute: unresolved?.shiftWindowStartMinute ?? draftShiftWindow.start,
          shiftWindowEndMinute: unresolved?.shiftWindowEndMinute ?? draftShiftWindow.end,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: selectedMap[wid] || null,
          siteId: effectiveSiteId
        });
        if (unresolved && unresolved.approvedFutureStartToday && unresolved.intentFingerprint === intentFp) {
          continue;
        }
        affected.push(wStart);
      }
    }
    return affected;
  }, [isToday, selectedIds, customStartMap, customEndMap, startMinute, endMinute, nowMin, unresolvedMap, workDate, selectedMap, effectiveSiteId, selectedShift, draftShiftWindow]);

  const hasBulkFutureScheduledEnd = useMemo(() => {
    if (!isToday) return false;
    if (selectedIds.length === 0) {
      return endMinute !== null && endMinute > startMinute && endMinute > nowMin;
    }
    return selectedIds.some((wid) => {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      return wEnd !== null && wEnd > wStart && wEnd > nowMin;
    });
  }, [isToday, selectedIds, customStartMap, customEndMap, startMinute, endMinute, nowMin]);

  const shiftConfigChangedSinceDraft =
    draftShiftWindow.start !== currentShiftRange.startMinute ||
    draftShiftWindow.end !== currentShiftRange.endMinute;

  // v2.12.3 Section 10.1: Unresolved submitted Worker A MUST NEVER grant implicit shift-config
  // approval to unrelated unsubmitted Worker B. Require review whenever ANY unsubmitted worker
  // is selected (or when no unresolved entries exist yet).
  const unsubmittedSelectedIds = useMemo(
    () => selectedIds.filter((wid) => !(wid in unresolvedMap)),
    [selectedIds, unresolvedMap]
  );

  const requiresShiftConfigReview =
    shiftConfigChangedSinceDraft && (unsubmittedSelectedIds.length > 0 || Object.keys(unresolvedMap).length === 0);

  const hasBulkFutureStartWarning = bulkFutureStartStarts.length > 0;
  const bulkBlockingError = useMemo(() => {
    if (workDate > today) return 'Không thể chấm công cho ngày trong tương lai.';
    if (requiresShiftConfigReview) {
      return `Khung giờ ${SHIFT_LABELS_VN[selectedShift]} đã đổi sang ${formatShiftRangeWallClock(currentShiftRange)}. Vui lòng xác nhận khung giờ mới ở thông báo phía trên trước khi lưu.`;
    }
    if (selectedIds.length === 0) {
      const sharedErr = validateShiftBounds(startMinute, endMinute, selectedShift, currentShiftRange, true);
      if (sharedErr) return sharedErr;
    }
    for (const wid of selectedIds) {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      const unres = unresolvedMap[wid];
      const effectiveRange =
        unres && typeof unres.shiftWindowStartMinute === 'number' && typeof unres.shiftWindowEndMinute === 'number'
          ? { startMinute: unres.shiftWindowStartMinute, endMinute: unres.shiftWindowEndMinute }
          : currentShiftRange;
      const boundErr = validateShiftBounds(wStart, wEnd, selectedShift, effectiveRange, true);
      if (boundErr) {
        const wName = workersById.get(wid)?.fullName || 'nhân công';
        return `${wName}: ${boundErr}`;
      }
    }
    return null;
  }, [workDate, today, requiresShiftConfigReview, endMinute, startMinute, selectedShift, currentShiftRange, selectedIds, customStartMap, customEndMap, unresolvedMap, workersById]);

  const canSubmit = selectedIds.length > 0 && missingEquipmentCount === 0 && !bulkBlockingError && !saving;

  const bulkSubmissionIntentFingerprint = () => {
    const parts = [...selectedIds]
      .sort()
      .map((wid) => {
        const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
        const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
        const eqId = selectedMap[wid] || 'none';
        return `${wid}:${wStart}:${wEnd === null ? 'active' : wEnd}:${eqId}`;
      });
    return `${workDate}|${effectiveSiteId || 'none'}|${selectedShift}|${draftShiftWindow.start}-${draftShiftWindow.end}|${parts.join(';')}`;
  };

  const handleConfirmTap = () => {
    if (submittingBulkRef.current || saving) return;
    setError(null);
    if (selectedIds.length === 0) {
      setError('Vui lòng chọn ít nhất một nhân công.');
      return;
    }
    if (bulkBlockingError) {
      setError(bulkBlockingError);
      return;
    }
    if (missingEquipmentCount > 0) {
      setError('Vui lòng chọn mã máy cho tất cả nhân công vào ca hoặc đặt lịch trong ngày.');
      return;
    }

    const liveNowMin = nowMinuteOfDayVN();
    const seenLiveEq = new Set<string>();
    for (const wid of selectedIds) {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      const eqId = selectedMap[wid] || null;
      const requiresLiveEq = isToday && (wEnd === null || (wEnd > wStart && wEnd > liveNowMin));
      if (requiresLiveEq) {
        if (!eqId) {
          setError('Vui lòng chọn mã máy cho tất cả nhân công vào ca hoặc đặt lịch trong ngày.');
          return;
        }
        if (seenLiveEq.has(eqId)) {
          setError('Không thể giao cùng một mã máy cho hai người đang làm hoặc đặt lịch cùng lúc.');
          return;
        }
        seenLiveEq.add(eqId);
      }
    }

    if (isToday) {
      const sortedWorkers = selectedIds
        .map((wid) => workersById.get(wid))
        .filter((w): w is Worker => Boolean(w))
        .sort(compareWorkers);
      const futureEntries: FutureStartConfirmEntry[] = [];
      const affectedWorkerIds: string[] = [];
      for (const w of sortedWorkers) {
        const wid = w.id;
        const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
        const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
        if (wStart > liveNowMin && (wEnd === null || wEnd > wStart)) {
          const unresolved = unresolvedRef.current[wid];
          const intentFp = buildCheckInIntentFingerprint({
            workDate,
            shift: selectedShift,
            shiftWindowStartMinute: draftShiftWindow.start,
            shiftWindowEndMinute: draftShiftWindow.end,
            startMinute: wStart,
            endMinute: wEnd,
            equipmentId: selectedMap[wid] || null,
            siteId: effectiveSiteId
          });
          if (unresolved && unresolved.approvedFutureStartToday && unresolved.intentFingerprint === intentFp) {
            continue;
          }
          affectedWorkerIds.push(wid);
          futureEntries.push({
            workerName: w.fullName,
            startMinute: wStart,
            scheduledEndMinute: wEnd !== null && wEnd > liveNowMin ? wEnd : null
          });
        }
      }
      if (futureEntries.length > 0) {
        setPendingBulkFutureConfirm({
          message: buildFutureStartDialogMessage(futureEntries, liveNowMin, false),
          fingerprint: bulkSubmissionIntentFingerprint(),
          affectedWorkerIds
        });
        return;
      }
    }

    void handleSubmit(false);
  };

  const handleSmartCreateOrRestoreEquipment = async (
    canonicalCode: string,
    targetWorkerIdOverride?: string | null
  ): Promise<{ ok: true; equipment: Equipment } | { ok: false; error: string }> => {
    const targetKey = targetWorkerIdOverride ?? (addWorkerEqPickerOpen ? '__nested_new_worker__' : pickerTargetWorker?.id || null);
    try {
      const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, canonicalCode, effectiveSiteId);
      if (ops.length > 0) {
        const isRestore = Boolean(dataset.equipment.find((e) => e.id === equipment.id && e.deletedAt));
        const existingPending = unresolvedDirectoryOpsRef.current.find(
          (op) =>
            (op.kind === 'equipment_create' || op.kind === 'equipment_restore') &&
            op.canonicalCode === equipment.normalizedCode &&
            op.targetWorkerId === targetKey
        );
        const dirOp: UnresolvedDirectoryOperation = existingPending || {
          id: ops[0].operationId,
          kind: isRestore ? 'equipment_restore' : 'equipment_create',
          entityId: equipment.id,
          label: equipment.code,
          canonicalCode: equipment.normalizedCode,
          targetWorkerId: targetKey,
          operations: ops,
          submittedAt: new Date().toISOString()
        };
        const nextDirOps = existingPending
          ? unresolvedDirectoryOpsRef.current
          : [...unresolvedDirectoryOpsRef.current, dirOp];
        const preSaved = saveWebCheckInDraft(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
        if (!preSaved.ok) {
          setDraftStorageError(preSaved.error);
          return { ok: false, error: `${preSaved.error} Đã dừng tạo mã máy để tránh trùng dữ liệu.` };
        }
        syncUnresolvedDirectoryOps(nextDirOps);
        lastSavedFingerprintRef.current = webDraftContentFingerprint(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
        onDraftChangedRef.current?.();

        setSaving(true);
        let singleOutcome: SingleCommitOutcome | null = null;
        const ok = await onCommit(dirOp.operations, `Đã sẵn sàng mã máy ${equipment.code}`, {
          onSingleOutcome: (o) => {
            singleOutcome = o;
          }
        });
        const resolvedSingle = singleOutcome as SingleCommitOutcome | null;
        if (ok) {
          const pruned = unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id);
          syncUnresolvedDirectoryOps(pruned);
          return { ok: true, equipment };
        }
        if (resolvedSingle && !resolvedSingle.networkError) {
          // Authoritative server rejection (conflict) -> remove pending op & report reason
          const pruned = unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id);
          syncUnresolvedDirectoryOps(pruned);
          return { ok: false, error: resolvedSingle.conflictReason || 'Không thể lưu mã máy mới lên máy chủ.' };
        }
        // Ambiguous network failure -> attempt immediate authoritative reconciliation
        if (onRefresh) {
          const latest = await onRefresh().catch(() => null);
          if (latest) {
            const matched =
              latest.equipment.find((e) => !e.deletedAt && e.isActive && e.id === dirOp.entityId) ||
              latest.equipment.find(
                (e) =>
                  !e.deletedAt &&
                  e.isActive &&
                  normalizeEquipmentCode(e.code) === equipment.normalizedCode &&
                  (!effectiveSiteId || e.siteId === effectiveSiteId)
              );
            if (matched) {
              const pruned = unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id);
              syncUnresolvedDirectoryOps(pruned);
              return { ok: true, equipment: matched };
            }
          }
        }
        return {
          ok: false,
          error: 'Mất kết nối khi lưu mã máy. Thao tác đã được giữ an toàn trong bản nháp — bấm thử lại hoặc tải lại để đối chiếu.'
        };
      }
      return { ok: true, equipment };
    } catch (e) {
      return { ok: false, error: e instanceof Error ? e.message : 'Không thể tạo mã máy.' };
    } finally {
      setSaving(false);
    }
  };

  const openIntegratedAddWorker = (prefillFromSearch = true) => {
    setAddWorkerError(null);
    setDupWorkerConfirm(null);
    setCreatedWorkersInNestedSession(0);
    const trimmed = query.trim();
    const shouldPrefill =
      prefillFromSearch &&
      !nestedNewWorker.fullName.trim() &&
      trimmed.length > 0 &&
      recentlyCreatedWorkers.length === 0 &&
      regularWorkers.length === 0 &&
      matchedActiveWorkers.length === 0;
    setNestedNewWorker((prev) => ({
      ...prev,
      isOpen: true,
      fullName: shouldPrefill ? trimmed : prev.fullName,
      customStartMinute: prev.customStartMinute ?? startMinute,
      customEndMinute: prev.useCustomTime ? prev.customEndMinute : endMinute
    }));
    setShowAddWorker(true);
    window.requestAnimationFrame(() => {
      window.requestAnimationFrame(() => {
        inlineAddWorkerPanelRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
      });
    });
  };

  const handleCreateNestedWorker = async (force = false, keepAdding = false) => {
    setAddWorkerError(null);
    const effectiveCStart = nestedNewWorker.useCustomTime
      ? (nestedNewWorker.customStartMinute ?? startMinute)
      : startMinute;
    const effectiveCEnd = nestedNewWorker.useCustomTime
      ? nestedNewWorker.customEndMinute
      : endMinute;
    if (effectiveCEnd !== null && effectiveCEnd <= effectiveCStart) {
      setAddWorkerError('Giờ ra phải sau giờ vào.');
      return;
    }
    try {
      const { worker, ops } = buildCreateWorkerOps(dataset, {
        fullName: nestedNewWorker.fullName,
        birthYearText: nestedNewWorker.birthYearText,
        cccdText: nestedNewWorker.cccdText,
        notes: nestedNewWorker.notes,
        siteId: effectiveSiteId
      });
      if (!force) {
        const dups = potentialDuplicateWorkers(
          worker.fullName,
          worker.birthYear,
          worker.cccd,
          dataset.workers,
          worker.id,
          effectiveSiteId
        );
        if (dups.length > 0) {
          setDupWorkerConfirm(dups);
          setPendingKeepAdding(keepAdding);
          return;
        }
      }
      setDupWorkerConfirm(null);
      const chosenEq = nestedNewWorker.equipmentId || '';
      const useCustom = nestedNewWorker.useCustomTime;
      const cStart = nestedNewWorker.customStartMinute ?? startMinute;
      const cEnd = nestedNewWorker.customEndMinute;

      // Reuse exact original operationId & entityId if retrying an unresolved worker creation!
      const existingPendingWorker = unresolvedDirectoryOpsRef.current.find(
        (op) =>
          op.kind === 'worker_create' &&
          op.label.trim().toLowerCase() === worker.fullName.trim().toLowerCase()
      );
      const dirOp: UnresolvedDirectoryOperation = existingPendingWorker || {
        id: ops[0].operationId,
        kind: 'worker_create',
        entityId: worker.id,
        label: worker.fullName,
        cccd: worker.cccd || null,
        intendedEquipmentId: chosenEq || null,
        intendedUseCustomTime: useCustom,
        intendedCustomStartMinute: useCustom ? cStart : null,
        intendedCustomEndMinute: useCustom ? cEnd : null,
        operations: ops,
        submittedAt: new Date().toISOString()
      };
      const nextDirOps = existingPendingWorker
        ? unresolvedDirectoryOpsRef.current
        : [...unresolvedDirectoryOpsRef.current, dirOp];
      const preSaved = saveWebCheckInDraft(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
      if (!preSaved.ok) {
        setDraftStorageError(preSaved.error);
        setAddWorkerError(`${preSaved.error} Đã dừng gửi để tránh tạo trùng nhân công.`);
        return;
      }
      syncUnresolvedDirectoryOps(nextDirOps);
      lastSavedFingerprintRef.current = webDraftContentFingerprint(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
      onDraftChangedRef.current?.();

      const applyCreatedWorkerToDraft = (resolvedWorkerId: string) => {
        const pruned = unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id);
        syncUnresolvedDirectoryOps(pruned);
        setRecentlyCreatedIds((prev) => [resolvedWorkerId, ...prev.filter((id) => id !== resolvedWorkerId)]);
        setSelectedMap((prev) => ({ ...prev, [resolvedWorkerId]: chosenEq }));
        if (useCustom) {
          if (cStart !== startMinute) {
            setCustomStartMap((prev) => ({ ...prev, [resolvedWorkerId]: cStart }));
          }
          if (cEnd !== endMinute) {
            setCustomEndMap((prev) => ({ ...prev, [resolvedWorkerId]: cEnd }));
          }
        }
        setQuery('');
        setCreatedWorkersInNestedSession((c) => c + 1);
        if (keepAdding) {
          setNestedNewWorker({
            ...emptyNestedNewWorkerDraft(),
            isOpen: true,
            customStartMinute: startMinute,
            customEndMinute: endMinute
          });
        } else {
          setNestedNewWorker(emptyNestedNewWorkerDraft());
          setShowAddWorker(false);
        }
        window.requestAnimationFrame(() => {
          if (workerListRef.current) {
            workerListRef.current.scrollTop = 0;
          }
        });
      };

      setSaving(true);
      let singleOutcome: SingleCommitOutcome | null = null;
      const ok = await onCommit(dirOp.operations, `Đã thêm ${worker.fullName}`, {
        onSingleOutcome: (o) => {
          singleOutcome = o;
        }
      });
      const resolvedSingle = singleOutcome as SingleCommitOutcome | null;
      if (ok) {
        applyCreatedWorkerToDraft(dirOp.entityId);
      } else if (resolvedSingle && !resolvedSingle.networkError) {
        // Authoritative conflict -> clear pending op & show exact error
        syncUnresolvedDirectoryOps(unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id));
        setAddWorkerError(resolvedSingle.conflictReason || 'Không thể thêm nhân công.');
      } else {
        // Network error / response lost -> attempt authoritative refresh & recovery!
        let recoveredId: string | null = null;
        if (onRefresh) {
          const latest = await onRefresh().catch(() => null);
          if (latest) {
            const matched =
              latest.workers.find((w) => !w.deletedAt && w.id === dirOp.entityId) ||
              (dirOp.cccd
                ? latest.workers.find(
                    (w) => !w.deletedAt && w.cccd === dirOp.cccd && (!effectiveSiteId || w.siteId === effectiveSiteId)
                  )
                : undefined);
            if (matched) recoveredId = matched.id;
          }
        }
        if (recoveredId) {
          applyCreatedWorkerToDraft(recoveredId);
        } else {
          setAddWorkerError(
            'Mất kết nối khi lưu nhân công. Thao tác gốc đã được lưu an toàn trong bản nháp — hãy bấm Lưu lại hoặc tải lại để đối chiếu (không tạo trùng).'
          );
        }
      }
    } catch (e) {
      setAddWorkerError(e instanceof Error ? e.message : 'Không thể thêm nhân công.');
    } finally {
      setSaving(false);
    }
  };

  const handleConfirmTransfer = async () => {
    if (!transferConfirm) return;
    setError(null);
    const { equipmentId, targetWorkerId, code, targetWorkerName } = transferConfirm;
    // Execution-path guard (v2.11.4): re-verify target worker's CURRENT effective attendance context
    // before transferring so changed hours or a stale confirmation never convert a completed/historical
    // session into an active transfer.
    const currentCtx = resolveWorkerPickerCtx(targetWorkerId, true);
    if (!currentCtx.isEffectiveActive) {
      setTransferConfirm(null);
      setError(
        currentCtx.isToday
          ? `Không thể chuyển máy ${code} cho ${targetWorkerName} vì phiên này đã có giờ ra cụ thể. Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất.`
          : `Không thể chuyển máy ${code} cho ngày cũ (${displayDDMMYYYY(workDate)}). Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất.`
      );
      return;
    }
    const wStart = targetWorkerId in customStartMap ? customStartMap[targetWorkerId] : startMinute;
    const wEnd = targetWorkerId in customEndMap ? customEndMap[targetWorkerId] : endMinute;
    const isFuture = isToday && wStart > nowMin;
    try {
      const existingPendingTransfer = unresolvedDirectoryOpsRef.current.find(
        (op) => op.kind === 'equipment_transfer' && op.targetWorkerId === targetWorkerId && op.intendedEquipmentId === equipmentId
      );
      const ops = existingPendingTransfer
        ? existingPendingTransfer.operations
        : buildRecordSessionOps(dataset, {
            workerId: targetWorkerId,
            workDate,
            startMinute: wStart,
            endMinute: wEnd ?? currentShiftRange.endMinute,
            equipmentId,
            siteId: effectiveSiteId,
            shift: selectedShift,
            transferOccupiedEquipment: true,
            allowFutureStartToday: isFuture
          });
      const sessionOp = ops.find((o) => o.entity === 'session');
      const dirOp: UnresolvedDirectoryOperation = existingPendingTransfer || {
        id: sessionOp?.operationId || ops[0].operationId,
        kind: 'equipment_transfer',
        entityId: sessionOp?.entityId || '',
        label: `Chuyển máy ${code} → ${targetWorkerName}`,
        canonicalCode: code,
        targetWorkerId,
        intendedEquipmentId: equipmentId,
        operations: ops,
        submittedAt: new Date().toISOString()
      };
      const nextDirOps = existingPendingTransfer
        ? unresolvedDirectoryOpsRef.current
        : [...unresolvedDirectoryOpsRef.current, dirOp];
      const preSaved = saveWebCheckInDraft(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
      if (!preSaved.ok) {
        setDraftStorageError(preSaved.error);
        setError(`${preSaved.error} Đã dừng chuyển máy để tránh trùng dữ liệu.`);
        return;
      }
      syncUnresolvedDirectoryOps(nextDirOps);
      lastSavedFingerprintRef.current = webDraftContentFingerprint(buildSnapshotNow({ unresolvedDirectoryOps: nextDirOps }));
      onDraftChangedRef.current?.();

      const completeTransferLocally = () => {
        const prunedDir = unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id);
        syncUnresolvedDirectoryOps(prunedDir);
        setTransferConfirm(null);
        setSelectedMap((prev) => {
          const next = { ...prev };
          delete next[targetWorkerId];
          return next;
        });
        setCustomStartMap((prev) => {
          const next = { ...prev };
          delete next[targetWorkerId];
          return next;
        });
        setCustomEndMap((prev) => {
          const next = { ...prev };
          delete next[targetWorkerId];
          return next;
        });
        const remainingWorkers = selectedIds.filter((id) => id !== targetWorkerId);
        if (remainingWorkers.length === 0 && Object.keys(unresolvedRef.current).length === 0 && prunedDir.length === 0) {
          finishedOrDiscardedRef.current = true;
          clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
          lastSavedFingerprintRef.current = '__empty__';
          onDraftChangedRef.current?.();
          onClose();
        }
      };

      setSaving(true);
      let singleOutcome: SingleCommitOutcome | null = null;
      const ok = await onCommit(dirOp.operations, `Đã chuyển máy ${code} & vào ca`, {
        onSingleOutcome: (o) => {
          singleOutcome = o;
        }
      });
      const resolvedSingle = singleOutcome as SingleCommitOutcome | null;
      if (ok) {
        completeTransferLocally();
      } else if (resolvedSingle && !resolvedSingle.networkError) {
        syncUnresolvedDirectoryOps(unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id));
        setError(resolvedSingle.conflictReason || 'Không thể chuyển máy.');
      } else {
        if (onRefresh) {
          const latest = await onRefresh().catch(() => null);
          if (latest && latest.sessions.some((s) => !s.deletedAt && s.id === dirOp.entityId)) {
            completeTransferLocally();
            return;
          }
        }
        setError('Mất kết nối khi chuyển máy. Thao tác gốc đã được giữ an toàn trong bản nháp — bấm thử lại hoặc tải lại để đối chiếu.');
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể chuyển máy.');
    } finally {
      setSaving(false);
    }
  };

  const handleRetryPendingDirectoryOp = async (dirOp: UnresolvedDirectoryOperation) => {
    setError(null);
    setSaving(true);
    try {
      // Refresh first so if server already committed, we recover without re-pushing!
      if (onRefresh) {
        const latest = await onRefresh().catch(() => null);
        if (latest) {
          const reval = applyRevalidationFromDataset(buildSnapshotNow(), latest);
          if (reval.recoveredDirectoryOps.some((r) => r.op.id === dirOp.id)) {
            return;
          }
        }
      }
      let singleOutcome: SingleCommitOutcome | null = null;
      const ok = await onCommit(dirOp.operations, `Đã hoàn tất ${dirOp.label}`, {
        onSingleOutcome: (o) => {
          singleOutcome = o;
        }
      });
      const resolvedSingle = singleOutcome as SingleCommitOutcome | null;
      if (ok) {
        const latest = onRefresh ? await onRefresh().catch(() => null) : null;
        if (latest) {
          applyRevalidationFromDataset(buildSnapshotNow(), latest);
        } else {
          syncUnresolvedDirectoryOps(unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id));
        }
      } else if (resolvedSingle && !resolvedSingle.networkError) {
        syncUnresolvedDirectoryOps(unresolvedDirectoryOpsRef.current.filter((x) => x.id !== dirOp.id));
        setError(resolvedSingle.conflictReason || `Không thể thực hiện ${dirOp.label}.`);
      } else {
        setError(`Chưa thể kết nối lại để gửi "${dirOp.label}". Thao tác gốc vẫn được giữ an toàn.`);
      }
    } finally {
      setSaving(false);
    }
  };

  const toggleWorker = (id: string) => {
    setSelectedMap((prev) => {
      const next = { ...prev };
      if (id in next) {
        // NEVER delete unresolvedRef.current[id] when deselecting a worker!
        // Unresolved submitted operations remain independently persisted until reconciled against server.
        delete next[id];
        setCustomStartMap((p) => {
          const c = { ...p };
          delete c[id];
          return c;
        });
        setCustomEndMap((p) => {
          const c = { ...p };
          delete c[id];
          return c;
        });
      } else {
        next[id] = '';
      }
      return next;
    });
  };

  /** Explicit `Về giờ chung` reset: removes individual start & end overrides cleanly. */
  const resetCustomHoursForWorker = (id: string) => {
    setCustomStartMap((p) => {
      const c = { ...p };
      delete c[id];
      return c;
    });
    setCustomEndMap((p) => {
      const c = { ...p };
      delete c[id];
      return c;
    });
  };

  /** Direct one-tap individual start-time update (v2.11.6): never mutates end time. */
  const updateWorkerStart = (id: string, picked: number | null) => {
    if (picked === null) return;
    setCustomStartMap((p) => {
      if (picked === startMinute) {
        if (!(id in p)) return p;
        const c = { ...p };
        delete c[id];
        return c;
      }
      if (p[id] === picked) return p;
      return { ...p, [id]: picked };
    });
  };

  /** Direct one-tap individual end-time update (v2.11.6): never mutates start time. */
  const updateWorkerEnd = (id: string, picked: number | null) => {
    setCustomEndMap((p) => {
      if (picked === endMinute) {
        if (!(id in p)) return p;
        const c = { ...p };
        delete c[id];
        return c;
      }
      if (id in p && p[id] === picked) return p;
      return { ...p, [id]: picked };
    });
  };

  const handleSubmit = async (allowFutureStartToday = false, approvedWorkerIdsOverride?: string[]) => {
    if (submittingBulkRef.current || saving) return;
    submittingBulkRef.current = true;
    setError(null);
    if (selectedIds.length === 0) {
      submittingBulkRef.current = false;
      setError('Vui lòng chọn ít nhất một nhân công.');
      return;
    }
    if (allowFutureStartToday) {
      setApprovedFutureStartWorkerIds(approvedWorkerIdsOverride ?? [...selectedIds]);
    } else {
      setApprovedFutureStartWorkerIds([]);
    }
    const groups: SyncOperationGroup[] = [];
    const submittedMeta: Array<{ workerId: string; label: string }> = [];
    const usedEq = new Set<string>();
    try {
      let needsAuthRefresh = false;
      for (const wid of selectedIds) {
        const unresolved = unresolvedRef.current[wid];
        if (!unresolved) continue;
        const eqId = selectedMap[wid] || null;
        const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
        const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
        const intentFp = buildCheckInIntentFingerprint({
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId,
          shift: selectedShift,
          shiftWindowStartMinute: draftShiftWindow.start,
          shiftWindowEndMinute: draftShiftWindow.end
        });
        if (unresolved.intentFingerprint !== intentFp) {
          needsAuthRefresh = true;
          break;
        }
      }

      let freshDataset: AppDataset | null = null;
      if (needsAuthRefresh) {
        setSaving(true);
        freshDataset = onRefresh ? await onRefresh() : dataset;
        if (!freshDataset) {
          setSaving(false);
          setError('Không thể kết nối máy chủ để đối soát lần gửi trước. Vui lòng thử lại khi có mạng.');
          return;
        }
      }

      const activeDataset = freshDataset || dataset;
      const nextUnresolved: Record<string, UnresolvedCheckInGroup> = { ...unresolvedRef.current };

      for (const wid of selectedIds) {
        const eqId = selectedMap[wid] || null;
        const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
        const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
        const requiresLiveEq = isToday && (wEnd === null || (wEnd > wStart && wEnd > nowMin));
        if (requiresLiveEq) {
          if (!eqId) throw new DomainValidationError('Vui lòng chọn mã máy cho tất cả nhân công vào ca hoặc đặt lịch trong ngày.');
          if (usedEq.has(eqId)) throw new DomainValidationError('Không thể giao cùng một mã máy cho hai người đang làm hoặc đặt lịch cùng lúc.');
          usedEq.add(eqId);
        }

        const existingUnres = nextUnresolved[wid];
        // v2.12.3 Section 10.1:
        // - For an existing unresolved Worker A, compare against Worker A's OWN immutable original shift window
        //   so acknowledging a new Site shift config for Worker B NEVER breaks replay or mutates Worker A.
        // - For an unsubmitted Worker B, use ONE single canonical reviewed window across fingerprint,
        //   buildRecordSessionOps(shiftWindowOverride), and nextUnresolved metadata so all three agree 100%.
        const reviewedWindow = {
          startMinute: draftShiftWindow.start,
          endMinute: draftShiftWindow.end
        };
        const replayCheckWindow = existingUnres
          ? {
              startMinute: existingUnres.shiftWindowStartMinute ?? reviewedWindow.startMinute,
              endMinute: existingUnres.shiftWindowEndMinute ?? reviewedWindow.endMinute
            }
          : reviewedWindow;

        const replayCheckFp = buildCheckInIntentFingerprint({
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId,
          shift: selectedShift,
          shiftWindowStartMinute: replayCheckWindow.startMinute,
          shiftWindowEndMinute: replayCheckWindow.endMinute
        });
        const plan = planBulkCheckInGroupRetry({
          workerId: wid,
          currentIntentFingerprint: replayCheckFp,
          unresolved: existingUnres,
          freshDataset
        });

        if (plan.mode === 'replay_unresolved') {
          groups.push(plan.group);
          submittedMeta.push({ workerId: wid, label: plan.group.label || wid });
          continue;
        }
        if (plan.mode === 'need_refresh') {
          throw new DomainValidationError('Không thể đối soát lần gửi trước. Vui lòng thử lại.');
        }

        if (plan.clearUnresolved) {
          delete nextUnresolved[wid];
        }
        const newIntentFp = buildCheckInIntentFingerprint({
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId,
          shift: selectedShift,
          shiftWindowStartMinute: reviewedWindow.startMinute,
          shiftWindowEndMinute: reviewedWindow.endMinute
        });
        const ops = buildRecordSessionOps(activeDataset, {
          workerId: wid,
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId,
          shift: selectedShift,
          shiftWindowOverride: reviewedWindow,
          allowFutureStartToday
        });
        const w = activeDataset.workers.find((x) => x.id === wid);
        const label = w?.fullName || wid;
        const sessionOp = ops.find((o) => o.entity === 'session');
        nextUnresolved[wid] = {
          workerId: wid,
          label,
          sessionId: sessionOp?.entityId || '',
          intentFingerprint: newIntentFp,
          approvedFutureStartToday: allowFutureStartToday,
          workDate,
          shift: selectedShift,
          shiftWindowStartMinute: reviewedWindow.startMinute,
          shiftWindowEndMinute: reviewedWindow.endMinute,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          operations: ops
        };
        groups.push({ workerId: wid, label, operations: ops });
        submittedMeta.push({ workerId: wid, label });
      }

      // Persist exact submitted operations & original operationIds BEFORE sending network request!
      // Mandatory durability gate: if localStorage save fails, abort immediately without sending!
      const preCommitSnap = buildSnapshotNow({ unresolvedMap: nextUnresolved });
      const preSaved = saveWebCheckInDraft(preCommitSnap);
      if (!preSaved.ok) {
        setDraftStorageError(preSaved.error);
        setError(`${preSaved.error} Đã dừng gửi chấm công để tránh ghi trùng khi mất kết nối.`);
        return;
      }
      syncUnresolved(nextUnresolved);
      lastSavedFingerprintRef.current = webDraftContentFingerprint(preCommitSnap);
      onDraftChangedRef.current?.();

      setSaving(true);
      let capturedOutcome: GroupedCommitOutcome | null = null;
      const ok = await onCommit([], `Đã ghi nhận cho ${selectedIds.length} nhân công`, {
        groups,
        onGroupOutcome: (outcome) => {
          capturedOutcome = outcome;
        }
      });
      const resolvedOutcome = capturedOutcome as GroupedCommitOutcome | null;
      if (resolvedOutcome) {
        const reconciled = reconcileBulkCheckInDraft(
          { selectedMap, customStartMap, customEndMap },
          submittedMeta,
          resolvedOutcome
        );
        let nextPrunedUnres = unresolvedRef.current;
        if (!resolvedOutcome.networkError && resolvedOutcome.groupResults.length > 0) {
          const pruned = { ...unresolvedRef.current };
          for (const wid of reconciled.succeededKeys) delete pruned[wid];
          for (const item of reconciled.failedItems) delete pruned[item.key];
          nextPrunedUnres = pruned;
          syncUnresolved(pruned);
        }
        setSelectedMap(reconciled.nextDraft.selectedMap);
        setCustomStartMap(reconciled.nextDraft.customStartMap);
        setCustomEndMap(reconciled.nextDraft.customEndMap);
        const stillHasUnresolved = hasUnresolvedWebOperations({
          unresolvedMap: nextPrunedUnres,
          unresolvedDirectoryOps: unresolvedDirectoryOpsRef.current
        });
        if (reconciled.shouldClose && !stillHasUnresolved) {
          finishedOrDiscardedRef.current = true;
          clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
          lastSavedFingerprintRef.current = '__empty__';
          onDraftChangedRef.current?.();
          setGroupFeedback(null);
          onClose();
        } else if (reconciled.summaryMessage) {
          setGroupFeedback({
            summary: reconciled.summaryMessage,
            succeededCount: reconciled.succeededCount,
            failures: reconciled.failedItems
          });
        }
      } else if (ok) {
        const stillHasDir = unresolvedDirectoryOpsRef.current.length > 0;
        syncUnresolved({});
        if (!stillHasDir) {
          finishedOrDiscardedRef.current = true;
          clearWebCheckInDraft(effectiveSiteId, undefined, operatorScopeId);
          lastSavedFingerprintRef.current = '__empty__';
          onDraftChangedRef.current?.();
          setGroupFeedback(null);
          onClose();
        }
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể lưu hàng loạt.');
    } finally {
      submittingBulkRef.current = false;
      setSaving(false);
    }
  };

  const orderedMissingEquipmentWorkerIds = useMemo(() => {
    const missingSet = new Set(
      selectedIds.filter((wid) => resolveWorkerPickerCtx(wid, false).requiresLiveCustody && !selectedMap[wid])
    );
    if (missingSet.size === 0) return [];
    const ordered: string[] = [];
    const seen = new Set<string>();
    for (const w of recentlyCreatedWorkers) {
      if (missingSet.has(w.id) && !seen.has(w.id)) {
        seen.add(w.id);
        ordered.push(w.id);
      }
    }
    for (const w of regularWorkers) {
      if (missingSet.has(w.id) && !seen.has(w.id)) {
        seen.add(w.id);
        ordered.push(w.id);
      }
    }
    // Include any selected unassigned workers currently hidden by the active search query
    const hidden = dataset.workers
      .filter((w) => missingSet.has(w.id) && !seen.has(w.id))
      .sort(compareWorkers);
    for (const w of hidden) {
      seen.add(w.id);
      ordered.push(w.id);
    }
    return ordered;
  }, [selectedIds, customEndMap, endMinute, selectedMap, recentlyCreatedWorkers, regularWorkers, dataset.workers]);

  useEffect(() => {
    if (missingEquipmentCount === 0) {
      setLastJumpedMissingId(null);
      setHighlightedMissingId(null);
      setMissingJumpHint(null);
    }
  }, [missingEquipmentCount]);

  useEffect(() => {
    return () => {
      if (highlightTimerRef.current !== null) {
        window.clearTimeout(highlightTimerRef.current);
      }
    };
  }, []);

  const jumpToNextMissingEquipment = () => {
    if (orderedMissingEquipmentWorkerIds.length === 0) return;
    let targetId: string;
    if (lastJumpedMissingId) {
      const idx = orderedMissingEquipmentWorkerIds.indexOf(lastJumpedMissingId);
      targetId =
        idx >= 0
          ? orderedMissingEquipmentWorkerIds[(idx + 1) % orderedMissingEquipmentWorkerIds.length]
          : orderedMissingEquipmentWorkerIds[0];
    } else {
      targetId = orderedMissingEquipmentWorkerIds[0];
    }

    const visibleIds = new Set([...recentlyCreatedWorkers.map((w) => w.id), ...regularWorkers.map((w) => w.id)]);
    if (!visibleIds.has(targetId) && query.trim()) {
      const targetName = workersById.get(targetId)?.fullName || 'nhân công';
      setQuery('');
      setMissingJumpHint(`Đã xóa lọc tìm kiếm để hiển thị ${targetName}`);
    } else {
      setMissingJumpHint(null);
    }

    setLastJumpedMissingId(targetId);
    setHighlightedMissingId(targetId);
    if (highlightTimerRef.current !== null) {
      window.clearTimeout(highlightTimerRef.current);
    }
    highlightTimerRef.current = window.setTimeout(() => {
      setHighlightedMissingId((curr) => (curr === targetId ? null : curr));
    }, 1800);

    // Defer scroll until after any filter-clearing re-render commits to DOM
    window.requestAnimationFrame(() => {
      window.requestAnimationFrame(() => {
        const el = document.querySelector(`[data-worker-row-id="${targetId}"]`);
        if (el && typeof el.scrollIntoView === 'function') {
          el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        }
      });
    });
  };

  const renderWorkerRow = (w: Worker, isRecentlyCreated: boolean) => {
    const checked = w.id in selectedMap;
    const hasStartOverride = w.id in customStartMap;
    const hasEndOverride = w.id in customEndMap;
    const hasOverride = hasStartOverride || hasEndOverride;
    const selectedEqId = selectedMap[w.id] || '';
    const selectedEq = selectedEqId ? equipmentById.get(selectedEqId) || null : null;
    const isUnresolved = w.id in unresolvedMap;
    const rowStart = hasStartOverride ? customStartMap[w.id] : startMinute;
    const rowEnd = hasEndOverride ? customEndMap[w.id] : endMinute;
    const rowCtx = resolveWorkerPickerCtx(w.id, true);
    const rowInvalid = rowCtx.hasInvalidInterval;
    const existingActiveSession = activeSessionByWorkerId.get(w.id) || null;
    const isConcurrentlyActive = !isUnresolved && rowCtx.requiresLiveCustody && Boolean(existingActiveSession);
    const existingActiveEqCode = existingActiveSession?.equipmentId
      ? equipmentById.get(existingActiveSession.equipmentId)?.code || null
      : null;
    const eqOccupiedByOther =
      selectedEq && rowCtx.requiresLiveCustody
        ? occupiedTodayByEqId.get(selectedEq.id)
        : null;
    const isJumpHighlighted = highlightedMissingId === w.id;

    return (
      <div
        key={w.id}
        data-worker-row-id={w.id}
        data-jump-highlighted={isJumpHighlighted ? 'true' : undefined}
        data-testid={isRecentlyCreated ? `recent-worker-${w.id}` : `worker-row-${w.id}`}
        className={`px-2.5 py-2 space-y-1.5 il-transition ${
          isJumpHighlighted
            ? 'ring-2 ring-inset ring-[var(--color-warning)] bg-[var(--color-warning-bg)]'
            : isRecentlyCreated
              ? 'pl-2.5 border-l-[3px] border-l-[var(--color-primary)] bg-[var(--color-primary-soft)]/50'
              : checked
                ? 'bg-[var(--color-primary-soft)]/30'
                : ''
        }`}
      >
        {/* Row 1: Selection checkbox + Worker identity (left) | Start time (upper right) */}
        <div className="flex items-center justify-between gap-2">
          <label className="flex items-center gap-2 min-w-0 flex-1 text-[0.875rem] font-semibold cursor-pointer">
            <input
              type="checkbox"
              checked={checked}
              onChange={() => toggleWorker(w.id)}
              className="w-4 h-4 rounded accent-[var(--color-primary)] shrink-0"
            />
            <span className="break-words leading-snug text-[var(--color-ink-primary)]">
              {workerDisplayName(w)}
              {isRecentlyCreated && (
                <span className="ml-1.5 text-[0.75rem] font-medium text-[var(--color-primary-text)]">
                  Mới tạo
                </span>
              )}
              {isUnresolved && (
                <span className="ml-1.5 text-[0.75rem] font-semibold text-[var(--color-warning)]">
                  (Chưa rõ kết quả)
                </span>
              )}
              {isConcurrentlyActive && (
                <span className="ml-1.5 text-[0.75rem] font-semibold text-[var(--color-warning)]">
                  {existingActiveEqCode ? `(Đang làm · giữ ${existingActiveEqCode})` : '(Đang làm)'}
                </span>
              )}
            </span>
          </label>

          {checked && (
            <CombinedTimePicker
              ariaLabel={`Giờ vào của ${w.fullName}`}
              value={rowStart}
              onChange={(m) => updateWorkerStart(w.id, m)}
              isOverridden={hasStartOverride}
              overrideTone="warning"
              isInvalid={rowInvalid}
              size="sm"
              testId={`checkin-worker-start-${w.id}`}
            />
          )}
        </div>

        {/* Row 2 (only when selected): Equipment selector (left) | Optional compact reset + End time (lower right) */}
        {checked && (
          <div className="pl-6 flex items-center justify-between gap-2">
            <button
              type="button"
              data-testid={`open-equip-picker-${w.id}`}
              onClick={() => {
                onRefresh?.();
                setPickerTargetWorker(w);
              }}
              aria-label={`Chọn mã máy cho ${w.fullName}`}
              className={`h-8 px-2.5 rounded-[8px] border text-[0.75rem] font-semibold tabular-nums inline-flex items-center gap-1.5 whitespace-nowrap shrink-0 cursor-pointer il-transition ${
                selectedEq
                  ? eqOccupiedByOther
                    ? 'border-[var(--color-warning)] bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
                    : 'border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)]'
                  : 'border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[var(--color-ink-secondary)]'
              }`}
            >
              <Camera className="w-3.5 h-3.5 shrink-0" />
              <span>{selectedEq ? selectedEq.code : 'Chọn máy'}</span>
              <ChevronDown className="w-3 h-3 opacity-70 shrink-0" />
            </button>

            <div className="flex items-center gap-1 shrink-0">
              {hasOverride && (
                <button
                  type="button"
                  data-testid={`reset-custom-hours-${w.id}`}
                  onClick={() => resetCustomHoursForWorker(w.id)}
                  aria-label={`Về giờ chung cho ${w.fullName}`}
                  title="Về giờ chung"
                  className="h-8 w-8 rounded-[8px] bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] inline-flex items-center justify-center cursor-pointer"
                >
                  <RotateCcw className="w-3.5 h-3.5" />
                </button>
              )}
              <CombinedTimePicker
                ariaLabel={`Giờ ra của ${w.fullName}`}
                value={rowEnd}
                onChange={(m) => updateWorkerEnd(w.id, m)}
                allowActive={isToday}
                defaultConcreteMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, rowStart) : null}
                isOverridden={hasEndOverride}
                overrideTone="warning"
                isInvalid={rowInvalid}
                size="sm"
                testId={`checkin-worker-end-${w.id}`}
              />
            </div>
          </div>
        )}

        {checked && rowInvalid && (
          <p
            data-testid={`checkin-worker-invalid-${w.id}`}
            className="pl-6 text-[0.75rem] font-medium text-[var(--color-destructive)]"
          >
            Giờ ra ({rowEnd !== null ? formatWallClockVietnamese(rowEnd) : ''}) phải sau giờ vào ({formatWallClockVietnamese(rowStart)}).
          </p>
        )}

        {checked && eqOccupiedByOther && (
          <p className="pl-6 text-[0.75rem] font-medium text-[var(--color-warning)]">
            Máy {selectedEq?.code} hiện đang được {eqOccupiedByOther.holderName} giữ hôm nay. Chạm để chọn máy khác hoặc chuyển máy.
          </p>
        )}
      </div>
    );
  };

  return (
    <>
    <Modal
      open={open}
      title="Vào ca"
      onClose={requestClose}
      maxWidthClass="max-w-xl"
      mobileFullScreen
      compactHeader
      stickySubheader={
        <div className="border-b border-[var(--color-border)] bg-[var(--color-surface-elevated)]">
          {/* Search-First Top Bar inside Vào ca (v2.12.0): immediately accessible without scrolling */}
          <div className="px-3.5 sm:px-4 pt-2 pb-2 space-y-1.5">
            <div className="relative w-full">
              <Search className="w-4 h-4 text-[var(--color-ink-muted)] absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none" />
              <input
                type="text"
                data-testid="checkin-worker-search"
                placeholder="Tìm tên, năm sinh hoặc CCCD..."
                value={query}
                onFocus={() => setContextExpanded(false)}
                onChange={(e) => setQuery(e.target.value)}
                className="w-full min-h-10 pl-9 pr-8 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[0.875rem] text-[var(--color-ink-primary)]"
              />
              {query && (
                <button
                  type="button"
                  onClick={() => setQuery('')}
                  aria-label="Xóa tìm kiếm"
                  className="absolute right-2.5 top-1/2 -translate-y-1/2 text-[var(--color-ink-muted)] hover:text-[var(--color-ink-primary)] cursor-pointer"
                >
                  <X className="w-4 h-4" />
                </button>
              )}
            </div>

            {/* Compact 1-line Shift Context Summary (tap to expand date/shift/shared-hours when needed) */}
            <div className="flex items-center justify-between gap-2">
              <button
                type="button"
                data-testid="checkin-shift-context-toggle"
                aria-expanded={contextExpanded}
                onClick={() => setContextExpanded((v) => !v)}
                className="flex-1 min-w-0 px-2.5 py-1.5 rounded-[8px] bg-[var(--color-surface-subtle)] border border-[var(--color-border)] flex items-center justify-between gap-2 text-left cursor-pointer"
              >
                <span className="text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] tabular-nums truncate">
                  {SHIFT_LABELS_VN[selectedShift]} · {formatWallClockVietnamese(startMinute)}–{endMinute != null ? formatWallClockVietnamese(endMinute) : 'Đang làm'}
                  <span className="font-normal text-[var(--color-ink-secondary)]"> · {displayDDMM(workDate)}</span>
                </span>
                <span className="inline-flex items-center gap-0.5 text-[0.75rem] font-semibold text-[var(--color-primary-text)] shrink-0">
                  <span>{contextExpanded ? 'Thu gọn' : 'Đổi'}</span>
                  <ChevronDown className={`w-3.5 h-3.5 il-transition ${contextExpanded ? 'rotate-180' : ''}`} />
                </span>
              </button>
            </div>
          </div>

          {missingEquipmentCount > 0 && (
            <button
              type="button"
              data-testid="sticky-missing-equipment-bar"
              onClick={jumpToNextMissingEquipment}
              aria-label={`Còn ${missingEquipmentCount} người chưa chọn mã máy. Chạm để nhảy tới người chưa gán máy.`}
              className="w-full px-4 py-2 bg-[var(--color-warning-bg)] border-t border-[var(--color-warning-border)] flex items-center justify-between gap-2.5 text-left hover:opacity-95 il-transition cursor-pointer"
            >
              <div className="flex items-center gap-2 min-w-0">
                <AlertTriangle className="w-4 h-4 shrink-0 text-[var(--color-warning)]" aria-hidden="true" />
                <div className="min-w-0">
                  <p className="text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] tabular-nums truncate">
                    Còn <strong>{missingEquipmentCount}</strong> người chưa chọn mã máy
                  </p>
                  <p className="text-[0.75rem] text-[var(--color-ink-secondary)] truncate">
                    {missingJumpHint || 'Chạm để nhảy tới nhân công chưa gán máy'}
                  </p>
                </div>
              </div>
              <span
                data-testid="sticky-missing-equipment-chevron"
                className="w-7 h-7 rounded-full bg-[var(--color-warning)]/15 text-[var(--color-warning)] inline-flex items-center justify-center shrink-0"
                aria-hidden="true"
              >
                <ChevronDown className="w-4 h-4 stroke-[2.5]" />
              </span>
            </button>
          )}
        </div>
      }
      footer={
        <div className="flex items-center justify-between gap-2" data-testid="checkin-footer-bar">
          <button
            type="button"
            data-testid="checkin-add-worker-btn"
            onClick={() => {
              if (showAddWorker) {
                setShowAddWorker(false);
                setDupWorkerConfirm(null);
                setAddWorkerError(null);
              } else {
                openIntegratedAddWorker(true);
              }
            }}
            aria-expanded={showAddWorker}
            className={`min-h-10 px-2.5 sm:px-3.5 rounded-[10px] text-[0.8125rem] font-semibold inline-flex items-center gap-1.5 whitespace-nowrap shrink-0 cursor-pointer il-transition ${
              showAddWorker
                ? 'border border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)]'
                : 'il-btn-secondary'
            }`}
          >
            <UserPlus className="w-3.5 h-3.5 shrink-0 text-[var(--color-primary-text)]" />
            <span>Thêm người mới</span>
          </button>
          <div className="flex items-center gap-1.5 sm:gap-2 shrink-0">
            <button
              type="button"
              data-testid="checkin-cancel-btn"
              onClick={requestClose}
              className="min-h-10 px-3 sm:px-4 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.875rem] font-medium text-[var(--color-ink-primary)] whitespace-nowrap cursor-pointer il-transition"
            >
              Hủy
            </button>
            <button
              type="button"
              data-testid="checkin-submit-btn"
              disabled={!canSubmit}
              onClick={handleConfirmTap}
              className="min-h-10 px-3.5 sm:px-5 rounded-[10px] il-btn-primary disabled:opacity-40 text-[0.875rem] font-semibold tabular-nums whitespace-nowrap cursor-pointer il-transition"
            >
              {saving ? 'Đang lưu...' : selectedIds.length > 0 ? `Xong (${selectedIds.length})` : 'Xong'}
            </button>
          </div>
        </div>
      }
    >
      {draftStorageError && (
        <div className="p-2.5 rounded-xl bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 text-xs text-[var(--color-warning)] font-medium">
          {draftStorageError}
        </div>
      )}

      {isPreviousDayRestoredDraft && (
        <div className="p-2.5 rounded-xl bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 text-xs text-[var(--color-ink-primary)]">
          <p className="font-semibold text-[var(--color-warning)]">
            Đang khôi phục bản nháp ngày {displayDDMMYYYY(workDate)}
          </p>
          <p className="mt-0.5 text-[var(--color-ink-secondary)]">
            Ngày và giờ cũ được giữ nguyên. Chọn giờ ra cụ thể nếu bổ sung cho ngày cũ, hoặc đổi sang hôm nay.
          </p>
        </div>
      )}

      {(unresolvedDirectoryOps.length > 0 || Object.keys(unresolvedMap).some((wid) => !(wid in selectedMap))) && (
        <div
          data-testid="unresolved-ops-panel"
          className="p-3 rounded-[10px] bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 text-xs space-y-2"
        >
          <div className="flex items-center justify-between gap-2">
            <p className="font-semibold text-[var(--color-warning)]">
              Thao tác đã gửi đang chờ đối chiếu ({unresolvedDirectoryOps.length + Object.keys(unresolvedMap).filter((wid) => !(wid in selectedMap)).length})
            </p>
            {onRefresh && (
              <button
                type="button"
                disabled={saving}
                onClick={async () => {
                  const latest = await onRefresh().catch(() => null);
                  if (latest) applyRevalidationFromDataset(buildSnapshotNow(), latest);
                }}
                className="text-[0.75rem] font-semibold text-[var(--color-primary-text)] hover:underline inline-flex items-center gap-1 cursor-pointer"
              >
                <RefreshCw className="w-3 h-3" />
                Đối chiếu ngay
              </button>
            )}
          </div>
          {unresolvedDirectoryOps.map((dirOp) => (
            <div
              key={dirOp.id}
              className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-[8px] bg-[var(--color-surface)] border border-[var(--color-border)]"
            >
              <span className="truncate font-medium text-[var(--color-ink-primary)]">
                {dirOp.kind === 'worker_create'
                  ? `Tạo nhân công: ${dirOp.label}`
                  : dirOp.kind === 'equipment_transfer'
                    ? dirOp.label
                    : `Mã máy: ${dirOp.label}`}
              </span>
              <button
                type="button"
                disabled={saving}
                onClick={() => handleRetryPendingDirectoryOp(dirOp)}
                className="shrink-0 min-h-7 px-2.5 rounded-[6px] il-btn-primary text-[0.75rem] font-semibold cursor-pointer"
              >
                Thử gửi lại
              </button>
            </div>
          ))}
          {Object.values(unresolvedMap)
            .filter((u) => !(u.workerId in selectedMap))
            .map((u) => (
              <div
                key={u.workerId}
                className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-[8px] bg-[var(--color-surface)] border border-[var(--color-border)]"
              >
                <span className="truncate font-medium text-[var(--color-ink-primary)]">
                  Chấm công đã gửi: {u.label}
                </span>
                <button
                  type="button"
                  disabled={saving}
                  onClick={() => {
                    setSelectedMap((prev) => ({ ...prev, [u.workerId]: u.equipmentId || '' }));
                  }}
                  className="shrink-0 min-h-7 px-2.5 rounded-[6px] il-btn-soft-primary text-[0.75rem] font-semibold cursor-pointer"
                >
                  Hiện lại để gửi
                </button>
              </div>
            ))}
        </div>
      )}

      {revalidationConflicts.length > 0 && (
        <div
          data-testid="draft-revalidation-conflicts"
          className="p-2.5 rounded-xl bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 text-xs space-y-1"
        >
          <p className="font-semibold text-[var(--color-warning)]">
            Cần kiểm tra {revalidationConflicts.length} thay đổi từ khi lưu nháp
          </p>
          <ul className="list-disc pl-4 space-y-0.5 text-[var(--color-ink-secondary)]">
            {revalidationConflicts.map((c) => (
              <li key={c.id}>{c.message}</li>
            ))}
          </ul>
        </div>
      )}

      {shiftConfigChangedSinceDraft && (
        <div
          data-testid="shift-config-changed-notice"
          className="p-2.5 rounded-xl bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 text-xs space-y-2"
        >
          <p className="font-semibold text-[var(--color-warning)]">
            Khung giờ {SHIFT_LABELS_VN[selectedShift]} đã thay đổi từ {formatWallClockVietnamese(draftShiftWindow.start)}–{formatWallClockVietnamese(draftShiftWindow.end)} sang {formatShiftRangeWallClock(currentShiftRange)}
          </p>
          <p className="text-[var(--color-ink-secondary)]">
            Các nhân công, mã máy và giờ đã nhập vẫn được giữ nguyên. Vui lòng xác nhận khung giờ mới trước khi gửi.
          </p>
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              data-testid="shift-config-keep-hours-btn"
              onClick={() => {
                setDraftShiftWindow({ start: currentShiftRange.startMinute, end: currentShiftRange.endMinute });
                setError(null);
              }}
              className="h-8 px-3 rounded-[7px] il-btn-primary text-[0.75rem] font-semibold cursor-pointer"
            >
              Giữ giờ đã nhập &amp; xác nhận
            </button>
            <button
              type="button"
              data-testid="shift-config-apply-default-btn"
              onClick={() => {
                // Preserve exact submitted hours of any unresolved workers before updating shared defaults
                const preservedStarts: Record<string, number> = {};
                const preservedEnds: Record<string, number | null> = {};
                for (const [uWid, uGroup] of Object.entries(unresolvedMap)) {
                  preservedStarts[uWid] = uGroup.startMinute;
                  preservedEnds[uWid] = uGroup.endMinute;
                }
                if (Object.keys(preservedStarts).length > 0) {
                  setCustomStartMap((prev) => ({ ...prev, ...preservedStarts }));
                  setCustomEndMap((prev) => ({ ...prev, ...preservedEnds }));
                }
                setDraftShiftWindow({ start: currentShiftRange.startMinute, end: currentShiftRange.endMinute });
                setStartMinute(currentShiftRange.startMinute);
                setEndMinute(currentShiftRange.endMinute);
                setError(null);
              }}
              className="h-8 px-3 rounded-[7px] il-btn-soft-primary text-[0.75rem] font-semibold cursor-pointer"
            >
              Đặt lại giờ mặc định ({formatShiftRangeWallClock(currentShiftRange)})
            </button>
          </div>
        </div>
      )}

      {contextExpanded && (
        <div
          data-testid="checkin-context-editor"
          className="px-3 py-2 rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface-subtle)] divide-y divide-[var(--color-hairline)]"
        >
          <div className="flex items-center justify-between gap-2 pb-2">
            <label className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)] shrink-0">Ngày</label>
            <label className="relative inline-flex items-center gap-1.5 h-9 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] font-semibold tabular-nums text-[var(--color-ink-primary)] cursor-pointer">
              <span>{displayDDMMYYYY(workDate)}</span>
              <input
                type="date"
                max={today}
                value={workDate}
                onChange={(e) => {
                  const d = e.target.value;
                  if (!d) return;
                  setWorkDate(d);
                  setIsPreviousDayRestoredDraft(d < today);
                  setRevalidationConflicts((prev) => prev.filter((c) => c.id !== 'previous_day_active'));
                }}
                className="absolute inset-0 w-full h-full opacity-0 cursor-pointer"
              />
            </label>
          </div>

          <div className="py-2 space-y-1.5">
            <span className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">Ca làm việc</span>
            <div className="grid grid-cols-3 gap-1 p-1 rounded-[9px] bg-[var(--color-surface-muted)] border border-[var(--color-border)]">
              {WORK_SHIFT_ORDER.map((sh) => {
                const isSel = selectedShift === sh;
                const r = siteShiftConfig[sh];
                return (
                  <button
                    key={sh}
                    type="button"
                    onClick={() => {
                      setSelectedShift(sh);
                      setDraftShiftWindow({ start: r.startMinute, end: r.endMinute });
                      setStartMinute(r.startMinute);
                      setEndMinute(r.endMinute);
                      setCustomStartMap({});
                      setCustomEndMap({});
                      setDidManuallyEditStart(false);
                      setDidManuallyEditEnd(false);
                    }}
                    className={`py-1.5 px-1 rounded-[7px] text-center cursor-pointer il-transition ${
                      isSel ? 'il-segmented-active text-[var(--color-ink-primary)]' : 'text-[var(--color-ink-secondary)]'
                    }`}
                  >
                    <div className="text-[0.8125rem] font-bold">{SHIFT_SHORT_LABELS_VN[sh]}</div>
                    <div className="text-[0.6875rem] tabular-nums opacity-80">{formatShiftRangeWallClock(r)}</div>
                  </button>
                );
              })}
            </div>
          </div>

          <div className="py-1.5">
            <TimePickerControl
              label="Giờ vào chung"
              value={startMinute}
              isInvalid={validateShiftBounds(startMinute, endMinute, selectedShift, currentShiftRange, true) !== null}
              testId="checkin-shared-start"
              onChange={(m) => {
                if (m !== null && m !== startMinute) {
                  setStartMinute(m);
                  setDidManuallyEditStart(true);
                }
              }}
            />
          </div>

          <div className="pt-1.5">
            <TimePickerControl
              label="Giờ ra chung"
              value={endMinute}
              isInvalid={validateShiftBounds(startMinute, endMinute, selectedShift, currentShiftRange, true) !== null}
              testId="checkin-shared-end"
              onChange={(m) => {
                if (m !== null && m !== endMinute) {
                  setEndMinute(m);
                  setDidManuallyEditEnd(true);
                }
              }}
              allowActive={false}
              defaultConcreteMinute={currentShiftRange.endMinute}
            />
          </div>
        </div>
      )}

      {transferConfirm && (
        <div className="p-2.5 rounded-xl bg-[var(--color-warning-bg)] border border-[var(--color-warning)]/40 space-y-2 text-xs">
          <p className="font-medium text-[var(--color-ink-primary)]">
            Máy <strong>{transferConfirm.code}</strong> đang do <strong>{transferConfirm.holder}</strong> giữ hôm nay. Chuyển máy sang <strong>{transferConfirm.targetWorkerName}</strong>? (Phiên đang làm của người cũ không bị tự chốt giờ.)
          </p>
          <div className="flex gap-2">
            <button
              type="button"
              disabled={saving}
              onClick={handleConfirmTransfer}
              className="min-h-8 px-3 rounded-lg bg-[var(--color-warning)] text-white font-semibold cursor-pointer"
            >
              Chuyển máy & vào ca
            </button>
            <button
              type="button"
              onClick={() => setTransferConfirm(null)}
              className="min-h-8 px-3 rounded-lg border border-[var(--color-border-strong)] cursor-pointer"
            >
              Hủy
            </button>
          </div>
        </div>
      )}

      {groupFeedback && (
        <div
          data-testid="bulk-checkin-feedback"
          className={`p-3 rounded-xl border text-xs space-y-1.5 ${
            groupFeedback.succeededCount > 0
              ? 'bg-[var(--color-warning-bg)] border-[var(--color-warning)]/40 text-[var(--color-ink-primary)]'
              : 'bg-[var(--color-destructive-bg)] border-[var(--color-destructive-border)] text-[var(--color-destructive)]'
          }`}
        >
          <p className="font-semibold">{groupFeedback.summary}</p>
          {groupFeedback.failures.length > 0 && (
            <ul className="space-y-0.5 pl-3 list-disc">
              {groupFeedback.failures.map((item) => (
                <li key={item.key}>
                  <strong>{item.label}:</strong> {item.reason}
                </li>
              ))}
            </ul>
          )}
        </div>
      )}

      {bulkBlockingError && (
        <div className="p-2.5 rounded-xl bg-[var(--color-destructive-bg)] border border-[var(--color-destructive-border)] text-xs text-[var(--color-destructive)]">
          {bulkBlockingError}
        </div>
      )}

      <div className="space-y-2">
        {/* Compact Inline Expandable Worker Registration Panel with Checkmark Collapse (v2.10.0) */}
        {showAddWorker && (
          <div
            ref={inlineAddWorkerPanelRef}
            data-testid="inline-add-worker-panel"
            className="p-3 rounded-[11px] border border-[var(--color-primary-border)] bg-[var(--color-surface-subtle)] space-y-2.5 scroll-mt-3"
          >
            <div className="flex items-center justify-between gap-2">
              <div className="min-w-0">
                <p className="text-[0.8125rem] font-bold text-[var(--color-ink-primary)]">
                  Thêm người vào bản nháp Vào ca
                </p>
                {createdWorkersInNestedSession > 0 && (
                  <p className="text-[0.75rem] font-semibold text-[var(--color-active)]">
                    Đã thêm {createdWorkersInNestedSession} người · Nhập người tiếp theo hoặc bấm ✓ để thu gọn
                  </p>
                )}
              </div>
              <div className="flex items-center gap-1.5 shrink-0">
                <button
                  type="button"
                  data-testid="nested-worker-confirm-collapse"
                  disabled={saving || !nestedNewWorker.fullName.trim()}
                  onClick={() => handleCreateNestedWorker(false, false)}
                  aria-label="Xác nhận lưu nhân công mới và thu gọn"
                  title="Lưu nhân công & thu gọn"
                  className="h-8 w-8 rounded-[8px] il-btn-primary disabled:opacity-40 inline-flex items-center justify-center cursor-pointer"
                >
                  <Check className="w-4 h-4 stroke-[2.6]" />
                </button>
                <button
                  type="button"
                  data-testid="nested-worker-close"
                  onClick={() => {
                    setShowAddWorker(false);
                    setDupWorkerConfirm(null);
                    setAddWorkerError(null);
                  }}
                  aria-label="Đóng khung thêm người"
                  className="h-8 w-8 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[var(--color-ink-secondary)] inline-flex items-center justify-center cursor-pointer"
                >
                  <X className="w-3.5 h-3.5" />
                </button>
              </div>
            </div>

            <div className="space-y-2">
              <input
                type="text"
                data-testid="nested-worker-name"
                placeholder="Họ và tên (VD: Nguyễn Văn An)"
                value={nestedNewWorker.fullName}
                onChange={(e) => setNestedNewWorker((p) => ({ ...p, fullName: e.target.value }))}
                className="w-full h-9 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] text-[var(--color-ink-primary)]"
              />
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                <input
                  type="text"
                  data-testid="nested-worker-birthyear"
                  inputMode="numeric"
                  placeholder="Năm sinh (VD: 1968)"
                  value={nestedNewWorker.birthYearText}
                  onChange={(e) => setNestedNewWorker((p) => ({ ...p, birthYearText: e.target.value }))}
                  className="w-full h-9 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] text-[var(--color-ink-primary)] tabular-nums"
                />
                <input
                  type="text"
                  data-testid="nested-worker-cccd"
                  inputMode="numeric"
                  placeholder="Số CCCD (12 chữ số)"
                  value={nestedNewWorker.cccdText}
                  onChange={(e) => setNestedNewWorker((p) => ({ ...p, cccdText: e.target.value }))}
                  className="w-full h-9 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] text-[var(--color-ink-primary)] tabular-nums"
                />
              </div>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <input
                type="text"
                placeholder="Ghi chú (tùy chọn)"
                value={nestedNewWorker.notes}
                onChange={(e) => setNestedNewWorker((p) => ({ ...p, notes: e.target.value }))}
                className="flex-1 min-w-[130px] h-9 px-2.5 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] text-[var(--color-ink-primary)]"
              />
              <button
                type="button"
                data-testid="nested-worker-pick-equipment"
                onClick={() => setAddWorkerEqPickerOpen(true)}
                className="h-9 px-2.5 rounded-[8px] border border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] text-[0.75rem] font-semibold inline-flex items-center gap-1.5 shrink-0 cursor-pointer"
              >
                <Camera className="w-3.5 h-3.5" />
                <span>
                  {nestedNewWorker.equipmentId
                    ? equipmentById.get(nestedNewWorker.equipmentId)?.code || 'Đã chọn'
                    : 'Chọn mã máy'}
                </span>
              </button>
            </div>

            {(() => {
              const effectiveNestedStart = nestedNewWorker.useCustomTime
                ? (nestedNewWorker.customStartMinute ?? startMinute)
                : startMinute;
              const effectiveNestedEnd = nestedNewWorker.useCustomTime
                ? nestedNewWorker.customEndMinute
                : endMinute;
              const nestedInvalid = effectiveNestedEnd !== null && effectiveNestedEnd <= effectiveNestedStart;
              return (
                <div className="space-y-1.5 pt-0.5" data-testid="nested-worker-direct-time-controls">
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">Giờ vào</span>
                    <div className="flex items-center gap-1 shrink-0">
                      {nestedNewWorker.useCustomTime && (
                        <button
                          type="button"
                          data-testid="nested-worker-reset-shared-time"
                          onClick={() =>
                            setNestedNewWorker((p) => ({
                              ...p,
                              useCustomTime: false,
                              customStartMinute: null,
                              customEndMinute: null
                            }))
                          }
                          aria-label="Về giờ chung"
                          title="Về giờ chung"
                          className="h-8 w-8 rounded-[8px] bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] inline-flex items-center justify-center cursor-pointer"
                        >
                          <RotateCcw className="w-3.5 h-3.5" />
                        </button>
                      )}
                      <CombinedTimePicker
                        ariaLabel="Giờ vào người mới"
                        value={effectiveNestedStart}
                        isOverridden={nestedNewWorker.useCustomTime && effectiveNestedStart !== startMinute}
                        overrideTone="warning"
                        isInvalid={nestedInvalid}
                        size="sm"
                        testId="nested-worker-start"
                        onChange={(m) => {
                          if (m === null) return;
                          setNestedNewWorker((p) => {
                            const curEnd = p.useCustomTime ? p.customEndMinute : endMinute;
                            const isCustom = m !== startMinute || curEnd !== endMinute;
                            return {
                              ...p,
                              useCustomTime: isCustom,
                              customStartMinute: isCustom ? m : null,
                              customEndMinute: isCustom ? curEnd : null
                            };
                          });
                        }}
                      />
                    </div>
                  </div>
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">Giờ ra</span>
                    <CombinedTimePicker
                      ariaLabel="Giờ ra người mới"
                      value={effectiveNestedEnd}
                      allowActive={isToday}
                      defaultConcreteMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, effectiveNestedStart) : null}
                      isOverridden={nestedNewWorker.useCustomTime && effectiveNestedEnd !== endMinute}
                      overrideTone="warning"
                      isInvalid={nestedInvalid}
                      size="sm"
                      testId="nested-worker-end"
                      onChange={(m) => {
                        setNestedNewWorker((p) => {
                          const curStart = p.useCustomTime ? (p.customStartMinute ?? startMinute) : startMinute;
                          const isCustom = curStart !== startMinute || m !== endMinute;
                          return {
                            ...p,
                            useCustomTime: isCustom,
                            customStartMinute: isCustom ? curStart : null,
                            customEndMinute: isCustom ? m : null
                          };
                        });
                      }}
                    />
                  </div>
                  {nestedInvalid && (
                    <p
                      data-testid="nested-worker-invalid-time"
                      className="text-[0.75rem] font-medium text-[var(--color-destructive)]"
                    >
                      Giờ ra ({effectiveNestedEnd !== null ? formatWallClockVietnamese(effectiveNestedEnd) : ''}) phải sau giờ vào ({formatWallClockVietnamese(effectiveNestedStart)}).
                    </p>
                  )}
                </div>
              );
            })()}

            {dupWorkerConfirm && (
              <div className="p-2 rounded-[8px] bg-[var(--color-warning-bg)] border border-[var(--color-warning-border)] space-y-1.5 text-xs">
                <p className="text-[var(--color-ink-primary)]">
                  Đã có tại Site này: <strong>{dupWorkerConfirm.map(workerDisplayName).join(', ')}</strong>. Nếu là người khác, vẫn có thể lưu.
                </p>
                <div className="flex gap-2">
                  <button
                    type="button"
                    disabled={saving}
                    onClick={() => handleCreateNestedWorker(true, pendingKeepAdding)}
                    className="h-7 px-2.5 rounded-[6px] bg-[var(--color-warning)] text-white font-semibold cursor-pointer"
                  >
                    Vẫn lưu
                  </button>
                  <button
                    type="button"
                    onClick={() => setDupWorkerConfirm(null)}
                    className="h-7 px-2.5 rounded-[6px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] cursor-pointer"
                  >
                    Kiểm tra lại
                  </button>
                </div>
              </div>
            )}

            {addWorkerError && <p className="text-xs text-[var(--color-destructive)] font-medium">{addWorkerError}</p>}

            {(() => {
              const effS = nestedNewWorker.useCustomTime ? (nestedNewWorker.customStartMinute ?? startMinute) : startMinute;
              const effE = nestedNewWorker.useCustomTime ? nestedNewWorker.customEndMinute : endMinute;
              const nestedTimeInvalid = effE !== null && effE <= effS;
              return (
            <div className="flex items-center justify-between gap-2 pt-0.5">
              <span className="text-[0.75rem] text-[var(--color-ink-muted)] tabular-nums">
                {nestedNewWorker.useCustomTime
                  ? `${formatWallClockVietnamese(effS)}–${effE != null ? formatWallClockVietnamese(effE) : 'Đang làm'}`
                  : `Giờ chung: ${formatWallClockVietnamese(startMinute)}–${endMinute != null ? formatWallClockVietnamese(endMinute) : 'Đang làm'}`}
              </span>
              <div className="flex items-center gap-1.5 shrink-0">
                <button
                  type="button"
                  data-testid="nested-worker-save-and-next"
                  disabled={saving || !nestedNewWorker.fullName.trim() || nestedTimeInvalid}
                  onClick={() => handleCreateNestedWorker(false, true)}
                  className="h-8 px-2.5 rounded-[7px] border border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] disabled:opacity-40 text-[0.75rem] font-semibold cursor-pointer"
                >
                  Lưu & thêm tiếp
                </button>
                <button
                  type="button"
                  data-testid="nested-worker-save"
                  disabled={saving || !nestedNewWorker.fullName.trim() || nestedTimeInvalid}
                  onClick={() => handleCreateNestedWorker(false, false)}
                  className="h-8 px-3 rounded-[7px] il-btn-primary disabled:opacity-40 text-[0.75rem] font-semibold inline-flex items-center gap-1 cursor-pointer"
                >
                  <Check className="w-3.5 h-3.5 stroke-[2.5]" />
                  <span>{saving ? 'Đang lưu...' : 'Lưu'}</span>
                </button>
              </div>
            </div>
              );
            })()}
          </div>
        )}
        <div
          ref={workerListRef}
          className="rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface)] divide-y divide-[var(--color-border)]"
        >
          {recentlyCreatedWorkers.length === 0 && regularWorkers.length === 0 && matchedActiveWorkers.length === 0 ? (
            <div className="p-4 text-center space-y-2.5">
              <p className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)] break-words">
                {query.trim()
                  ? `Không tìm thấy "${query.trim()}"`
                  : 'Không có nhân công khả dụng tại Site này.'}
              </p>
              {query.trim() && (
                <button
                  type="button"
                  data-testid="empty-search-add-worker-btn"
                  onClick={() => openIntegratedAddWorker(true)}
                  className="min-h-10 max-w-full px-3.5 py-2 rounded-[10px] il-btn-primary text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 text-center break-words cursor-pointer il-transition"
                >
                  <UserPlus className="w-3.5 h-3.5 shrink-0" />
                  <span className="break-words">{`Thêm ${query.trim()}`}</span>
                </button>
              )}
            </div>
          ) : (
            <>
              {recentlyCreatedWorkers.length > 0 && (
                <div data-testid="recently-created-section" className="divide-y divide-[var(--color-border)]">
                  <div className="px-3 py-1.5 bg-[var(--color-primary-soft)] flex items-center justify-between text-[0.75rem] font-semibold text-[var(--color-primary-text)]">
                    <span>Vừa thêm</span>
                    <span className="tabular-nums">{recentlyCreatedWorkers.length} mới</span>
                  </div>
                  {recentlyCreatedWorkers.map((w) => renderWorkerRow(w, true))}
                </div>
              )}

              {recentlyCreatedWorkers.length > 0 && regularWorkers.length > 0 && (
                <div className="px-3 py-1.5 bg-[var(--color-surface-subtle)] text-[0.75rem] font-semibold text-[var(--color-ink-muted)]">
                  Danh sách nhân công ({regularWorkers.length})
                </div>
              )}

              {regularWorkers.map((w) => renderWorkerRow(w, false))}

              {matchedActiveWorkers.length > 0 && (
                <div data-testid="matched-active-workers-section" className="divide-y divide-[var(--color-border)]">
                  {matchedActiveWorkers.map(({ worker: aw, session: asess }) => {
                    const st = asess.startMinute ?? 0;
                    const isFutureSt = st > nowMin;
                    const stLabel = formatWallClockVietnamese(st);
                    const eqCode = asess.equipmentId ? equipmentById.get(asess.equipmentId)?.code : null;
                    const statusText =
                      asess.scheduledEndMinute != null
                        ? `${isFutureSt ? 'Sắp vào' : 'Đang làm từ'} ${stLabel} · hẹn ra ${formatWallClockVietnamese(asess.scheduledEndMinute)}`
                        : `${isFutureSt ? 'Sắp vào' : 'Đang làm từ'} ${stLabel}`;
                    return (
                      <div
                        key={aw.id}
                        data-testid={`matched-active-worker-${aw.id}`}
                        className="px-3 py-2.5 flex items-center justify-between gap-2 bg-[var(--color-surface-subtle)]/60"
                      >
                        <div className="min-w-0">
                          <p className="text-[0.875rem] font-semibold text-[var(--color-ink-muted)] break-words">
                            {workerDisplayName(aw)}
                          </p>
                          <p className="text-[0.75rem] font-medium text-[var(--color-active)]">
                            {statusText}
                            {eqCode ? ` · ${eqCode}` : ''}
                          </p>
                        </div>
                        <span className="text-[0.75rem] font-semibold px-2 py-0.5 rounded-[6px] il-badge-ok shrink-0">
                          Đang có ca
                        </span>
                      </div>
                    );
                  })}
                </div>
              )}
            </>
          )}
        </div>
      </div>

      {error && <p className="text-xs text-[var(--color-destructive)] font-medium">{error}</p>}
    </Modal>

    {/* Redesigned Compact 3-Way Cancel Confirmation Sheet/Dialog (Hallmark Cobalt v2.9.1) */}
    <Modal
      open={showCancelConfirm}
      title="Chưa hoàn tất vào ca"
      subtitle={
        selectedIds.length > 0
          ? `${selectedIds.length} nhân công · ${selectedIds.filter((id) => Boolean(selectedMap[id])).length} máy đã chọn`
          : hasUnresolvedOps
            ? 'Có thao tác đã gửi đang chờ đối chiếu'
            : 'Có thông tin đang nhập dở'
      }
      onClose={() => setShowCancelConfirm(false)}
      maxWidthClass="max-w-sm"
    >
      <div className="space-y-2">
        <button
          type="button"
          data-testid="cancel-confirm-continue"
          onClick={() => setShowCancelConfirm(false)}
          className="w-full min-h-11 px-4 rounded-[8px] il-btn-primary text-[0.9375rem] font-semibold cursor-pointer"
        >
          Tiếp tục nhập
        </button>
        <button
          type="button"
          data-testid="cancel-confirm-save-exit"
          onClick={handleSaveDraftAndExit}
          className="w-full min-h-11 px-4 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] il-transition cursor-pointer"
        >
          Lưu nháp và thoát
        </button>
        {!hasUnresolvedOps && (
          <button
            type="button"
            data-testid="cancel-confirm-discard"
            onClick={handleDiscardDraft}
            className="w-full min-h-10 px-4 rounded-[8px] text-[0.875rem] font-semibold text-[var(--color-destructive)] hover:bg-[var(--color-destructive-bg)] il-transition cursor-pointer"
          >
            Xác nhận hủy
          </button>
        )}
      </div>
      <p className="text-[0.75rem] text-[var(--color-ink-muted)] text-center pt-1">
        {hasUnresolvedOps
          ? 'Không thể hủy khi còn thao tác đã gửi chưa đối chiếu kết quả.'
          : 'Bản nháp đang nhập dở sẽ bị bỏ. Chấm công đã lưu và danh bạ không bị ảnh hưởng.'}
      </p>
    </Modal>

    <FutureStartConfirmDialog
      open={Boolean(pendingBulkFutureConfirm)}
      message={pendingBulkFutureConfirm?.message || ''}
      confirmTitle="Vẫn thêm"
      busy={saving}
      onCancel={() => setPendingBulkFutureConfirm(null)}
      onConfirm={() => {
        const confirm = pendingBulkFutureConfirm;
        setPendingBulkFutureConfirm(null);
        if (!confirm || submittingBulkRef.current || saving) return;
        if (bulkSubmissionIntentFingerprint() !== confirm.fingerprint) {
          handleConfirmTap();
          return;
        }
        void handleSubmit(true, confirm.affectedWorkerIds);
      }}
    />

    {/* Smart Equipment Picker for a Specific Worker in the Check-In Draft */}
    {pickerTargetWorker && (() => {
      const targetCtx = resolveWorkerPickerCtx(pickerTargetWorker.id, true);
      return (
        <SmartEquipmentPickerModal
          key={pickerTargetWorker.id}
          open={Boolean(pickerTargetWorker)}
          workerName={pickerTargetWorker.fullName}
          currentWorkerId={pickerTargetWorker.id}
          currentEquipmentId={selectedMap[pickerTargetWorker.id] || null}
          siteEquipment={siteEquipmentAll}
          occupiedTodayByEqId={occupiedTodayByEqId}
          draftSelectedByEqId={buildDraftSelectedByEqId(pickerTargetWorker.id, targetCtx.requiresLiveCustody, false)}
          allowTransferOccupied={targetCtx.allowTransferOccupied}
          allowSelectingOccupied={targetCtx.allowSelectingOccupied}
          initialSearchText={nestedEquipment.targetWorkerId === pickerTargetWorker.id ? nestedEquipment.searchText : ''}
          initialCustomCodeInput={nestedEquipment.targetWorkerId === pickerTargetWorker.id ? nestedEquipment.customCodeInput : ''}
          initialCustomExpanded={nestedEquipment.targetWorkerId === pickerTargetWorker.id ? nestedEquipment.isCustomExpanded : false}
          onDraftInputChange={(sText, cCode, expanded) => {
            setNestedEquipment({
              targetWorkerId: pickerTargetWorker.id,
              searchText: sText,
              customCodeInput: cCode,
              isCustomExpanded: expanded
            });
          }}
          onSelect={(chosenEqId) => {
            setSelectedMap((p) => ({ ...p, [pickerTargetWorker.id]: chosenEqId || '' }));
            setRevalidationConflicts((prev) => prev.filter((c) => c.workerId !== pickerTargetWorker.id));
          }}
          onCreateOrRestoreCode={(code) => handleSmartCreateOrRestoreEquipment(code, pickerTargetWorker.id)}
          onRequestTransfer={(eq, holderName) => {
            setTransferConfirm({
              equipmentId: eq.id,
              code: eq.code,
              holder: holderName,
              targetWorkerId: pickerTargetWorker.id,
              targetWorkerName: workerDisplayName(pickerTargetWorker)
            });
          }}
          onClose={() => {
            setNestedEquipment(emptyNestedEquipmentDraft());
            setPickerTargetWorker(null);
          }}
        />
      );
    })()}

    {/* Smart Equipment Picker launched from Compact Inline New-Worker Form */}
    {addWorkerEqPickerOpen && (() => {
      const nestedStart = nestedNewWorker.useCustomTime ? (nestedNewWorker.customStartMinute ?? startMinute) : startMinute;
      const nestedEnd = nestedNewWorker.useCustomTime ? nestedNewWorker.customEndMinute : endMinute;
      const nestedCtx = resolveEquipmentPickerContext({
        workDate,
        today,
        effectiveStartMinute: nestedStart,
        effectiveEndMinute: nestedEnd,
        nowMinute: nowMin,
        supportsActiveTransfer: false
      });
      return (
        <SmartEquipmentPickerModal
          key="__nested_new_worker__"
          open={addWorkerEqPickerOpen}
          workerName={nestedNewWorker.fullName.trim() || 'Nhân công mới'}
          currentWorkerId={null}
          currentEquipmentId={nestedNewWorker.equipmentId || null}
          siteEquipment={siteEquipmentAll}
          occupiedTodayByEqId={occupiedTodayByEqId}
          draftSelectedByEqId={buildDraftSelectedByEqId(null, nestedCtx.requiresLiveCustody, true)}
          allowTransferOccupied={false}
          allowSelectingOccupied={nestedCtx.allowSelectingOccupied}
          onSelect={(chosenEqId) => {
            setNestedNewWorker((p) => ({ ...p, equipmentId: chosenEqId || '' }));
          }}
          onCreateOrRestoreCode={(code) => handleSmartCreateOrRestoreEquipment(code, '__nested_new_worker__')}
          onClose={() => setAddWorkerEqPickerOpen(false)}
        />
      );
    })()}
    </>
  );
};

export const BulkCheckoutModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  workDate: string;
  selectedSiteId: string | null;
  filterShift?: WorkShiftId | 'unclassified' | null;
  operatorScopeId?: string | null;
  restoredDraft?: WebCheckOutDraft | null;
  onDraftChanged?: () => void;
  onClose: () => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}> = ({
  open,
  dataset,
  workDate: initialWorkDate,
  selectedSiteId,
  filterShift = null,
  operatorScopeId = null,
  restoredDraft = null,
  onDraftChanged,
  onClose,
  onCommit,
  onRefresh
}) => {
  const today = todayVN();
  const effectiveSiteId = selectedSiteId || findDefaultSiteId(dataset) || null;
  const effectiveSiteObj = useMemo(
    () => (effectiveSiteId ? dataset.sites.find((s) => s.id === effectiveSiteId && !s.deletedAt) ?? null : null),
    [dataset.sites, effectiveSiteId]
  );
  const siteShiftConfig = useMemo(() => resolveSiteShiftConfig(effectiveSiteObj), [effectiveSiteObj]);
  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const initialSavedDraft = useMemo(
    () => restoredDraft || loadWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [open, effectiveSiteId, operatorScopeId]
  );
  const initialHasDraft = Boolean(
    initialSavedDraft &&
      (hasMeaningfulWebCheckOutDraftChanges(initialSavedDraft) ||
        Object.keys(initialSavedDraft.failedMessagesBySessionId || {}).length > 0)
  );

  const [draftId] = useState<string>(() => (initialHasDraft && initialSavedDraft ? initialSavedDraft.draftId : newUUID()));
  const [draftCreatedAt] = useState<string>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.createdAt : new Date().toISOString()
  );
  const [workDate] = useState<string>(() => (initialHasDraft && initialSavedDraft ? initialSavedDraft.workDate : initialWorkDate));
  const effectiveFilterShift: WorkShiftId | 'unclassified' | null =
    initialHasDraft && initialSavedDraft && isValidWorkShiftId(initialSavedDraft.shift)
      ? initialSavedDraft.shift
      : filterShift;
  const shiftBoundEnd = isValidWorkShiftId(effectiveFilterShift)
    ? siteShiftConfig[effectiveFilterShift].endMinute
    : null;
  const isToday = workDate === today;
  const isPreviousDayRestoredDraft = workDate < today;
  const nowMin = nowMinuteOfDayVN();
  const suggested = isToday
    ? clampedSuggestedCheckoutMinute(nowMin, 0, shiftBoundEnd)
    : (shiftBoundEnd ?? 17 * 60);

  const [selectedIds, setSelectedIds] = useState<string[]>(() =>
    initialHasDraft && initialSavedDraft ? [...initialSavedDraft.selectedSessionIds] : []
  );
  const [endMinute, setEndMinute] = useState<number>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.sharedEndMinute : suggested
  );
  const [useCurrentTime, setUseCurrentTime] = useState<boolean>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.useCurrentTime : false
  );
  const [didManuallyEditSharedEnd, setDidManuallyEditSharedEnd] = useState<boolean>(() =>
    initialHasDraft && initialSavedDraft ? initialSavedDraft.didManuallyEditSharedEnd : false
  );
  const [customEndMap, setCustomEndMap] = useState<Record<string, number>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.customEndMap } : {}
  );
  const [searchQuery, setSearchQuery] = useState('');
  const [sortBy, setSortBy] = useState<CheckOutSortOption>(() => loadCheckOutSortOption());
  const [error, setError] = useState<string | null>(null);
  const [draftStorageError, setDraftStorageError] = useState<string | null>(null);
  const [revalidationConflicts, setRevalidationConflicts] = useState<WebCheckOutDraftConflict[]>([]);
  const [materiallyChangedIds, setMateriallyChangedIds] = useState<string[]>([]);
  const [failedMessagesBySessionId, setFailedMessagesBySessionId] = useState<Record<string, string>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.failedMessagesBySessionId } : {}
  );
  const [groupFeedback, setGroupFeedback] = useState<{
    summary: string;
    succeededCount: number;
    failures: BulkGroupFailureItem[];
  } | null>(null);
  const [saving, setSaving] = useState(false);
  const submittingRef = useRef(false);
  const [showCancelConfirm, setShowCancelConfirm] = useState(false);

  const [unresolvedMap, setUnresolvedMap] = useState<Record<string, UnresolvedCheckoutGroup>>(() =>
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.unresolvedMap } : {}
  );
  const unresolvedRef = useRef<Record<string, UnresolvedCheckoutGroup>>(unresolvedMap);
  const retainedMetaRef = useRef<Record<string, WebCheckOutSessionContext>>(
    initialHasDraft && initialSavedDraft ? { ...initialSavedDraft.sessionContextMap } : {}
  );
  const finishedOrDiscardedRef = useRef(false);
  const lastSavedFingerprintRef = useRef<string>(
    initialHasDraft && initialSavedDraft ? webCheckOutDraftContentFingerprint(initialSavedDraft) : '__empty__'
  );
  const onDraftChangedRef = useRef(onDraftChanged);
  onDraftChangedRef.current = onDraftChanged;

  const syncUnresolved = (next: Record<string, UnresolvedCheckoutGroup>) => {
    unresolvedRef.current = next;
    setUnresolvedMap(next);
  };

  const activeItems = useMemo(() => {
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    return dataset.sessions
      .filter((s) => {
        if (s.deletedAt || s.workDate !== workDate || s.state !== 'active') return false;
        if (effectiveSiteId && !sessionMatchesSite(s, effectiveSiteId, legacyDefaultSiteId)) return false;
        if (effectiveFilterShift === 'unclassified') {
          return !isValidWorkShiftId(s.shift);
        }
        if (isValidWorkShiftId(effectiveFilterShift)) {
          return s.shift === effectiveFilterShift;
        }
        return true;
      })
      .map((s) => ({ session: s, worker: workerById.get(s.workerId) }))
      .filter((x): x is { session: AttendanceSession; worker: Worker } => Boolean(x.worker))
      .sort((a, b) => compareWorkers(a.worker, b.worker));
  }, [dataset, workDate, effectiveSiteId, legacyDefaultSiteId, effectiveFilterShift]);

  const captureBaselineContextIfMissing = (sid: string) => {
    if (retainedMetaRef.current[sid]) return;
    const item = activeItems.find((x) => x.session.id === sid);
    if (!item) return;
    retainedMetaRef.current[sid] = buildWebCheckOutSessionContext(
      dataset,
      item.session,
      workerDisplayName(item.worker)
    );
  };

  const buildSnapshotNow = (overrides?: Partial<WebCheckOutDraft>): WebCheckOutDraft => {
    const activeById = new Map(activeItems.map((x) => [x.session.id, x]));
    const contexts: Record<string, WebCheckOutSessionContext> = { ...retainedMetaRef.current };
    const currentSelected = overrides?.selectedSessionIds ?? selectedIds;
    // P1-2: NEVER overwrite an existing baseline sessionContextMap[sid] with freshly fetched dataset!
    // Only initialize context the first time a session is selected so remote edits remain detectable.
    for (const sid of currentSelected) {
      if (contexts[sid]) continue;
      const item = activeById.get(sid);
      if (item) {
        const initialCtx = buildWebCheckOutSessionContext(
          dataset,
          item.session,
          workerDisplayName(item.worker)
        );
        contexts[sid] = initialCtx;
        retainedMetaRef.current[sid] = initialCtx;
      }
    }
    return {
      version: 1,
      workflowType: 'checkout',
      draftId,
      ...(operatorScopeId ? { operatorScopeId } : {}),
      siteId: effectiveSiteId,
      workDate,
      ...(isValidWorkShiftId(effectiveFilterShift) ? { shift: effectiveFilterShift } : {}),
      selectedSessionIds: currentSelected,
      sessionContextMap: contexts,
      sharedEndMinute: endMinute,
      useCurrentTime,
      didManuallyEditSharedEnd,
      customEndMap,
      unresolvedMap: unresolvedRef.current,
      failedMessagesBySessionId,
      validationMessage: revalidationConflicts.length > 0 ? revalidationConflicts.map((c) => c.message).join('\n') : null,
      createdAt: draftCreatedAt,
      updatedAt: new Date().toISOString(),
      ...overrides
    };
  };

  const acknowledgeMaterialChanges = () => {
    // Bind acknowledgment strictly to the EXACT currently reviewed live session & custody snapshot.
    // Never maintain a permanent session-ID bypass set so any subsequent remote edit is immediately blocked!
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    const updatedContexts = acknowledgeWebCheckOutMaterialChanges(
      retainedMetaRef.current,
      dataset,
      materiallyChangedIds,
      (workerId, fallback) => {
        const w = workerById.get(workerId);
        return w ? workerDisplayName(w) : fallback;
      }
    );
    retainedMetaRef.current = updatedContexts;
    const nextFailed = { ...failedMessagesBySessionId };
    for (const sid of materiallyChangedIds) {
      delete nextFailed[sid];
    }
    setFailedMessagesBySessionId(nextFailed);
    const refreshedSnap = buildSnapshotNow({
      sessionContextMap: { ...retainedMetaRef.current },
      failedMessagesBySessionId: nextFailed
    });
    const reval = revalidateWebCheckOutDraft(refreshedSnap, dataset);
    setRevalidationConflicts(reval.conflicts);
    setMateriallyChangedIds(reval.materiallyChangedActiveSessionIds);
  };

  // Revalidate checkout draft on open AND whenever authoritative dataset updates while modal stays open!
  useEffect(() => {
    if (!open || finishedOrDiscardedRef.current) return;
    if (selectedIds.length === 0 && Object.keys(unresolvedRef.current).length === 0) {
      setRevalidationConflicts([]);
      setMateriallyChangedIds([]);
      return;
    }
    const snap = buildSnapshotNow();
    const reval = revalidateWebCheckOutDraft(snap, dataset);
    setRevalidationConflicts(reval.conflicts);
    setMateriallyChangedIds(reval.materiallyChangedActiveSessionIds);
    if (reval.confirmedCompletedSessionIds.length > 0) {
      const { nextDraft } = applyWebCheckOutDraftRevalidation(snap, reval);
      if (!nextDraft) {
        finishedOrDiscardedRef.current = true;
        clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
        lastSavedFingerprintRef.current = '__empty__';
        onDraftChangedRef.current?.();
      } else {
        setSelectedIds(nextDraft.selectedSessionIds);
        setCustomEndMap(nextDraft.customEndMap);
        syncUnresolved(nextDraft.unresolvedMap);
        setFailedMessagesBySessionId(nextDraft.failedMessagesBySessionId);
      }
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, dataset.latestSeq, dataset.sessions, dataset.equipmentAssignments]);

  // Zero-loop autosave (writes strictly when content fingerprint excluding updatedAt changes)
  const currentDraftSnapshot = buildSnapshotNow();
  const currentFingerprint = hasMeaningfulWebCheckOutDraftChanges(currentDraftSnapshot)
    ? webCheckOutDraftContentFingerprint(currentDraftSnapshot)
    : '__empty__';

  useEffect(() => {
    if (!open || finishedOrDiscardedRef.current) return;
    if (currentFingerprint === lastSavedFingerprintRef.current) return;
    if (currentFingerprint === '__empty__') {
      clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
      lastSavedFingerprintRef.current = '__empty__';
      setDraftStorageError(null);
      onDraftChangedRef.current?.();
      return;
    }
    const saved = saveWebCheckOutDraft(currentDraftSnapshot);
    if (!saved.ok) {
      setDraftStorageError(saved.error);
    } else {
      lastSavedFingerprintRef.current = currentFingerprint;
      setDraftStorageError(null);
      onDraftChangedRef.current?.();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, currentFingerprint, effectiveSiteId, operatorScopeId]);

  const displayItems = useMemo(() => {
    const activeById = new Map(activeItems.map((x) => [x.session.id, x]));
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    const extras: Array<{
      sessionId: string;
      worker: Worker | null;
      label: string;
      startMinute: number | null;
      equipmentCode: string | null;
      activeItem: { session: AttendanceSession; worker: Worker } | null;
      isUnresolved: boolean;
      disappearedFromActive: boolean;
      failureMessage: string | null;
    }> = [];

    for (const item of activeItems) {
      const eq = dataset.equipment.find((e) => e.id === item.session.equipmentId);
      extras.push({
        sessionId: item.session.id,
        worker: item.worker,
        label: workerDisplayName(item.worker),
        startMinute: item.session.startMinute,
        equipmentCode: eq?.code || null,
        activeItem: item,
        isUnresolved: item.session.id in unresolvedMap,
        disappearedFromActive: false,
        failureMessage: failedMessagesBySessionId[item.session.id] || null
      });
    }

    const extraIds = Array.from(new Set([...selectedIds, ...Object.keys(unresolvedMap)]));
    for (const sid of extraIds) {
      if (activeById.has(sid)) continue;
      const unres = unresolvedMap[sid];
      const retained = retainedMetaRef.current[sid];
      const workerId = unres?.workerId || retained?.workerId || '';
      const worker = workerById.get(workerId) || null;
      extras.push({
        sessionId: sid,
        worker,
        label: worker ? workerDisplayName(worker) : unres?.label || retained?.label || 'Nhân công',
        startMinute: unres?.startMinute ?? retained?.startMinute ?? null,
        equipmentCode: unres?.equipmentCode ?? retained?.equipmentCode ?? null,
        activeItem: null,
        isUnresolved: Boolean(unres),
        disappearedFromActive: true,
        failureMessage: failedMessagesBySessionId[sid] || null
      });
    }
    return extras;
  }, [activeItems, selectedIds, unresolvedMap, failedMessagesBySessionId, dataset.workers, dataset.equipment]);

  const trimmedQuery = searchQuery.trim();
  const filteredDisplayItems = useMemo(() => {
    const matching = trimmedQuery
      ? displayItems.filter((item) => {
          if (item.worker && matchesSearch(trimmedQuery, workerSearchableText(item.worker))) return true;
          if (matchesSearch(trimmedQuery, item.label)) return true;
          if (item.equipmentCode && matchesSearch(trimmedQuery, item.equipmentCode)) return true;
          return false;
        })
      : displayItems;
    return sortCheckOutItems(matching, sortBy);
  }, [displayItems, trimmedQuery, sortBy]);

  const hiddenSelectedCount = useMemo(() => {
    if (!trimmedQuery) return 0;
    const visibleSet = new Set(filteredDisplayItems.map((x) => x.sessionId));
    return selectedIds.filter((sid) => !visibleSet.has(sid)).length;
  }, [trimmedQuery, filteredDisplayItems, selectedIds]);

  const hiddenUnresolvedCount = useMemo(() => {
    if (!trimmedQuery) return 0;
    const visibleSet = new Set(filteredDisplayItems.map((x) => x.sessionId));
    return Object.keys(unresolvedMap).filter((sid) => !visibleSet.has(sid)).length;
  }, [trimmedQuery, filteredDisplayItems, unresolvedMap]);

  const hasUnresolved = Object.keys(unresolvedMap).length > 0;
  const hasMeaningfulChanges = hasMeaningfulWebCheckOutDraftChanges(currentDraftSnapshot);
  const isFiltering = trimmedQuery.length > 0;
  const allVisibleSelected =
    filteredDisplayItems.length > 0 && filteredDisplayItems.every((item) => selectedIds.includes(item.sessionId));

  const requestClose = () => {
    if (hasMeaningfulChanges) {
      setShowCancelConfirm(true);
    } else {
      finishedOrDiscardedRef.current = true;
      clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
      lastSavedFingerprintRef.current = '__empty__';
      onDraftChangedRef.current?.();
      onClose();
    }
  };

  const handleSaveDraftAndExit = () => {
    const snap = buildSnapshotNow();
    if (hasMeaningfulWebCheckOutDraftChanges(snap)) {
      const res = saveWebCheckOutDraft(snap);
      if (!res.ok) {
        setDraftStorageError(res.error);
        // Close confirmation dialog so error banner is immediately visible while keeping Ra ca open!
        setShowCancelConfirm(false);
        return;
      }
      lastSavedFingerprintRef.current = webCheckOutDraftContentFingerprint(snap);
      onDraftChangedRef.current?.();
    }
    setShowCancelConfirm(false);
    onClose();
  };

  const handleDiscardDraft = () => {
    const snap = buildSnapshotNow();
    const preserved = discardOrdinaryWebCheckOutWork(snap);
    if (preserved) {
      saveWebCheckOutDraft(preserved);
      lastSavedFingerprintRef.current = webCheckOutDraftContentFingerprint(preserved);
    } else {
      finishedOrDiscardedRef.current = true;
      clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
      lastSavedFingerprintRef.current = '__empty__';
    }
    onDraftChangedRef.current?.();
    setShowCancelConfirm(false);
    onClose();
  };

  const toggle = (sid: string) => {
    setSelectedIds((prev) => {
      if (prev.includes(sid)) {
        // Never allow silently wiping an unresolved submitted checkout by unchecking
        if (sid in unresolvedRef.current) return prev;
        delete retainedMetaRef.current[sid];
        setCustomEndMap((p) => {
          const c = { ...p };
          delete c[sid];
          return c;
        });
        return prev.filter((x) => x !== sid);
      }
      captureBaselineContextIfMissing(sid);
      return [...prev, sid];
    });
  };

  const handleConfirm = async () => {
    if (submittingRef.current || saving || selectedIds.length === 0 || isPreviousDayRestoredDraft) return;
    submittingRef.current = true;
    setError(null);
    try {
      const activeById = new Map(activeItems.map((x) => [x.session.id, x]));
      const selectedEntries = selectedIds.filter((sid) => activeById.has(sid) || sid in unresolvedRef.current);
      if (selectedEntries.length === 0) {
        setError('Chọn ít nhất một nhân công để kết thúc phiên.');
        return;
      }

      const groups: SyncOperationGroup[] = [];
      const submittedMeta: Array<{ sessionId: string; workerId: string; label: string }> = [];
      const localBlockedFailures: BulkGroupFailureItem[] = [];
      const alreadyConfirmedIds: string[] = [];
      const effectiveSharedEnd = isToday && useCurrentTime ? nowMinuteOfDayVN() : endMinute;

      // Resolve the requested targetEnd per session:
      // For unresolved submissions, passive clock ticking / useCurrentTime MUST NEVER alter unresolved.targetEnd!
      const resolveRequestedTargetEnd = (sid: string): number => {
        const unresolved = unresolvedRef.current[sid];
        if (unresolved) {
          if (sid in customEndMap) return customEndMap[sid];
          if (didManuallyEditSharedEnd && !useCurrentTime) return endMinute;
          return unresolved.targetEnd;
        }
        return sid in customEndMap ? customEndMap[sid] : effectiveSharedEnd;
      };

      let needsAuthRefresh = false;
      for (const sid of selectedEntries) {
        const unresolved = unresolvedRef.current[sid];
        if (!unresolved) continue;
        const targetEnd = resolveRequestedTargetEnd(sid);
        if (targetEnd !== unresolved.targetEnd) {
          needsAuthRefresh = true;
          break;
        }
      }

      let freshDataset: AppDataset | null = null;
      if (needsAuthRefresh) {
        if (!onRefresh) {
          setError('Không thể đối soát máy chủ trước khi đổi giờ ra cho thao tác đang chờ. Vui lòng tải lại dữ liệu.');
          return;
        }
        setSaving(true);
        freshDataset = await onRefresh().catch(() => null);
        if (!freshDataset) {
          setSaving(false);
          setError('Không thể kết nối máy chủ để đối soát lần gửi trước. Vui lòng thử lại khi có mạng.');
          return;
        }
      }

      const activeDataset = freshDataset || dataset;
      const nextUnresolved: Record<string, UnresolvedCheckoutGroup> = { ...unresolvedRef.current };
      const nextCustomFrozen: Record<string, number> = { ...customEndMap };

      for (const sid of selectedEntries) {
        const targetEnd = resolveRequestedTargetEnd(sid);
        const plan = planBulkCheckoutGroupRetry({
          sessionId: sid,
          targetEnd,
          unresolved: nextUnresolved[sid],
          activeItem: activeById.get(sid),
          freshDataset
        });

        if (plan.mode === 'replay_unresolved') {
          groups.push(plan.group);
          submittedMeta.push(plan.meta);
          continue;
        }
        if (plan.mode === 'already_confirmed') {
          alreadyConfirmedIds.push(sid);
          delete nextUnresolved[sid];
          delete retainedMetaRef.current[sid];
          delete nextCustomFrozen[sid];
          continue;
        }
        if (plan.mode === 'reconcile_conflict') {
          localBlockedFailures.push({
            key: sid,
            label: plan.label,
            reason: plan.reason
          });
          continue;
        }
        if (plan.mode === 'need_refresh') {
          throw new DomainValidationError('Không thể đối soát lần gửi trước. Vui lòng thử lại.');
        }
        if (plan.mode === 'missing_session') {
          continue;
        }

        // ALWAYS validate exact reviewed baseline context BEFORE building fresh checkout ops!
        // Zero permanent session-ID bypass: if another remote change occurred AFTER an earlier review,
        // `detectWebCheckOutSessionContextMismatch` immediately blocks ONLY this session while unaffected
        // sessions in the same batch proceed cleanly.
        const baseline = retainedMetaRef.current[sid];
        if (baseline && !plan.clearUnresolved) {
          const changeReasons = detectWebCheckOutSessionContextMismatch(baseline, plan.session, activeDataset);
          if (changeReasons.length > 0) {
            localBlockedFailures.push({
              key: sid,
              label: workerDisplayName(plan.worker),
              reason: `Dữ liệu phiên đã thay đổi (${changeReasons.join(', ')}). Hãy bấm "Đã kiểm tra — dùng dữ liệu mới" trước khi ra ca.`
            });
            continue;
          }
        }

        if (plan.clearUnresolved) {
          delete nextUnresolved[sid];
        }
        const ops = buildCheckoutSessionOps(activeDataset, plan.session, targetEnd);
        const eq = activeDataset.equipment.find((e) => e.id === plan.session.equipmentId);
        const activeAssign = activeDataset.equipmentAssignments.find(
          (a) => !a.deletedAt && a.returnedAt == null && a.sessionId === sid
        );
        nextUnresolved[sid] = {
          sessionId: sid,
          workerId: plan.worker.id,
          label: plan.worker.fullName,
          targetEnd,
          baseRevision: plan.session.revision,
          startMinute: plan.session.startMinute,
          equipmentId: plan.session.equipmentId,
          equipmentCode: eq?.code || null,
          assignmentId: activeAssign?.id ?? null,
          assignmentBaseRevision: activeAssign?.revision ?? null,
          operations: ops
        };
        nextCustomFrozen[sid] = targetEnd;
        if (!retainedMetaRef.current[sid] || plan.clearUnresolved) {
          retainedMetaRef.current[sid] = buildWebCheckOutSessionContext(
            activeDataset,
            plan.session,
            workerDisplayName(plan.worker)
          );
        }
        groups.push({
          workerId: plan.worker.id,
          label: plan.worker.fullName,
          operations: ops
        });
        submittedMeta.push({
          sessionId: sid,
          workerId: plan.worker.id,
          label: plan.worker.fullName
        });
      }

      if (alreadyConfirmedIds.length > 0) {
        const confirmedSet = new Set(alreadyConfirmedIds);
        setSelectedIds((prev) => prev.filter((id) => !confirmedSet.has(id)));
      }

      if (groups.length === 0) {
        if (localBlockedFailures.length > 0) {
          const nextFailed = { ...failedMessagesBySessionId };
          for (const f of localBlockedFailures) nextFailed[f.key] = f.reason;
          setFailedMessagesBySessionId(nextFailed);
          setGroupFeedback({
            summary:
              alreadyConfirmedIds.length > 0
                ? `Đã đối chiếu ${alreadyConfirmedIds.length} phiên đã hoàn tất; còn ${localBlockedFailures.length} phiên cần kiểm tra.`
                : `Có ${localBlockedFailures.length} phiên cần kiểm tra lại trước khi ra ca.`,
            succeededCount: alreadyConfirmedIds.length,
            failures: localBlockedFailures
          });
          syncUnresolved(nextUnresolved);
        } else if (alreadyConfirmedIds.length > 0) {
          syncUnresolved(nextUnresolved);
          if (Object.keys(nextUnresolved).length === 0 && selectedIds.every((id) => alreadyConfirmedIds.includes(id))) {
            finishedOrDiscardedRef.current = true;
            clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
            lastSavedFingerprintRef.current = '__empty__';
            onDraftChangedRef.current?.();
            onClose();
          }
        } else {
          setError('Chọn ít nhất một nhân công để kết thúc phiên.');
        }
        return;
      }

      // MANDATORY PRE-COMMIT DURABILITY GATE: persist exact operationIds & frozen targetEnd BEFORE network push!
      const preCommitDraft = buildSnapshotNow({
        customEndMap: nextCustomFrozen,
        unresolvedMap: nextUnresolved,
        sessionContextMap: { ...retainedMetaRef.current }
      });
      const preSaved = saveWebCheckOutDraft(preCommitDraft);
      if (!preSaved.ok) {
        setDraftStorageError(preSaved.error);
        setError(`${preSaved.error} Đã dừng gửi để tránh mất dữ liệu đối chiếu.`);
        return;
      }
      lastSavedFingerprintRef.current = webCheckOutDraftContentFingerprint(preCommitDraft);
      setCustomEndMap(nextCustomFrozen);
      syncUnresolved(nextUnresolved);
      onDraftChangedRef.current?.();

      setSaving(true);
      let capturedOutcome: GroupedCommitOutcome | null = null;
      const scheduledGroupCount = submittedMeta.filter((m) => {
        const target = nextCustomFrozen[m.sessionId] ?? endMinute;
        return isScheduledCheckoutTarget(workDate, target);
      }).length;
      const immediateGroupCount = Math.max(0, groups.length - scheduledGroupCount);
      const bulkToastMsg =
        scheduledGroupCount > 0 && immediateGroupCount > 0
          ? `Đã ra ca ngay ${immediateGroupCount} · Đặt lịch tự ra ca ${scheduledGroupCount}`
          : scheduledGroupCount > 0
            ? `Đã đặt lịch tự ra ca cho ${scheduledGroupCount} nhân công`
            : `Đã trả máy & ra ca cho ${groups.length} nhân công`;
      const ok = await onCommit([], bulkToastMsg, {
        groups,
        onGroupOutcome: (outcome) => {
          capturedOutcome = outcome;
        }
      });
      const resolvedOutcome = capturedOutcome as GroupedCommitOutcome | null;
      if (resolvedOutcome) {
        const reconciled = reconcileBulkCheckoutDraft(
          { selectedIds, customEndMap: nextCustomFrozen },
          submittedMeta,
          resolvedOutcome
        );
        let nextPrunedUnres = unresolvedRef.current;
        const combinedFailures: BulkGroupFailureItem[] = [...reconciled.failedItems, ...localBlockedFailures];
        if (!resolvedOutcome.networkError && resolvedOutcome.groupResults.length > 0) {
          const pruned = { ...unresolvedRef.current };
          const nextFailed: Record<string, string> = {};
          for (const sid of [...reconciled.succeededKeys, ...alreadyConfirmedIds]) {
            delete pruned[sid];
            delete retainedMetaRef.current[sid];
          }
          for (const item of reconciled.failedItems) {
            delete pruned[item.key];
            nextFailed[item.key] = item.reason;
          }
          for (const item of localBlockedFailures) {
            nextFailed[item.key] = item.reason;
          }
          nextPrunedUnres = pruned;
          syncUnresolved(pruned);
          setFailedMessagesBySessionId(nextFailed);
        }
        const confirmedSet = new Set([...reconciled.succeededKeys, ...alreadyConfirmedIds]);
        const remainingSelected = reconciled.nextDraft.selectedIds.filter((id) => !confirmedSet.has(id));
        setSelectedIds(remainingSelected);
        setCustomEndMap(reconciled.nextDraft.customEndMap);
        const stillHasUnresolved = hasUnresolvedWebCheckOutOperations({ unresolvedMap: nextPrunedUnres });
        if (reconciled.shouldClose && combinedFailures.length === 0 && !stillHasUnresolved && remainingSelected.length === 0) {
          finishedOrDiscardedRef.current = true;
          clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
          lastSavedFingerprintRef.current = '__empty__';
          onDraftChangedRef.current?.();
          setGroupFeedback(null);
          onClose();
        } else if (reconciled.summaryMessage || combinedFailures.length > 0) {
          setGroupFeedback({
            summary:
              reconciled.summaryMessage ||
              `Đã ra ca ${reconciled.succeededCount + alreadyConfirmedIds.length} phiên; còn ${combinedFailures.length} phiên cần kiểm tra.`,
            succeededCount: reconciled.succeededCount + alreadyConfirmedIds.length,
            failures: combinedFailures
          });
        }
      } else if (ok && localBlockedFailures.length === 0) {
        finishedOrDiscardedRef.current = true;
        syncUnresolved({});
        retainedMetaRef.current = {};
        clearWebCheckOutDraft(effectiveSiteId, undefined, operatorScopeId);
        lastSavedFingerprintRef.current = '__empty__';
        onDraftChangedRef.current?.();
        setGroupFeedback(null);
        onClose();
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể ra ca hàng loạt.');
    } finally {
      submittingRef.current = false;
      setSaving(false);
    }
  };

  const hasInvalidCheckoutTime = useMemo(() => {
    for (const sid of selectedIds) {
      const item = displayItems.find((x) => x.sessionId === sid);
      if (!item || item.startMinute == null) continue;
      const effEnd = sid in customEndMap ? customEndMap[sid] : endMinute;
      if (effEnd <= item.startMinute) return true;
    }
    return false;
  }, [selectedIds, displayItems, customEndMap, endMinute]);

  const confirmButtonLabel = saving
    ? 'Đang lưu...'
    : selectedIds.length > 0
      ? `Xong (${selectedIds.length})`
      : 'Xong';

  return (
    <>
    <Modal
      open={open}
      title={
        isValidWorkShiftId(effectiveFilterShift)
          ? `Ra ca · ${SHIFT_SHORT_LABELS_VN[effectiveFilterShift]}`
          : 'Ra ca'
      }
      onClose={requestClose}
      maxWidthClass="max-w-lg"
      mobileFullScreen
      compactHeader
      hideCloseIcon
      stickySubheader={
        displayItems.length > 0 ? (
          <div className="px-3.5 sm:px-4 pt-2 pb-2 border-b border-[var(--color-border)] bg-[var(--color-surface-elevated)] space-y-2">
            <div className="relative">
              <Search className="w-4 h-4 text-[var(--color-ink-muted)] absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none" />
              <input
                type="text"
                data-testid="bulk-checkout-search"
                placeholder="Tìm tên, năm sinh, CCCD, mã máy…"
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                className="w-full min-h-10 pl-9 pr-8 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[0.875rem] text-[var(--color-ink-primary)]"
              />
              {searchQuery && (
                <button
                  type="button"
                  data-testid="bulk-checkout-search-clear"
                  onClick={() => setSearchQuery('')}
                  aria-label="Xóa từ khóa tìm kiếm"
                  className="absolute right-2.5 top-1/2 -translate-y-1/2 text-[var(--color-ink-muted)] hover:text-[var(--color-ink-primary)] cursor-pointer"
                >
                  <X className="w-4 h-4" />
                </button>
              )}
            </div>
            <TimePickerControl
              label="Giờ ra chung"
              value={endMinute}
              testId="checkout-shared-end"
              onChange={(m) => {
                if (m !== null && m !== endMinute) {
                  setEndMinute(m);
                  setUseCurrentTime(false);
                  setDidManuallyEditSharedEnd(true);
                }
              }}
            />
          </div>
        ) : undefined
      }
      headerLeft={
        <button
          type="button"
          data-testid="checkout-cancel-btn"
          onClick={requestClose}
          className="min-h-10 px-2.5 rounded-[9px] text-[0.9375rem] font-medium text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] hover:bg-[var(--color-surface-muted)] il-transition cursor-pointer"
        >
          Hủy
        </button>
      }
      headerRight={
        <button
          type="button"
          data-testid="checkout-submit-btn"
          disabled={saving || selectedIds.length === 0 || isPreviousDayRestoredDraft || hasInvalidCheckoutTime}
          onClick={handleConfirm}
          className="min-h-10 px-3.5 rounded-[9px] il-btn-primary disabled:opacity-40 text-[0.875rem] font-semibold tabular-nums whitespace-nowrap cursor-pointer"
        >
          {confirmButtonLabel}
        </button>
      }
    >
      {draftStorageError && (
        <div className="p-2.5 rounded-[9px] bg-[var(--color-warning-bg)] border border-[var(--color-warning-border)] text-xs text-[var(--color-warning)] font-medium">
          {draftStorageError}
        </div>
      )}

      {isPreviousDayRestoredDraft && (
        <div className="p-2.5 rounded-[9px] bg-[var(--color-warning-bg)] border border-[var(--color-warning-border)] text-xs text-[var(--color-ink-primary)]">
          <p className="font-semibold text-[var(--color-warning)]">
            Bản nháp Ra ca thuộc ngày {displayDDMMYYYY(workDate)} (ngày trước)
          </p>
          <p className="mt-0.5 text-[var(--color-ink-secondary)]">
            Phiên ngày cũ đã tự chuyển sang Chưa chốt giờ. Mở Chi tiết chấm công ngày {displayDDMMYYYY(workDate)} để bổ sung giờ ra thực tế.
          </p>
        </div>
      )}

      {revalidationConflicts.length > 0 && (
        <div
          data-testid="checkout-revalidation-conflicts"
          className="p-2.5 rounded-[9px] bg-[var(--color-warning-bg)] border border-[var(--color-warning-border)] text-xs space-y-2"
        >
          <p className="font-semibold text-[var(--color-warning)]">
            Cần kiểm tra {revalidationConflicts.length} thay đổi từ khi lưu nháp
          </p>
          <ul className="list-disc pl-4 space-y-0.5 text-[var(--color-ink-secondary)]">
            {revalidationConflicts.map((c) => (
              <li key={c.id}>{c.message}</li>
            ))}
          </ul>
          {materiallyChangedIds.length > 0 && (
            <button
              type="button"
              data-testid="checkout-ack-material-changes-btn"
              onClick={acknowledgeMaterialChanges}
              className="h-8 px-3 rounded-[7px] il-btn-soft-primary text-[0.75rem] font-semibold inline-flex items-center gap-1.5 cursor-pointer"
            >
              <Check className="w-3.5 h-3.5" />
              <span>Đã kiểm tra — dùng dữ liệu mới</span>
            </button>
          )}
        </div>
      )}

      {isToday && endMinute > nowMin && (
        <div
          data-testid="bulk-checkout-scheduled-hint"
          className="p-2.5 rounded-[9px] bg-[var(--color-primary-soft)] text-xs text-[var(--color-ink-secondary)]"
        >
          Giờ ra sau hiện tại (<strong className="text-[var(--color-primary-text)] tabular-nums">{formatWallClockVietnamese(endMinute)}</strong>) sẽ đặt lịch tự ra ca — phiên vẫn đang làm và giữ máy đến đúng giờ hẹn.
        </div>
      )}

      {groupFeedback && (
        <div
          data-testid="bulk-checkout-feedback"
          className={`p-3 rounded-[9px] border text-xs space-y-1.5 ${
            groupFeedback.succeededCount > 0
              ? 'bg-[var(--color-warning-bg)] border-[var(--color-warning-border)] text-[var(--color-ink-primary)]'
              : 'bg-[var(--color-destructive-bg)] border-[var(--color-destructive-border)] text-[var(--color-destructive)]'
          }`}
        >
          <p className="font-semibold">{groupFeedback.summary}</p>
          {groupFeedback.failures.length > 0 && (
            <ul className="space-y-0.5 pl-3 list-disc">
              {groupFeedback.failures.map((item) => (
                <li key={item.key}>
                  <strong>{item.label}:</strong> {item.reason}
                </li>
              ))}
            </ul>
          )}
        </div>
      )}

      {displayItems.length > 0 && (
        <div className="space-y-2">

          <div
            role="group"
            aria-label="Sắp xếp danh sách ra ca"
            className="grid grid-cols-2 gap-1 p-1 rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface-muted)]"
          >
            {(
              [
                { id: 'name' as const, label: 'Theo tên', testId: 'bulk-checkout-sort-name' },
                { id: 'equipment' as const, label: 'Theo mã máy', testId: 'bulk-checkout-sort-equipment' }
              ]
            ).map((opt) => {
              const active = sortBy === opt.id;
              return (
                <button
                  key={opt.id}
                  type="button"
                  data-testid={opt.testId}
                  aria-pressed={active}
                  onClick={() => {
                    setSortBy(opt.id);
                    saveCheckOutSortOption(opt.id);
                  }}
                  className={`min-h-9 px-3 rounded-[8px] text-[0.8125rem] il-transition cursor-pointer ${
                    active
                      ? 'bg-[var(--color-surface)] border border-[var(--color-primary-border)] text-[var(--color-primary-text)] font-semibold'
                      : 'border border-transparent text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] font-medium'
                  }`}
                >
                  {opt.label}
                </button>
              );
            })}
          </div>

          {hiddenUnresolvedCount > 0 && (
            <div
              data-testid="checkout-hidden-unresolved-banner"
              className="px-2.5 py-2 rounded-[9px] bg-[var(--color-warning-bg)] border border-[var(--color-warning-border)] flex items-center justify-between gap-2 text-xs"
            >
              <span className="font-medium text-[var(--color-warning)]">
                Còn {hiddenUnresolvedCount} thao tác chờ đối chiếu đang ẩn bởi bộ lọc
              </span>
              <button
                type="button"
                onClick={() => setSearchQuery('')}
                className="font-semibold text-[var(--color-primary-text)] hover:underline shrink-0 cursor-pointer"
              >
                Xem tất cả
              </button>
            </div>
          )}

          <div className="flex items-center justify-between text-xs">
            <span className="font-semibold text-[var(--color-ink-secondary)] tabular-nums" data-testid="bulk-checkout-selected-summary">
              {isFiltering
                ? `Khớp ${filteredDisplayItems.length}/${displayItems.length} · Đã chọn ${selectedIds.length}${hiddenSelectedCount > 0 ? ` (${hiddenSelectedCount} đang ẩn)` : ''}`
                : `Đã chọn ${selectedIds.length}/${displayItems.length}`}
            </span>
            {filteredDisplayItems.length > 0 && (
              <button
                type="button"
                data-testid="bulk-checkout-select-all-btn"
                onClick={() => {
                  if (allVisibleSelected) {
                    if (isFiltering) {
                      const visibleRemovable = new Set(
                        filteredDisplayItems
                          .map((x) => x.sessionId)
                          .filter((sid) => !(sid in unresolvedRef.current))
                      );
                      setSelectedIds((prev) => prev.filter((sid) => !visibleRemovable.has(sid)));
                      setCustomEndMap((prev) => {
                        const next = { ...prev };
                        for (const sid of visibleRemovable) {
                          delete next[sid];
                          delete retainedMetaRef.current[sid];
                        }
                        return next;
                      });
                    } else {
                      const keptUnres = selectedIds.filter((sid) => sid in unresolvedRef.current);
                      setSelectedIds(keptUnres);
                      setCustomEndMap((prev) => {
                        const next: Record<string, number> = {};
                        for (const sid of keptUnres) {
                          if (sid in prev) next[sid] = prev[sid];
                        }
                        return next;
                      });
                    }
                  } else {
                    const visibleIds = filteredDisplayItems.map((x) => x.sessionId);
                    for (const sid of visibleIds) captureBaselineContextIfMissing(sid);
                    setSelectedIds((prev) => Array.from(new Set([...prev, ...visibleIds])));
                  }
                }}
                className="font-semibold text-[var(--color-primary-text)] hover:underline cursor-pointer"
              >
                {isFiltering
                  ? allVisibleSelected
                    ? 'Bỏ chọn kết quả'
                    : `Chọn kết quả (${filteredDisplayItems.length})`
                  : allVisibleSelected
                    ? 'Bỏ chọn hết'
                    : 'Chọn tất cả'}
              </button>
            )}
          </div>
        </div>
      )}

      <div
        data-testid="bulk-checkout-session-list"
        className="rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface)] divide-y divide-[var(--color-hairline)]"
      >
        {displayItems.length === 0 ? (
          <p className="text-xs text-[var(--color-ink-muted)] p-4 text-center">Không có nhân công nào đang làm trong ngày này.</p>
        ) : filteredDisplayItems.length === 0 ? (
          <p className="text-xs text-[var(--color-ink-muted)] p-4 text-center">
            Không tìm thấy phiên đang làm nào khớp &ldquo;{trimmedQuery}&rdquo;. Các phiên đã chọn trước đó vẫn được giữ nguyên.
          </p>
        ) : (
          filteredDisplayItems.map((item) => {
            const sid = item.sessionId;
            const checked = selectedIds.includes(sid);
            const customMin = customEndMap[sid];
            const effectiveEndMin = customMin !== undefined ? customMin : endMinute;
            const rowEndInvalid = checked && item.startMinute != null && effectiveEndMin <= item.startMinute;
            return (
              <div
                key={sid}
                data-testid={`checkout-session-row-${sid}`}
                className={`px-2.5 py-2 space-y-1.5 il-transition ${checked ? 'bg-[var(--color-primary-soft)]/35' : ''}`}
              >
                <div className="flex items-center justify-between gap-2">
                  <label className="flex items-center gap-2 min-w-0 flex-1 cursor-pointer">
                    <input
                      type="checkbox"
                      checked={checked}
                      onChange={() => toggle(sid)}
                      className="w-4 h-4 rounded accent-[var(--color-primary)] shrink-0"
                    />
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-[var(--color-ink-primary)] leading-snug break-words">
                        {item.label}
                        {item.isUnresolved && (
                          <span className="ml-1.5 text-[11px] font-semibold text-[var(--color-warning)]">
                            (Chờ đối chiếu)
                          </span>
                        )}
                        {!item.isUnresolved && item.disappearedFromActive && (
                          <span className="ml-1.5 text-[11px] font-semibold text-[var(--color-destructive)]">
                            (Đã thay đổi)
                          </span>
                        )}
                      </p>
                      <p className="text-xs text-[var(--color-ink-secondary)] tabular-nums flex items-center gap-2 flex-wrap mt-0.5">
                        <span className="inline-flex items-center gap-1">
                          <Clock className="w-3 h-3 text-[var(--color-ink-muted)]" />
                          <span>{item.startMinute != null ? formatWallClockVietnamese(item.startMinute) : '?'}</span>
                        </span>
                        {isToday && item.startMinute != null && nowMin < item.startMinute && (
                          <span
                            className={`text-[11px] font-semibold ${
                              effectiveEndMin > nowMin && effectiveEndMin > item.startMinute
                                ? 'text-[var(--color-warning)]'
                                : 'text-[var(--color-destructive)]'
                            }`}
                          >
                            {effectiveEndMin > nowMin && effectiveEndMin > item.startMinute ? 'Sắp vào' : 'Chưa đến giờ vào'}
                          </span>
                        )}
                        {item.equipmentCode && (
                          <span className="inline-flex items-center gap-1 text-[var(--color-primary-text)] font-semibold">
                            <Camera className="w-3 h-3" />
                            {item.equipmentCode}
                          </span>
                        )}
                      </p>
                      {checked && isToday && !rowEndInvalid && effectiveEndMin > nowMin ? (
                        <p className="inline-flex items-center gap-1 text-[11px] font-semibold text-[var(--color-primary-text)] tabular-nums mt-0.5">
                          <Clock className="w-3 h-3 shrink-0" />
                          <span>Tự ra ca lúc {formatWallClockVietnamese(effectiveEndMin)}</span>
                        </p>
                      ) : item.activeItem?.session.scheduledEndMinute != null ? (
                        <p className="inline-flex items-center gap-1 text-[11px] font-semibold text-[var(--color-ink-secondary)] tabular-nums mt-0.5">
                          <Clock className="w-3 h-3 shrink-0" />
                          <span>Đã hẹn lúc {formatWallClockVietnamese(item.activeItem.session.scheduledEndMinute)}</span>
                        </p>
                      ) : null}
                    </div>
                  </label>

                  <div className="flex items-center gap-1 shrink-0">
                    {customMin !== undefined && (
                      <button
                        type="button"
                        data-testid={`checkout-reset-time-${sid}`}
                        onClick={() => {
                          setCustomEndMap((p) => {
                            const c = { ...p };
                            delete c[sid];
                            return c;
                          });
                        }}
                        aria-label={`Về giờ chung cho ${item.worker?.fullName || item.label}`}
                        title="Về giờ chung"
                        className="h-8 w-8 rounded-[8px] bg-[var(--color-surface-muted)] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] inline-flex items-center justify-center cursor-pointer"
                      >
                        <RotateCcw className="w-3.5 h-3.5" />
                      </button>
                    )}
                    <CombinedTimePicker
                      ariaLabel={`Giờ ra của ${item.worker?.fullName || item.label}`}
                      value={effectiveEndMin}
                      allowActive={false}
                      isOverridden={customMin !== undefined}
                      overrideTone="primary"
                      isInvalid={rowEndInvalid}
                      size="sm"
                      testId={`checkout-time-${sid}`}
                      onChange={(picked) => {
                        if (picked === null) return;
                        if (!checked) {
                          captureBaselineContextIfMissing(sid);
                          setSelectedIds((p) => (p.includes(sid) ? p : [...p, sid]));
                        }
                        if (picked === endMinute && !useCurrentTime) {
                          setCustomEndMap((p) => {
                            if (!(sid in p)) return p;
                            const c = { ...p };
                            delete c[sid];
                            return c;
                          });
                        } else {
                          setCustomEndMap((p) => (p[sid] === picked ? p : { ...p, [sid]: picked }));
                        }
                      }}
                    />
                  </div>
                </div>

                {rowEndInvalid && (
                  <p
                    data-testid={`checkout-invalid-time-${sid}`}
                    className="pl-6 text-[0.75rem] font-medium text-[var(--color-destructive)]"
                  >
                    Giờ ra ({formatWallClockVietnamese(effectiveEndMin)}) phải sau giờ vào ({item.startMinute != null ? formatWallClockVietnamese(item.startMinute) : ''}).
                  </p>
                )}

                {item.failureMessage && (
                  <p className="pl-6 text-[0.75rem] font-medium text-[var(--color-destructive)]">
                    {item.failureMessage}
                  </p>
                )}
              </div>
            );
          })
        )}
      </div>

      {error && <p className="text-xs text-[var(--color-destructive)] font-medium">{error}</p>}
    </Modal>

    {/* 3-Way Checkout Cancellation Confirmation with Owner-Approved `Xác nhận hủy` Wording */}
    <Modal
      open={showCancelConfirm}
      title="Chưa hoàn tất ra ca"
      subtitle={
        hasUnresolved
          ? 'Có thao tác ra ca đã gửi đang chờ đối chiếu'
          : selectedIds.length > 0
            ? `${selectedIds.length} phiên đang làm đã chọn để ra ca`
            : 'Có giờ ra ca đã chỉnh dở'
      }
      onClose={() => setShowCancelConfirm(false)}
      maxWidthClass="max-w-sm"
    >
      <div className="space-y-2">
        <button
          type="button"
          data-testid="checkout-cancel-confirm-continue"
          onClick={() => setShowCancelConfirm(false)}
          className="w-full min-h-11 px-4 rounded-[9px] il-btn-primary text-[0.9375rem] font-semibold cursor-pointer"
        >
          Tiếp tục nhập
        </button>
        <button
          type="button"
          data-testid="checkout-cancel-confirm-save-exit"
          onClick={handleSaveDraftAndExit}
          className="w-full min-h-11 px-4 rounded-[9px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-muted)] text-[0.9375rem] font-semibold text-[var(--color-ink-primary)] il-transition cursor-pointer"
        >
          Lưu nháp và thoát
        </button>
        {!hasUnresolved && (
          <button
            type="button"
            data-testid="checkout-cancel-confirm-discard"
            onClick={handleDiscardDraft}
            className="w-full min-h-10 px-4 rounded-[9px] text-[0.875rem] font-semibold text-[var(--color-destructive)] hover:bg-[var(--color-destructive-bg)] il-transition cursor-pointer"
          >
            Xác nhận hủy
          </button>
        )}
      </div>
      <p className="text-[0.75rem] text-[var(--color-ink-muted)] text-center pt-1">
        {hasUnresolved
          ? 'Không thể hủy khi còn thao tác ra ca đã gửi chưa đối chiếu.'
          : 'Bản nháp ra ca sẽ bị bỏ. Các phiên đã chốt trước đó không bị hoàn tác.'}
      </p>
    </Modal>
    </>
  );
};
