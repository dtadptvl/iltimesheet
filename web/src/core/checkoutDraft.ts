import type { AppDataset, WorkShiftId } from './types';
import type { UnresolvedCheckoutGroup } from './operations';
import type { DraftStorageAdapter, PostLoginRecoveryResult, VaultLogoutOptions, VaultLogoutResult } from './checkInDraft';
import { formatWallClockVietnamese, todayVN } from './time.ts';

export interface WebCheckOutSessionContext {
  sessionId: string;
  workerId: string;
  label: string;
  startMinute: number | null;
  equipmentId: string | null;
  equipmentCode: string | null;
  baseRevision: number;
  /** Exact active EquipmentAssignment ID observed when selected/reviewed (optional for Build 43/44 drafts). */
  assignmentId?: string | null;
  /** Exact active EquipmentAssignment revision observed when selected/reviewed (optional for Build 43/44 drafts). */
  assignmentBaseRevision?: number | null;
  /** Scheduled auto-checkout minute observed when selected/reviewed (optional for Build ≤46 drafts). */
  scheduledEndMinute?: number | null;
}

export interface WebCheckOutDraft {
  version: 1;
  workflowType: 'checkout';
  draftId: string;
  operatorScopeId?: string | null;
  siteId: string | null;
  workDate: string; // YYYY-MM-DD
  /** Optional shift context for shift-scoped `Ra ca` drafts (v2.12.0). */
  shift?: WorkShiftId | null;
  /** Identifies the ACTUAL attendance sessions (`AttendanceSession.id`) being completed — never merely worker IDs. */
  selectedSessionIds: string[];
  sessionContextMap: Record<string, WebCheckOutSessionContext>;
  sharedEndMinute: number;
  useCurrentTime: boolean;
  didManuallyEditSharedEnd: boolean;
  /** Individual checkout-time overrides keyed strictly by `sessionId`. */
  customEndMap: Record<string, number>;
  /** Exact submitted checkout operations preserved across crashes/refreshes/logout with original operationIds. */
  unresolvedMap: Record<string, UnresolvedCheckoutGroup>;
  failedMessagesBySessionId: Record<string, string>;
  validationMessage: string | null;
  createdAt: string;
  updatedAt: string;
}

export type WebCheckOutConflictKind =
  | 'previous_day_draft'
  | 'completed_by_another_device'
  | 'session_deleted'
  | 'session_incomplete_rolled_over'
  | 'session_edited_remotely'
  | 'worker_started_new_session'
  | 'equipment_custody_changed';

export interface WebCheckOutDraftConflict {
  id: string;
  sessionId: string | null;
  kind: WebCheckOutConflictKind;
  message: string;
}

export interface WebCheckOutDraftRevalidation {
  isPreviousDayDraft: boolean;
  confirmedCompletedSessionIds: string[];
  externallyCompletedSessionIds: string[];
  unavailableSessionIds: string[];
  materiallyChangedActiveSessionIds: string[];
  conflicts: WebCheckOutDraftConflict[];
}

const SCOPED_CHECKOUT_PREFIX = 'il_checkout_draft_v2_';
const UNSCOPED_CHECKOUT_PREFIX = 'il_checkout_draft_v1_';
const CHECKOUT_VAULT_PREFIX = 'il_web_unresolved_checkout_v1_';

function defaultStorage(): DraftStorageAdapter | null {
  if (typeof window === 'undefined' || !window.localStorage) return null;
  return window.localStorage;
}

function listStorageKeys(storage: DraftStorageAdapter): string[] {
  if (typeof storage.keys === 'function') return storage.keys();
  const out: string[] = [];
  if (typeof storage.length === 'number' && typeof storage.key === 'function') {
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k) out.push(k);
    }
  }
  return out;
}

export function checkOutDraftStorageKey(
  siteId: string | null,
  operatorScopeId?: string | null
): string {
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  if (scope) {
    return `${SCOPED_CHECKOUT_PREFIX}${scope}_${siteId || 'default'}`;
  }
  return `${UNSCOPED_CHECKOUT_PREFIX}${siteId || 'default'}`;
}

export function unresolvedCheckOutVaultStorageKey(operatorScopeId: string, siteId: string | null): string {
  return `${CHECKOUT_VAULT_PREFIX}${operatorScopeId}_${siteId || 'default'}`;
}

export function hasUnresolvedWebCheckOutOperations(draft: Pick<WebCheckOutDraft, 'unresolvedMap'>): boolean {
  return Object.keys(draft.unresolvedMap || {}).length > 0;
}

export function hasMeaningfulWebCheckOutDraftChanges(draft: WebCheckOutDraft): boolean {
  return (
    draft.selectedSessionIds.length > 0 ||
    draft.didManuallyEditSharedEnd ||
    Object.keys(draft.customEndMap || {}).length > 0 ||
    hasUnresolvedWebCheckOutOperations(draft)
  );
}

/**
 * Stable serialized content fingerprint excluding `updatedAt` so autosave NEVER writes
 * unchanged checkout snapshots or triggers idle React render loops.
 */
export function webCheckOutDraftContentFingerprint(draft: WebCheckOutDraft): string {
  const { updatedAt: _ignored, ...rest } = draft;
  return JSON.stringify(rest);
}

export function checkoutDraftSummaryCounts(draft: WebCheckOutDraft): {
  selectedSessions: number;
  customOverrides: number;
  unresolvedCount: number;
} {
  const tracked = new Set([...draft.selectedSessionIds, ...Object.keys(draft.unresolvedMap || {})]);
  return {
    selectedSessions: tracked.size,
    customOverrides: Object.keys(draft.customEndMap || {}).length,
    unresolvedCount: Object.keys(draft.unresolvedMap || {}).length
  };
}

function parseNormalizedCheckOutDraft(raw: string | null, fallbackSiteId: string | null): WebCheckOutDraft | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<WebCheckOutDraft>;
    if (!parsed || parsed.version !== 1 || !parsed.draftId || !parsed.workDate) return null;
    return {
      version: 1,
      workflowType: 'checkout',
      draftId: parsed.draftId,
      ...(typeof parsed.operatorScopeId === 'string' && parsed.operatorScopeId.trim()
        ? { operatorScopeId: parsed.operatorScopeId.trim() }
        : {}),
      siteId: parsed.siteId ?? fallbackSiteId ?? null,
      workDate: parsed.workDate,
      selectedSessionIds: Array.isArray(parsed.selectedSessionIds) ? parsed.selectedSessionIds : [],
      sessionContextMap: parsed.sessionContextMap && typeof parsed.sessionContextMap === 'object' ? parsed.sessionContextMap : {},
      sharedEndMinute: typeof parsed.sharedEndMinute === 'number' ? parsed.sharedEndMinute : 17 * 60,
      useCurrentTime: Boolean(parsed.useCurrentTime),
      didManuallyEditSharedEnd: Boolean(parsed.didManuallyEditSharedEnd),
      customEndMap: parsed.customEndMap && typeof parsed.customEndMap === 'object' ? parsed.customEndMap : {},
      unresolvedMap: parsed.unresolvedMap && typeof parsed.unresolvedMap === 'object' ? parsed.unresolvedMap : {},
      failedMessagesBySessionId:
        parsed.failedMessagesBySessionId && typeof parsed.failedMessagesBySessionId === 'object'
          ? parsed.failedMessagesBySessionId
          : {},
      validationMessage: typeof parsed.validationMessage === 'string' ? parsed.validationMessage : null,
      createdAt: parsed.createdAt || new Date().toISOString(),
      updatedAt: parsed.updatedAt || new Date().toISOString()
    };
  } catch {
    return null;
  }
}

function listOwnedCheckOutDraftEntries(
  operatorScopeId: string,
  storage: DraftStorageAdapter
): Array<{ key: string; draft: WebCheckOutDraft }> {
  const prefix = `${SCOPED_CHECKOUT_PREFIX}${operatorScopeId}_`;
  const entries: Array<{ key: string; draft: WebCheckOutDraft }> = [];
  for (const k of listStorageKeys(storage)) {
    if (!k.startsWith(prefix)) continue;
    const parsed = parseNormalizedCheckOutDraft(storage.getItem(k), null);
    if (!parsed) continue;
    if (parsed.operatorScopeId && parsed.operatorScopeId !== operatorScopeId) continue;
    entries.push({ key: k, draft: { ...parsed, operatorScopeId } });
  }
  return entries;
}

export function saveWebCheckOutDraft(
  draft: WebCheckOutDraft,
  storage: DraftStorageAdapter | null = defaultStorage()
): { ok: true } | { ok: false; error: string } {
  if (!storage) return { ok: false, error: 'Trình duyệt không hỗ trợ lưu bản nháp cục bộ.' };
  const scope = typeof draft.operatorScopeId === 'string' && draft.operatorScopeId.trim() ? draft.operatorScopeId.trim() : null;
  const targetKey = checkOutDraftStorageKey(draft.siteId, scope);
  try {
    storage.setItem(targetKey, JSON.stringify(draft));
    return { ok: true };
  } catch {
    return { ok: false, error: 'Không thể lưu bản nháp Ra ca vào bộ nhớ trình duyệt (có thể bộ nhớ đã đầy hoặc bị khóa).' };
  }
}

export function loadWebCheckOutDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage(),
  expectedOperatorScopeId: string | null = null
): WebCheckOutDraft | null {
  if (!storage) return null;
  const scope =
    typeof expectedOperatorScopeId === 'string' && expectedOperatorScopeId.trim()
      ? expectedOperatorScopeId.trim()
      : null;
  if (!scope) {
    return parseNormalizedCheckOutDraft(storage.getItem(checkOutDraftStorageKey(siteId, null)), siteId);
  }
  const parsed = parseNormalizedCheckOutDraft(storage.getItem(checkOutDraftStorageKey(siteId, scope)), siteId);
  if (!parsed) return null;
  if (parsed.operatorScopeId && parsed.operatorScopeId !== scope) return null;
  return { ...parsed, operatorScopeId: scope };
}

export function clearWebCheckOutDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): { ok: true } | { ok: false; error: string } {
  if (!storage) return { ok: true };
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  try {
    storage.removeItem(checkOutDraftStorageKey(siteId, scope));
    return { ok: true };
  } catch {
    return { ok: false, error: 'Không thể xóa bản nháp Ra ca khỏi bộ nhớ trình duyệt.' };
  }
}

/**
 * Discards ONLY ordinary unsent checkout selections while keeping all unresolved submitted
 * checkout operations intact. Returns `null` when nothing unresolved remains.
 */
export function discardOrdinaryWebCheckOutWork(
  draft: WebCheckOutDraft,
  nowIso: string = new Date().toISOString()
): WebCheckOutDraft | null {
  const unresolvedIds = Object.keys(draft.unresolvedMap || {});
  if (unresolvedIds.length === 0) return null;
  const keptContexts: Record<string, WebCheckOutSessionContext> = {};
  const keptCustomEnd: Record<string, number> = {};
  const keptFailures: Record<string, string> = {};
  for (const sid of unresolvedIds) {
    const u = draft.unresolvedMap[sid];
    keptContexts[sid] = draft.sessionContextMap[sid] || {
      sessionId: sid,
      workerId: u.workerId,
      label: u.label,
      startMinute: u.startMinute,
      equipmentId: null,
      equipmentCode: u.equipmentCode,
      baseRevision: u.baseRevision
    };
    keptCustomEnd[sid] = u.targetEnd;
    if (draft.failedMessagesBySessionId[sid]) {
      keptFailures[sid] = draft.failedMessagesBySessionId[sid];
    }
  }
  return {
    ...draft,
    selectedSessionIds: unresolvedIds,
    sessionContextMap: keptContexts,
    useCurrentTime: false,
    didManuallyEditSharedEnd: false,
    customEndMap: keptCustomEnd,
    failedMessagesBySessionId: keptFailures,
    validationMessage: `Đã hủy các lựa chọn chưa gửi. Vẫn giữ ${unresolvedIds.length} thao tác ra ca đã gửi chờ đối chiếu.`,
    updatedAt: nowIso
  };
}

export function countUnresolvedCheckOutDraftsAcrossSites(
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): number {
  if (!storage) return 0;
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  if (!scope) return 0;
  let total = 0;
  try {
    for (const entry of listOwnedCheckOutDraftEntries(scope, storage)) {
      if (hasUnresolvedWebCheckOutOperations(entry.draft)) total += 1;
    }
  } catch {
    // ignore
  }
  return total;
}

export function clearAllWebCheckOutDrafts(
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): void {
  if (!storage) return;
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  if (!scope) return;
  try {
    for (const entry of listOwnedCheckOutDraftEntries(scope, storage)) {
      storage.removeItem(entry.key);
    }
  } catch {
    // ignore
  }
}

export function revalidateWebCheckOutDraft(
  draft: WebCheckOutDraft,
  dataset: AppDataset,
  now: Date = new Date()
): WebCheckOutDraftRevalidation {
  const today = todayVN(now);
  const isPreviousDay = draft.workDate < today;
  const sessionsById = new Map(dataset.sessions.map((s) => [s.id, s]));
  const workersById = new Map(dataset.workers.map((w) => [w.id, w]));
  const eqById = new Map(dataset.equipment.map((e) => [e.id, e]));

  const confirmedCompletedSessionIds: string[] = [];
  const externallyCompletedSessionIds: string[] = [];
  const unavailableSessionIds: string[] = [];
  const materiallyChangedActiveSessionIds: string[] = [];
  const conflicts: WebCheckOutDraftConflict[] = [];

  if (isPreviousDay) {
    const [y, m, d] = draft.workDate.split('-');
    conflicts.push({
      id: 'previous_day_checkout',
      sessionId: null,
      kind: 'previous_day_draft',
      message: `Bản nháp Ra ca thuộc ngày ${d}/${m}/${y} (ngày trước). Phiên ngày cũ đã chuyển sang Chưa chốt giờ — hãy mở Chi tiết chấm công ngày ${d}/${m}/${y} để bổ sung giờ ra thực tế.`
    });
  }

  const orderedIds: string[] = [];
  const seen = new Set<string>();
  for (const sid of [...draft.selectedSessionIds, ...Object.keys(draft.unresolvedMap || {})]) {
    if (!seen.has(sid)) {
      seen.add(sid);
      orderedIds.push(sid);
    }
  }

  for (const sid of orderedIds) {
    const ctx = draft.sessionContextMap[sid];
    const unres = draft.unresolvedMap[sid];
    const workerId = unres?.workerId || ctx?.workerId;
    const workerName = (workerId && workersById.get(workerId)?.fullName) || unres?.label || ctx?.label || 'Nhân công';
    const session = sessionsById.get(sid);

    if (!session || session.deletedAt) {
      unavailableSessionIds.push(sid);
      conflicts.push({
        id: `deleted_${sid}`,
        sessionId: sid,
        kind: 'session_deleted',
        message: `Phiên chấm công của ${workerName} đã bị xóa.`
      });
      continue;
    }

    const newerActiveForSameWorker = dataset.sessions.find(
      (s) => !s.deletedAt && s.workerId === session.workerId && s.id !== sid && s.state === 'active' && s.workDate === draft.workDate
    );

    if (session.state === 'completed') {
      const endText = session.endMinute != null ? formatWallClockVietnamese(session.endMinute) : '?';
      if (unres && session.endMinute === unres.targetEnd && session.revision > unres.baseRevision) {
        confirmedCompletedSessionIds.push(sid);
      } else {
        externallyCompletedSessionIds.push(sid);
        if (newerActiveForSameWorker) {
          conflicts.push({
            id: `worker_new_session_${sid}`,
            sessionId: sid,
            kind: 'worker_started_new_session',
            message: `Phiên cũ của ${workerName} đã kết thúc lúc ${endText} và nhân công đã vào phiên mới khác. Phiên mới sẽ không bị tự đóng.`
          });
        } else {
          conflicts.push({
            id: `completed_by_other_${sid}`,
            sessionId: sid,
            kind: 'completed_by_another_device',
            message: `Phiên của ${workerName} đã được thiết bị khác chốt giờ ra lúc ${endText}.`
          });
        }
      }
      continue;
    }

    if (session.state === 'incomplete') {
      unavailableSessionIds.push(sid);
      conflicts.push({
        id: `incomplete_${sid}`,
        sessionId: sid,
        kind: 'session_incomplete_rolled_over',
        message: `Phiên của ${workerName} đã chuyển sang Chưa chốt giờ (máy đã được tự trả). Hãy bổ sung giờ ra trong Chi tiết chấm công.`
      });
      continue;
    }

    // Still active — if an unresolved submission targeted a future scheduled checkout and the
    // authoritative session already holds that exact scheduledEndMinute at a newer revision, confirm it!
    if (
      unres &&
      session.scheduledEndMinute === unres.targetEnd &&
      session.revision > unres.baseRevision
    ) {
      confirmedCompletedSessionIds.push(sid);
      continue;
    }

    // Still active — check equipment custody (including assignment identity & revision),
    // start-time, and revision remote changes against the exact reviewed baseline (or unresolved op).
    const expectedEqId = unres?.equipmentId !== undefined ? unres.equipmentId : ctx?.equipmentId;
    const expectedAssignId = unres?.assignmentId !== undefined ? unres.assignmentId : ctx?.assignmentId;
    const expectedAssignRev =
      unres?.assignmentBaseRevision !== undefined ? unres.assignmentBaseRevision : ctx?.assignmentBaseRevision;
    const liveActiveAssign = dataset.equipmentAssignments.find(
      (a) => !a.deletedAt && a.returnedAt == null && a.sessionId === sid
    );
    const activeCustodyEqId = liveActiveAssign?.equipmentId ?? session.equipmentId;
    let detectedMaterialChange = false;
    const equipmentChanged =
      expectedEqId !== undefined &&
      (expectedEqId !== session.equipmentId || expectedEqId !== activeCustodyEqId);
    const assignIdChanged =
      expectedAssignId !== undefined &&
      expectedAssignId !== null &&
      (liveActiveAssign?.id ?? null) !== expectedAssignId;
    const assignRevChanged =
      expectedAssignRev !== undefined &&
      expectedAssignRev !== null &&
      liveActiveAssign != null &&
      liveActiveAssign.revision !== expectedAssignRev;
    if (equipmentChanged || assignIdChanged || assignRevChanged) {
      const latestEqCode =
        (activeCustodyEqId && eqById.get(activeCustodyEqId)?.code) ||
        (session.equipmentId && eqById.get(session.equipmentId)?.code) ||
        'chưa gán máy';
      conflicts.push({
        id: `eq_changed_${sid}`,
        sessionId: sid,
        kind: 'equipment_custody_changed',
        message: equipmentChanged
          ? `Mã máy của ${workerName} đã thay đổi (hiện tại: ${latestEqCode}).`
          : `Phiếu giao máy ${latestEqCode} của ${workerName} đã thay đổi từ thiết bị khác.`
      });
      detectedMaterialChange = true;
    }
    const expectedStart = unres?.startMinute ?? ctx?.startMinute;
    if (expectedStart != null && session.startMinute != null && expectedStart !== session.startMinute) {
      conflicts.push({
        id: `edited_start_${sid}`,
        sessionId: sid,
        kind: 'session_edited_remotely',
        message: `Giờ vào của ${workerName} đã được chỉnh sang ${formatWallClockVietnamese(session.startMinute)}.`
      });
      detectedMaterialChange = true;
    }
    const expectedBaseRevision = unres?.baseRevision ?? ctx?.baseRevision;
    if (
      expectedBaseRevision != null &&
      expectedBaseRevision > 0 &&
      session.revision !== expectedBaseRevision &&
      !detectedMaterialChange
    ) {
      conflicts.push({
        id: `edited_rev_${sid}`,
        sessionId: sid,
        kind: 'session_edited_remotely',
        message: `Phiên chấm công của ${workerName} đã được chỉnh sửa từ thiết bị khác. Hãy kiểm tra lại trước khi ra ca.`
      });
      detectedMaterialChange = true;
    }
    if (detectedMaterialChange) {
      materiallyChangedActiveSessionIds.push(sid);
    }
  }

  return {
    isPreviousDayDraft: isPreviousDay,
    confirmedCompletedSessionIds,
    externallyCompletedSessionIds,
    unavailableSessionIds,
    materiallyChangedActiveSessionIds,
    conflicts
  };
}

/**
 * Captures the exact live session + active custody assignment context for a checkout draft baseline.
 */
export function buildWebCheckOutSessionContext(
  dataset: AppDataset,
  session: AppDataset['sessions'][number],
  label: string
): WebCheckOutSessionContext {
  const eq = session.equipmentId ? dataset.equipment.find((e) => e.id === session.equipmentId) : undefined;
  const activeAssign = dataset.equipmentAssignments.find(
    (a) => !a.deletedAt && a.returnedAt == null && a.sessionId === session.id
  );
  return {
    sessionId: session.id,
    workerId: session.workerId,
    label,
    startMinute: session.startMinute,
    equipmentId: session.equipmentId,
    equipmentCode: eq?.code || null,
    baseRevision: session.revision,
    assignmentId: activeAssign?.id ?? null,
    assignmentBaseRevision: activeAssign?.revision ?? null,
    scheduledEndMinute: session.scheduledEndMinute ?? null
  };
}

/**
 * Validates the exact live session + active custody assignment against the last reviewed baseline.
 * Never relies on a session-ID-only bypass set — any subsequent remote change immediately fails validation.
 */
export function detectWebCheckOutSessionContextMismatch(
  baseline: WebCheckOutSessionContext | undefined,
  liveSession: AppDataset['sessions'][number],
  dataset: AppDataset
): string[] {
  if (!baseline) return [];
  const liveActiveAssign = dataset.equipmentAssignments.find(
    (a) => !a.deletedAt && a.returnedAt == null && a.sessionId === liveSession.id
  );
  const liveCustodyEqId = liveActiveAssign?.equipmentId ?? liveSession.equipmentId;
  const reasons: string[] = [];
  if (
    baseline.startMinute != null &&
    liveSession.startMinute != null &&
    baseline.startMinute !== liveSession.startMinute
  ) {
    reasons.push(`giờ vào đổi sang ${formatWallClockVietnamese(liveSession.startMinute)}`);
  }
  const eqMismatch =
    baseline.equipmentId !== liveSession.equipmentId || baseline.equipmentId !== liveCustodyEqId;
  const assignIdMismatch =
    baseline.assignmentId != null && (liveActiveAssign?.id ?? null) !== baseline.assignmentId;
  const assignRevMismatch =
    baseline.assignmentBaseRevision != null &&
    liveActiveAssign != null &&
    liveActiveAssign.revision !== baseline.assignmentBaseRevision;
  if (eqMismatch || assignIdMismatch || assignRevMismatch) {
    const latestCode =
      (liveCustodyEqId && dataset.equipment.find((e) => e.id === liveCustodyEqId)?.code) ||
      (liveSession.equipmentId && dataset.equipment.find((e) => e.id === liveSession.equipmentId)?.code) ||
      'chưa gán máy';
    reasons.push(eqMismatch ? `mã máy đổi sang ${latestCode}` : `phiếu giao máy ${latestCode} đã thay đổi`);
  }
  if (baseline.baseRevision > 0 && liveSession.revision !== baseline.baseRevision && reasons.length === 0) {
    reasons.push('phiên đã được chỉnh sửa từ thiết bị khác');
  }
  return reasons;
}

/**
 * Updates `sessionContextMap` for the specified session IDs to the EXACT currently reviewed live
 * session & custody state in `dataset`, binding acknowledgment strictly to that exact version.
 */
export function acknowledgeWebCheckOutMaterialChanges(
  sessionContextMap: Record<string, WebCheckOutSessionContext>,
  dataset: AppDataset,
  sessionIds: string[],
  labelResolver?: (workerId: string, fallback: string) => string
): Record<string, WebCheckOutSessionContext> {
  const next = { ...sessionContextMap };
  for (const sid of sessionIds) {
    const live = dataset.sessions.find((s) => s.id === sid && !s.deletedAt && s.state === 'active');
    if (!live) continue;
    const worker = dataset.workers.find((w) => w.id === live.workerId);
    const fallbackLabel = worker?.fullName || next[sid]?.label || 'Nhân công';
    const label = labelResolver ? labelResolver(live.workerId, fallbackLabel) : fallbackLabel;
    next[sid] = buildWebCheckOutSessionContext(dataset, live, label);
  }
  return next;
}

export function applyWebCheckOutDraftRevalidation(
  draft: WebCheckOutDraft,
  reval: WebCheckOutDraftRevalidation,
  nowIso: string = new Date().toISOString()
): { nextDraft: WebCheckOutDraft | null; didChange: boolean } {
  let didChange = false;
  const confirmedSet = new Set(reval.confirmedCompletedSessionIds);
  const deadSet = new Set([...reval.externallyCompletedSessionIds, ...reval.unavailableSessionIds]);

  const nextSelected = draft.selectedSessionIds.filter((sid) => !confirmedSet.has(sid) && !deadSet.has(sid));
  if (nextSelected.length !== draft.selectedSessionIds.length) didChange = true;

  const nextCustomEnd = { ...draft.customEndMap };
  const nextContexts = { ...draft.sessionContextMap };
  const nextUnresolved = { ...draft.unresolvedMap };
  const nextFailures = { ...draft.failedMessagesBySessionId };

  for (const sid of confirmedSet) {
    if (sid in nextUnresolved) { delete nextUnresolved[sid]; didChange = true; }
    if (sid in nextCustomEnd) { delete nextCustomEnd[sid]; didChange = true; }
    if (sid in nextContexts) { delete nextContexts[sid]; didChange = true; }
    if (sid in nextFailures) { delete nextFailures[sid]; didChange = true; }
  }
  for (const sid of deadSet) {
    if (sid in nextUnresolved) { delete nextUnresolved[sid]; didChange = true; }
    if (sid in nextCustomEnd) { delete nextCustomEnd[sid]; didChange = true; }
    const matchingConflict = reval.conflicts.find((c) => c.sessionId === sid);
    if (matchingConflict && nextFailures[sid] !== matchingConflict.message) {
      nextFailures[sid] = matchingConflict.message;
      didChange = true;
    }
  }

  const nextValidation = reval.conflicts.length > 0 ? reval.conflicts.map((c) => c.message).join('\n') : draft.validationMessage;
  if (nextValidation !== draft.validationMessage) didChange = true;

  const nextDraft: WebCheckOutDraft = {
    ...draft,
    selectedSessionIds: nextSelected,
    sessionContextMap: nextContexts,
    customEndMap: nextCustomEnd,
    unresolvedMap: nextUnresolved,
    failedMessagesBySessionId: nextFailures,
    validationMessage: nextValidation,
    updatedAt: didChange ? nowIso : draft.updatedAt
  };

  if (!hasMeaningfulWebCheckOutDraftChanges(nextDraft) && Object.keys(nextFailures).length === 0) {
    return { nextDraft: null, didChange: true };
  }
  return { nextDraft, didChange };
}

// --- Encrypted Per-Identity Checkout Vault (AES-256-GCM, strictly separate from Check-In vault) ---

interface EncryptedCheckoutVaultEnvelope {
  v: 1;
  iv: string;
  ct: string;
}

interface VaultedCheckOutSitePayload {
  v: 1;
  workflowType: 'checkout';
  draftId: string;
  siteId: string | null;
  workDate: string;
  sharedEndMinute: number;
  selectedSessionIds: string[];
  sessionContextMap: Record<string, WebCheckOutSessionContext>;
  customEndMap: Record<string, number>;
  unresolvedMap: Record<string, UnresolvedCheckoutGroup>;
  createdAt: string;
  updatedAt: string;
}

function bytesToBase64(bytes: Uint8Array): string {
  if (typeof Buffer !== 'undefined') return Buffer.from(bytes).toString('base64');
  let binary = '';
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  if (typeof Buffer !== 'undefined') return new Uint8Array(Buffer.from(b64, 'base64'));
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

async function importAesKey(keyBase64: string): Promise<CryptoKey> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) throw new Error('WebCrypto unavailable');
  const raw = base64ToBytes(keyBase64);
  return subtle.importKey('raw', raw.buffer as ArrayBuffer, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt']);
}

async function encryptCheckoutVault(payload: VaultedCheckOutSitePayload, keyBase64: string): Promise<string> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) throw new Error('WebCrypto unavailable');
  const key = await importAesKey(keyBase64);
  const iv = globalThis.crypto.getRandomValues(new Uint8Array(12));
  const encoded = new TextEncoder().encode(JSON.stringify(payload));
  const cipherBuf = await subtle.encrypt({ name: 'AES-GCM', iv }, key, encoded);
  const env: EncryptedCheckoutVaultEnvelope = {
    v: 1,
    iv: bytesToBase64(iv),
    ct: bytesToBase64(new Uint8Array(cipherBuf))
  };
  return JSON.stringify(env);
}

async function decryptCheckoutVault(raw: string, keyBase64: string): Promise<VaultedCheckOutSitePayload | null> {
  try {
    const subtle = globalThis.crypto?.subtle;
    if (!subtle) return null;
    const env = JSON.parse(raw) as Partial<EncryptedCheckoutVaultEnvelope>;
    if (!env || env.v !== 1 || typeof env.iv !== 'string' || typeof env.ct !== 'string') return null;
    const key = await importAesKey(keyBase64);
    const iv = base64ToBytes(env.iv);
    const ct = base64ToBytes(env.ct);
    const plainBuf = await subtle.decrypt({ name: 'AES-GCM', iv: iv.buffer as ArrayBuffer }, key, ct.buffer as ArrayBuffer);
    const parsed = JSON.parse(new TextDecoder().decode(plainBuf)) as Partial<VaultedCheckOutSitePayload>;
    if (!parsed || parsed.v !== 1 || !parsed.workDate) return null;
    return {
      v: 1,
      workflowType: 'checkout',
      draftId: parsed.draftId || 'recovered-checkout',
      siteId: parsed.siteId ?? null,
      workDate: parsed.workDate,
      sharedEndMinute: typeof parsed.sharedEndMinute === 'number' ? parsed.sharedEndMinute : 17 * 60,
      selectedSessionIds: Array.isArray(parsed.selectedSessionIds) ? parsed.selectedSessionIds : [],
      sessionContextMap: parsed.sessionContextMap && typeof parsed.sessionContextMap === 'object' ? parsed.sessionContextMap : {},
      customEndMap: parsed.customEndMap && typeof parsed.customEndMap === 'object' ? parsed.customEndMap : {},
      unresolvedMap: parsed.unresolvedMap && typeof parsed.unresolvedMap === 'object' ? parsed.unresolvedMap : {},
      createdAt: parsed.createdAt || new Date().toISOString(),
      updatedAt: parsed.updatedAt || new Date().toISOString()
    };
  } catch {
    return null;
  }
}

export async function vaultUnresolvedWebCheckOutOperationsOnLogout(
  operatorScopeId: string | null,
  recoveryKeyBase64: string | null,
  storage: DraftStorageAdapter | null = defaultStorage(),
  options: VaultLogoutOptions = {}
): Promise<VaultLogoutResult> {
  if (!storage) {
    return { ok: true, vaultedSites: 0, vaultedOperations: 0, failedVaultSites: 0, failedCleanupSites: 0 };
  }
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  if (!scope) {
    return {
      ok: false,
      vaultedSites: 0,
      vaultedOperations: 0,
      failedVaultSites: 0,
      failedCleanupSites: 0,
      error: 'Không xác định được phạm vi tài khoản để bảo vệ bản nháp Ra ca.'
    };
  }

  const mode = options.mode ?? 'explicit_logout';
  const owned = listOwnedCheckOutDraftEntries(scope, storage);
  const unresolvedEntries = owned.filter((e) => hasUnresolvedWebCheckOutOperations(e.draft));
  const ordinaryEntries = owned.filter((e) => !hasUnresolvedWebCheckOutOperations(e.draft));

  let vaultedSites = 0;
  let vaultedOperations = 0;
  let failedVaultSites = 0;
  let failedCleanupSites = 0;
  const safelyVaultedKeys: string[] = [];

  if (unresolvedEntries.length > 0) {
    if (!recoveryKeyBase64) {
      if (mode === 'session_expired') {
        for (const e of ordinaryEntries) {
          try { storage.removeItem(e.key); } catch { failedCleanupSites += 1; }
        }
      }
      return {
        ok: false,
        vaultedSites: 0,
        vaultedOperations: 0,
        failedVaultSites: unresolvedEntries.length,
        failedCleanupSites,
        error: 'Không có khóa bảo vệ phiên để lưu mã hóa các thao tác Ra ca chưa đối chiếu.'
      };
    }

    for (const { key, draft } of unresolvedEntries) {
      const targetKey = unresolvedCheckOutVaultStorageKey(scope, draft.siteId);
      let mergedUnresolved: Record<string, UnresolvedCheckoutGroup> = {};
      let mergedContexts: Record<string, WebCheckOutSessionContext> = {};
      let mergedCustomEnd: Record<string, number> = {};

      const existingRaw = storage.getItem(targetKey);
      if (existingRaw) {
        const prev = await decryptCheckoutVault(existingRaw, recoveryKeyBase64);
        if (prev) {
          mergedUnresolved = { ...prev.unresolvedMap };
          mergedContexts = { ...prev.sessionContextMap };
          mergedCustomEnd = { ...prev.customEndMap };
        }
      }

      // Preserve ONLY sessions tied to submitted unresolved checkout operations (strip ordinary unsent selections!)
      for (const [sid, group] of Object.entries(draft.unresolvedMap)) {
        mergedUnresolved[sid] = group;
        mergedContexts[sid] = draft.sessionContextMap[sid] || {
          sessionId: sid,
          workerId: group.workerId,
          label: group.label,
          startMinute: group.startMinute,
          equipmentId: null,
          equipmentCode: group.equipmentCode,
          baseRevision: group.baseRevision
        };
        mergedCustomEnd[sid] = group.targetEnd;
      }

      const payload: VaultedCheckOutSitePayload = {
        v: 1,
        workflowType: 'checkout',
        draftId: draft.draftId,
        siteId: draft.siteId,
        workDate: draft.workDate,
        sharedEndMinute: draft.sharedEndMinute,
        selectedSessionIds: Object.keys(mergedUnresolved),
        sessionContextMap: mergedContexts,
        customEndMap: mergedCustomEnd,
        unresolvedMap: mergedUnresolved,
        createdAt: draft.createdAt,
        updatedAt: new Date().toISOString()
      };

      try {
        options.onPhase?.('before_encrypt', draft.siteId);
        const cipher = await encryptCheckoutVault(payload, recoveryKeyBase64);
        storage.setItem(targetKey, cipher);
        options.onPhase?.('after_vault_write', draft.siteId);
        vaultedSites += 1;
        vaultedOperations += Object.keys(mergedUnresolved).length;
        safelyVaultedKeys.push(key);
      } catch {
        failedVaultSites += 1;
      }
    }
  }

  for (const key of safelyVaultedKeys) {
    try {
      options.onPhase?.('before_plaintext_remove', key);
      storage.removeItem(key);
    } catch {
      failedCleanupSites += 1;
    }
  }

  if (failedVaultSites === 0 || mode === 'session_expired') {
    for (const e of ordinaryEntries) {
      try { storage.removeItem(e.key); } catch { failedCleanupSites += 1; }
    }
  }

  if (failedVaultSites > 0) {
    return {
      ok: false,
      vaultedSites,
      vaultedOperations,
      failedVaultSites,
      failedCleanupSites,
      error:
        mode === 'explicit_logout'
          ? 'Không thể lưu mã hóa thao tác Ra ca chưa đối chiếu. Đã hủy đăng xuất để bảo vệ dữ liệu.'
          : 'Phiên đăng nhập đã hết hạn và không thể mã hóa một số thao tác Ra ca chờ đối chiếu. Các thao tác vẫn được giữ riêng theo tài khoản cũ.'
    };
  }
  if (failedCleanupSites > 0) {
    return {
      ok: false,
      vaultedSites,
      vaultedOperations,
      failedVaultSites: 0,
      failedCleanupSites,
      error: 'Đã mã hóa thao tác Ra ca nhưng không thể dọn sạch bản nháp cũ trong bộ nhớ trình duyệt.'
    };
  }
  return { ok: true, vaultedSites, vaultedOperations, failedVaultSites: 0, failedCleanupSites: 0 };
}

export async function restoreAndReconcileVaultedCheckOutOps(
  operatorScopeId: string | null,
  recoveryKeyBase64: string | null,
  dataset: AppDataset,
  storage: DraftStorageAdapter | null = defaultStorage(),
  now: Date = new Date()
): Promise<PostLoginRecoveryResult> {
  if (!storage || !operatorScopeId) {
    return { reconciledCount: 0, restoredPendingCount: 0, touchedSiteIds: [], failedRestoreSites: 0, failedCleanupSites: 0, error: null };
  }

  const scope = operatorScopeId.trim();
  let reconciledCount = 0;
  let restoredPendingCount = 0;
  let failedRestoreSites = 0;
  let failedCleanupSites = 0;
  const touchedSiteIds = new Set<string>();

  // Phase 1: Reconcile encrypted checkout vaults strictly scoped to `scope`
  if (recoveryKeyBase64) {
    const scopePrefix = `${CHECKOUT_VAULT_PREFIX}${scope}_`;
    const matchingKeys = listStorageKeys(storage).filter((k) => k.startsWith(scopePrefix));

    for (const key of matchingKeys) {
      const raw = storage.getItem(key);
      if (!raw) continue;
      const payload = await decryptCheckoutVault(raw, recoveryKeyBase64);
      if (!payload) continue;

      const syntheticDraft: WebCheckOutDraft = {
        version: 1,
        workflowType: 'checkout',
        draftId: payload.draftId,
        operatorScopeId: scope,
        siteId: payload.siteId,
        workDate: payload.workDate,
        selectedSessionIds: [...payload.selectedSessionIds],
        sessionContextMap: { ...payload.sessionContextMap },
        sharedEndMinute: payload.sharedEndMinute,
        useCurrentTime: false,
        didManuallyEditSharedEnd: false,
        customEndMap: { ...payload.customEndMap },
        unresolvedMap: { ...payload.unresolvedMap },
        failedMessagesBySessionId: {},
        validationMessage: null,
        createdAt: payload.createdAt,
        updatedAt: payload.updatedAt
      };

      const reval = revalidateWebCheckOutDraft(syntheticDraft, dataset, now);
      const { nextDraft } = applyWebCheckOutDraftRevalidation(syntheticDraft, reval, now.toISOString());
      reconciledCount += reval.confirmedCompletedSessionIds.length;

      const remainingPending = nextDraft ? Object.keys(nextDraft.unresolvedMap).length : 0;
      if (nextDraft && (remainingPending > 0 || Object.keys(nextDraft.failedMessagesBySessionId).length > 0)) {
        const existingLive = loadWebCheckOutDraft(payload.siteId, storage, scope);
        const restoredDraft: WebCheckOutDraft = existingLive
          ? {
              ...existingLive,
              operatorScopeId: scope,
              selectedSessionIds: Array.from(new Set([...existingLive.selectedSessionIds, ...nextDraft.selectedSessionIds])),
              sessionContextMap: { ...nextDraft.sessionContextMap, ...existingLive.sessionContextMap },
              customEndMap: { ...nextDraft.customEndMap, ...existingLive.customEndMap },
              unresolvedMap: { ...nextDraft.unresolvedMap, ...existingLive.unresolvedMap },
              failedMessagesBySessionId: { ...nextDraft.failedMessagesBySessionId, ...existingLive.failedMessagesBySessionId },
              validationMessage: nextDraft.validationMessage || existingLive.validationMessage,
              updatedAt: now.toISOString()
            }
          : nextDraft;

        const saved = saveWebCheckOutDraft(restoredDraft, storage);
        if (saved.ok) {
          restoredPendingCount += remainingPending;
          touchedSiteIds.add(payload.siteId || 'default');
          try { storage.removeItem(key); } catch { failedCleanupSites += 1; }
        } else {
          failedRestoreSites += 1;
        }
      } else {
        touchedSiteIds.add(payload.siteId || 'default');
        try { storage.removeItem(key); } catch { failedCleanupSites += 1; }
      }
    }
  }

  // Phase 2: Reconcile any `scope`-owned live checkout drafts (e.g. surviving vault-write failure or browser close)
  for (const { key, draft } of listOwnedCheckOutDraftEntries(scope, storage)) {
    const reval = revalidateWebCheckOutDraft(draft, dataset, now);
    const { nextDraft, didChange } = applyWebCheckOutDraftRevalidation(draft, reval, now.toISOString());
    if (reval.confirmedCompletedSessionIds.length > 0) {
      reconciledCount += reval.confirmedCompletedSessionIds.length;
      touchedSiteIds.add(draft.siteId || 'default');
    }
    if (didChange) {
      if (!nextDraft) {
        try { storage.removeItem(key); } catch { failedCleanupSites += 1; }
      } else {
        const saved = saveWebCheckOutDraft({ ...nextDraft, operatorScopeId: scope }, storage);
        if (!saved.ok) failedRestoreSites += 1;
        else touchedSiteIds.add(draft.siteId || 'default');
      }
    }
  }

  let error: string | null = null;
  if (failedRestoreSites > 0) {
    error = 'Không thể khôi phục một số thao tác Ra ca chưa đối chiếu vào bộ nhớ trình duyệt. Bản sao mã hóa vẫn được giữ an toàn.';
  } else if (failedCleanupSites > 0) {
    error = 'Đã đối chiếu các thao tác Ra ca trước đó nhưng không thể dọn sạch bản sao cũ.';
  }

  return {
    reconciledCount,
    restoredPendingCount,
    touchedSiteIds: Array.from(touchedSiteIds),
    failedRestoreSites,
    failedCleanupSites,
    error
  };
}
