import React, { useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  Camera,
  Check,
  ChevronDown,
  Clock,
  Pencil,
  Plus,
  RefreshCw,
  Search,
  Square,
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
  SyncOperationGroup,
  SyncPushOperation,
  Worker
} from '../core/types';
import {
  compareEquipment,
  compareSites,
  compareWorkers,
  matchesSearch,
  normalizeEquipmentCode,
  potentialDuplicateWorkers,
  workerDisplayName,
  workerSearchableText
} from '../core/vietnamese';
import {
  displayDDMMYYYY,
  formatClockColon,
  formatDurationShortVietnamese,
  formatSessionRangeVietnamese,
  formatSessionsForQuickEditing,
  formatVND,
  nowMinuteOfDayVN,
  parseQuickSessionsText,
  safeSuggestedCheckoutMinute,
  suggestedRoundedStartMinute,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import { dailySummaryForWorker, dailyWageVND, ruleForDate } from '../core/payroll';
import {
  activeSessionForEquipment,
  activeSessionForWorker,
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
import { TimePickerControl } from './TimePickerControl';

const FutureStartWarningCard: React.FC<{
  message: string;
  actionTitle: string;
  disabled: boolean;
  onApprove: () => void;
}> = ({ message, actionTitle, disabled, onApprove }) => (
  <div
    data-testid="future-start-warning"
    className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 space-y-2"
  >
    <div className="flex items-start gap-2">
      <Clock className="w-4 h-4 shrink-0 mt-0.5 text-amber-600 dark:text-amber-400" />
      <div className="text-xs space-y-0.5">
        <p className="font-semibold text-amber-900 dark:text-amber-100">Giờ vào lớn hơn giờ hiện tại</p>
        <p className="text-amber-800 dark:text-amber-200 tabular-nums">{message}</p>
      </div>
    </div>
    <button
      type="button"
      data-testid="future-start-override-btn"
      disabled={disabled}
      onClick={onApprove}
      className="w-full min-h-10 px-3 rounded-lg bg-amber-600 hover:bg-amber-700 disabled:opacity-45 text-white text-xs font-semibold cursor-pointer"
    >
      {actionTitle}
    </button>
  </div>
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
  selectedSiteId: string | null;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, worker, workDate, selectedSiteId, onClose, onCommit }) => {
  const today = todayVN();
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();
  const daySessions = dataset.sessions.filter((s) => !s.deletedAt && s.workerId === worker.id && s.workDate === workDate);
  const lastEnd = Math.max(0, ...daySessions.map((s) => s.endMinute ?? 0));
  const defaultStart = isToday
    ? Math.max(suggestedRoundedStartMinute(nowMin), lastEnd)
    : lastEnd > 0
      ? Math.min(lastEnd + 30, 23 * 60)
      : 7 * 60 + 30;
  const hasActiveAlready = daySessions.some((s) => s.state === 'active');

  const [startMinute, setStartMinute] = useState(defaultStart);
  const [endMinute, setEndMinute] = useState<number | null>(
    isToday && !hasActiveAlready ? null : Math.min(defaultStart + 240, 23 * 60 + 55)
  );
  const [equipmentId, setEquipmentId] = useState<string>('');
  const [newEqCode, setNewEqCode] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [transferConfirm, setTransferConfirm] = useState<{ code: string; holder: string; allowFutureStartToday: boolean } | null>(null);

  const effectiveSiteId = selectedSiteId || worker.siteId || daySessions[0]?.siteId || findDefaultSiteId(dataset) || null;
  const isFutureStartWarning = isToday && endMinute === null && startMinute > nowMin;
  const quickAddBlockingError =
    workDate > today
      ? 'Không thể chấm công cho ngày trong tương lai.'
      : isToday && endMinute !== null && startMinute > nowMin
        ? `Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`
        : endMinute === null && !equipmentId
          ? 'Vui lòng chọn mã máy.'
          : null;

  const sortedEquipment = useMemo(
    () =>
      dataset.equipment
        .filter((e) => !e.deletedAt && e.isActive && (!effectiveSiteId || e.siteId === effectiveSiteId))
        .sort(compareEquipment),
    [dataset.equipment, effectiveSiteId]
  );

  const handleSave = async (allowTransfer = false, allowFutureStartToday = false) => {
    setError(null);
    setTransferConfirm(null);
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute,
        endMinute,
        equipmentId: equipmentId || null,
        siteId: effectiveSiteId,
        transferOccupiedEquipment: allowTransfer,
        allowFutureStartToday
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã thêm phiên mới');
      if (ok) onClose();
    } catch (e) {
      if (e instanceof DomainValidationError && e.code === 'equipment_occupied' && e.meta) {
        setTransferConfirm({
          code: String(e.meta.equipmentCode || ''),
          holder: String(e.meta.holderName || ''),
          allowFutureStartToday
        });
      } else {
        setError(e instanceof Error ? e.message : 'Không thể lưu phiên mới.');
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Thêm phiên mới"
      subtitle={`${workerDisplayName(worker)} · ${displayDDMMYYYY(workDate)}`}
      onClose={onClose}
      maxWidthClass="max-w-md"
      headerRight={
        <button
          type="button"
          disabled={saving || isFutureStartWarning || Boolean(quickAddBlockingError)}
          onClick={() => handleSave(false, false)}
          aria-label="Lưu phiên mới"
          className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-full bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white cursor-pointer"
        >
          <Check className="w-5 h-5" />
        </button>
      }
    >
      <TimePickerControl
        label="Giờ vào"
        value={startMinute}
        onChange={(m) => {
          if (m !== null) {
            setStartMinute(m);
            setTransferConfirm(null);
            setError(null);
          }
        }}
        quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        onChange={(m) => {
          setEndMinute(m);
          setTransferConfirm(null);
          setError(null);
        }}
        allowActive={isToday && !hasActiveAlready}
        quickSuggestedMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, startMinute) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <div className="space-y-1.5">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">
          {endMinute === null ? 'Mã máy (bắt buộc)' : 'Mã máy'}
        </label>
        <select
          value={equipmentId}
          onChange={(e) => setEquipmentId(e.target.value)}
          className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
        >
          <option value="">{endMinute === null ? '— Chọn mã máy —' : 'Không chọn'}</option>
          {sortedEquipment.map((eq) => {
            const holder = activeSessionForEquipment(dataset, eq.id);
            const hName = holder ? dataset.workers.find((w) => w.id === holder.workerId)?.fullName : null;
            return (
              <option key={eq.id} value={eq.id}>
                {eq.code}
                {hName ? ` (Đang bận · ${hName})` : ''}
              </option>
            );
          })}
        </select>
        <div className="flex gap-2">
          <input
            type="text"
            placeholder="Thêm mã máy mới (VD: IL20)"
            value={newEqCode}
            onChange={(e) => setNewEqCode(normalizeEquipmentCode(e.target.value))}
            className="flex-1 min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-slate-50 dark:bg-slate-950 text-xs uppercase"
          />
          <button
            type="button"
            disabled={saving || !newEqCode.trim()}
            onClick={async () => {
              try {
                const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, newEqCode, effectiveSiteId);
                if (ops.length > 0) await onCommit(ops);
                setEquipmentId(equipment.id);
                setNewEqCode('');
              } catch (e) {
                setError(e instanceof Error ? e.message : 'Lỗi thêm mã máy.');
              }
            }}
            className="min-h-10 px-3 rounded-xl bg-slate-200 dark:bg-slate-800 text-xs font-semibold cursor-pointer"
          >
            Thêm
          </button>
        </div>
      </div>

      {isFutureStartWarning && (
        <FutureStartWarningCard
          message={`Giờ vào: ${formatClockColon(startMinute)} — Hiện tại: ${formatClockColon(nowMin)}.`}
          actionTitle={saving ? 'Đang lưu...' : 'Vẫn thêm'}
          disabled={saving || Boolean(quickAddBlockingError)}
          onApprove={() => handleSave(false, true)}
        />
      )}

      {transferConfirm && (
        <div className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 text-xs space-y-2">
          <p>
            Mã máy <strong>{transferConfirm.code}</strong> đang được <strong>{transferConfirm.holder}</strong> giữ. Xác nhận chuyển máy?
          </p>
          <div className="flex gap-2">
            <button
              type="button"
              onClick={() => handleSave(true, transferConfirm.allowFutureStartToday)}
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
    </Modal>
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
  const prematureMessage =
    isBeforeStart && session.startMinute != null
      ? `Chưa đến giờ vào ca (${formatClockColon(session.startMinute)}). Không thể ra ca trước giờ vào.`
      : null;
  const suggested = isToday
    ? safeSuggestedCheckoutMinute(nowMin, session.startMinute ?? null)
    : Math.min((session.startMinute ?? 450) + 240, 23 * 60 + 55);
  const [endMinute, setEndMinute] = useState<number>(suggested);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const eq = dataset.equipment.find((e) => e.id === session.equipmentId);
  const durationPreview = session.startMinute != null && endMinute > session.startMinute ? endMinute - session.startMinute : 0;

  const handleConfirm = async () => {
    setError(null);
    try {
      const ops = buildCheckoutSessionOps(dataset, session, endMinute);
      setSaving(true);
      const ok = await onCommit(ops, `Đã trả máy & kết thúc phiên cho ${worker.fullName}`);
      if (ok) onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể kết thúc phiên.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Trả máy & kết thúc phiên"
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
            disabled={saving || isBeforeStart}
            onClick={handleConfirm}
            className="min-h-11 px-4 rounded-xl bg-red-600 hover:bg-red-700 disabled:opacity-50 text-white text-sm font-semibold inline-flex items-center gap-1.5 cursor-pointer"
          >
            <Square className="w-3.5 h-3.5 fill-current" />
            <span>{saving ? 'Đang lưu...' : 'Xác nhận ra'}</span>
          </button>
        </div>
      }
    >
      <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800 text-sm flex items-center justify-between gap-2">
        <div>
          <p className="text-xs text-slate-500">Giờ vào</p>
          <p className="font-semibold tabular-nums">{session.startMinute != null ? formatClockColon(session.startMinute) : '?'}</p>
        </div>
        <div>
          <p className="text-xs text-slate-500">Mã máy trả</p>
          <p className="font-semibold">{eq ? eq.code : 'Không gắn máy'}</p>
        </div>
        <div className="text-right">
          <p className="text-xs text-slate-500">Thời lượng phiên</p>
          <p className="font-semibold text-blue-600 dark:text-blue-400 tabular-nums">
            {formatDurationShortVietnamese(durationPreview)}
          </p>
        </div>
      </div>

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        onChange={(m) => m !== null && setEndMinute(m)}
        quickSuggestedMinute={isToday ? suggested : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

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
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, worker, workDate, onClose, onCommit }) => {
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

  // Collapsible "Thêm phiên mới" (Local X / Checkmark)
  const [showAdd, setShowAdd] = useState(false);
  const [addStart, setAddStart] = useState(7 * 60 + 30);
  const [addEnd, setAddEnd] = useState<number | null>(11 * 60 + 30);
  const [addEqId, setAddEqId] = useState('');
  const [addSiteId, setAddSiteId] = useState(() => findDefaultSiteId(dataset) || '');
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

  const workerSiteId = worker.siteId || findDefaultSiteId(dataset) || null;
  const sortedEquipment = useMemo(
    () =>
      dataset.equipment
        .filter((e) => !e.deletedAt && e.isActive && (!workerSiteId || e.siteId === workerSiteId))
        .sort(compareEquipment),
    [dataset.equipment, workerSiteId]
  );
  const sortedSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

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
    setEditEnd(s.state === 'active' ? null : (s.endMinute ?? Math.min((s.startMinute ?? 450) + 240, 23 * 60 + 55)));
    setEditEqId(s.equipmentId || '');
    setEditSiteId(s.siteId || '');
    setEditNotes(s.notes || '');
    setGeneralError(null);
  };

  const saveSingleEdit = async (s: AttendanceSession, allowFutureStartToday = false) => {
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
      setSaving(false);
    }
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

  const handleSaveNewSession = async (allowFutureStartToday = false) => {
    setAddError(null);
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute: addStart,
        endMinute: addEnd,
        equipmentId: addEqId || null,
        siteId: addSiteId || null,
        allowFutureStartToday
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã thêm phiên mới');
      if (ok) setShowAdd(false);
    } catch (e) {
      setAddError(e instanceof Error ? e.message : 'Không thể lưu phiên mới.');
    } finally {
      setSaving(false);
    }
  };

  const handleSaveQuickText = async (allowFutureStartToday = false) => {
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
      setSaving(false);
    }
  };

  const eqMap = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);
  const siteMap = useMemo(() => new Map(dataset.sites.map((s) => [s.id, s.name])), [dataset.sites]);
  const dayRule = useMemo(() => ruleForDate(workDate, dataset.payrollRules), [workDate, dataset.payrollRules]);
  const addIsFutureStartWarning = isToday && addEnd === null && addStart > nowMin;
  const quickFutureStartToken = useMemo(() => {
    if (!isToday || quickPreview.errors.length > 0) return null;
    for (const tok of quickPreview.tokens) {
      if (tok.startMinute != null && tok.endMinute == null && !tok.isExplicitIncomplete && tok.startMinute > nowMin) {
        const unchanged = sessions.some((s) => s.state === 'active' && s.startMinute === tok.startMinute && s.endMinute == null);
        if (!unchanged) return tok.startMinute;
      }
    }
    return null;
  }, [isToday, quickPreview, nowMin, sessions]);

  return (
    <Modal
      open={open}
      title="Chi tiết chấm công"
      subtitle={`${workerDisplayName(worker)} · ${weekdayVietnamese(workDate)}, ${displayDDMMYYYY(workDate)}`}
      onClose={onClose}
      maxWidthClass="max-w-xl"
    >
      {/* Daily Totals */}
      <div className="grid grid-cols-2 gap-2.5">
        <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] font-medium text-slate-500">Tổng giờ hoàn tất</p>
          <p className="text-lg font-bold text-slate-900 dark:text-slate-100 tabular-nums">
            {formatDurationShortVietnamese(summary.totalCompletedMinutes)}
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
              const editIsFutureStartWarning =
                isEditing && isToday && editEnd === null && editStart > nowMin && !(s.state === 'active' && s.startMinute === editStart);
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
                            disabled={saving || editIsFutureStartWarning}
                            onClick={() => saveSingleEdit(s, false)}
                            aria-label="Lưu sửa phiên"
                            className="w-9 h-9 rounded-full bg-blue-600 disabled:opacity-40 text-white inline-flex items-center justify-center cursor-pointer"
                          >
                            <Check className="w-4 h-4" />
                          </button>
                        </div>
                      </div>
                      <TimePickerControl label="Giờ vào" value={editStart} onChange={(m) => m !== null && setEditStart(m)} />
                      <TimePickerControl label="Giờ ra" value={editEnd} onChange={setEditEnd} allowActive={isToday || s.state === 'active'} />
                      {editIsFutureStartWarning && (
                        <FutureStartWarningCard
                          message={`Giờ vào: ${formatClockColon(editStart)} — Hiện tại: ${formatClockColon(nowMin)}.`}
                          actionTitle={saving ? 'Đang lưu...' : 'Vẫn lưu'}
                          disabled={saving}
                          onApprove={() => saveSingleEdit(s, true)}
                        />
                      )}
                      <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                        <select
                          value={editEqId}
                          onChange={(e) => setEditEqId(e.target.value)}
                          className="min-h-10 px-2.5 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
                        >
                          <option value="">Không gắn mã máy</option>
                          {sortedEquipment.map((eq) => (
                            <option key={eq.id} value={eq.id}>
                              {eq.code}
                            </option>
                          ))}
                        </select>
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
                        <p className="text-sm font-semibold tabular-nums text-slate-900 dark:text-slate-100">
                          {formatSessionRangeVietnamese(s)}
                        </p>
                        <div className="flex items-center gap-1.5 flex-wrap text-xs">
                          {s.state === 'completed' && s.startMinute != null && s.endMinute != null && (
                            <span className="text-slate-500 tabular-nums">
                              {formatDurationShortVietnamese(s.endMinute - s.startMinute)}
                            </span>
                          )}
                          {s.equipmentId && eqMap.get(s.equipmentId) ? (
                            <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-blue-50 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 font-semibold">
                              <Camera className="w-3 h-3" />
                              {eqMap.get(s.equipmentId)}
                            </span>
                          ) : (
                            <span className="px-2 py-0.5 rounded-full bg-amber-50 dark:bg-amber-950/50 text-amber-700 dark:text-amber-300 font-medium">
                              Thiếu mã máy
                            </span>
                          )}
                          {s.siteId && siteMap.get(s.siteId) && (
                            <span className="text-slate-500">{siteMap.get(s.siteId)}</span>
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
                  disabled={saving || addIsFutureStartWarning}
                  onClick={() => handleSaveNewSession(false)}
                  aria-label="Lưu phiên mới"
                  className="w-9 h-9 rounded-full bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white inline-flex items-center justify-center cursor-pointer"
                >
                  <Check className="w-4 h-4" />
                </button>
              </div>
            </div>
            <TimePickerControl
              label="Giờ vào"
              value={addStart}
              onChange={(m) => m !== null && setAddStart(m)}
              quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
              quickCurrentMinute={isToday ? nowMin : null}
            />
            <TimePickerControl
              label="Giờ ra"
              value={addEnd}
              onChange={setAddEnd}
              allowActive={isToday && !sessions.some((s) => s.state === 'active')}
              quickSuggestedMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, addStart) : null}
              quickCurrentMinute={isToday ? nowMin : null}
            />
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <select
                value={addEqId}
                onChange={(e) => setAddEqId(e.target.value)}
                className="min-h-10 px-2.5 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
              >
                <option value="">{addEnd === null ? '— Chọn mã máy —' : 'Không chọn mã máy'}</option>
                {sortedEquipment.map((eq) => (
                  <option key={eq.id} value={eq.id}>
                    {eq.code}
                  </option>
                ))}
              </select>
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
            {addIsFutureStartWarning && (
              <FutureStartWarningCard
                message={`Giờ vào: ${formatClockColon(addStart)} — Hiện tại: ${formatClockColon(nowMin)}.`}
                actionTitle={saving ? 'Đang lưu...' : 'Vẫn thêm'}
                disabled={saving || !addEqId}
                onApprove={() => handleSaveNewSession(true)}
              />
            )}
            {addError && <p className="text-xs text-red-600 dark:text-red-400">{addError}</p>}
          </>
        ) : (
          <button
            type="button"
            onClick={() => {
              const lastEnd = Math.max(0, ...sessions.map((s) => s.endMinute ?? 0));
              const suggested = isToday
                ? Math.max(suggestedRoundedStartMinute(nowMin), lastEnd)
                : lastEnd > 0
                  ? Math.min(lastEnd + 30, 23 * 60)
                  : 7 * 60 + 30;
              setAddStart(suggested);
              setAddEnd(isToday && !sessions.some((s) => s.state === 'active') ? null : Math.min(suggested + 240, 23 * 60 + 55));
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
                  disabled={saving || quickPreview.errors.length > 0 || quickFutureStartToken !== null}
                  onClick={() => handleSaveQuickText(false)}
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
              quickText.trim() && (
                <div className="flex items-center justify-between text-xs text-slate-600 dark:text-slate-400 tabular-nums">
                  <span>
                    {quickPreview.tokens.length} phiên ·{' '}
                    {formatDurationShortVietnamese(
                      quickPreview.tokens.reduce(
                        (a, t) => a + (t.startMinute != null && t.endMinute != null ? t.endMinute - t.startMinute : 0),
                        0
                      )
                    )}
                  </span>
                  <span className="font-semibold text-blue-600 dark:text-blue-400">
                    {formatVND(
                      dailyWageVND(
                        quickPreview.tokens.reduce(
                          (a, t) => a + (t.startMinute != null && t.endMinute != null ? t.endMinute - t.startMinute : 0),
                          0
                        ),
                        ruleForDate(workDate, dataset.payrollRules)
                      )
                    )}
                  </span>
                </div>
              )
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

            {quickFutureStartToken !== null && (
              <FutureStartWarningCard
                message={`Giờ vào: ${formatClockColon(quickFutureStartToken)} — Hiện tại: ${formatClockColon(nowMin)}.`}
                actionTitle={saving ? 'Đang lưu...' : 'Vẫn lưu'}
                disabled={saving || quickPreview.errors.length > 0 || isQuickBaselineStale}
                onApprove={() => handleSaveQuickText(true)}
              />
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
    </Modal>
  );
};

// ============================================================
// 5. Compact Bulk Check-In & Bulk Checkout Modals
// ============================================================

export const BulkCheckInModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  initialDate: string;
  selectedSiteId: string | null;
  preselectedWorkerId?: string | null;
  onClose: () => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}> = ({ open, dataset, initialDate, selectedSiteId, preselectedWorkerId = null, onClose, onCommit, onRefresh }) => {
  const today = todayVN();
  const [workDate, setWorkDate] = useState(initialDate);
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();

  const [startMinute, setStartMinute] = useState(() => (isToday ? suggestedRoundedStartMinute(nowMin) : 7 * 60 + 30));
  const [endMinute, setEndMinute] = useState<number | null>(() => (isToday ? null : 11 * 60 + 30));
  const [query, setQuery] = useState('');
  const [selectedMap, setSelectedMap] = useState<Record<string, string>>(() => {
    if (!preselectedWorkerId) return {};
    const active = activeSessionForWorker(dataset, preselectedWorkerId);
    if (isToday && active?.workDate === today) return {};
    return { [preselectedWorkerId]: '' };
  }); // workerId -> equipmentId
  const [customStartMap, setCustomStartMap] = useState<Record<string, number>>({});
  const [customEndMap, setCustomEndMap] = useState<Record<string, number | null>>({});
  const [newEqCode, setNewEqCode] = useState('');
  const [showAddWorker, setShowAddWorker] = useState(false);
  const [recentlyCreatedIds, setRecentlyCreatedIds] = useState<string[]>([]);
  const workerListRef = useRef<HTMLDivElement | null>(null);
  const [newWorkerName, setNewWorkerName] = useState('');
  const [newWorkerIdent, setNewWorkerIdent] = useState('');
  const [newWorkerNotes, setNewWorkerNotes] = useState('');
  const [dupWorkerConfirm, setDupWorkerConfirm] = useState<Worker[] | null>(null);
  const [addWorkerError, setAddWorkerError] = useState<string | null>(null);
  const [showOccupiedEq, setShowOccupiedEq] = useState(false);
  const [transferConfirm, setTransferConfirm] = useState<{
    equipmentId: string;
    code: string;
    holder: string;
    targetWorkerId: string;
    targetWorkerName: string;
  } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [groupFeedback, setGroupFeedback] = useState<{
    summary: string;
    succeededCount: number;
    failures: BulkGroupFailureItem[];
  } | null>(null);
  const [saving, setSaving] = useState(false);
  // Preserves exact submitted operations, operationIds & authorization across ambiguous network failures
  const [unresolvedMap, setUnresolvedMap] = useState<Record<string, UnresolvedCheckInGroup>>({});
  const unresolvedRef = useRef<Record<string, UnresolvedCheckInGroup>>({});
  const syncUnresolved = (next: Record<string, UnresolvedCheckInGroup>) => {
    unresolvedRef.current = next;
    setUnresolvedMap(next);
  };

  const effectiveSiteId = selectedSiteId || findDefaultSiteId(dataset) || null;

  // Precompute active worker & equipment sets once per dataset change (O(S) instead of O(W*S))
  const activeTodayWorkerIds = useMemo(() => {
    const set = new Set<string>();
    for (const s of dataset.sessions) {
      if (!s.deletedAt && s.state === 'active' && s.workDate === today) {
        set.add(s.workerId);
      }
    }
    return set;
  }, [dataset.sessions, today]);

  const activeSessionByEqId = useMemo(() => {
    const map = new Map<string, AttendanceSession>();
    for (const s of dataset.sessions) {
      if (!s.deletedAt && s.state === 'active' && s.equipmentId) {
        map.set(s.equipmentId, s);
      }
    }
    return map;
  }, [dataset.sessions]);

  const equipmentById = useMemo(
    () => new Map(dataset.equipment.map((e) => [e.id, e])),
    [dataset.equipment]
  );

  const { recentlyCreatedWorkers, regularWorkers } = useMemo(() => {
    const filtered = dataset.workers
      .filter((w) => !w.deletedAt && w.isActive && (!effectiveSiteId || w.siteId === effectiveSiteId))
      .filter(
        (w) =>
          w.id in selectedMap ||
          !isToday ||
          endMinute !== null ||
          !activeTodayWorkerIds.has(w.id)
      )
      .filter((w) => !query.trim() || matchesSearch(query, workerSearchableText(w)))
      .sort(compareWorkers);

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
    return { recentlyCreatedWorkers: recent, regularWorkers: regular };
  }, [dataset.workers, isToday, endMinute, query, effectiveSiteId, preselectedWorkerId, selectedMap, activeTodayWorkerIds, recentlyCreatedIds]);

  const availableEquipment = useMemo(
    () =>
      dataset.equipment
        .filter(
          (e) =>
            !e.deletedAt &&
            e.isActive &&
            (!effectiveSiteId || e.siteId === effectiveSiteId) &&
            (!isToday || endMinute !== null || !activeSessionByEqId.has(e.id))
        )
        .sort(compareEquipment),
    [dataset.equipment, isToday, endMinute, effectiveSiteId, activeSessionByEqId]
  );

  const occupiedEquipment = useMemo(() => {
    if (!isToday || endMinute !== null) return [];
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    return dataset.equipment
      .filter((e) => !e.deletedAt && e.isActive && (!effectiveSiteId || e.siteId === effectiveSiteId))
      .map((e) => {
        const active = activeSessionByEqId.get(e.id);
        if (!active) return null;
        return { equipment: e, holder: workerById.get(active.workerId) || null };
      })
      .filter((x): x is { equipment: Equipment; holder: Worker | null } => Boolean(x))
      .sort((a, b) => compareEquipment(a.equipment, b.equipment));
  }, [dataset.equipment, dataset.workers, isToday, endMinute, effectiveSiteId, activeSessionByEqId]);

  const selectedIds = Object.keys(selectedMap);
  const transferTargetWorker = useMemo(() => {
    if (!isToday || endMinute !== null) return null;
    const unassigned = selectedIds.filter((wid) => !selectedMap[wid]);
    const targetId = unassigned.length === 1 ? unassigned[0] : selectedIds.length === 1 ? selectedIds[0] : null;
    return targetId ? dataset.workers.find((w) => w.id === targetId) || null : null;
  }, [isToday, endMinute, selectedIds, selectedMap, dataset.workers]);

  const missingEquipmentCount = selectedIds.filter((id) => {
    const wEnd = id in customEndMap ? customEndMap[id] : endMinute;
    return wEnd === null && !selectedMap[id];
  }).length;
  const bulkFutureStartStarts = useMemo(() => {
    if (!isToday) return [] as number[];
    if (selectedIds.length === 0) {
      return endMinute === null && startMinute > nowMin ? [startMinute] : [];
    }
    const affected: number[] = [];
    for (const wid of selectedIds) {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      if (wEnd === null && wStart > nowMin) {
        // Replaying an already-authorized unresolved operation for the exact same intent does not require re-approval
        const unresolved = unresolvedMap[wid];
        const intentFp = buildCheckInIntentFingerprint({
          workDate,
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
  }, [isToday, selectedIds, customStartMap, customEndMap, startMinute, endMinute, nowMin, unresolvedMap, workDate, selectedMap, effectiveSiteId]);
  const hasBulkFutureStartWarning = bulkFutureStartStarts.length > 0;
  const bulkBlockingError = useMemo(() => {
    if (workDate > today) return 'Không thể chấm công cho ngày trong tương lai.';
    if (isToday && endMinute !== null && startMinute > nowMin) {
      return `Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`;
    }
    for (const wid of selectedIds) {
      const wStart = wid in customStartMap ? customStartMap[wid] : startMinute;
      const wEnd = wid in customEndMap ? customEndMap[wid] : endMinute;
      if (wEnd !== null && isToday && wStart > nowMin) {
        return `Có phiên hoàn tất có giờ vào lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`;
      }
    }
    return null;
  }, [workDate, today, isToday, endMinute, startMinute, nowMin, selectedIds, customStartMap, customEndMap]);
  const canApproveBulkFutureStart = selectedIds.length > 0 && missingEquipmentCount === 0 && !bulkBlockingError && !saving;
  const canSubmit = canApproveBulkFutureStart && !hasBulkFutureStartWarning;

  const handleAddInlineEquipment = async () => {
    setError(null);
    try {
      const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, newEqCode, effectiveSiteId);
      if (ops.length > 0) {
        setSaving(true);
        const ok = await onCommit(ops, `Đã sẵn sàng mã máy ${equipment.code}`);
        if (!ok) return;
      }
      setNewEqCode('');
      const unassigned = Object.keys(selectedMap).filter((wid) => !selectedMap[wid]);
      const alreadyUsed = new Set(Object.values(selectedMap).filter(Boolean));
      if (unassigned.length === 1 && !alreadyUsed.has(equipment.id)) {
        setSelectedMap((prev) => ({ ...prev, [unassigned[0]]: equipment.id }));
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể thêm mã máy.');
    } finally {
      setSaving(false);
    }
  };

  const handleCreateNestedWorker = async (force = false) => {
    setAddWorkerError(null);
    try {
      const { worker, ops } = buildCreateWorkerOps(dataset, {
        fullName: newWorkerName,
        identifierText: newWorkerIdent,
        notes: newWorkerNotes,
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
          return;
        }
      }
      setDupWorkerConfirm(null);
      setSaving(true);
      const ok = await onCommit(ops, `Đã thêm ${worker.fullName}`);
      if (ok) {
        setRecentlyCreatedIds((prev) => [worker.id, ...prev.filter((id) => id !== worker.id)]);
        setSelectedMap((prev) => ({ ...prev, [worker.id]: '' }));
        setQuery('');
        setNewWorkerName('');
        setNewWorkerIdent('');
        setNewWorkerNotes('');
        setShowAddWorker(false);
        window.requestAnimationFrame(() => {
          if (workerListRef.current) {
            workerListRef.current.scrollTop = 0;
          }
        });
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
    const { equipmentId, targetWorkerId } = transferConfirm;
    const wStart = targetWorkerId in customStartMap ? customStartMap[targetWorkerId] : startMinute;
    const isFuture = isToday && wStart > nowMin;
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: targetWorkerId,
        workDate,
        startMinute: wStart,
        endMinute: null,
        equipmentId,
        siteId: effectiveSiteId,
        transferOccupiedEquipment: true,
        allowFutureStartToday: isFuture
      });
      setSaving(true);
      const ok = await onCommit(ops, `Đã chuyển máy ${transferConfirm.code} & vào ca`);
      if (ok) {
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
        if (selectedIds.length <= 1) onClose();
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể chuyển máy.');
    } finally {
      setSaving(false);
    }
  };

  const toggleWorker = (id: string) => {
    setSelectedMap((prev) => {
      const next = { ...prev };
      if (id in next) {
        if (id in unresolvedRef.current) {
          const nextUnres = { ...unresolvedRef.current };
          delete nextUnres[id];
          syncUnresolved(nextUnres);
        }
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

  const toggleCustomTime = (id: string) => {
    if (id in customStartMap) {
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
      setCustomStartMap((p) => ({ ...p, [id]: startMinute }));
      setCustomEndMap((p) => ({ ...p, [id]: endMinute }));
    }
  };

  const handleSubmit = async (allowFutureStartToday = false) => {
    setError(null);
    if (selectedIds.length === 0) {
      setError('Vui lòng chọn ít nhất một nhân công.');
      return;
    }
    const groups: SyncOperationGroup[] = [];
    const submittedMeta: Array<{ workerId: string; label: string }> = [];
    const usedEq = new Set<string>();
    try {
      // If any selected entry has a materially edited intent while its previous submission is unresolved,
      // refresh authoritative server state first before creating any materially different mutation.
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
          siteId: effectiveSiteId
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
        if (wEnd === null) {
          if (!eqId) throw new DomainValidationError('Vui lòng chọn mã máy cho tất cả nhân công vào ca đang làm.');
          if (usedEq.has(eqId)) throw new DomainValidationError('Không thể giao cùng một mã máy cho hai người đang làm cùng lúc.');
          usedEq.add(eqId);
        }

        const intentFp = buildCheckInIntentFingerprint({
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId
        });
        const plan = planBulkCheckInGroupRetry({
          workerId: wid,
          currentIntentFingerprint: intentFp,
          unresolved: nextUnresolved[wid],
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
        const ops = buildRecordSessionOps(activeDataset, {
          workerId: wid,
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          siteId: effectiveSiteId,
          allowFutureStartToday
        });
        const w = activeDataset.workers.find((x) => x.id === wid);
        const label = w?.fullName || wid;
        const sessionOp = ops.find((o) => o.entity === 'session');
        nextUnresolved[wid] = {
          workerId: wid,
          label,
          sessionId: sessionOp?.entityId || '',
          intentFingerprint: intentFp,
          approvedFutureStartToday: allowFutureStartToday,
          workDate,
          startMinute: wStart,
          endMinute: wEnd,
          equipmentId: eqId,
          operations: ops
        };
        groups.push({ workerId: wid, label, operations: ops });
        submittedMeta.push({ workerId: wid, label });
      }

      syncUnresolved(nextUnresolved);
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
        if (!resolvedOutcome.networkError && resolvedOutcome.groupResults.length > 0) {
          const pruned = { ...unresolvedRef.current };
          for (const wid of reconciled.succeededKeys) {
            delete pruned[wid];
          }
          for (const item of reconciled.failedItems) {
            delete pruned[item.key];
          }
          syncUnresolved(pruned);
        }
        setSelectedMap(reconciled.nextDraft.selectedMap);
        setCustomStartMap(reconciled.nextDraft.customStartMap);
        setCustomEndMap(reconciled.nextDraft.customEndMap);
        if (reconciled.shouldClose) {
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
        syncUnresolved({});
        setGroupFeedback(null);
        onClose();
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể lưu hàng loạt.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <>
    <Modal
      open={open}
      title="Vào ca"
      subtitle={`${selectedIds.length} nhân công đã chọn`}
      onClose={onClose}
      maxWidthClass="max-w-xl"
      footer={
        <div className="flex justify-end gap-2">
          <button
            type="button"
            onClick={onClose}
            className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer"
          >
            Hủy
          </button>
          <button
            type="button"
            disabled={!canSubmit}
            onClick={() => handleSubmit(false)}
            className="min-h-11 px-5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-40 text-white text-sm font-semibold tabular-nums cursor-pointer"
          >
            {saving ? 'Đang lưu...' : selectedIds.length > 0 ? `Xong (${selectedIds.length})` : 'Xong'}
          </button>
        </div>
      }
    >
      <div className="space-y-1">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Ngày</label>
        <input
          type="date"
          max={today}
          value={workDate}
          onChange={(e) => {
            const d = e.target.value;
            if (!d) return;
            setWorkDate(d);
            if (d !== today && endMinute === null) setEndMinute(Math.min(startMinute + 240, 23 * 60 + 55));
          }}
          className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
        />
      </div>

      <TimePickerControl
        label="Giờ vào chung"
        value={startMinute}
        onChange={(m) => m !== null && setStartMinute(m)}
        quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <TimePickerControl
        label="Giờ ra chung"
        value={endMinute}
        onChange={setEndMinute}
        allowActive={isToday}
        quickSuggestedMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, startMinute) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      {/* Quick equipment creation + optional busy equipment disclosure */}
      <div className="space-y-2 rounded-[10px] border border-[var(--color-border)] p-2.5 il-surface-subtle">
        <div className="flex gap-2">
          <input
            type="text"
            placeholder="Thêm nhanh mã máy mới (VD: IL43)"
            value={newEqCode}
            onChange={(e) => setNewEqCode(e.target.value.toUpperCase())}
            className="flex-1 min-h-9 px-3 rounded-[9px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] tabular-nums text-[var(--color-ink-primary)]"
          />
          <button
            type="button"
            disabled={saving || !newEqCode.trim()}
            onClick={handleAddInlineEquipment}
            className="min-h-9 px-3 rounded-lg bg-blue-600 hover:bg-blue-700 disabled:opacity-40 text-white text-xs font-semibold cursor-pointer"
          >
            Thêm
          </button>
        </div>
        {occupiedEquipment.length > 0 && (
          <div>
            <button
              type="button"
              onClick={() => setShowOccupiedEq((v) => !v)}
              className="text-xs font-semibold text-slate-600 dark:text-slate-400 hover:text-slate-900 dark:hover:text-slate-200 cursor-pointer"
            >
              {showOccupiedEq ? '▾' : '▸'} Máy đang bận ({occupiedEquipment.length})
            </button>
            {showOccupiedEq && (
              <div className="mt-1.5 space-y-1">
                {occupiedEquipment.map(({ equipment, holder }) => (
                  <div key={equipment.id} className="flex items-center justify-between gap-2 text-xs py-1 px-2 rounded-lg bg-white dark:bg-slate-950/70">
                    <span className="font-semibold tabular-nums text-[var(--color-ink-primary)] inline-flex items-center gap-1">
                      <Camera className="w-3 h-3" /> {equipment.code}
                    </span>
                    <span className="text-slate-500 truncate flex-1 text-right">{holder?.fullName || 'Đang bận'}</span>
                    {transferTargetWorker && (
                      <button
                        type="button"
                        onClick={() =>
                          setTransferConfirm({
                            equipmentId: equipment.id,
                            code: equipment.code,
                            holder: holder ? workerDisplayName(holder) : 'nhân công khác',
                            targetWorkerId: transferTargetWorker.id,
                            targetWorkerName: workerDisplayName(transferTargetWorker)
                          })
                        }
                        className="text-amber-600 dark:text-amber-400 font-semibold hover:underline cursor-pointer shrink-0"
                      >
                        Chuyển
                      </button>
                    )}
                  </div>
                ))}
              </div>
            )}
          </div>
        )}
        {transferConfirm && (
          <div className="p-2.5 rounded-lg bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 space-y-2 text-xs">
            <p className="font-medium text-amber-900 dark:text-amber-200">
              Máy <strong>{transferConfirm.code}</strong> đang do <strong>{transferConfirm.holder}</strong> giữ. Chuyển máy sang <strong>{transferConfirm.targetWorkerName}</strong>? (Phiên đang làm của người cũ không bị tự chốt giờ.)
            </p>
            <div className="flex gap-2">
              <button
                type="button"
                disabled={saving}
                onClick={handleConfirmTransfer}
                className="min-h-8 px-3 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold cursor-pointer"
              >
                Chuyển máy & vào ca
              </button>
              <button
                type="button"
                onClick={() => setTransferConfirm(null)}
                className="min-h-8 px-3 rounded-lg border border-slate-300 dark:border-slate-700 cursor-pointer"
              >
                Hủy
              </button>
            </div>
          </div>
        )}
      </div>

      {groupFeedback && (
        <div
          data-testid="bulk-checkin-feedback"
          className={`p-3 rounded-xl border text-xs space-y-1.5 ${
            groupFeedback.succeededCount > 0
              ? 'bg-amber-50 dark:bg-amber-950/40 border-amber-300 dark:border-amber-800 text-amber-900 dark:text-amber-100'
              : 'bg-red-50 dark:bg-red-950/40 border-red-200 dark:border-red-900 text-red-700 dark:text-red-300'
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
        <div className="p-2.5 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-700 dark:text-red-300">
          {bulkBlockingError}
        </div>
      )}

      {missingEquipmentCount > 0 && (
        <div className="p-2.5 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 text-xs text-amber-800 dark:text-amber-200 flex items-center gap-2">
          <AlertTriangle className="w-4 h-4 shrink-0 text-amber-600" />
          <span>Còn <strong>{missingEquipmentCount}</strong> người chưa chọn mã máy.</span>
        </div>
      )}

      {hasBulkFutureStartWarning && (
        <FutureStartWarningCard
          message={
            selectedIds.length === 0
              ? `Giờ vào: ${formatClockColon(bulkFutureStartStarts[0])} — Hiện tại: ${formatClockColon(nowMin)}. Chọn nhân công và mã máy để tiếp tục.`
              : bulkFutureStartStarts.length === 1
                ? `Giờ vào: ${formatClockColon(bulkFutureStartStarts[0])} — Hiện tại: ${formatClockColon(nowMin)}.`
                : `Có ${bulkFutureStartStarts.length} nhân công có giờ vào sau giờ hiện tại (${formatClockColon(nowMin)}).`
          }
          actionTitle={saving ? 'Đang lưu...' : 'Vẫn thêm'}
          disabled={!canApproveBulkFutureStart}
          onApprove={() => handleSubmit(true)}
        />
      )}

      <div className="space-y-2">
        <div className="flex items-center gap-2">
          <input
            type="text"
            placeholder="Tìm tên, năm sinh hoặc CCCD..."
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            className="flex-1 min-h-10 px-3 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[0.875rem] text-[var(--color-ink-primary)]"
          />
          <button
            type="button"
            onClick={() => {
              setAddWorkerError(null);
              setDupWorkerConfirm(null);
              setShowAddWorker(true);
            }}
            className="min-h-10 px-3.5 rounded-[10px] il-btn-primary text-[0.8125rem] font-semibold inline-flex items-center gap-1.5 whitespace-nowrap shrink-0 il-transition cursor-pointer"
          >
            <UserPlus className="w-3.5 h-3.5" />
            <span>Thêm người</span>
          </button>
        </div>
        <div
          ref={workerListRef}
          className="max-h-72 overflow-y-auto rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface)] divide-y divide-[var(--color-border)]"
        >
          {recentlyCreatedWorkers.length === 0 && regularWorkers.length === 0 ? (
            <p className="text-[0.8125rem] text-[var(--color-ink-muted)] p-4 text-center">
              Không có nhân công khả dụng tại Site này.
            </p>
          ) : (
            <>
              {recentlyCreatedWorkers.length > 0 && (
                <div data-testid="recently-created-section" className="divide-y divide-[var(--color-border)]">
                  <div className="px-3 py-1.5 bg-[var(--color-primary-soft)] flex items-center justify-between text-[0.75rem] font-semibold text-[var(--color-primary-text)]">
                    <span>Vừa thêm</span>
                    <span className="tabular-nums">{recentlyCreatedWorkers.length} mới</span>
                  </div>
                  {recentlyCreatedWorkers.map((w) => {
                    const checked = w.id in selectedMap;
                    const hasOverride = w.id in customStartMap;
                    const usedByOthers = new Set(
                      Object.entries(selectedMap)
                        .filter(([k, v]) => k !== w.id && Boolean(v))
                        .map(([, v]) => v)
                    );
                    const eqChoices = availableEquipment.filter((eq) => !usedByOthers.has(eq.id));
                    const selectedEqId = selectedMap[w.id] || '';
                    const retainedUnavailableEq =
                      selectedEqId && !eqChoices.some((eq) => eq.id === selectedEqId)
                        ? equipmentById.get(selectedEqId) || null
                        : null;
                    const isUnresolved = w.id in unresolvedMap;
                    const rowStart = customStartMap[w.id] ?? startMinute;
                    return (
                      <div
                        key={w.id}
                        data-testid={`recent-worker-${w.id}`}
                        className="p-2.5 pl-3 space-y-2 border-l-3 border-l-[var(--color-primary)] bg-[var(--color-primary-soft)]/50"
                      >
                        <label className="flex items-center gap-2.5 text-[0.875rem] font-semibold cursor-pointer">
                          <input
                            type="checkbox"
                            checked={checked}
                            onChange={() => toggleWorker(w.id)}
                            className="w-4 h-4 rounded accent-[var(--color-primary)] shrink-0"
                          />
                          <span className="break-words leading-snug text-[var(--color-ink-primary)]">
                            {workerDisplayName(w)}
                            <span className="ml-2 text-[0.75rem] font-medium text-[var(--color-primary-text)]">
                              Mới tạo
                            </span>
                            {isUnresolved && (
                              <span className="ml-1.5 text-[0.75rem] font-semibold text-[var(--color-warning)]">
                                (Chưa rõ kết quả)
                              </span>
                            )}
                          </span>
                        </label>
                        {checked && (
                          <div className="pl-6 space-y-2">
                            <div className="flex items-center justify-between gap-2">
                              <div className="relative inline-flex items-center min-w-0">
                                <Camera className="w-3.5 h-3.5 text-[var(--color-primary-text)] absolute left-2.5 pointer-events-none" />
                                <select
                                  value={selectedMap[w.id]}
                                  onChange={(e) => {
                                    const nextEq = e.target.value;
                                    setSelectedMap((p) => ({ ...p, [w.id]: nextEq }));
                                  }}
                                  aria-label={`Chọn mã máy cho ${w.fullName}`}
                                  className="h-9 pl-7 pr-6 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] font-semibold tabular-nums whitespace-nowrap max-w-[175px]"
                                >
                                  <option value="">Chọn máy</option>
                                  {retainedUnavailableEq && (
                                    <option value={retainedUnavailableEq.id}>
                                      {isUnresolved ? retainedUnavailableEq.code : `${retainedUnavailableEq.code} (Đang bận)`}
                                    </option>
                                  )}
                                  {eqChoices.map((eq) => (
                                    <option key={eq.id} value={eq.id}>
                                      {eq.code}
                                    </option>
                                  ))}
                                </select>
                              </div>
                              <button
                                type="button"
                                onClick={() => toggleCustomTime(w.id)}
                                className={`h-9 px-2.5 rounded-[8px] text-[0.8125rem] font-semibold inline-flex items-center gap-1 whitespace-nowrap shrink-0 il-transition cursor-pointer ${
                                  hasOverride
                                    ? 'bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
                                    : 'il-surface-muted text-[var(--color-primary-text)]'
                                }`}
                              >
                                <Clock className="w-3.5 h-3.5" />
                                <span>{hasOverride ? 'Giờ chung' : 'Giờ riêng'}</span>
                              </button>
                            </div>
                            {hasOverride && (
                              <div className="space-y-2 pt-1">
                                <TimePickerControl
                                  label="Giờ vào riêng"
                                  value={rowStart}
                                  onChange={(m) => m !== null && setCustomStartMap((p) => ({ ...p, [w.id]: m }))}
                                  quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
                                  quickCurrentMinute={isToday ? nowMin : null}
                                />
                                <TimePickerControl
                                  label="Giờ ra riêng"
                                  value={w.id in customEndMap ? customEndMap[w.id] : endMinute}
                                  onChange={(m) => setCustomEndMap((p) => ({ ...p, [w.id]: m }))}
                                  allowActive={isToday}
                                  quickSuggestedMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, rowStart) : null}
                                  quickCurrentMinute={isToday ? nowMin : null}
                                />
                              </div>
                            )}
                          </div>
                        )}
                      </div>
                    );
                  })}
                </div>
              )}

              {recentlyCreatedWorkers.length > 0 && regularWorkers.length > 0 && (
                <div className="px-3 py-1.5 bg-[var(--color-surface-subtle)] text-[0.75rem] font-semibold text-[var(--color-ink-muted)]">
                  Danh sách nhân công ({regularWorkers.length})
                </div>
              )}

              {regularWorkers.map((w) => {
                const checked = w.id in selectedMap;
                const hasOverride = w.id in customStartMap;
                const usedByOthers = new Set(
                  Object.entries(selectedMap)
                    .filter(([k, v]) => k !== w.id && Boolean(v))
                    .map(([, v]) => v)
                );
                const eqChoices = availableEquipment.filter((eq) => !usedByOthers.has(eq.id));
                const selectedEqId = selectedMap[w.id] || '';
                const retainedUnavailableEq =
                  selectedEqId && !eqChoices.some((eq) => eq.id === selectedEqId)
                    ? equipmentById.get(selectedEqId) || null
                    : null;
                const isUnresolved = w.id in unresolvedMap;
                const isConcurrentlyActive =
                  !isUnresolved && isToday && endMinute === null && activeTodayWorkerIds.has(w.id);
                const rowStart = customStartMap[w.id] ?? startMinute;
                return (
                  <div
                    key={w.id}
                    className={`p-2.5 space-y-2 ${checked ? 'bg-[var(--color-primary-soft)]/40' : ''}`}
                  >
                    <label className="flex items-center gap-2.5 text-[0.875rem] font-medium cursor-pointer">
                      <input
                        type="checkbox"
                        checked={checked}
                        onChange={() => toggleWorker(w.id)}
                        className="w-4 h-4 rounded accent-[var(--color-primary)] shrink-0"
                      />
                      <span className="break-words leading-snug text-[var(--color-ink-primary)]">
                        {workerDisplayName(w)}
                        {isUnresolved && (
                          <span className="ml-1.5 text-[0.75rem] font-semibold text-[var(--color-warning)]">
                            (Chưa rõ kết quả)
                          </span>
                        )}
                        {isConcurrentlyActive && (
                          <span className="ml-1.5 text-[0.75rem] font-semibold text-[var(--color-warning)]">
                            (Đang làm)
                          </span>
                        )}
                      </span>
                    </label>
                    {checked && (
                      <div className="pl-6 space-y-2">
                        <div className="flex items-center justify-between gap-2">
                          <div className="relative inline-flex items-center min-w-0">
                            <Camera className="w-3.5 h-3.5 text-[var(--color-primary-text)] absolute left-2.5 pointer-events-none" />
                            <select
                              value={selectedMap[w.id]}
                              onChange={(e) => {
                                const nextEq = e.target.value;
                                setSelectedMap((p) => ({ ...p, [w.id]: nextEq }));
                              }}
                              aria-label={`Chọn mã máy cho ${w.fullName}`}
                              className="h-9 pl-7 pr-6 rounded-[8px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.8125rem] font-semibold tabular-nums whitespace-nowrap max-w-[175px]"
                            >
                              <option value="">Chọn máy</option>
                              {retainedUnavailableEq && (
                                <option value={retainedUnavailableEq.id}>
                                  {isUnresolved ? retainedUnavailableEq.code : `${retainedUnavailableEq.code} (Đang bận)`}
                                </option>
                              )}
                              {eqChoices.map((eq) => (
                                <option key={eq.id} value={eq.id}>
                                  {eq.code}
                                </option>
                              ))}
                            </select>
                          </div>
                          <button
                            type="button"
                            onClick={() => toggleCustomTime(w.id)}
                            className={`h-9 px-2.5 rounded-[8px] text-[0.8125rem] font-semibold inline-flex items-center gap-1 whitespace-nowrap shrink-0 il-transition cursor-pointer ${
                              hasOverride
                                ? 'bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
                                : 'il-surface-muted text-[var(--color-primary-text)]'
                            }`}
                          >
                            <Clock className="w-3.5 h-3.5" />
                            <span>{hasOverride ? 'Giờ chung' : 'Giờ riêng'}</span>
                          </button>
                        </div>
                        {hasOverride && (
                          <div className="space-y-2 pt-1">
                            <TimePickerControl
                              label="Giờ vào riêng"
                              value={rowStart}
                              onChange={(m) => m !== null && setCustomStartMap((p) => ({ ...p, [w.id]: m }))}
                              quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
                              quickCurrentMinute={isToday ? nowMin : null}
                            />
                            <TimePickerControl
                              label="Giờ ra riêng"
                              value={w.id in customEndMap ? customEndMap[w.id] : endMinute}
                              onChange={(m) => setCustomEndMap((p) => ({ ...p, [w.id]: m }))}
                              allowActive={isToday}
                              quickSuggestedMinute={isToday ? safeSuggestedCheckoutMinute(nowMin, rowStart) : null}
                              quickCurrentMinute={isToday ? nowMin : null}
                            />
                          </div>
                        )}
                      </div>
                    )}
                  </div>
                );
              })}
            </>
          )}
        </div>
      </div>

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}
    </Modal>

    {/* Nested Worker Creation Modal preserving the entire current check-in draft */}
    <Modal
      open={showAddWorker}
      title="Thêm nhân công"
      subtitle="Hồ sơ mới sẽ tự động được chọn trong danh sách Vào ca"
      onClose={() => {
        setShowAddWorker(false);
        setDupWorkerConfirm(null);
        setAddWorkerError(null);
      }}
      maxWidthClass="max-w-md"
      footer={
        <div className="flex justify-end gap-2">
          <button
            type="button"
            onClick={() => {
              setShowAddWorker(false);
              setDupWorkerConfirm(null);
              setAddWorkerError(null);
            }}
            className="min-h-10 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer"
          >
            Hủy
          </button>
          <button
            type="button"
            disabled={saving || !newWorkerName.trim()}
            onClick={() => handleCreateNestedWorker(false)}
            className="min-h-10 px-4 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-40 text-white text-sm font-semibold cursor-pointer"
          >
            {saving ? 'Đang lưu...' : 'Lưu'}
          </button>
        </div>
      }
    >
      <div className="space-y-3">
        <div className="space-y-1">
          <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Họ và tên</label>
          <input
            type="text"
            placeholder="VD: Nguyễn Văn An"
            value={newWorkerName}
            onChange={(e) => setNewWorkerName(e.target.value)}
            className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
          />
        </div>
        <div className="space-y-1">
          <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Năm sinh / CCCD</label>
          <input
            type="text"
            inputMode="numeric"
            placeholder="4 số năm sinh hoặc 12 số CCCD"
            value={newWorkerIdent}
            onChange={(e) => setNewWorkerIdent(e.target.value)}
            className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
          />
        </div>
        <div className="space-y-1">
          <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Ghi chú (tùy chọn)</label>
          <input
            type="text"
            placeholder="Ghi chú..."
            value={newWorkerNotes}
            onChange={(e) => setNewWorkerNotes(e.target.value)}
            className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
          />
        </div>
        {dupWorkerConfirm && (
          <div className="p-2.5 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 space-y-2 text-xs">
            <p className="text-amber-900 dark:text-amber-200">
              Trong danh bạ Site này đã có: <strong>{dupWorkerConfirm.map(workerDisplayName).join(', ')}</strong>. Nếu đây là người khác trùng tên/năm sinh, bạn vẫn có thể lưu.
            </p>
            <div className="flex gap-2">
              <button
                type="button"
                disabled={saving}
                onClick={() => handleCreateNestedWorker(true)}
                className="min-h-8 px-3 rounded-lg bg-amber-600 text-white font-semibold cursor-pointer"
              >
                Vẫn lưu
              </button>
              <button
                type="button"
                onClick={() => setDupWorkerConfirm(null)}
                className="min-h-8 px-3 rounded-lg border border-slate-300 dark:border-slate-700 cursor-pointer"
              >
                Kiểm tra lại
              </button>
            </div>
          </div>
        )}
        {addWorkerError && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{addWorkerError}</p>}
      </div>
    </Modal>
    </>
  );
};

export const BulkCheckoutModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  workDate: string;
  selectedSiteId: string | null;
  onClose: () => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}> = ({ open, dataset, workDate, selectedSiteId, onClose, onCommit, onRefresh }) => {
  const isToday = workDate === todayVN();
  const nowMin = nowMinuteOfDayVN();
  const suggested = isToday ? safeSuggestedCheckoutMinute(nowMin, null) : 17 * 60;
  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const activeItems = useMemo(() => {
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    return dataset.sessions
      .filter(
        (s) =>
          !s.deletedAt &&
          s.workDate === workDate &&
          s.state === 'active' &&
          (!selectedSiteId || sessionMatchesSite(s, selectedSiteId, legacyDefaultSiteId))
      )
      .map((s) => ({ session: s, worker: workerById.get(s.workerId) }))
      .filter((x): x is { session: AttendanceSession; worker: Worker } => Boolean(x.worker))
      .sort((a, b) => compareWorkers(a.worker, b.worker));
  }, [dataset, workDate, selectedSiteId, legacyDefaultSiteId]);

  // ALWAYS start with 0/N selected every time BulkCheckoutModal opens!
  const [selectedIds, setSelectedIds] = useState<string[]>([]);
  const [endMinute, setEndMinute] = useState<number>(suggested);
  const [customEndMap, setCustomEndMap] = useState<Record<string, number>>({});
  const [expandedCustomId, setExpandedCustomId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [groupFeedback, setGroupFeedback] = useState<{
    summary: string;
    succeededCount: number;
    failures: BulkGroupFailureItem[];
  } | null>(null);
  const [saving, setSaving] = useState(false);
  // Preserves exact submitted checkout ops & metadata independently of activeItems across lost responses
  const [unresolvedMap, setUnresolvedMap] = useState<Record<string, UnresolvedCheckoutGroup>>({});
  const unresolvedRef = useRef<Record<string, UnresolvedCheckoutGroup>>({});
  const retainedMetaRef = useRef<
    Record<string, { sessionId: string; workerId: string; label: string; startMinute: number | null; equipmentCode: string | null }>
  >({});
  const syncUnresolved = (next: Record<string, UnresolvedCheckoutGroup>) => {
    unresolvedRef.current = next;
    setUnresolvedMap(next);
  };

  // Display all currently active sessions PLUS any selected unresolved/conflicted sessions
  // that disappeared from `activeItems` after a best-effort refresh, preventing ghost selections.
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
        disappearedFromActive: false
      });
    }

    for (const sid of selectedIds) {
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
        disappearedFromActive: true
      });
    }
    return extras;
  }, [activeItems, selectedIds, unresolvedMap, dataset.workers, dataset.equipment]);

  const hasUnresolved = Object.keys(unresolvedMap).length > 0;
  const allSelected = displayItems.length > 0 && selectedIds.length === displayItems.length;

  const toggle = (sid: string) => {
    setSelectedIds((prev) => {
      if (prev.includes(sid)) {
        if (sid in unresolvedRef.current) {
          const nextUnres = { ...unresolvedRef.current };
          delete nextUnres[sid];
          syncUnresolved(nextUnres);
        }
        delete retainedMetaRef.current[sid];
        setCustomEndMap((p) => {
          const c = { ...p };
          delete c[sid];
          return c;
        });
        if (expandedCustomId === sid) setExpandedCustomId(null);
        return prev.filter((x) => x !== sid);
      }
      return [...prev, sid];
    });
  };

  const handleConfirm = async () => {
    setError(null);
    const activeById = new Map(activeItems.map((x) => [x.session.id, x]));
    const selectedEntries = selectedIds.filter((sid) => activeById.has(sid) || sid in unresolvedRef.current);
    if (selectedEntries.length === 0) {
      setError('Chọn ít nhất một nhân công để kết thúc phiên.');
      return;
    }

    const groups: SyncOperationGroup[] = [];
    const submittedMeta: Array<{ sessionId: string; workerId: string; label: string }> = [];
    try {
      // If any selected unresolved checkout had its end time edited, refresh authoritative state first
      let needsAuthRefresh = false;
      for (const sid of selectedEntries) {
        const unresolved = unresolvedRef.current[sid];
        if (!unresolved) continue;
        const targetEnd = sid in customEndMap ? customEndMap[sid] : endMinute;
        if (targetEnd !== unresolved.targetEnd) {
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
      const nextUnresolved: Record<string, UnresolvedCheckoutGroup> = { ...unresolvedRef.current };

      for (const sid of selectedEntries) {
        const targetEnd = sid in customEndMap ? customEndMap[sid] : endMinute;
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
        if (plan.mode === 'need_refresh') {
          throw new DomainValidationError('Không thể đối soát lần gửi trước. Vui lòng thử lại.');
        }
        if (plan.mode === 'missing_session') {
          continue;
        }

        if (plan.clearUnresolved) {
          delete nextUnresolved[sid];
        }
        const ops = buildCheckoutSessionOps(activeDataset, plan.session, targetEnd);
        const eq = activeDataset.equipment.find((e) => e.id === plan.session.equipmentId);
        nextUnresolved[sid] = {
          sessionId: sid,
          workerId: plan.worker.id,
          label: plan.worker.fullName,
          targetEnd,
          baseRevision: plan.session.revision,
          startMinute: plan.session.startMinute,
          equipmentCode: eq?.code || null,
          operations: ops
        };
        retainedMetaRef.current[sid] = {
          sessionId: sid,
          workerId: plan.worker.id,
          label: plan.worker.fullName,
          startMinute: plan.session.startMinute,
          equipmentCode: eq?.code || null
        };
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

      if (groups.length === 0) {
        setError('Chọn ít nhất một nhân công để kết thúc phiên.');
        return;
      }

      syncUnresolved(nextUnresolved);
      setSaving(true);
      let capturedOutcome: GroupedCommitOutcome | null = null;
      const ok = await onCommit([], `Đã trả máy & ra cho ${groups.length} nhân công`, {
        groups,
        onGroupOutcome: (outcome) => {
          capturedOutcome = outcome;
        }
      });
      const resolvedOutcome = capturedOutcome as GroupedCommitOutcome | null;
      if (resolvedOutcome) {
        const reconciled = reconcileBulkCheckoutDraft(
          { selectedIds, customEndMap },
          submittedMeta,
          resolvedOutcome
        );
        if (!resolvedOutcome.networkError && resolvedOutcome.groupResults.length > 0) {
          const pruned = { ...unresolvedRef.current };
          for (const sid of reconciled.succeededKeys) {
            delete pruned[sid];
            delete retainedMetaRef.current[sid];
            if (expandedCustomId === sid) setExpandedCustomId(null);
          }
          for (const item of reconciled.failedItems) {
            delete pruned[item.key];
          }
          syncUnresolved(pruned);
        }
        setSelectedIds(reconciled.nextDraft.selectedIds);
        setCustomEndMap(reconciled.nextDraft.customEndMap);
        if (reconciled.shouldClose) {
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
        syncUnresolved({});
        retainedMetaRef.current = {};
        setGroupFeedback(null);
        onClose();
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể ra hàng loạt.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Ra ca"
      subtitle={`${selectedIds.length}/${displayItems.length} nhân công`}
      onClose={onClose}
      maxWidthClass="max-w-lg"
      footer={
        <div className="flex justify-end gap-2">
          <button
            type="button"
            onClick={onClose}
            className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer"
          >
            Hủy
          </button>
          <button
            type="button"
            disabled={saving || selectedIds.length === 0}
            onClick={handleConfirm}
            className="min-h-11 px-4 rounded-xl bg-red-600 hover:bg-red-700 disabled:opacity-40 text-white text-sm font-semibold cursor-pointer"
          >
            {saving
              ? 'Đang lưu...'
              : hasUnresolved
                ? `Thử lại / Đối soát (${selectedIds.length})`
                : `Trả máy & ra (${selectedIds.length})`}
          </button>
        </div>
      }
    >
      <TimePickerControl
        label="Giờ ra chung"
        value={endMinute}
        onChange={(m) => m !== null && setEndMinute(m)}
        quickSuggestedMinute={isToday ? suggested : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      {groupFeedback && (
        <div
          data-testid="bulk-checkout-feedback"
          className={`p-3 rounded-xl border text-xs space-y-1.5 ${
            groupFeedback.succeededCount > 0
              ? 'bg-amber-50 dark:bg-amber-950/40 border-amber-300 dark:border-amber-800 text-amber-900 dark:text-amber-100'
              : 'bg-red-50 dark:bg-red-950/40 border-red-200 dark:border-red-900 text-red-700 dark:text-red-300'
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
        <div className="flex items-center justify-between text-xs">
          <span className="font-semibold text-slate-600 dark:text-slate-400 tabular-nums">
            Đã chọn {selectedIds.length}/{displayItems.length}
          </span>
          <button
            type="button"
            onClick={() => {
              if (allSelected) {
                syncUnresolved({});
                retainedMetaRef.current = {};
                setSelectedIds([]);
                setCustomEndMap({});
                setExpandedCustomId(null);
              } else {
                setSelectedIds(displayItems.map((x) => x.sessionId));
              }
            }}
            className="font-semibold text-blue-600 dark:text-blue-400 hover:underline cursor-pointer"
          >
            {allSelected ? 'Bỏ chọn hết' : 'Chọn tất cả'}
          </button>
        </div>
      )}

      <div className="max-h-64 overflow-y-auto rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800">
        {displayItems.length === 0 ? (
          <p className="text-xs text-slate-500 p-4 text-center">Không có nhân công nào đang làm trong ngày này.</p>
        ) : (
          displayItems.map((item) => {
            const sid = item.sessionId;
            const checked = selectedIds.includes(sid);
            const customMin = customEndMap[sid];
            const isExpanded = expandedCustomId === sid;
            return (
              <div
                key={sid}
                className={`p-2.5 space-y-2 transition-colors ${checked ? 'bg-blue-50/50 dark:bg-blue-950/25' : ''}`}
              >
                <div className="flex items-center justify-between gap-2">
                  <label className="flex items-center gap-2.5 min-w-0 flex-1 cursor-pointer">
                    <input
                      type="checkbox"
                      checked={checked}
                      onChange={() => toggle(sid)}
                      className="w-4 h-4 rounded accent-blue-600 shrink-0"
                    />
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-slate-900 dark:text-slate-100 leading-snug break-words">
                        {item.label}
                        {item.isUnresolved && (
                          <span className="ml-1.5 text-[11px] font-semibold text-amber-600 dark:text-amber-400">
                            (Chưa rõ kết quả)
                          </span>
                        )}
                        {!item.isUnresolved && item.disappearedFromActive && (
                          <span className="ml-1.5 text-[11px] font-semibold text-red-600 dark:text-red-400">
                            (Đã thay đổi)
                          </span>
                        )}
                      </p>
                      <p className="text-xs text-slate-500 tabular-nums flex items-center gap-1.5 flex-wrap">
                        <span>Vào {item.startMinute != null ? formatClockColon(item.startMinute) : '?'}</span>
                        {isToday && item.startMinute != null && nowMin < item.startMinute && (
                          <span className="text-[11px] font-semibold text-red-600 dark:text-red-400">
                            Chưa đến giờ vào
                          </span>
                        )}
                        {item.equipmentCode && (
                          <span className="inline-flex items-center gap-1 text-blue-700 dark:text-blue-300 font-semibold">
                            <Camera className="w-3 h-3" />
                            {item.equipmentCode}
                          </span>
                        )}
                      </p>
                    </div>
                  </label>

                  {/* Right-side compact clock icon or actual custom checkout time */}
                  <button
                    type="button"
                    onClick={() => {
                      if (!checked) setSelectedIds((p) => [...p, sid]);
                      if (customMin === undefined) {
                        setCustomEndMap((p) => ({
                          ...p,
                          [sid]: Math.max(endMinute, (item.startMinute ?? 0) + 1)
                        }));
                        setExpandedCustomId(sid);
                      } else {
                        setExpandedCustomId(isExpanded ? null : sid);
                      }
                    }}
                    aria-label={
                      customMin !== undefined
                        ? `Giờ ra riêng ${formatClockColon(customMin)} cho ${item.worker?.fullName || item.label}`
                        : `Đặt giờ ra riêng cho ${item.worker?.fullName || item.label}`
                    }
                    className={`shrink-0 h-9 rounded-full inline-flex items-center justify-center gap-1 cursor-pointer ${
                      customMin !== undefined
                        ? 'px-2.5 bg-blue-100 dark:bg-blue-950/70 text-blue-700 dark:text-blue-300 text-xs font-semibold tabular-nums'
                        : 'w-9 bg-slate-100 dark:bg-slate-800 text-slate-500 hover:text-blue-600'
                    }`}
                  >
                    <Clock className="w-4 h-4" />
                    {customMin !== undefined && <span>{formatClockColon(customMin)}</span>}
                  </button>
                </div>

                {checked && isExpanded && customMin !== undefined && (
                  <div className="pl-6 space-y-1.5">
                    <TimePickerControl
                      label="Giờ ra riêng"
                      value={customMin}
                      onChange={(m) => m !== null && setCustomEndMap((p) => ({ ...p, [sid]: m }))}
                      quickCurrentMinute={isToday ? nowMin : null}
                    />
                    <div className="flex justify-end">
                      <button
                        type="button"
                        onClick={() => {
                          setCustomEndMap((p) => {
                            const c = { ...p };
                            delete c[sid];
                            return c;
                          });
                          setExpandedCustomId(null);
                        }}
                        className="text-xs font-semibold text-slate-500 hover:text-slate-700 cursor-pointer"
                      >
                        Dùng giờ chung
                      </button>
                    </div>
                  </div>
                )}
              </div>
            );
          })
        )}
      </div>

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}
    </Modal>
  );
};
