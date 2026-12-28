import type { AppDataset, SyncPushOperation } from './types';
import type { UnresolvedCheckInGroup } from './operations';
import { activeSessionForEquipment, activeSessionForWorker } from './operations.ts';
import { normalizeEquipmentCode } from './vietnamese.ts';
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

export type UnresolvedDirectoryOpKind =
  | 'worker_create'
  | 'equipment_create'
  | 'equipment_restore'
  | 'equipment_transfer';

/**
 * Exact submitted directory / transfer operation persisted BEFORE sending a network request
 * so response loss, reload, or browser close never creates duplicate workers/equipment or
 * loses the operator's intended check-in association.
 */
export interface UnresolvedDirectoryOperation {
  id: string; // stable id (e.g. primary operationId)
  kind: UnresolvedDirectoryOpKind;
  entityId: string; // workerId, equipmentId, or transferred sessionId
  label: string;
  canonicalCode?: string | null;
  cccd?: string | null;
  /** Target worker in the check-in draft (or '__nested_new_worker__' for nested worker form). */
  targetWorkerId?: string | null;
  intendedEquipmentId?: string | null;
  intendedUseCustomTime?: boolean;
  intendedCustomStartMinute?: number | null;
  intendedCustomEndMinute?: number | null;
  operations: SyncPushOperation[];
  submittedAt: string;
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
  unresolvedDirectoryOps: UnresolvedDirectoryOperation[];
  validationMessage: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface CheckInDraftConflict {
  id: string;
  workerId: string | null;
  message: string;
}

export interface RecoveredDirectoryOperation {
  op: UnresolvedDirectoryOperation;
  resolvedEntityId: string;
}

export interface CheckInDraftRevalidation {
  isPreviousDayDraft: boolean;
  requiresHistoricalEndTime: boolean;
  confirmedSubmittedWorkerIds: string[];
  recoveredDirectoryOps: RecoveredDirectoryOperation[];
  pendingDirectoryOps: UnresolvedDirectoryOperation[];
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

export function hasUnresolvedWebOperations(draft: Pick<WebCheckInDraft, 'unresolvedMap' | 'unresolvedDirectoryOps'>): boolean {
  return (
    Object.keys(draft.unresolvedMap || {}).length > 0 ||
    (draft.unresolvedDirectoryOps?.length || 0) > 0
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
    hasUnresolvedWebOperations(draft)
  );
}

/**
 * Stable serialized content fingerprint excluding `updatedAt` so autosave NEVER writes
 * unchanged draft snapshots or triggers idle parent/child render loops.
 */
export function webDraftContentFingerprint(draft: WebCheckInDraft): string {
  const { updatedAt: _ignored, ...rest } = draft;
  return JSON.stringify(rest);
}

export function draftSummaryCounts(draft: WebCheckInDraft): {
  selectedWorkers: number;
  assignedEquipment: number;
  unresolvedCount: number;
  unresolvedDirectoryCount: number;
} {
  const selectedIds = Object.keys(draft.selectedMap);
  const assignedEquipment = selectedIds.filter((id) => Boolean(draft.selectedMap[id])).length;
  const unresolvedCheckIns = Object.keys(draft.unresolvedMap || {}).length;
  const unresolvedDir = draft.unresolvedDirectoryOps?.length || 0;
  return {
    selectedWorkers: selectedIds.length,
    assignedEquipment,
    unresolvedCount: unresolvedCheckIns + unresolvedDir,
    unresolvedDirectoryCount: unresolvedDir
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
      unresolvedDirectoryOps: Array.isArray(parsed.unresolvedDirectoryOps) ? parsed.unresolvedDirectoryOps : [],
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

/**
 * Checks whether ANY persisted Site draft contains unresolved submitted operations
 * (used before logout so submitted operations are never silently discarded).
 */
export function countUnresolvedDraftsAcrossSites(storage: DraftStorageAdapter | null = defaultStorage()): number {
  if (!storage || typeof window === 'undefined' || !window.localStorage) return 0;
  let total = 0;
  try {
    for (let i = 0; i < window.localStorage.length; i++) {
      const k = window.localStorage.key(i);
      if (!k || !k.startsWith(STORAGE_PREFIX)) continue;
      const raw = storage.getItem(k);
      if (!raw) continue;
      const parsed = JSON.parse(raw) as Partial<WebCheckInDraft>;
      if (parsed && hasUnresolvedWebOperations({
        unresolvedMap: parsed.unresolvedMap || {},
        unresolvedDirectoryOps: parsed.unresolvedDirectoryOps || []
      })) {
        total += 1;
      }
    }
  } catch {
    // ignore
  }
  return total;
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
  const recoveredDirectoryOps: RecoveredDirectoryOperation[] = [];
  const pendingDirectoryOps: UnresolvedDirectoryOperation[] = [];
  const conflicts: CheckInDraftConflict[] = [];

  if (requiresHistoricalEndTime) {
    const [y, m, d] = draft.workDate.split('-');
    conflicts.push({
      id: 'previous_day_active',
      workerId: null,
      message: `Bản nháp thuộc ngày ${d}/${m}/${y} (ngày trước). Không thể tạo phiên Đang làm cho ngày cũ — hãy chọn giờ ra cụ thể hoặc đổi sang ngày hôm nay.`
    });
  }

  // 1. Reconcile unresolved check-in attendance submissions against freshly pulled authoritative dataset
  const liveSessionIds = new Set(dataset.sessions.filter((s) => !s.deletedAt).map((s) => s.id));
  for (const [wid, sub] of Object.entries(draft.unresolvedMap || {})) {
    if (sub.sessionId && liveSessionIds.has(sub.sessionId)) {
      confirmedSubmittedWorkerIds.push(wid);
    }
  }

  // 2. Reconcile unresolved directory / transfer operations (worker create, equipment create/restore, transfer)
  const workersById = new Map(dataset.workers.map((w) => [w.id, w]));
  const eqById = new Map(dataset.equipment.map((e) => [e.id, e]));

  for (const dirOp of draft.unresolvedDirectoryOps || []) {
    if (dirOp.kind === 'worker_create') {
      const matched =
        dataset.workers.find((w) => !w.deletedAt && w.id === dirOp.entityId) ||
        (dirOp.cccd
          ? dataset.workers.find(
              (w) => !w.deletedAt && w.cccd === dirOp.cccd && (!draft.siteId || w.siteId === draft.siteId)
            )
          : undefined);
      if (matched) {
        recoveredDirectoryOps.push({ op: dirOp, resolvedEntityId: matched.id });
      } else {
        pendingDirectoryOps.push(dirOp);
      }
    } else if (dirOp.kind === 'equipment_create' || dirOp.kind === 'equipment_restore') {
      const targetNorm = dirOp.canonicalCode ? normalizeEquipmentCode(dirOp.canonicalCode) : null;
      const matched =
        dataset.equipment.find((e) => !e.deletedAt && e.isActive && e.id === dirOp.entityId) ||
        (targetNorm
          ? dataset.equipment.find(
              (e) =>
                !e.deletedAt &&
                e.isActive &&
                normalizeEquipmentCode(e.code) === targetNorm &&
                (!draft.siteId || e.siteId === draft.siteId)
            )
          : undefined);
      if (matched) {
        recoveredDirectoryOps.push({ op: dirOp, resolvedEntityId: matched.id });
      } else {
        pendingDirectoryOps.push(dirOp);
      }
    } else if (dirOp.kind === 'equipment_transfer') {
      if (liveSessionIds.has(dirOp.entityId)) {
        recoveredDirectoryOps.push({ op: dirOp, resolvedEntityId: dirOp.entityId });
        if (dirOp.targetWorkerId && !confirmedSubmittedWorkerIds.includes(dirOp.targetWorkerId)) {
          confirmedSubmittedWorkerIds.push(dirOp.targetWorkerId);
        }
      } else {
        pendingDirectoryOps.push(dirOp);
      }
    }
  }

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
    if (wEnd === null && !isPreviousDay) {
      const active = activeSessionForWorker(dataset, wid, today);
      if (active && active.workDate >= today) {
        conflicts.push({
          id: `already_active_${wid}`,
          workerId: wid,
          message: `${worker.fullName} đã có phiên đang làm hôm nay.`
        });
      }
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
        const occ = activeSessionForEquipment(dataset, eqId, today);
        if (occ && occ.workDate >= today && occ.workerId !== wid) {
          const holder = workersById.get(occ.workerId);
          conflicts.push({
            id: `occupied_eq_${wid}`,
            workerId: wid,
            message: `Mã máy ${eq.code} (chọn cho ${worker.fullName}) hiện đang được ${holder?.fullName || 'người khác'} giữ hôm nay.`
          });
        }
      }
    }
  }

  return {
    isPreviousDayDraft: isPreviousDay,
    requiresHistoricalEndTime,
    confirmedSubmittedWorkerIds,
    recoveredDirectoryOps,
    pendingDirectoryOps,
    conflicts
  };
}

/**
 * Pure helper that applies a `CheckInDraftRevalidation` onto a `WebCheckInDraft`,
 * removing confirmed submissions and re-associating recovered workers/equipment/transfers
 * without dropping remaining unsubmitted work or pending unresolved operations.
 */
export function applyWebDraftRevalidation(
  draft: WebCheckInDraft,
  reval: CheckInDraftRevalidation,
  nowIso: string = new Date().toISOString()
): { nextDraft: WebCheckInDraft | null; didChange: boolean } {
  let didChange = false;
  const selectedMap = { ...draft.selectedMap };
  const customStartMap = { ...draft.customStartMap };
  const customEndMap = { ...draft.customEndMap };
  let recentlyCreatedIds = [...draft.recentlyCreatedIds];
  let nestedNewWorker = { ...draft.nestedNewWorker };
  const unresolvedMap = { ...draft.unresolvedMap };
  let unresolvedDirectoryOps = [...(draft.unresolvedDirectoryOps || [])];

  // 1. Prune confirmed check-in submissions
  for (const wid of reval.confirmedSubmittedWorkerIds) {
    if (wid in selectedMap) {
      delete selectedMap[wid];
      didChange = true;
    }
    if (wid in customStartMap) {
      delete customStartMap[wid];
      didChange = true;
    }
    if (wid in customEndMap) {
      delete customEndMap[wid];
      didChange = true;
    }
    if (wid in unresolvedMap) {
      delete unresolvedMap[wid];
      didChange = true;
    }
  }

  // 2. Apply recovered directory / transfer operations
  const recoveredIds = new Set(reval.recoveredDirectoryOps.map((r) => r.op.id));
  if (recoveredIds.size > 0) {
    didChange = true;
    unresolvedDirectoryOps = unresolvedDirectoryOps.filter((op) => !recoveredIds.has(op.id));
    for (const { op, resolvedEntityId } of reval.recoveredDirectoryOps) {
      if (op.kind === 'worker_create') {
        recentlyCreatedIds = [resolvedEntityId, ...recentlyCreatedIds.filter((id) => id !== resolvedEntityId)];
        if (!(resolvedEntityId in selectedMap)) {
          selectedMap[resolvedEntityId] = op.intendedEquipmentId || '';
        }
        if (op.intendedUseCustomTime && op.intendedCustomStartMinute != null) {
          customStartMap[resolvedEntityId] = op.intendedCustomStartMinute;
          customEndMap[resolvedEntityId] = op.intendedCustomEndMinute ?? null;
        }
        // Clear matching nested new-worker draft if it matches the recovered worker
        if (nestedNewWorker.fullName.trim() && nestedNewWorker.fullName.trim().toLowerCase() === op.label.trim().toLowerCase()) {
          nestedNewWorker = emptyNestedNewWorkerDraft();
        }
      } else if (op.kind === 'equipment_create' || op.kind === 'equipment_restore') {
        if (op.targetWorkerId === '__nested_new_worker__') {
          nestedNewWorker = { ...nestedNewWorker, equipmentId: resolvedEntityId };
        } else if (op.targetWorkerId && op.targetWorkerId in selectedMap) {
          selectedMap[op.targetWorkerId] = resolvedEntityId;
        }
      } else if (op.kind === 'equipment_transfer' && op.targetWorkerId) {
        delete selectedMap[op.targetWorkerId];
        delete customStartMap[op.targetWorkerId];
        delete customEndMap[op.targetWorkerId];
        delete unresolvedMap[op.targetWorkerId];
      }
    }
  }

  const nextDraft: WebCheckInDraft = {
    ...draft,
    selectedMap,
    customStartMap,
    customEndMap,
    recentlyCreatedIds,
    nestedNewWorker,
    unresolvedMap,
    unresolvedDirectoryOps,
    updatedAt: didChange ? nowIso : draft.updatedAt
  };

  if (!hasMeaningfulWebDraftChanges(nextDraft)) {
    return { nextDraft: null, didChange: true };
  }
  return { nextDraft, didChange };
}
