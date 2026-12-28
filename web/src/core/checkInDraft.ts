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
  operatorScopeId?: string | null;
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
  length?: number;
  key?(index: number): string | null;
  keys?(): string[];
}

const STORAGE_PREFIX = 'il_checkin_draft_v1_';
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

export function checkInDraftStorageKey(siteId: string | null): string {
  return `${STORAGE_PREFIX}${siteId || 'default'}`;
}

export function unresolvedVaultStorageKey(operatorScopeId: string, siteId: string | null): string {
  return `${VAULT_PREFIX}${operatorScopeId}_${siteId || 'default'}`;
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
  storage: DraftStorageAdapter | null = defaultStorage(),
  expectedOperatorScopeId: string | null = null
): WebCheckInDraft | null {
  if (!storage) return null;
  try {
    const raw = storage.getItem(checkInDraftStorageKey(siteId));
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<WebCheckInDraft>;
    if (!parsed || parsed.version !== 1 || !parsed.draftId || !parsed.workDate) return null;
    // Strict identity isolation: never expose a draft stamped for a different operator identity
    // (legacy Build 40/41 drafts with null/undefined operatorScopeId remain upgrade-compatible).
    if (expectedOperatorScopeId && parsed.operatorScopeId && parsed.operatorScopeId !== expectedOperatorScopeId) {
      return null;
    }
    return {
      version: 1,
      draftId: parsed.draftId,
      ...(typeof parsed.operatorScopeId === 'string' ? { operatorScopeId: parsed.operatorScopeId } : {}),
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
  if (!storage) return 0;
  let total = 0;
  try {
    for (const k of listStorageKeys(storage)) {
      if (!k.startsWith(STORAGE_PREFIX)) continue;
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
  if (!storage) return;
  try {
    const keys = listStorageKeys(storage).filter((k) => k.startsWith(STORAGE_PREFIX));
    for (const k of keys) storage.removeItem(k);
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

/**
 * Strips all ordinary unsent draft content (unsubmitted selections, nested forms, CCCD, search queries),
 * encrypts ONLY unresolved submitted operations with AES-256-GCM under the operator's authenticated scope,
 * and ONLY AFTER vaulting succeeds clears all plaintext `il_checkin_draft_v1_*` entries from storage.
 */
export async function vaultUnresolvedWebOperationsOnLogout(
  operatorScopeId: string | null,
  recoveryKeyBase64: string | null,
  storage: DraftStorageAdapter | null = defaultStorage()
): Promise<{ ok: true; vaultedSites: number; vaultedOperations: number } | { ok: false; error: string }> {
  if (!storage) return { ok: true, vaultedSites: 0, vaultedOperations: 0 };

  const draftKeys = listStorageKeys(storage).filter((k) => k.startsWith(STORAGE_PREFIX));
  const draftsWithUnresolved: WebCheckInDraft[] = [];

  for (const k of draftKeys) {
    try {
      const raw = storage.getItem(k);
      if (!raw) continue;
      const parsed = JSON.parse(raw) as Partial<WebCheckInDraft>;
      if (!parsed || parsed.version !== 1 || !parsed.draftId || !parsed.workDate) continue;
      const normalized: WebCheckInDraft = {
        version: 1,
        draftId: parsed.draftId,
        operatorScopeId: typeof parsed.operatorScopeId === 'string' ? parsed.operatorScopeId : operatorScopeId,
        siteId: parsed.siteId ?? null,
        workDate: parsed.workDate,
        startMinute: typeof parsed.startMinute === 'number' ? parsed.startMinute : 7 * 60 + 30,
        endMinute: typeof parsed.endMinute === 'number' ? parsed.endMinute : null,
        didManuallyEditStart: Boolean(parsed.didManuallyEditStart),
        didManuallyEditEnd: Boolean(parsed.didManuallyEditEnd),
        selectedMap: parsed.selectedMap && typeof parsed.selectedMap === 'object' ? parsed.selectedMap : {},
        customStartMap: parsed.customStartMap && typeof parsed.customStartMap === 'object' ? parsed.customStartMap : {},
        customEndMap: parsed.customEndMap && typeof parsed.customEndMap === 'object' ? parsed.customEndMap : {},
        recentlyCreatedIds: Array.isArray(parsed.recentlyCreatedIds) ? parsed.recentlyCreatedIds : [],
        query: '',
        nestedNewWorker: emptyNestedNewWorkerDraft(),
        nestedEquipment: emptyNestedEquipmentDraft(),
        approvedFutureStartWorkerIds: Array.isArray(parsed.approvedFutureStartWorkerIds) ? parsed.approvedFutureStartWorkerIds : [],
        unresolvedMap: parsed.unresolvedMap && typeof parsed.unresolvedMap === 'object' ? parsed.unresolvedMap : {},
        unresolvedDirectoryOps: Array.isArray(parsed.unresolvedDirectoryOps) ? parsed.unresolvedDirectoryOps : [],
        validationMessage: null,
        createdAt: parsed.createdAt || new Date().toISOString(),
        updatedAt: parsed.updatedAt || new Date().toISOString()
      };
      if (hasUnresolvedWebOperations(normalized)) {
        draftsWithUnresolved.push(normalized);
      }
    } catch {
      // ignore corrupted entry
    }
  }

  let vaultedSites = 0;
  let vaultedOperations = 0;

  if (draftsWithUnresolved.length > 0) {
    if (!operatorScopeId || !recoveryKeyBase64) {
      return {
        ok: false,
        error: 'Không có khóa bảo vệ phiên để lưu an toàn các thao tác chưa đối chiếu trước khi đăng xuất.'
      };
    }

    for (const draft of draftsWithUnresolved) {
      const targetKey = unresolvedVaultStorageKey(operatorScopeId, draft.siteId);
      // Merge with any previously vaulted unresolved ops for the same operator & Site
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
        const cipher = await encryptVaultPayload(payload, recoveryKeyBase64);
        storage.setItem(targetKey, cipher);
        vaultedSites += 1;
        vaultedOperations += Object.keys(mergedUnresolvedMap).length + mergedDirOps.length;
      } catch {
        return {
          ok: false,
          error: 'Không thể lưu mã hóa các thao tác chưa đối chiếu vào bộ nhớ trình duyệt. Đã hủy đăng xuất để bảo vệ dữ liệu.'
        };
      }
    }
  }

  // Only wipe plaintext drafts AFTER all unresolved operations have been encrypted & vaulted cleanly
  clearAllWebCheckInDrafts(storage);
  return { ok: true, vaultedSites, vaultedOperations };
}

/**
 * Called immediately after authorized login & authoritative dataset pull:
 * decrypts ONLY vault records scoped to `operatorScopeId`, reconciles every Site's
 * previously submitted operations against `dataset`, removes confirmed server-committed
 * operations without duplicating or fabricating unsent drafts, and restores only genuinely
 * still-pending operations (preserving exact original operationIds) for safe operator retry.
 */
export async function restoreAndReconcileVaultedUnresolvedOps(
  operatorScopeId: string | null,
  recoveryKeyBase64: string | null,
  dataset: AppDataset,
  storage: DraftStorageAdapter | null = defaultStorage(),
  now: Date = new Date()
): Promise<{ reconciledCount: number; restoredPendingCount: number; touchedSiteIds: string[] }> {
  if (!storage || !operatorScopeId || !recoveryKeyBase64) {
    return { reconciledCount: 0, restoredPendingCount: 0, touchedSiteIds: [] };
  }

  const scopePrefix = `${VAULT_PREFIX}${operatorScopeId}_`;
  const matchingKeys = listStorageKeys(storage).filter((k) => k.startsWith(scopePrefix));

  let reconciledCount = 0;
  let restoredPendingCount = 0;
  const touchedSiteIds: string[] = [];

  for (const key of matchingKeys) {
    const raw = storage.getItem(key);
    if (!raw) continue;
    const payload = await decryptVaultPayload(raw, recoveryKeyBase64);
    if (!payload) {
      // Wrong key or corrupted ciphertext — never leak or throw
      continue;
    }

    const syntheticDraft: WebCheckInDraft = {
      version: 1,
      draftId: payload.draftId,
      operatorScopeId,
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

    // Keep ONLY genuinely unconfirmed operations (server never received them -> safe manual retry).
    // Confirmed operations are reconciled & removed cleanly without fabricating new unsent draft selections!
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
      const existingLive = loadWebCheckInDraft(payload.siteId, storage, operatorScopeId);
      const restoredDraft: WebCheckInDraft = existingLive
        ? {
            ...existingLive,
            operatorScopeId,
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
            operatorScopeId,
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
        storage.removeItem(key);
        restoredPendingCount += pendingInSite;
        touchedSiteIds.push(payload.siteId || 'default');
      }
    } else {
      // Every vaulted operation for this Site was confirmed committed on the server!
      storage.removeItem(key);
      touchedSiteIds.push(payload.siteId || 'default');
    }
  }

  return { reconciledCount, restoredPendingCount, touchedSiteIds };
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
