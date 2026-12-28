import type { AppDataset } from './types';
import type { UnresolvedCheckInGroup } from './operations';
import { activeSessionForEquipment, activeSessionForWorker } from './operations.ts';
import { todayVN } from './time.ts';

export interface NestedNewWorkerDraft {
  isOpen: boolean;
  fullName: string;
  identifierText: string;
  notes: string;
  equipmentId: string;
  useCustomTime: boolean;
  customStartMinute: number | null;
  customEndMinute: number | null;
}

export interface NestedEquipmentDraft {
  targetWorkerId: string | null;
  searchText: string;
  customCodeInput: string;
  isCustomExpanded: boolean;
}

export interface WebCheckInDraft {
  version: 1;
  draftId: string;
  siteId: string | null;
  workDate: string; // YYYY-MM-DD
  startMinute: number;
  endMinute: number | null;
  didManuallyEditStart: boolean;
  didManuallyEditEnd: boolean;
  selectedMap: Record<string, string>; // workerId -> equipmentId ('' when unassigned)
  customStartMap: Record<string, number>;
  customEndMap: Record<string, number | null>;
  recentlyCreatedIds: string[];
  query: string;
  nestedNewWorker: NestedNewWorkerDraft;
  nestedEquipment: NestedEquipmentDraft;
  approvedFutureStartWorkerIds: string[];
  unresolvedMap: Record<string, UnresolvedCheckInGroup>;
  validationMessage: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface CheckInDraftConflict {
  id: string;
  workerId: string | null;
  message: string;
}

export interface CheckInDraftRevalidation {
  isPreviousDayDraft: boolean;
  requiresHistoricalEndTime: boolean;
  confirmedSubmittedWorkerIds: string[];
  conflicts: CheckInDraftConflict[];
}

export interface DraftStorageAdapter {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

const STORAGE_PREFIX = 'il_checkin_draft_v1_';

export function checkInDraftStorageKey(siteId: string | null): string {
  return `${STORAGE_PREFIX}${siteId || 'default'}`;
}

export function emptyNestedNewWorkerDraft(): NestedNewWorkerDraft {
  return {
    isOpen: false,
    fullName: '',
    identifierText: '',
    notes: '',
    equipmentId: '',
    useCustomTime: false,
    customStartMinute: null,
    customEndMinute: null
  };
}

export function emptyNestedEquipmentDraft(): NestedEquipmentDraft {
  return {
    targetWorkerId: null,
    searchText: '',
    customCodeInput: '',
    isCustomExpanded: false
  };
}

export function hasNestedNewWorkerContent(nested: NestedNewWorkerDraft): boolean {
  return Boolean(
    nested.fullName.trim() ||
    nested.identifierText.trim() ||
    nested.notes.trim() ||
    nested.equipmentId ||
    nested.useCustomTime
  );
}

export function hasMeaningfulWebDraftChanges(draft: WebCheckInDraft): boolean {
  return (
    Object.keys(draft.selectedMap).length > 0 ||
    draft.didManuallyEditStart ||
    draft.didManuallyEditEnd ||
    Object.keys(draft.customStartMap).length > 0 ||
    Object.keys(draft.customEndMap).length > 0 ||
    hasNestedNewWorkerContent(draft.nestedNewWorker) ||
    Boolean(draft.nestedEquipment.customCodeInput.trim() || draft.nestedEquipment.searchText.trim()) ||
    Object.keys(draft.unresolvedMap).length > 0
  );
}

export function draftSummaryCounts(draft: WebCheckInDraft): { selectedWorkers: number; assignedEquipment: number; unresolvedCount: number } {
  const selectedIds = Object.keys(draft.selectedMap);
  const assignedEquipment = selectedIds.filter((id) => Boolean(draft.selectedMap[id])).length;
  return {
    selectedWorkers: selectedIds.length,
    assignedEquipment,
    unresolvedCount: Object.keys(draft.unresolvedMap).length
  };
}

function defaultStorage(): DraftStorageAdapter | null {
  if (typeof window === 'undefined' || !window.localStorage) return null;
  return window.localStorage;
}

export function saveWebCheckInDraft(
  draft: WebCheckInDraft,
  storage: DraftStorageAdapter | null = defaultStorage()
): { ok: true } | { ok: false; error: string } {
  if (!storage) return { ok: false, error: 'Trình duyệt không hỗ trợ lưu bản nháp cục bộ.' };
  try {
    storage.setItem(checkInDraftStorageKey(draft.siteId), JSON.stringify(draft));
    return { ok: true };
  } catch {
    return { ok: false, error: 'Không thể lưu bản nháp vào bộ nhớ trình duyệt (có thể bộ nhớ đã đầy hoặc bị khóa).' };
  }
}

export function loadWebCheckInDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage()
): WebCheckInDraft | null {
  if (!storage) return null;
  try {
    const raw = storage.getItem(checkInDraftStorageKey(siteId));
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<WebCheckInDraft>;
    if (!parsed || parsed.version !== 1 || !parsed.draftId || !parsed.workDate) return null;
    return {
      version: 1,
      draftId: parsed.draftId,
      siteId: parsed.siteId ?? siteId ?? null,
      workDate: parsed.workDate,
      startMinute: typeof parsed.startMinute === 'number' ? parsed.startMinute : 7 * 60 + 30,
      endMinute: typeof parsed.endMinute === 'number' ? parsed.endMinute : null,
      didManuallyEditStart: Boolean(parsed.didManuallyEditStart),
      didManuallyEditEnd: Boolean(parsed.didManuallyEditEnd),
      selectedMap: parsed.selectedMap && typeof parsed.selectedMap === 'object' ? parsed.selectedMap : {},
      customStartMap: parsed.customStartMap && typeof parsed.customStartMap === 'object' ? parsed.customStartMap : {},
      customEndMap: parsed.customEndMap && typeof parsed.customEndMap === 'object' ? parsed.customEndMap : {},
      recentlyCreatedIds: Array.isArray(parsed.recentlyCreatedIds) ? parsed.recentlyCreatedIds : [],
      query: typeof parsed.query === 'string' ? parsed.query : '',
      nestedNewWorker: { ...emptyNestedNewWorkerDraft(), ...(parsed.nestedNewWorker || {}) },
      nestedEquipment: { ...emptyNestedEquipmentDraft(), ...(parsed.nestedEquipment || {}) },
      approvedFutureStartWorkerIds: Array.isArray(parsed.approvedFutureStartWorkerIds) ? parsed.approvedFutureStartWorkerIds : [],
      unresolvedMap: parsed.unresolvedMap && typeof parsed.unresolvedMap === 'object' ? parsed.unresolvedMap : {},
      validationMessage: typeof parsed.validationMessage === 'string' ? parsed.validationMessage : null,
      createdAt: parsed.createdAt || new Date().toISOString(),
      updatedAt: parsed.updatedAt || new Date().toISOString()
    };
  } catch {
    return null;
  }
}

export function clearWebCheckInDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage()
): void {
  if (!storage) return;
  try {
    storage.removeItem(checkInDraftStorageKey(siteId));
  } catch {
    // ignore
  }
}

export function clearAllWebCheckInDrafts(storage: DraftStorageAdapter | null = defaultStorage()): void {
  if (!storage || typeof window === 'undefined' || !window.localStorage) return;
  try {
    const keys: string[] = [];
    for (let i = 0; i < window.localStorage.length; i++) {
      const k = window.localStorage.key(i);
      if (k && k.startsWith(STORAGE_PREFIX)) keys.push(k);
    }
    for (const k of keys) storage.removeItem(k);
  } catch {
    // ignore
  }
}

export function revalidateWebCheckInDraft(
  draft: WebCheckInDraft,
  dataset: AppDataset,
  now: Date = new Date()
): CheckInDraftRevalidation {
  const today = todayVN(now);
  const isPreviousDay = draft.workDate < today;
  const selectedIds = Object.keys(draft.selectedMap);

  const requiresHistoricalEndTime =
    isPreviousDay &&
    (selectedIds.length === 0
      ? draft.endMinute === null
      : selectedIds.some((wid) => (wid in draft.customEndMap ? draft.customEndMap[wid] : draft.endMinute) === null));

  const confirmedSubmittedWorkerIds: string[] = [];
  const conflicts: CheckInDraftConflict[] = [];

  if (requiresHistoricalEndTime) {
    const [y, m, d] = draft.workDate.split('-');
    conflicts.push({
      id: 'previous_day_active',
      workerId: null,
      message: `Bản nháp thuộc ngày ${d}/${m}/${y} (ngày trước). Không thể tạo phiên Đang làm cho ngày cũ — hãy chọn giờ ra cụ thể hoặc đổi sang ngày hôm nay.`
    });
  }

  // Reconcile unresolved submissions against freshly pulled authoritative dataset
  const liveSessionIds = new Set(dataset.sessions.filter((s) => !s.deletedAt).map((s) => s.id));
  for (const [wid, sub] of Object.entries(draft.unresolvedMap)) {
    if (sub.sessionId && liveSessionIds.has(sub.sessionId)) {
      confirmedSubmittedWorkerIds.push(wid);
    }
  }

  const workersById = new Map(dataset.workers.map((w) => [w.id, w]));
  const eqById = new Map(dataset.equipment.map((e) => [e.id, e]));

  for (const wid of selectedIds) {
    if (confirmedSubmittedWorkerIds.includes(wid)) continue;
    const worker = workersById.get(wid);
    if (!worker || worker.deletedAt) {
      conflicts.push({
        id: `missing_worker_${wid}`,
        workerId: wid,
        message: 'Một nhân công trong bản nháp không còn hoạt động tại Site này.'
      });
      continue;
    }
    const wEnd = wid in draft.customEndMap ? draft.customEndMap[wid] : draft.endMinute;
    if (wEnd === null && !isPreviousDay && activeSessionForWorker(dataset, wid, undefined, now)) {
      conflicts.push({
        id: `already_active_${wid}`,
        workerId: wid,
        message: `${worker.fullName} đã có phiên đang làm hôm nay.`
      });
    }
    const eqId = draft.selectedMap[wid];
    if (eqId) {
      const eq = eqById.get(eqId);
      if (!eq || eq.deletedAt) {
        conflicts.push({
          id: `deleted_eq_${wid}`,
          workerId: wid,
          message: `Mã máy gán cho ${worker.fullName} đã bị xóa.`
        });
      } else if (wEnd === null && !isPreviousDay) {
        const holderSess = activeSessionForEquipment(dataset, eqId, undefined, now);
        if (holderSess && holderSess.workerId !== wid) {
          const holder = workersById.get(holderSess.workerId);
          conflicts.push({
            id: `occupied_eq_${wid}`,
            workerId: wid,
            message: `Mã máy ${eq.code} (chọn cho ${worker.fullName}) hiện đang được ${holder?.fullName || 'nhân công khác'} giữ hôm nay.`
          });
        }
      }
    }
  }

  return {
    isPreviousDayDraft: isPreviousDay,
    requiresHistoricalEndTime,
    confirmedSubmittedWorkerIds,
    conflicts
  };
}
