import type { AppDataset, SyncPushOperation, WorkShiftId } from './types';
import type { UnresolvedCheckInGroup } from './operations';
import { activeSessionForEquipment, activeSessionForWorker } from './operations.ts';
import { normalizeEquipmentCode } from './vietnamese.ts';
import { nowMinuteOfDayVN, todayVN } from './time.ts';

export interface NestedNewWorkerDraft {
  isOpen: boolean;
  fullName: string;
  birthYearText: string;
  cccdText: string;
  /** Legacy compatibility field from pre-v2.12.3 drafts (auto-migrated into birthYearText / cccdText on load). */
  identifierText?: string;
  notes: string;
  equipmentId: string;
  useCustomTime: boolean;
  customStartMinute: number | null;
  customEndMinute: number | null;
}

export function splitLegacyIdentifierText(raw: string | null | undefined): { birthYearText: string; cccdText: string } {
  const trimmed = String(raw ?? '').trim();
  if (!trimmed) return { birthYearText: '', cccdText: '' };
  if (/^\d{1,4}$/.test(trimmed)) return { birthYearText: trimmed, cccdText: '' };
  if (/^\d{12}$/.test(trimmed)) return { birthYearText: '', cccdText: trimmed };
  return { birthYearText: '', cccdText: trimmed };
}

export function normalizeNestedNewWorkerDraft(raw?: Partial<NestedNewWorkerDraft> | null): NestedNewWorkerDraft {
  const base = emptyNestedNewWorkerDraft();
  if (!raw || typeof raw !== 'object') return base;
  const hasSeparate = typeof raw.birthYearText === 'string' || typeof raw.cccdText === 'string';
  const split = !hasSeparate && typeof raw.identifierText === 'string'
    ? splitLegacyIdentifierText(raw.identifierText)
    : { birthYearText: typeof raw.birthYearText === 'string' ? raw.birthYearText : '', cccdText: typeof raw.cccdText === 'string' ? raw.cccdText : '' };
  return {
    isOpen: Boolean(raw.isOpen),
    fullName: typeof raw.fullName === 'string' ? raw.fullName : '',
    birthYearText: split.birthYearText,
    cccdText: split.cccdText,
    notes: typeof raw.notes === 'string' ? raw.notes : '',
    equipmentId: typeof raw.equipmentId === 'string' ? raw.equipmentId : '',
    useCustomTime: Boolean(raw.useCustomTime),
    customStartMinute: typeof raw.customStartMinute === 'number' ? raw.customStartMinute : null,
    customEndMinute: typeof raw.customEndMinute === 'number' ? raw.customEndMinute : null
  };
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
  operatorScopeId?: string | null;
  siteId: string | null;
  workDate: string; // YYYY-MM-DD
  /** Fixed shift context captured when starting the check-in draft (v2.12.0). */
  shift?: WorkShiftId | null;
  shiftWindowStartMinute?: number | null;
  shiftWindowEndMinute?: number | null;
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
  length?: number;
  key?(index: number): string | null;
  keys?(): string[];
}

const LEGACY_STORAGE_PREFIX = 'il_checkin_draft_v1_';
const SCOPED_STORAGE_PREFIX = 'il_checkin_draft_v2_';
const VAULT_PREFIX = 'il_web_unresolved_recovery_v1_';

function listStorageKeys(storage: DraftStorageAdapter): string[] {
  if (typeof storage.keys === 'function') {
    return storage.keys();
  }
  const out: string[] = [];
  if (typeof storage.length === 'number' && typeof storage.key === 'function') {
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k) out.push(k);
    }
  }
  return out;
}

export function legacyCheckInDraftStorageKey(siteId: string | null): string {
  return `${LEGACY_STORAGE_PREFIX}${siteId || 'default'}`;
}

export function checkInDraftStorageKey(
  siteId: string | null,
  operatorScopeId?: string | null
): string {
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  if (scope) {
    return `${SCOPED_STORAGE_PREFIX}${scope}_${siteId || 'default'}`;
  }
  return legacyCheckInDraftStorageKey(siteId);
}

export function unresolvedVaultStorageKey(operatorScopeId: string, siteId: string | null): string {
  return `${VAULT_PREFIX}${operatorScopeId}_${siteId || 'default'}`;
}

export function emptyNestedNewWorkerDraft(): NestedNewWorkerDraft {
  return {
    isOpen: false,
    fullName: '',
    birthYearText: '',
    cccdText: '',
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
    (nested.birthYearText || '').trim() ||
    (nested.cccdText || '').trim() ||
    (nested.identifierText || '').trim() ||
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

function parseNormalizedDraft(raw: string | null, fallbackSiteId: string | null): WebCheckInDraft | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<WebCheckInDraft>;
    if (!parsed || parsed.version !== 1 || !parsed.draftId || !parsed.workDate) return null;
    return {
      version: 1,
      draftId: parsed.draftId,
      ...(typeof parsed.operatorScopeId === 'string' && parsed.operatorScopeId.trim()
        ? { operatorScopeId: parsed.operatorScopeId.trim() }
        : {}),
      siteId: parsed.siteId ?? fallbackSiteId ?? null,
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
      nestedNewWorker: normalizeNestedNewWorkerDraft(parsed.nestedNewWorker),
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

interface OwnedDraftEntry {
  key: string;
  draft: WebCheckInDraft;
  isLegacyV1: boolean;
}

interface OwnedSiteDraftGroup {
  siteKey: string;
  siteId: string | null;
  v2Entry: OwnedDraftEntry | null;
  legacyV1Entry: OwnedDraftEntry | null;
}

/**
 * Enumerates ONLY live draft keys provably owned by `operatorScopeId`:
 * - Identity-scoped v2 keys (`il_checkin_draft_v2_<scope>_*`) whose payload matches `operatorScopeId` (or omits it)
 * - Build 42 v1 keys (`il_checkin_draft_v1_*`) explicitly stamped with `operatorScopeId === scope`
 * NEVER returns keys owned by another identity and NEVER adopts unowned legacy Build 40–41 drafts.
 */
function listOwnedDraftEntries(
  operatorScopeId: string,
  storage: DraftStorageAdapter
): OwnedDraftEntry[] {
  const scopedPrefix = `${SCOPED_STORAGE_PREFIX}${operatorScopeId}_`;
  const entries: OwnedDraftEntry[] = [];
  for (const k of listStorageKeys(storage)) {
    if (k.startsWith(scopedPrefix)) {
      const parsed = parseNormalizedDraft(storage.getItem(k), null);
      if (!parsed) continue;
      if (parsed.operatorScopeId && parsed.operatorScopeId !== operatorScopeId) continue;
      entries.push({ key: k, draft: { ...parsed, operatorScopeId }, isLegacyV1: false });
    } else if (k.startsWith(LEGACY_STORAGE_PREFIX)) {
      const parsed = parseNormalizedDraft(storage.getItem(k), null);
      if (!parsed) continue;
      // Strict ownership check: ONLY accept legacy v1 key if explicitly stamped with this exact operatorScopeId!
      if (parsed.operatorScopeId === operatorScopeId) {
        entries.push({ key: k, draft: parsed, isLegacyV1: true });
      }
    }
  }
  return entries;
}

/**
 * Groups owned live drafts by Site so coexisting `v2` and legacy Build 42 `v1` copies for the
 * same `(operatorScopeId, siteId)` are ALWAYS treated as related copies of one Site recovery state.
 */
function groupOwnedDraftEntriesBySite(
  operatorScopeId: string,
  storage: DraftStorageAdapter
): OwnedSiteDraftGroup[] {
  const groups = new Map<string, OwnedSiteDraftGroup>();
  for (const entry of listOwnedDraftEntries(operatorScopeId, storage)) {
    const siteKey = entry.draft.siteId || 'default';
    let group = groups.get(siteKey);
    if (!group) {
      group = {
        siteKey,
        siteId: entry.draft.siteId ?? null,
        v2Entry: null,
        legacyV1Entry: null
      };
      groups.set(siteKey, group);
    }
    if (entry.isLegacyV1) {
      group.legacyV1Entry = entry;
    } else {
      group.v2Entry = entry;
    }
  }
  return Array.from(groups.values());
}

/**
 * Merges a newer identity-scoped `v2` draft with a coexisting Build 42 `v1` draft for the SAME
 * `(operatorScopeId, siteId)`:
 * - `primaryV2` remains authoritative for all newer edits (selections, equipment, custom hours,
 *   nested worker/equipment forms, search query, date/times, timestamps).
 * - Unique unresolved attendance & directory operations from `secondaryV1` are unioned without
 *   ever overwriting `primaryV2` entries or resurrecting stale `v1` ordinary unsent selections.
 */
function mergeCoexistingOwnedSiteDrafts(
  primaryV2: WebCheckInDraft,
  secondaryV1: WebCheckInDraft
): { merged: WebCheckInDraft; addedFromLegacy: boolean } {
  const selectedMap = { ...primaryV2.selectedMap };
  const customStartMap = { ...primaryV2.customStartMap };
  const customEndMap = { ...primaryV2.customEndMap };
  const unresolvedMap = { ...primaryV2.unresolvedMap };
  const unresolvedDirectoryOps = [...(primaryV2.unresolvedDirectoryOps || [])];
  const seenDirIds = new Set(unresolvedDirectoryOps.map((op) => op.id));
  let addedFromLegacy = false;

  for (const [wid, group] of Object.entries(secondaryV1.unresolvedMap || {})) {
    if (wid in unresolvedMap) continue;
    unresolvedMap[wid] = group;
    addedFromLegacy = true;
    if (!(wid in selectedMap)) {
      selectedMap[wid] = secondaryV1.selectedMap[wid] || group.equipmentId || '';
    }
    if (!(wid in customStartMap)) {
      if (wid in secondaryV1.customStartMap) {
        customStartMap[wid] = secondaryV1.customStartMap[wid];
      } else if (group.startMinute !== primaryV2.startMinute) {
        customStartMap[wid] = group.startMinute;
      }
    }
    if (!(wid in customEndMap)) {
      if (wid in secondaryV1.customEndMap) {
        customEndMap[wid] = secondaryV1.customEndMap[wid];
      } else if (group.endMinute !== primaryV2.endMinute) {
        customEndMap[wid] = group.endMinute;
      }
    }
  }

  for (const dirOp of secondaryV1.unresolvedDirectoryOps || []) {
    if (seenDirIds.has(dirOp.id)) continue;
    unresolvedDirectoryOps.push(dirOp);
    seenDirIds.add(dirOp.id);
    addedFromLegacy = true;
  }

  if (!addedFromLegacy) {
    return { merged: primaryV2, addedFromLegacy: false };
  }

  return {
    merged: {
      ...primaryV2,
      selectedMap,
      customStartMap,
      customEndMap,
      unresolvedMap,
      unresolvedDirectoryOps
    },
    addedFromLegacy: true
  };
}

export function saveWebCheckInDraft(
  draft: WebCheckInDraft,
  storage: DraftStorageAdapter | null = defaultStorage()
): { ok: true; legacyCleanupFailed?: boolean } | { ok: false; error: string } {
  if (!storage) return { ok: false, error: 'Trình duyệt không hỗ trợ lưu bản nháp cục bộ.' };
  const scope = typeof draft.operatorScopeId === 'string' && draft.operatorScopeId.trim() ? draft.operatorScopeId.trim() : null;
  const targetKey = checkInDraftStorageKey(draft.siteId, scope);
  try {
    storage.setItem(targetKey, JSON.stringify(draft));
  } catch {
    return { ok: false, error: 'Không thể lưu bản nháp vào bộ nhớ trình duyệt (có thể bộ nhớ đã đầy hoặc bị khóa).' };
  }
  // If migrating a Build 42 identity-stamped v1 key for THIS exact operator, clean it up ONLY AFTER v2 write succeeded
  let legacyCleanupFailed = false;
  if (scope) {
    const legacyKey = legacyCheckInDraftStorageKey(draft.siteId);
    try {
      const legacyParsed = parseNormalizedDraft(storage.getItem(legacyKey), draft.siteId);
      if (legacyParsed && legacyParsed.operatorScopeId === scope) {
        storage.removeItem(legacyKey);
      }
    } catch {
      // Non-fatal: the v2 copy is already durable; legacy cleanup will retry safely on next save/logout/login
      legacyCleanupFailed = true;
    }
  }
  return legacyCleanupFailed ? { ok: true, legacyCleanupFailed: true } : { ok: true };
}

export function loadWebCheckInDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage(),
  expectedOperatorScopeId: string | null = null
): WebCheckInDraft | null {
  if (!storage) return null;
  const scope =
    typeof expectedOperatorScopeId === 'string' && expectedOperatorScopeId.trim()
      ? expectedOperatorScopeId.trim()
      : null;

  if (scope) {
    // 1. Read strictly scoped v2 key (`il_checkin_draft_v2_<scope>_<site>`)
    const scopedKey = checkInDraftStorageKey(siteId, scope);
    const scopedDraft = parseNormalizedDraft(storage.getItem(scopedKey), siteId);
    const validScoped =
      scopedDraft && (!scopedDraft.operatorScopeId || scopedDraft.operatorScopeId === scope)
        ? { ...scopedDraft, operatorScopeId: scope }
        : null;

    // 2. Also inspect Build 42 v1 key ONLY if explicitly stamped with this exact operatorScopeId!
    // Never load another identity's draft and never silently adopt unowned legacy Build 40–41 drafts.
    const legacyKey = legacyCheckInDraftStorageKey(siteId);
    const legacyDraft = parseNormalizedDraft(storage.getItem(legacyKey), siteId);
    const validLegacy = legacyDraft && legacyDraft.operatorScopeId === scope ? legacyDraft : null;

    if (validScoped && validLegacy) {
      return mergeCoexistingOwnedSiteDrafts(validScoped, validLegacy).merged;
    }
    if (validScoped) return validScoped;
    if (validLegacy) return validLegacy;
    return null;
  }

  // Unscoped low-level read (used only by non-authenticated legacy compatibility tests)
  return parseNormalizedDraft(storage.getItem(legacyCheckInDraftStorageKey(siteId)), siteId);
}

export function clearWebCheckInDraft(
  siteId: string | null,
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): { ok: true } | { ok: false; error: string } {
  if (!storage) return { ok: true };
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  let failed = false;
  if (scope) {
    try {
      storage.removeItem(checkInDraftStorageKey(siteId, scope));
    } catch {
      failed = true;
    }
    // Also remove Build 42 v1 key ONLY if provably owned by this exact operatorScopeId
    try {
      const legacyKey = legacyCheckInDraftStorageKey(siteId);
      const legacyDraft = parseNormalizedDraft(storage.getItem(legacyKey), siteId);
      if (legacyDraft && legacyDraft.operatorScopeId === scope) {
        storage.removeItem(legacyKey);
      }
    } catch {
      failed = true;
    }
  } else {
    // Unscoped clear only touches an unowned legacy v1 key (never wipes an identity-owned draft)
    try {
      const legacyKey = legacyCheckInDraftStorageKey(siteId);
      const legacyDraft = parseNormalizedDraft(storage.getItem(legacyKey), siteId);
      if (!legacyDraft || !legacyDraft.operatorScopeId) {
        storage.removeItem(legacyKey);
      }
    } catch {
      failed = true;
    }
  }
  return failed
    ? { ok: false, error: 'Không thể xóa bản nháp cũ khỏi bộ nhớ trình duyệt.' }
    : { ok: true };
}

/**
 * Counts persisted drafts with unresolved submitted operations belonging strictly to `operatorScopeId`.
 * Groups coexisting `v2` and Build 42 `v1` copies by Site so one Site is never double-counted.
 * When `operatorScopeId` is omitted, counts only unowned legacy entries. Never inspects or counts another operator's drafts.
 */
export function countUnresolvedDraftsAcrossSites(
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): number {
  if (!storage) return 0;
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  let total = 0;
  try {
    if (scope) {
      for (const group of groupOwnedDraftEntriesBySite(scope, storage)) {
        const hasUnresolved =
          (group.v2Entry ? hasUnresolvedWebOperations(group.v2Entry.draft) : false) ||
          (group.legacyV1Entry ? hasUnresolvedWebOperations(group.legacyV1Entry.draft) : false);
        if (hasUnresolved) total += 1;
      }
    } else {
      for (const k of listStorageKeys(storage)) {
        if (!k.startsWith(LEGACY_STORAGE_PREFIX)) continue;
        const parsed = parseNormalizedDraft(storage.getItem(k), null);
        if (parsed && !parsed.operatorScopeId && hasUnresolvedWebOperations(parsed)) {
          total += 1;
        }
      }
    }
  } catch {
    // ignore
  }
  return total;
}

/**
 * Read-only count of legacy Build 40–41 drafts lacking an `operatorScopeId` stamp.
 * Preserved untouched without exposing their contents or assigning them to any operator.
 */
export function countUnownedLegacyDrafts(storage: DraftStorageAdapter | null = defaultStorage()): number {
  if (!storage) return 0;
  let total = 0;
  try {
    for (const k of listStorageKeys(storage)) {
      if (!k.startsWith(LEGACY_STORAGE_PREFIX)) continue;
      const parsed = parseNormalizedDraft(storage.getItem(k), null);
      if (parsed && !parsed.operatorScopeId && hasMeaningfulWebDraftChanges(parsed)) {
        total += 1;
      }
    }
  } catch {
    // ignore
  }
  return total;
}

/**
 * Clears plaintext drafts belonging strictly to `operatorScopeId`.
 * Never removes drafts owned by another identity or unowned legacy Build 40–41 drafts.
 */
export function clearAllWebCheckInDrafts(
  storage: DraftStorageAdapter | null = defaultStorage(),
  operatorScopeId: string | null = null
): void {
  if (!storage) return;
  const scope = typeof operatorScopeId === 'string' && operatorScopeId.trim() ? operatorScopeId.trim() : null;
  try {
    if (scope) {
      for (const entry of listOwnedDraftEntries(scope, storage)) {
        storage.removeItem(entry.key);
      }
    } else {
      for (const k of listStorageKeys(storage)) {
        if (!k.startsWith(LEGACY_STORAGE_PREFIX)) continue;
        const parsed = parseNormalizedDraft(storage.getItem(k), null);
        if (!parsed || !parsed.operatorScopeId) {
          storage.removeItem(k);
        }
      }
    }
  } catch {
    // ignore
  }
}

interface EncryptedVaultEnvelope {
  v: 1;
  iv: string;
  ct: string;
}

interface VaultedSiteRecoveryPayload {
  v: 1;
  draftId: string;
  siteId: string | null;
  workDate: string;
  startMinute: number;
  endMinute: number | null;
  selectedMap: Record<string, string>;
  customStartMap: Record<string, number>;
  customEndMap: Record<string, number | null>;
  unresolvedMap: Record<string, UnresolvedCheckInGroup>;
  unresolvedDirectoryOps: UnresolvedDirectoryOperation[];
  createdAt: string;
  updatedAt: string;
}

function bytesToBase64(bytes: Uint8Array): string {
  if (typeof Buffer !== 'undefined') {
    return Buffer.from(bytes).toString('base64');
  }
  let binary = '';
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  if (typeof Buffer !== 'undefined') {
    return new Uint8Array(Buffer.from(b64, 'base64'));
  }
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

async function importRecoveryAesKey(keyBase64: string): Promise<CryptoKey> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) throw new Error('WebCrypto unavailable');
  const raw = base64ToBytes(keyBase64);
  return subtle.importKey('raw', raw.buffer as ArrayBuffer, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt']);
}

async function encryptVaultPayload(payload: VaultedSiteRecoveryPayload, keyBase64: string): Promise<string> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) throw new Error('WebCrypto unavailable');
  const key = await importRecoveryAesKey(keyBase64);
  const iv = globalThis.crypto.getRandomValues(new Uint8Array(12));
  const encoded = new TextEncoder().encode(JSON.stringify(payload));
  const cipherBuf = await subtle.encrypt({ name: 'AES-GCM', iv }, key, encoded);
  const env: EncryptedVaultEnvelope = {
    v: 1,
    iv: bytesToBase64(iv),
    ct: bytesToBase64(new Uint8Array(cipherBuf))
  };
  return JSON.stringify(env);
}

async function decryptVaultPayload(raw: string, keyBase64: string): Promise<VaultedSiteRecoveryPayload | null> {
  try {
    const subtle = globalThis.crypto?.subtle;
    if (!subtle) return null;
    const env = JSON.parse(raw) as Partial<EncryptedVaultEnvelope>;
    if (!env || env.v !== 1 || typeof env.iv !== 'string' || typeof env.ct !== 'string') return null;
    const key = await importRecoveryAesKey(keyBase64);
    const iv = base64ToBytes(env.iv);
    const ct = base64ToBytes(env.ct);
    const plainBuf = await subtle.decrypt({ name: 'AES-GCM', iv: iv.buffer as ArrayBuffer }, key, ct.buffer as ArrayBuffer);
    const parsed = JSON.parse(new TextDecoder().decode(plainBuf)) as Partial<VaultedSiteRecoveryPayload>;
    if (!parsed || parsed.v !== 1 || !parsed.workDate) return null;
    return {
      v: 1,
      draftId: parsed.draftId || 'recovered',
      siteId: parsed.siteId ?? null,
      workDate: parsed.workDate,
      startMinute: typeof parsed.startMinute === 'number' ? parsed.startMinute : 7 * 60 + 30,
      endMinute: typeof parsed.endMinute === 'number' ? parsed.endMinute : null,
      selectedMap: parsed.selectedMap && typeof parsed.selectedMap === 'object' ? parsed.selectedMap : {},
      customStartMap: parsed.customStartMap && typeof parsed.customStartMap === 'object' ? parsed.customStartMap : {},
      customEndMap: parsed.customEndMap && typeof parsed.customEndMap === 'object' ? parsed.customEndMap : {},
      unresolvedMap: parsed.unresolvedMap && typeof parsed.unresolvedMap === 'object' ? parsed.unresolvedMap : {},
      unresolvedDirectoryOps: Array.isArray(parsed.unresolvedDirectoryOps) ? parsed.unresolvedDirectoryOps : [],
      createdAt: parsed.createdAt || new Date().toISOString(),
      updatedAt: parsed.updatedAt || new Date().toISOString()
    };
  } catch {
    return null;
  }
}

export interface VaultLogoutOptions {
  /**
   * - `'explicit_logout'` (default): stops without wiping ordinary unsent drafts if any unresolved Site fails to vault.
   * - `'session_expired'`: vaults every Site that can be encrypted, removes ONLY plaintext copies that are safely vaulted
   *   or have no unresolved operations, and retains scoped plaintext for any Site whose vault write failed.
   */
  mode?: 'explicit_logout' | 'session_expired';
  /** Optional deterministic test hook invoked at migration boundaries (`before_encrypt`, `after_vault_write`, `before_plaintext_remove`). */
  onPhase?: (phase: 'before_encrypt' | 'after_vault_write' | 'before_plaintext_remove', siteId: string | null) => void;
}

export type VaultLogoutResult =
  | {
      ok: true;
      vaultedSites: number;
      vaultedOperations: number;
      failedVaultSites: 0;
      failedCleanupSites: 0;
    }
  | {
      ok: false;
      vaultedSites: number;
      vaultedOperations: number;
      failedVaultSites: number;
      failedCleanupSites: number;
      error: string;
    };

/**
 * Strictly identity-scoped logout/expiration vaulting:
 * 1. Enumerates ONLY live drafts provably owned by `operatorScopeId` (never touches another operator's drafts or unowned legacy drafts).
 * 2. Strips all ordinary unsent draft content (unsubmitted selections, nested forms, CCCD, search text) and encrypts ONLY
 *    unresolved submitted operations with AES-256-GCM under `il_web_unresolved_recovery_v1_<operatorScopeId>_<siteId>`.
 * 3. NEVER deletes a Site's plaintext draft containing unresolved operations unless its encrypted vault copy was durably written first.
 * 4. Handles per-Site encryption failures, storage-write failures, and plaintext-cleanup failures safely and reports exact outcomes.
 */
export async function vaultUnresolvedWebOperationsOnLogout(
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
    // Cannot establish ownership without an authenticated operatorScopeId — never touch or delete drafts
    return {
      ok: false,
      vaultedSites: 0,
      vaultedOperations: 0,
      failedVaultSites: 0,
      failedCleanupSites: 0,
      error: 'Không xác định được phạm vi tài khoản để bảo vệ bản nháp.'
    };
  }

  const mode = options.mode ?? 'explicit_logout';
  const siteGroups = groupOwnedDraftEntriesBySite(scope, storage);
  const unresolvedGroups: Array<{ group: OwnedSiteDraftGroup; draft: WebCheckInDraft; keys: string[] }> = [];
  const ordinaryOnlyKeys: string[] = [];

  for (const group of siteGroups) {
    const keys: string[] = [];
    if (group.v2Entry) keys.push(group.v2Entry.key);
    if (group.legacyV1Entry) keys.push(group.legacyV1Entry.key);

    const effectiveDraft =
      group.v2Entry && group.legacyV1Entry
        ? mergeCoexistingOwnedSiteDrafts(group.v2Entry.draft, group.legacyV1Entry.draft).merged
        : group.v2Entry
          ? group.v2Entry.draft
          : group.legacyV1Entry!.draft;

    if (hasUnresolvedWebOperations(effectiveDraft)) {
      unresolvedGroups.push({ group, draft: effectiveDraft, keys });
    } else {
      ordinaryOnlyKeys.push(...keys);
    }
  }

  let vaultedSites = 0;
  let vaultedOperations = 0;
  let failedVaultSites = 0;
  let failedCleanupSites = 0;
  const safelyVaultedKeys: string[] = [];

  if (unresolvedGroups.length > 0) {
    if (!recoveryKeyBase64) {
      // Missing recovery key: NEVER delete unresolved drafts; on session expiry still clean ordinary-only drafts owned by `scope`
      if (mode === 'session_expired') {
        for (const key of ordinaryOnlyKeys) {
          try {
            storage.removeItem(key);
          } catch {
            failedCleanupSites += 1;
          }
        }
      }
      return {
        ok: false,
        vaultedSites: 0,
        vaultedOperations: 0,
        failedVaultSites: unresolvedGroups.length,
        failedCleanupSites,
        error: 'Không có khóa bảo vệ phiên để lưu mã hóa các thao tác chưa đối chiếu.'
      };
    }

    for (const { draft, keys } of unresolvedGroups) {
      const targetKey = unresolvedVaultStorageKey(scope, draft.siteId);
      let mergedUnresolvedMap: Record<string, UnresolvedCheckInGroup> = {};
      let mergedDirOps: UnresolvedDirectoryOperation[] = [];
      let mergedSelected: Record<string, string> = {};
      let mergedCustomStart: Record<string, number> = {};
      let mergedCustomEnd: Record<string, number | null> = {};

      const existingRaw = storage.getItem(targetKey);
      if (existingRaw) {
        const prev = await decryptVaultPayload(existingRaw, recoveryKeyBase64);
        if (prev) {
          mergedUnresolvedMap = { ...prev.unresolvedMap };
          mergedDirOps = [...prev.unresolvedDirectoryOps];
          mergedSelected = { ...prev.selectedMap };
          mergedCustomStart = { ...prev.customStartMap };
          mergedCustomEnd = { ...prev.customEndMap };
        }
      }

      // Preserve ONLY workers tied to submitted unresolved attendance operations (strip ordinary unsent selections!)
      for (const [wid, group] of Object.entries(draft.unresolvedMap)) {
        mergedUnresolvedMap[wid] = group;
        mergedSelected[wid] = draft.selectedMap[wid] || '';
        if (wid in draft.customStartMap) mergedCustomStart[wid] = draft.customStartMap[wid];
        if (wid in draft.customEndMap) mergedCustomEnd[wid] = draft.customEndMap[wid];
      }

      const existingDirIds = new Set(mergedDirOps.map((o) => o.id));
      for (const dirOp of draft.unresolvedDirectoryOps) {
        if (!existingDirIds.has(dirOp.id)) {
          mergedDirOps.push(dirOp);
          existingDirIds.add(dirOp.id);
        }
      }

      const payload: VaultedSiteRecoveryPayload = {
        v: 1,
        draftId: draft.draftId,
        siteId: draft.siteId,
        workDate: draft.workDate,
        startMinute: draft.startMinute,
        endMinute: draft.endMinute,
        selectedMap: mergedSelected,
        customStartMap: mergedCustomStart,
        customEndMap: mergedCustomEnd,
        unresolvedMap: mergedUnresolvedMap,
        unresolvedDirectoryOps: mergedDirOps,
        createdAt: draft.createdAt,
        updatedAt: new Date().toISOString()
      };

      try {
        options.onPhase?.('before_encrypt', draft.siteId);
        const cipher = await encryptVaultPayload(payload, recoveryKeyBase64);
        storage.setItem(targetKey, cipher);
        options.onPhase?.('after_vault_write', draft.siteId);
        vaultedSites += 1;
        vaultedOperations += Object.keys(mergedUnresolvedMap).length + mergedDirOps.length;
        safelyVaultedKeys.push(...keys);
      } catch {
        // Vault write failed -> KEEP all plaintext keys for this Site intact so unresolved operations are NEVER lost!
        failedVaultSites += 1;
      }
    }
  }

  // Remove plaintext keys ONLY for Sites whose encrypted vault copy was durably written above
  for (const key of safelyVaultedKeys) {
    try {
      options.onPhase?.('before_plaintext_remove', key);
      storage.removeItem(key);
    } catch {
      failedCleanupSites += 1;
    }
  }

  // Remove ordinary-only drafts owned by `scope` when either:
  // - All unresolved Sites vaulted cleanly, OR
  // - Session has already expired (minimize leftover ordinary plaintext while keeping failed unresolved drafts isolated under `scope`)
  if (failedVaultSites === 0 || mode === 'session_expired') {
    for (const key of ordinaryOnlyKeys) {
      try {
        storage.removeItem(key);
      } catch {
        failedCleanupSites += 1;
      }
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
          ? 'Không thể lưu mã hóa các thao tác chưa đối chiếu vào bộ nhớ trình duyệt. Đã hủy đăng xuất để bảo vệ dữ liệu.'
          : 'Phiên đăng nhập đã hết hạn và bộ nhớ trình duyệt không thể mã hóa một số thao tác chờ đối chiếu. Các thao tác này vẫn được giữ riêng theo tài khoản cũ để tự đối chiếu khi đúng người vận hành đăng nhập lại.'
    };
  }

  if (failedCleanupSites > 0) {
    return {
      ok: false,
      vaultedSites,
      vaultedOperations,
      failedVaultSites: 0,
      failedCleanupSites,
      error:
        'Các thao tác chưa đối chiếu đã được sao lưu mã hóa an toàn, nhưng không thể dọn sạch bản nháp cũ trong bộ nhớ trình duyệt.'
    };
  }

  return { ok: true, vaultedSites, vaultedOperations, failedVaultSites: 0, failedCleanupSites: 0 };
}

export interface PostLoginRecoveryResult {
  reconciledCount: number;
  restoredPendingCount: number;
  touchedSiteIds: string[];
  failedRestoreSites: number;
  failedCleanupSites: number;
  error: string | null;
}

/**
 * Called immediately after authorized login & authoritative dataset pull:
 * 1. Decrypts ONLY vault records scoped to `operatorScopeId` and reconciles against `dataset`.
 * 2. Restores only genuinely unreceived operations into `il_checkin_draft_v2_<scope>_<site>`
 *    WITHOUT overwriting another identity's storage and WITHOUT deleting the vault copy until
 *    the replacement live draft is durably written.
 * 3. Also reconciles any `operatorScopeId`-owned live drafts that survived a prior vault-write
 *    failure or crash (pruning confirmed server-committed ops and migrating Build 42 `v1` drafts to `v2`).
 */
export async function restoreAndReconcileVaultedUnresolvedOps(
  operatorScopeId: string | null,
  recoveryKeyBase64: string | null,
  dataset: AppDataset,
  storage: DraftStorageAdapter | null = defaultStorage(),
  now: Date = new Date()
): Promise<PostLoginRecoveryResult> {
  if (!storage || !operatorScopeId) {
    return {
      reconciledCount: 0,
      restoredPendingCount: 0,
      touchedSiteIds: [],
      failedRestoreSites: 0,
      failedCleanupSites: 0,
      error: null
    };
  }

  const scope = operatorScopeId.trim();
  let reconciledCount = 0;
  let restoredPendingCount = 0;
  let failedRestoreSites = 0;
  let failedCleanupSites = 0;
  const touchedSiteIds = new Set<string>();

  // Phase 1: Reconcile encrypted vault records scoped strictly to `scope`
  if (recoveryKeyBase64) {
    const scopePrefix = `${VAULT_PREFIX}${scope}_`;
    const matchingKeys = listStorageKeys(storage).filter((k) => k.startsWith(scopePrefix));

    for (const key of matchingKeys) {
      const raw = storage.getItem(key);
      if (!raw) continue;
      const payload = await decryptVaultPayload(raw, recoveryKeyBase64);
      if (!payload) {
        // Wrong key or corrupted ciphertext — never leak, never delete another key's vault
        continue;
      }

      const syntheticDraft: WebCheckInDraft = {
        version: 1,
        draftId: payload.draftId,
        operatorScopeId: scope,
        siteId: payload.siteId,
        workDate: payload.workDate,
        startMinute: payload.startMinute,
        endMinute: payload.endMinute,
        didManuallyEditStart: false,
        didManuallyEditEnd: false,
        selectedMap: { ...payload.selectedMap },
        customStartMap: { ...payload.customStartMap },
        customEndMap: { ...payload.customEndMap },
        recentlyCreatedIds: [],
        query: '',
        nestedNewWorker: emptyNestedNewWorkerDraft(),
        nestedEquipment: emptyNestedEquipmentDraft(),
        approvedFutureStartWorkerIds: [],
        unresolvedMap: { ...payload.unresolvedMap },
        unresolvedDirectoryOps: [...payload.unresolvedDirectoryOps],
        validationMessage: null,
        createdAt: payload.createdAt,
        updatedAt: payload.updatedAt
      };

      const reval = revalidateWebCheckInDraft(syntheticDraft, dataset, now);
      const confirmedWorkerSet = new Set(reval.confirmedSubmittedWorkerIds);
      const recoveredDirIdSet = new Set(reval.recoveredDirectoryOps.map((r) => r.op.id));

      reconciledCount += reval.confirmedSubmittedWorkerIds.length + reval.recoveredDirectoryOps.length;

      const remainingUnresolvedMap: Record<string, UnresolvedCheckInGroup> = {};
      const remainingSelectedMap: Record<string, string> = {};
      const remainingCustomStart: Record<string, number> = {};
      const remainingCustomEnd: Record<string, number | null> = {};

      for (const [wid, group] of Object.entries(payload.unresolvedMap)) {
        if (confirmedWorkerSet.has(wid)) continue;
        remainingUnresolvedMap[wid] = group;
        remainingSelectedMap[wid] = payload.selectedMap[wid] || '';
        if (wid in payload.customStartMap) remainingCustomStart[wid] = payload.customStartMap[wid];
        if (wid in payload.customEndMap) remainingCustomEnd[wid] = payload.customEndMap[wid];
      }

      const remainingDirOps = payload.unresolvedDirectoryOps.filter((op) => !recoveredDirIdSet.has(op.id));
      const pendingInSite = Object.keys(remainingUnresolvedMap).length + remainingDirOps.length;

      if (pendingInSite > 0) {
        const existingLive = loadWebCheckInDraft(payload.siteId, storage, scope);
        const restoredDraft: WebCheckInDraft = existingLive
          ? {
              ...existingLive,
              operatorScopeId: scope,
              selectedMap: { ...remainingSelectedMap, ...existingLive.selectedMap },
              customStartMap: { ...remainingCustomStart, ...existingLive.customStartMap },
              customEndMap: { ...remainingCustomEnd, ...existingLive.customEndMap },
              unresolvedMap: { ...remainingUnresolvedMap, ...existingLive.unresolvedMap },
              unresolvedDirectoryOps: [
                ...existingLive.unresolvedDirectoryOps,
                ...remainingDirOps.filter((op) => !existingLive.unresolvedDirectoryOps.some((e) => e.id === op.id))
              ],
              updatedAt: now.toISOString()
            }
          : {
              version: 1,
              draftId: payload.draftId,
              operatorScopeId: scope,
              siteId: payload.siteId,
              workDate: payload.workDate,
              startMinute: payload.startMinute,
              endMinute: payload.endMinute,
              didManuallyEditStart: false,
              didManuallyEditEnd: false,
              selectedMap: remainingSelectedMap,
              customStartMap: remainingCustomStart,
              customEndMap: remainingCustomEnd,
              recentlyCreatedIds: [],
              query: '',
              nestedNewWorker: emptyNestedNewWorkerDraft(),
              nestedEquipment: emptyNestedEquipmentDraft(),
              approvedFutureStartWorkerIds: [],
              unresolvedMap: remainingUnresolvedMap,
              unresolvedDirectoryOps: remainingDirOps,
              validationMessage: null,
              createdAt: payload.createdAt,
              updatedAt: now.toISOString()
            };

        const saved = saveWebCheckInDraft(restoredDraft, storage);
        if (saved.ok) {
          restoredPendingCount += pendingInSite;
          touchedSiteIds.add(payload.siteId || 'default');
          if (saved.legacyCleanupFailed) {
            failedCleanupSites += 1;
          }
          try {
            storage.removeItem(key);
          } catch {
            failedCleanupSites += 1;
          }
        } else {
          // NEVER remove the encrypted vault copy if persisting the live draft failed!
          failedRestoreSites += 1;
        }
      } else {
        touchedSiteIds.add(payload.siteId || 'default');
        try {
          storage.removeItem(key);
        } catch {
          failedCleanupSites += 1;
        }
      }
    }
  }

  // Phase 2: Reconcile any `scope`-owned live drafts grouped by Site so coexisting `v2` and
  // Build 42 `v1` copies for the same `(operatorScopeId, siteId)` NEVER overwrite newer `v2`
  // work, NEVER clear `v2` based on a stale `v1` copy, and NEVER discard unique unresolved ops.
  const ownedSiteGroups = groupOwnedDraftEntriesBySite(scope, storage);
  for (const group of ownedSiteGroups) {
    const { siteKey, v2Entry, legacyV1Entry } = group;

    // Case 2A: Only a Build 42 identity-stamped `v1` draft exists (no `v2` copy yet)
    if (!v2Entry && legacyV1Entry) {
      const legacyDraft = { ...legacyV1Entry.draft, operatorScopeId: scope };
      if (!hasUnresolvedWebOperations(legacyDraft)) {
        if (hasMeaningfulWebDraftChanges(legacyDraft)) {
          const migrated = saveWebCheckInDraft(legacyDraft, storage);
          if (!migrated.ok) {
            failedRestoreSites += 1;
          } else {
            touchedSiteIds.add(siteKey);
            if (migrated.legacyCleanupFailed) failedCleanupSites += 1;
          }
        } else {
          try {
            storage.removeItem(legacyV1Entry.key);
          } catch {
            failedCleanupSites += 1;
          }
        }
        continue;
      }

      const reval = revalidateWebCheckInDraft(legacyDraft, dataset, now);
      const { nextDraft } = applyWebDraftRevalidation(legacyDraft, reval, now.toISOString());
      const siteReconciled = reval.confirmedSubmittedWorkerIds.length + reval.recoveredDirectoryOps.length;
      if (siteReconciled > 0) {
        reconciledCount += siteReconciled;
        touchedSiteIds.add(siteKey);
      }

      if (!nextDraft) {
        try {
          storage.removeItem(legacyV1Entry.key);
        } catch {
          failedCleanupSites += 1;
        }
      } else {
        const saved = saveWebCheckInDraft({ ...nextDraft, operatorScopeId: scope }, storage);
        if (!saved.ok) {
          failedRestoreSites += 1;
        } else {
          touchedSiteIds.add(siteKey);
          if (saved.legacyCleanupFailed) failedCleanupSites += 1;
        }
      }
      continue;
    }

    // Case 2B: `v2` exists (with or without a coexisting Build 42 `v1` copy for the same Site)
    if (!v2Entry) continue;
    const v2Draft = { ...v2Entry.draft, operatorScopeId: scope };
    const legacyDraft = legacyV1Entry ? { ...legacyV1Entry.draft, operatorScopeId: scope } : null;

    // 1. Reconcile `v2` itself against authoritative `dataset`
    let v2NextDraft: WebCheckInDraft | null = v2Draft;
    let v2DidChange = false;
    let siteReconciled = 0;

    if (hasUnresolvedWebOperations(v2Draft)) {
      const v2Reval = revalidateWebCheckInDraft(v2Draft, dataset, now);
      const appliedV2 = applyWebDraftRevalidation(v2Draft, v2Reval, now.toISOString());
      v2NextDraft = appliedV2.nextDraft;
      v2DidChange = appliedV2.didChange;
      siteReconciled += v2Reval.confirmedSubmittedWorkerIds.length + v2Reval.recoveredDirectoryOps.length;
    }

    // 2. If a coexisting Build 42 `v1` draft exists, reconcile ONLY its unique unresolved operations
    //    (never double-counting ops already tracked by `v2` and never resurrecting stale `v1` unsent edits!)
    const remainingLegacyUnresolvedMap: Record<string, UnresolvedCheckInGroup> = {};
    const remainingLegacySelectedMap: Record<string, string> = {};
    const remainingLegacyCustomStart: Record<string, number> = {};
    const remainingLegacyCustomEnd: Record<string, number | null> = {};
    const remainingLegacyDirOps: UnresolvedDirectoryOperation[] = [];

    if (legacyDraft && hasUnresolvedWebOperations(legacyDraft)) {
      const v2UnresolvedWorkerIds = new Set(Object.keys(v2Draft.unresolvedMap || {}));
      const v2DirIds = new Set((v2Draft.unresolvedDirectoryOps || []).map((op) => op.id));

      const uniqueLegacyUnresolvedMap: Record<string, UnresolvedCheckInGroup> = {};
      for (const [wid, grp] of Object.entries(legacyDraft.unresolvedMap || {})) {
        if (!v2UnresolvedWorkerIds.has(wid)) {
          uniqueLegacyUnresolvedMap[wid] = grp;
        }
      }
      const uniqueLegacyDirOps = (legacyDraft.unresolvedDirectoryOps || []).filter((op) => !v2DirIds.has(op.id));

      if (Object.keys(uniqueLegacyUnresolvedMap).length > 0 || uniqueLegacyDirOps.length > 0) {
        const legacyOnlySynthetic: WebCheckInDraft = {
          ...legacyDraft,
          selectedMap: {},
          customStartMap: {},
          customEndMap: {},
          nestedNewWorker: emptyNestedNewWorkerDraft(),
          nestedEquipment: emptyNestedEquipmentDraft(),
          unresolvedMap: uniqueLegacyUnresolvedMap,
          unresolvedDirectoryOps: uniqueLegacyDirOps
        };
        const legacyReval = revalidateWebCheckInDraft(legacyOnlySynthetic, dataset, now);
        const confirmedLegacyWorkers = new Set(legacyReval.confirmedSubmittedWorkerIds);
        const recoveredLegacyDirIds = new Set(legacyReval.recoveredDirectoryOps.map((r) => r.op.id));
        siteReconciled += legacyReval.confirmedSubmittedWorkerIds.length + legacyReval.recoveredDirectoryOps.length;

        for (const [wid, grp] of Object.entries(uniqueLegacyUnresolvedMap)) {
          if (confirmedLegacyWorkers.has(wid)) continue;
          remainingLegacyUnresolvedMap[wid] = grp;
          remainingLegacySelectedMap[wid] = legacyDraft.selectedMap[wid] || grp.equipmentId || '';
          if (wid in legacyDraft.customStartMap) {
            remainingLegacyCustomStart[wid] = legacyDraft.customStartMap[wid];
          } else if (grp.startMinute !== v2Draft.startMinute) {
            remainingLegacyCustomStart[wid] = grp.startMinute;
          }
          if (wid in legacyDraft.customEndMap) {
            remainingLegacyCustomEnd[wid] = legacyDraft.customEndMap[wid];
          } else if (grp.endMinute !== v2Draft.endMinute) {
            remainingLegacyCustomEnd[wid] = grp.endMinute;
          }
        }
        for (const dirOp of uniqueLegacyDirOps) {
          if (!recoveredLegacyDirIds.has(dirOp.id)) {
            remainingLegacyDirOps.push(dirOp);
          }
        }
      }
    }

    if (siteReconciled > 0) {
      reconciledCount += siteReconciled;
      touchedSiteIds.add(siteKey);
    }

    const hasRemainingLegacyOps =
      Object.keys(remainingLegacyUnresolvedMap).length > 0 || remainingLegacyDirOps.length > 0;

    // 3. Produce the authoritative unified Site draft (preserving newer `v2` edits + all unconfirmed ops)
    let finalDraft: WebCheckInDraft | null = v2NextDraft;
    if (hasRemainingLegacyOps) {
      if (finalDraft) {
        const mergedSelected = { ...finalDraft.selectedMap };
        const mergedCustomStart = { ...finalDraft.customStartMap };
        const mergedCustomEnd = { ...finalDraft.customEndMap };
        const mergedUnresolved = { ...finalDraft.unresolvedMap };
        for (const [wid, grp] of Object.entries(remainingLegacyUnresolvedMap)) {
          if (!(wid in mergedUnresolved)) mergedUnresolved[wid] = grp;
          if (!(wid in mergedSelected)) mergedSelected[wid] = remainingLegacySelectedMap[wid];
          if (!(wid in mergedCustomStart) && wid in remainingLegacyCustomStart) {
            mergedCustomStart[wid] = remainingLegacyCustomStart[wid];
          }
          if (!(wid in mergedCustomEnd) && wid in remainingLegacyCustomEnd) {
            mergedCustomEnd[wid] = remainingLegacyCustomEnd[wid];
          }
        }
        const existingFinalDirIds = new Set(finalDraft.unresolvedDirectoryOps.map((op) => op.id));
        const mergedDirOps = [
          ...finalDraft.unresolvedDirectoryOps,
          ...remainingLegacyDirOps.filter((op) => !existingFinalDirIds.has(op.id))
        ];
        finalDraft = {
          ...finalDraft,
          operatorScopeId: scope,
          selectedMap: mergedSelected,
          customStartMap: mergedCustomStart,
          customEndMap: mergedCustomEnd,
          unresolvedMap: mergedUnresolved,
          unresolvedDirectoryOps: mergedDirOps,
          updatedAt: now.toISOString()
        };
      } else {
        finalDraft = {
          version: 1,
          draftId: v2Draft.draftId,
          operatorScopeId: scope,
          siteId: v2Draft.siteId,
          workDate: v2Draft.workDate,
          startMinute: v2Draft.startMinute,
          endMinute: v2Draft.endMinute,
          didManuallyEditStart: false,
          didManuallyEditEnd: false,
          selectedMap: remainingLegacySelectedMap,
          customStartMap: remainingLegacyCustomStart,
          customEndMap: remainingLegacyCustomEnd,
          recentlyCreatedIds: [],
          query: '',
          nestedNewWorker: emptyNestedNewWorkerDraft(),
          nestedEquipment: emptyNestedEquipmentDraft(),
          approvedFutureStartWorkerIds: [],
          unresolvedMap: remainingLegacyUnresolvedMap,
          unresolvedDirectoryOps: remainingLegacyDirOps,
          validationMessage: null,
          createdAt: v2Draft.createdAt,
          updatedAt: now.toISOString()
        };
      }
    }

    // 4. Persist reconciled `v2` FIRST; remove obsolete `v1` ONLY when `v2` is durably saved or
    //    when ZERO remaining work exists across BOTH copies.
    if (!finalDraft) {
      let cleanupFailed = false;
      try {
        storage.removeItem(v2Entry.key);
      } catch {
        cleanupFailed = true;
      }
      if (legacyV1Entry) {
        try {
          storage.removeItem(legacyV1Entry.key);
        } catch {
          cleanupFailed = true;
        }
      }
      if (cleanupFailed) failedCleanupSites += 1;
    } else if (v2DidChange || hasRemainingLegacyOps) {
      const saved = saveWebCheckInDraft({ ...finalDraft, operatorScopeId: scope }, storage);
      if (!saved.ok) {
        // NEVER remove `v1` when persisting reconciled `v2` failed!
        failedRestoreSites += 1;
      } else {
        touchedSiteIds.add(siteKey);
        if (saved.legacyCleanupFailed) failedCleanupSites += 1;
      }
    } else if (legacyV1Entry) {
      // `v2` is already durable and completely up-to-date; safely remove obsolete duplicate `v1` copy
      try {
        storage.removeItem(legacyV1Entry.key);
      } catch {
        failedCleanupSites += 1;
      }
    }

    if (finalDraft && hasUnresolvedWebOperations(finalDraft)) {
      touchedSiteIds.add(siteKey);
    }
  }

  let error: string | null = null;
  if (failedRestoreSites > 0) {
    error =
      'Không thể khôi phục một số thao tác chưa đối chiếu vào bộ nhớ trình duyệt. Bản sao mã hóa vẫn được giữ an toàn để thử lại sau.';
  } else if (failedCleanupSites > 0) {
    error = 'Đã đối chiếu các thao tác trước đó nhưng không thể dọn sạch bản sao cũ trong bộ nhớ trình duyệt.';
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

  const nowMin = nowMinuteOfDayVN(now);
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
    const wStart = wid in draft.customStartMap ? draft.customStartMap[wid] : draft.startMinute;
    const wEnd = wid in draft.customEndMap ? draft.customEndMap[wid] : draft.endMinute;
    const requiresLiveCustody =
      !isPreviousDay &&
      draft.workDate === today &&
      (wEnd === null || (wEnd > wStart && wEnd > nowMin));
    if (requiresLiveCustody) {
      const active = activeSessionForWorker(dataset, wid, undefined, now);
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
      } else if (requiresLiveCustody) {
        const occ = activeSessionForEquipment(dataset, eqId, undefined, now);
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
