import React, { useMemo, useState } from 'react';
import {
  AlertTriangle,
  Camera,
  Check,
  ChevronDown,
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
  SyncOperationGroup,
  SyncPushOperation,
  Worker,
  WorkerDayBaseline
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
  suggestedRoundedEndMinute,
  suggestedRoundedStartMinute,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import { dailySummaryForWorker, dailyWageVND, ruleForDate } from '../core/payroll';
import {
  activeSessionForEquipment,
  activeSessionForWorker,
  buildCheckoutSessionOps,
  buildCreateWorkerOps,
  buildDeleteSessionOps,
  buildFindOrCreateEquipmentOps,
  buildQuickTextSaveOps,
  buildRecordSessionOps,
  buildUpdateSessionOps,
  DomainValidationError,
  findDefaultSiteId
} from '../core/operations';
import { Modal } from './Modal';
import { TimePickerControl } from './TimePickerControl';

type CommitFn = (
  ops: SyncPushOperation[],
  toastMessage?: string,
  options?: { workerDayBaseline?: WorkerDayBaseline; groups?: SyncOperationGroup[] }
) => Promise<boolean>;

// ============================================================
// 1. Single Check-In / Attendance Entry Modal ("Vào ca")
// ============================================================

export const CheckInModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  initialDate: string;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, initialDate, onClose, onCommit }) => {
  const today = todayVN();
  const [workDate, setWorkDate] = useState(initialDate);
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();

  const [workerId, setWorkerId] = useState<string>('');
  const [workerQuery, setWorkerQuery] = useState('');
  const [showNewWorker, setShowNewWorker] = useState(false);
  const [newWorkerName, setNewWorkerName] = useState('');
  const [newWorkerIdent, setNewWorkerIdent] = useState('');

  const [equipmentId, setEquipmentId] = useState<string>('');
  const [newEqCode, setNewEqCode] = useState('');
  const [siteId, setSiteId] = useState<string>(() => findDefaultSiteId(dataset) || '');
  const [startMinute, setStartMinute] = useState<number>(() =>
    isToday ? suggestedRoundedStartMinute(nowMin) : 7 * 60 + 30
  );
  const [endMinute, setEndMinute] = useState<number | null>(() => (isToday ? null : 11 * 60 + 30));
  const [notes, setNotes] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [transferConfirm, setTransferConfirm] = useState<{ code: string; holder: string } | null>(null);
  const [dupWorkerConfirm, setDupWorkerConfirm] = useState<Worker[] | null>(null);

  const activeWorkers = useMemo(
    () =>
      dataset.workers
        .filter((w) => !w.deletedAt && w.isActive)
        .filter((w) => !workerQuery.trim() || matchesSearch(workerQuery, workerSearchableText(w)))
        .sort(compareWorkers),
    [dataset.workers, workerQuery]
  );

  const sortedEquipment = useMemo(
    () => dataset.equipment.filter((e) => !e.deletedAt && e.isActive).sort(compareEquipment),
    [dataset.equipment]
  );

  const sortedSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

  const selectedWorker = dataset.workers.find((w) => w.id === workerId);

  const handleCreateInlineWorker = async (force = false) => {
    setError(null);
    try {
      const { worker, ops } = buildCreateWorkerOps(dataset, {
        fullName: newWorkerName,
        identifierText: newWorkerIdent
      });
      if (!force) {
        const dups = potentialDuplicateWorkers(worker.fullName, worker.birthYear, worker.cccd, dataset.workers);
        if (dups.length > 0) {
          setDupWorkerConfirm(dups);
          return;
        }
      }
      setDupWorkerConfirm(null);
      setSaving(true);
      const ok = await onCommit(ops, `Đã thêm ${worker.fullName}`);
      if (ok) {
        setWorkerId(worker.id);
        setWorkerQuery('');
        setNewWorkerName('');
        setNewWorkerIdent('');
        setShowNewWorker(false);
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể thêm nhân công.');
    } finally {
      setSaving(false);
    }
  };

  const handleAddInlineEquipment = async () => {
    setError(null);
    try {
      const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, newEqCode);
      if (ops.length > 0) {
        setSaving(true);
        const ok = await onCommit(ops, `Đã sẵn sàng mã máy ${equipment.code}`);
        if (!ok) return;
      }
      setEquipmentId(equipment.id);
      setNewEqCode('');
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể thêm mã máy.');
    } finally {
      setSaving(false);
    }
  };

  const handleSubmit = async (allowTransfer = false) => {
    setError(null);
    setTransferConfirm(null);
    if (!workerId) {
      setError('Vui lòng chọn nhân công.');
      return;
    }
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId,
        workDate,
        startMinute,
        endMinute,
        equipmentId: equipmentId || null,
        siteId: siteId || null,
        notes,
        transferOccupiedEquipment: allowTransfer
      });
      setSaving(true);
      const ok = await onCommit(ops, endMinute === null ? 'Đã ghi nhận vào ca' : 'Đã lưu chấm công');
      if (ok) onClose();
    } catch (e) {
      if (e instanceof DomainValidationError && e.code === 'equipment_occupied' && e.meta) {
        setTransferConfirm({
          code: String(e.meta.equipmentCode || ''),
          holder: String(e.meta.holderName || '')
        });
      } else {
        setError(e instanceof Error ? e.message : 'Không thể lưu chấm công.');
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Vào ca"
      subtitle={`${weekdayVietnamese(workDate)}, ${displayDDMMYYYY(workDate)}`}
      onClose={onClose}
      footer={
        <div className="flex items-center justify-end gap-2">
          <button
            type="button"
            onClick={onClose}
            className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm font-medium text-slate-700 dark:text-slate-300 hover:bg-slate-100 dark:hover:bg-slate-800 cursor-pointer"
          >
            Hủy
          </button>
          <button
            type="button"
            disabled={saving || !workerId}
            onClick={() => handleSubmit(false)}
            className="min-h-11 px-5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-sm font-semibold cursor-pointer"
          >
            {saving ? 'Đang lưu...' : 'Xong'}
          </button>
        </div>
      }
    >
      {/* Date */}
      <div className="space-y-1">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Ngày chấm công</label>
        <input
          type="date"
          max={today}
          value={workDate}
          onChange={(e) => {
            const nextDate = e.target.value;
            if (!nextDate) return;
            setWorkDate(nextDate);
            if (nextDate !== today && endMinute === null) {
              setEndMinute(Math.min(startMinute + 240, 23 * 60 + 55));
            }
          }}
          className="w-full min-h-11 px-3 py-2 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm font-medium"
        />
      </div>

      {/* Worker picker + inline creation */}
      <div className="space-y-1.5">
        <div className="flex items-center justify-between">
          <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Nhân công</label>
          <button
            type="button"
            onClick={() => setShowNewWorker((v) => !v)}
            className="text-xs font-semibold text-blue-600 dark:text-blue-400 inline-flex items-center gap-1 hover:underline cursor-pointer"
          >
            <UserPlus className="w-3.5 h-3.5" />
            <span>{showNewWorker ? 'Đóng thêm nhanh' : 'Thêm nhân công mới'}</span>
          </button>
        </div>

        {showNewWorker && (
          <div className="p-3 rounded-xl bg-blue-50/70 dark:bg-blue-950/30 border border-blue-200 dark:border-blue-900 space-y-2">
            <input
              type="text"
              placeholder="Họ và tên"
              value={newWorkerName}
              onChange={(e) => setNewWorkerName(e.target.value)}
              className="w-full min-h-10 px-3 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
            />
            <div className="flex gap-2">
              <input
                type="text"
                inputMode="numeric"
                placeholder="Năm sinh / CCCD"
                value={newWorkerIdent}
                onChange={(e) => setNewWorkerIdent(e.target.value)}
                className="flex-1 min-h-10 px-3 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
              />
              <button
                type="button"
                disabled={saving || !newWorkerName.trim()}
                onClick={() => handleCreateInlineWorker(false)}
                className="min-h-10 px-3 rounded-lg bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold shrink-0 cursor-pointer"
              >
                Lưu & chọn
              </button>
            </div>
            {dupWorkerConfirm && (
              <div className="p-2.5 rounded-lg bg-amber-50 dark:bg-amber-950/50 border border-amber-300 dark:border-amber-800 text-xs text-amber-800 dark:text-amber-200 space-y-1.5">
                <p>
                  Đã có hồ sơ tương tự: {dupWorkerConfirm.map((w) => workerDisplayName(w)).join(', ')}. Vẫn thêm mới?
                </p>
                <div className="flex gap-2">
                  <button
                    type="button"
                    onClick={() => handleCreateInlineWorker(true)}
                    className="px-2.5 py-1 rounded bg-amber-600 text-white font-semibold cursor-pointer"
                  >
                    Vẫn thêm
                  </button>
                  <button
                    type="button"
                    onClick={() => setDupWorkerConfirm(null)}
                    className="px-2.5 py-1 rounded bg-white dark:bg-slate-800 border border-amber-300 dark:border-slate-700 cursor-pointer"
                  >
                    Kiểm tra lại
                  </button>
                </div>
              </div>
            )}
          </div>
        )}

        {selectedWorker ? (
          <div className="flex items-center justify-between gap-2 px-3 py-2.5 rounded-xl bg-emerald-50 dark:bg-emerald-950/40 border border-emerald-200 dark:border-emerald-800">
            <span className="text-sm font-semibold text-emerald-900 dark:text-emerald-200">
              {workerDisplayName(selectedWorker)}
            </span>
            <button
              type="button"
              onClick={() => setWorkerId('')}
              className="text-xs font-semibold text-slate-600 dark:text-slate-300 hover:underline cursor-pointer"
            >
              Đổi
            </button>
          </div>
        ) : (
          <div className="space-y-1.5">
            <div className="relative">
              <Search className="w-4 h-4 text-slate-400 absolute left-3 top-1/2 -translate-y-1/2" />
              <input
                type="text"
                placeholder="Tìm tên, năm sinh hoặc CCCD..."
                value={workerQuery}
                onChange={(e) => setWorkerQuery(e.target.value)}
                className="w-full min-h-10 pl-9 pr-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
              />
            </div>
            <div className="max-h-40 overflow-y-auto rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800">
              {activeWorkers.length === 0 ? (
                <p className="text-xs text-slate-500 p-3 text-center">Không tìm thấy nhân công phù hợp.</p>
              ) : (
                activeWorkers.map((w) => {
                  const hasActiveToday = isToday && activeSessionForWorker(dataset, w.id)?.workDate === today;
                  return (
                    <button
                      key={w.id}
                      type="button"
                      onClick={() => setWorkerId(w.id)}
                      className="w-full text-left px-3 py-2.5 text-sm hover:bg-blue-50 dark:hover:bg-slate-800 flex items-center justify-between gap-2 cursor-pointer"
                    >
                      <span className="font-medium text-slate-800 dark:text-slate-100">{workerDisplayName(w)}</span>
                      {hasActiveToday && (
                        <span className="text-[11px] font-semibold px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300 shrink-0">
                          Đang làm
                        </span>
                      )}
                    </button>
                  );
                })
              )}
            </div>
          </div>
        )}
      </div>

      {/* Equipment picker + inline create */}
      <div className="space-y-1.5">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300 flex items-center gap-1.5">
          <Camera className="w-3.5 h-3.5 text-blue-600 dark:text-blue-400" />
          <span>{endMinute === null ? 'Mã máy (bắt buộc khi đang làm)' : 'Mã máy'}</span>
        </label>
        <div className="flex gap-2">
          <select
            value={equipmentId}
            onChange={(e) => {
              setEquipmentId(e.target.value);
              setTransferConfirm(null);
            }}
            className="flex-1 min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm font-medium"
          >
            <option value="">{endMinute === null ? '— Chọn mã máy —' : 'Không chọn'}</option>
            {sortedEquipment.map((eq) => {
              const holder = activeSessionForEquipment(dataset, eq.id);
              const holderName = holder ? dataset.workers.find((w) => w.id === holder.workerId)?.fullName : null;
              return (
                <option key={eq.id} value={eq.id}>
                  {eq.code}
                  {holderName ? ` (Đang bận · ${holderName})` : ''}
                </option>
              );
            })}
          </select>
        </div>
        <div className="flex gap-2">
          <input
            type="text"
            placeholder="Thêm mã máy mới (VD: IL20)"
            value={newEqCode}
            onChange={(e) => setNewEqCode(normalizeEquipmentCode(e.target.value))}
            className="flex-1 min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-slate-50 dark:bg-slate-950 text-xs uppercase font-medium"
          />
          <button
            type="button"
            disabled={saving || !newEqCode.trim()}
            onClick={handleAddInlineEquipment}
            className="min-h-10 px-3 rounded-xl bg-slate-200 hover:bg-slate-300 dark:bg-slate-800 dark:hover:bg-slate-700 disabled:opacity-50 text-xs font-semibold cursor-pointer"
          >
            Thêm máy
          </button>
        </div>
      </div>

      {/* Time controls */}
      <TimePickerControl
        label="Giờ vào"
        value={startMinute}
        onChange={(m) => m !== null && setStartMinute(m)}
        quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        onChange={(m) => setEndMinute(m)}
        allowActive={isToday}
        quickSuggestedMinute={isToday ? suggestedRoundedEndMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      {/* Site */}
      <div className="space-y-1">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Site</label>
        <select
          value={siteId}
          onChange={(e) => setSiteId(e.target.value)}
          className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
        >
          <option value="">Không chọn</option>
          {sortedSites.map((s) => (
            <option key={s.id} value={s.id}>
              {s.name}
            </option>
          ))}
        </select>
      </div>

      {transferConfirm && (
        <div className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 dark:border-amber-800 text-xs text-amber-900 dark:text-amber-200 space-y-2">
          <div className="flex items-start gap-2">
            <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5 text-amber-600" />
            <p>
              Mã máy <strong>{transferConfirm.code}</strong> đang được <strong>{transferConfirm.holder}</strong> giữ. Chuyển máy sẽ gỡ mã máy khỏi phiên đang chạy của người trước (không tự chốt giờ ra) và giao ngay cho nhân công này.
            </p>
          </div>
          <div className="flex gap-2">
            <button
              type="button"
              disabled={saving}
              onClick={() => handleSubmit(true)}
              className="px-3 py-1.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold cursor-pointer"
            >
              Chuyển máy & vào ca
            </button>
            <button
              type="button"
              onClick={() => setTransferConfirm(null)}
              className="px-3 py-1.5 rounded-lg bg-white dark:bg-slate-800 border border-amber-300 dark:border-slate-700 cursor-pointer"
            >
              Hủy
            </button>
          </div>
        </div>
      )}

      {error && (
        <div className="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-700 dark:text-red-300">
          {error}
        </div>
      )}
    </Modal>
  );
};

// ============================================================
// 2. Direct Returning-Worker Popup ("Thêm phiên mới" from + button)
// ============================================================

export const QuickAddSessionModal: React.FC<{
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
  const [siteId, setSiteId] = useState<string>(daySessions[0]?.siteId || findDefaultSiteId(dataset) || '');
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [transferConfirm, setTransferConfirm] = useState<{ code: string; holder: string } | null>(null);

  const sortedEquipment = useMemo(
    () => dataset.equipment.filter((e) => !e.deletedAt && e.isActive).sort(compareEquipment),
    [dataset.equipment]
  );
  const sortedSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

  const handleSave = async (allowTransfer = false) => {
    setError(null);
    setTransferConfirm(null);
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute,
        endMinute,
        equipmentId: equipmentId || null,
        siteId: siteId || null,
        transferOccupiedEquipment: allowTransfer
      });
      setSaving(true);
      const ok = await onCommit(ops, 'Đã thêm phiên mới');
      if (ok) onClose();
    } catch (e) {
      if (e instanceof DomainValidationError && e.code === 'equipment_occupied' && e.meta) {
        setTransferConfirm({ code: String(e.meta.equipmentCode || ''), holder: String(e.meta.holderName || '') });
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
          disabled={saving}
          onClick={() => handleSave(false)}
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
        onChange={(m) => m !== null && setStartMinute(m)}
        quickSuggestedMinute={isToday ? suggestedRoundedStartMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <TimePickerControl
        label="Giờ ra"
        value={endMinute}
        onChange={setEndMinute}
        allowActive={isToday && !hasActiveAlready}
        quickSuggestedMinute={isToday ? suggestedRoundedEndMinute(nowMin) : null}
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
                const { equipment, ops } = buildFindOrCreateEquipmentOps(dataset, newEqCode);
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

      <div className="space-y-1">
        <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Site</label>
        <select
          value={siteId}
          onChange={(e) => setSiteId(e.target.value)}
          className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
        >
          <option value="">Không chọn</option>
          {sortedSites.map((s) => (
            <option key={s.id} value={s.id}>
              {s.name}
            </option>
          ))}
        </select>
      </div>

      {transferConfirm && (
        <div className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 text-xs space-y-2">
          <p>
            Mã máy <strong>{transferConfirm.code}</strong> đang được <strong>{transferConfirm.holder}</strong> giữ. Xác nhận chuyển máy?
          </p>
          <div className="flex gap-2">
            <button
              type="button"
              onClick={() => handleSave(true)}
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
  const isToday = session.workDate === todayVN();
  const suggested = isToday ? suggestedRoundedEndMinute(nowMin) : Math.min((session.startMinute ?? 450) + 240, 23 * 60 + 55);
  const [endMinute, setEndMinute] = useState<number>(Math.max(suggested, (session.startMinute ?? 0) + 5));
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
            disabled={saving}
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

  const sortedEquipment = useMemo(
    () => dataset.equipment.filter((e) => !e.deletedAt && e.isActive).sort(compareEquipment),
    [dataset.equipment]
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

  const saveSingleEdit = async (s: AttendanceSession) => {
    setGeneralError(null);
    try {
      const ops = buildUpdateSessionOps(dataset, s, {
        startMinute: editStart,
        endMinute: editEnd,
        equipmentId: editEqId || null,
        siteId: editSiteId || null,
        notes: editNotes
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

  const handleSaveNewSession = async () => {
    setAddError(null);
    try {
      const ops = buildRecordSessionOps(dataset, {
        workerId: worker.id,
        workDate,
        startMinute: addStart,
        endMinute: addEnd,
        equipmentId: addEqId || null,
        siteId: addSiteId || null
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

  const handleSaveQuickText = async () => {
    setQuickError(null);
    try {
      const ops = buildQuickTextSaveOps(dataset, {
        workerId: worker.id,
        workDate,
        text: quickText,
        defaultEquipmentId: quickEqId || null,
        defaultSiteId: quickSiteId || null,
        expectedBaselineRevisions: quickBaselineRevs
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
          <p className="text-[11px] text-blue-600/80 dark:text-blue-400">Làm tròn lên 5.000 đ</p>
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
          <h3 className="text-xs font-semibold uppercase tracking-wider text-slate-500">Các phiên trong ngày ({sessions.length})</h3>
        </div>

        {sessions.length === 0 ? (
          <p className="text-xs text-slate-500 p-3 rounded-xl border border-dashed border-slate-300 dark:border-slate-700 text-center">
            Chưa có phiên nào. Mở Thêm phiên mới bên dưới.
          </p>
        ) : (
          <div className="divide-y divide-slate-200 dark:divide-slate-800 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900">
            {sessions.map((s) => {
              const isEditing = editingSessionId === s.id;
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
                            disabled={saving}
                            onClick={() => saveSingleEdit(s)}
                            aria-label="Lưu sửa phiên"
                            className="w-9 h-9 rounded-full bg-blue-600 text-white inline-flex items-center justify-center cursor-pointer"
                          >
                            <Check className="w-4 h-4" />
                          </button>
                        </div>
                      </div>
                      <TimePickerControl label="Giờ vào" value={editStart} onChange={(m) => m !== null && setEditStart(m)} />
                      <TimePickerControl label="Giờ ra" value={editEnd} onChange={setEditEnd} allowActive={isToday || s.state === 'active'} />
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
                  disabled={saving}
                  onClick={handleSaveNewSession}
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
              quickSuggestedMinute={isToday ? suggestedRoundedEndMinute(nowMin) : null}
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
                  disabled={saving || quickPreview.errors.length > 0}
                  onClick={handleSaveQuickText}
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
// 5. Bulk Check-In & Bulk Checkout Modals
// ============================================================

export const BulkCheckInModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  initialDate: string;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, initialDate, onClose, onCommit }) => {
  const today = todayVN();
  const [workDate, setWorkDate] = useState(initialDate);
  const isToday = workDate === today;
  const nowMin = nowMinuteOfDayVN();

  const [startMinute, setStartMinute] = useState(() => (isToday ? suggestedRoundedStartMinute(nowMin) : 7 * 60 + 30));
  const [endMinute, setEndMinute] = useState<number | null>(() => (isToday ? null : 11 * 60 + 30));
  const [siteId, setSiteId] = useState(() => findDefaultSiteId(dataset) || '');
  const [query, setQuery] = useState('');
  const [selectedMap, setSelectedMap] = useState<Record<string, string>>({}); // workerId -> equipmentId
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const workers = useMemo(
    () =>
      dataset.workers
        .filter((w) => !w.deletedAt && w.isActive)
        .filter((w) => !isToday || activeSessionForWorker(dataset, w.id)?.workDate !== today)
        .filter((w) => !query.trim() || matchesSearch(query, workerSearchableText(w)))
        .sort(compareWorkers),
    [dataset, isToday, today, query]
  );

  const availableEquipment = useMemo(
    () =>
      dataset.equipment
        .filter((e) => !e.deletedAt && e.isActive && (!isToday || endMinute !== null || !activeSessionForEquipment(dataset, e.id)))
        .sort(compareEquipment),
    [dataset, isToday, endMinute]
  );

  const sortedSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );

  const selectedIds = Object.keys(selectedMap);

  const toggleWorker = (id: string) => {
    setSelectedMap((prev) => {
      const next = { ...prev };
      if (id in next) delete next[id];
      else next[id] = '';
      return next;
    });
  };

  const handleSubmit = async () => {
    setError(null);
    if (selectedIds.length === 0) {
      setError('Vui lòng chọn ít nhất một nhân công.');
      return;
    }
    const groups: SyncOperationGroup[] = [];
    const usedEq = new Set<string>();
    try {
      for (const wid of selectedIds) {
        const eqId = selectedMap[wid] || null;
        if (endMinute === null) {
          if (!eqId) throw new DomainValidationError('Vui lòng chọn mã máy cho tất cả nhân công vào ca đang làm.');
          if (usedEq.has(eqId)) throw new DomainValidationError('Không thể giao cùng một mã máy cho hai người đang làm cùng lúc.');
          usedEq.add(eqId);
        }
        const ops = buildRecordSessionOps(dataset, {
          workerId: wid,
          workDate,
          startMinute,
          endMinute,
          equipmentId: eqId,
          siteId: siteId || null
        });
        const w = dataset.workers.find((x) => x.id === wid);
        groups.push({ workerId: wid, label: w?.fullName || wid, operations: ops });
      }
      setSaving(true);
      const ok = await onCommit([], `Đã ghi nhận cho ${selectedIds.length} nhân công`, { groups });
      if (ok) onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể lưu hàng loạt.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Vào hàng loạt"
      subtitle={`${selectedIds.length} nhân công đã chọn`}
      onClose={onClose}
      maxWidthClass="max-w-xl"
      footer={
        <div className="flex justify-end gap-2">
          <button type="button" onClick={onClose} className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer">
            Hủy
          </button>
          <button
            type="button"
            disabled={saving || selectedIds.length === 0}
            onClick={handleSubmit}
            className="min-h-11 px-5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-sm font-semibold cursor-pointer"
          >
            {saving ? 'Đang lưu...' : `Xác nhận (${selectedIds.length})`}
          </button>
        </div>
      }
    >
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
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
        <div className="space-y-1">
          <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Site</label>
          <select
            value={siteId}
            onChange={(e) => setSiteId(e.target.value)}
            className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
          >
            <option value="">Không chọn</option>
            {sortedSites.map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
        </div>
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
        quickSuggestedMinute={isToday ? suggestedRoundedEndMinute(nowMin) : null}
        quickCurrentMinute={isToday ? nowMin : null}
      />

      <div className="space-y-1.5">
        <input
          type="text"
          placeholder="Tìm nhân công..."
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          className="w-full min-h-10 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
        />
        <div className="max-h-56 overflow-y-auto rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800">
          {workers.map((w) => {
            const checked = w.id in selectedMap;
            return (
              <div key={w.id} className="p-2.5 flex items-center justify-between gap-2 flex-wrap">
                <label className="flex items-center gap-2.5 text-sm font-medium cursor-pointer flex-1 min-w-0">
                  <input
                    type="checkbox"
                    checked={checked}
                    onChange={() => toggleWorker(w.id)}
                    className="w-4 h-4 rounded accent-blue-600"
                  />
                  <span className="truncate">{workerDisplayName(w)}</span>
                </label>
                {checked && (
                  <select
                    value={selectedMap[w.id]}
                    onChange={(e) => setSelectedMap((p) => ({ ...p, [w.id]: e.target.value }))}
                    className="min-h-9 px-2 rounded-lg border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-xs font-medium"
                  >
                    <option value="">{endMinute === null ? '— Chọn máy —' : 'Không gắn máy'}</option>
                    {availableEquipment.map((eq) => (
                      <option key={eq.id} value={eq.id}>
                        {eq.code}
                      </option>
                    ))}
                  </select>
                )}
              </div>
            );
          })}
        </div>
      </div>

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}
    </Modal>
  );
};

export const BulkCheckoutModal: React.FC<{
  open: boolean;
  dataset: AppDataset;
  workDate: string;
  onClose: () => void;
  onCommit: CommitFn;
}> = ({ open, dataset, workDate, onClose, onCommit }) => {
  const isToday = workDate === todayVN();
  const nowMin = nowMinuteOfDayVN();
  const suggested = isToday ? suggestedRoundedEndMinute(nowMin) : 17 * 60;

  const activeItems = useMemo(() => {
    const workerById = new Map(dataset.workers.map((w) => [w.id, w]));
    return dataset.sessions
      .filter((s) => !s.deletedAt && s.workDate === workDate && s.state === 'active')
      .map((s) => ({ session: s, worker: workerById.get(s.workerId) }))
      .filter((x): x is { session: AttendanceSession; worker: Worker } => Boolean(x.worker))
      .sort((a, b) => compareWorkers(a.worker, b.worker));
  }, [dataset, workDate]);

  const [selectedIds, setSelectedIds] = useState<string[]>(() => activeItems.map((x) => x.session.id));
  const [endMinute, setEndMinute] = useState<number>(suggested);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const toggle = (sid: string) => {
    setSelectedIds((prev) => (prev.includes(sid) ? prev.filter((x) => x !== sid) : [...prev, sid]));
  };

  const handleConfirm = async () => {
    setError(null);
    const chosen = activeItems.filter((x) => selectedIds.includes(x.session.id));
    if (chosen.length === 0) {
      setError('Chọn ít nhất một nhân công để kết thúc phiên.');
      return;
    }
    const groups: SyncOperationGroup[] = [];
    try {
      for (const item of chosen) {
        groups.push({
          workerId: item.worker.id,
          label: item.worker.fullName,
          operations: buildCheckoutSessionOps(dataset, item.session, endMinute)
        });
      }
      setSaving(true);
      const ok = await onCommit([], `Đã trả máy & ra cho ${chosen.length} nhân công`, { groups });
      if (ok) onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Không thể ra hàng loạt.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      title="Ra hàng loạt"
      subtitle={`${selectedIds.length}/${activeItems.length} nhân công đang làm`}
      onClose={onClose}
      maxWidthClass="max-w-lg"
      footer={
        <div className="flex justify-end gap-2">
          <button type="button" onClick={onClose} className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer">
            Hủy
          </button>
          <button
            type="button"
            disabled={saving || selectedIds.length === 0}
            onClick={handleConfirm}
            className="min-h-11 px-4 rounded-xl bg-red-600 hover:bg-red-700 disabled:opacity-50 text-white text-sm font-semibold cursor-pointer"
          >
            {saving ? 'Đang lưu...' : `Trả máy & ra (${selectedIds.length})`}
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

      <div className="max-h-60 overflow-y-auto rounded-xl border border-slate-200 dark:border-slate-800 divide-y divide-slate-100 dark:divide-slate-800">
        {activeItems.length === 0 ? (
          <p className="text-xs text-slate-500 p-4 text-center">Không có nhân công nào đang làm trong ngày này.</p>
        ) : (
          activeItems.map(({ session, worker }) => {
            const eq = dataset.equipment.find((e) => e.id === session.equipmentId);
            return (
              <label key={session.id} className="p-2.5 flex items-center justify-between gap-2 cursor-pointer hover:bg-slate-50 dark:hover:bg-slate-800/60">
                <div className="flex items-center gap-2.5 min-w-0">
                  <input
                    type="checkbox"
                    checked={selectedIds.includes(session.id)}
                    onChange={() => toggle(session.id)}
                    className="w-4 h-4 accent-red-600"
                  />
                  <div className="min-w-0">
                    <p className="text-sm font-medium truncate">{workerDisplayName(worker)}</p>
                    <p className="text-xs text-slate-500 tabular-nums">
                      Vào {session.startMinute != null ? formatClockColon(session.startMinute) : '?'}
                      {eq ? ` · ${eq.code}` : ''}
                    </p>
                  </div>
                </div>
              </label>
            );
          })
        )}
      </div>

      {error && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{error}</p>}
    </Modal>
  );
};
