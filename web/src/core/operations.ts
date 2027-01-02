import type {
  AppDataset,
  AttendanceSession,
  Equipment,
  EquipmentAssignment,
  GroupedCommitOutcome,
  PaymentRecord,
  SiteShiftConfig,
  SyncOperationGroup,
  SyncPushOperation,
  Worker,
  WorkShiftId,
  WorkSite
} from './types';
import { newUUID } from './api.ts';
import {
  foldVietnamese,
  maskCCCD,
  normalizeEquipmentCode,
  normalizeWorkerNameOnSave,
  parseBirthYear,
  parseCCCD,
  parseWorkerIdentifier,
  workerDisplayName
} from './vietnamese.ts';
import {
  cycleEndISO,
  formatClockColon,
  isValidWorkShiftId,
  maxAuthorizedEndMinuteForToday,
  nowMinuteOfDayVN,
  parseQuickSessionsText,
  resolveSiteShiftConfig,
  todayVN,
  validateShiftBounds,
  validateSiteShiftConfig
} from './time.ts';
import { computeOldestDayFirstAllocations } from './payroll.ts';

export class DomainValidationError extends Error {
  code: string;
  meta?: Record<string, unknown>;
  constructor(message: string, code = 'invalid_input', meta?: Record<string, unknown>) {
    super(message);
    this.code = code;
    this.meta = meta;
  }
}

export function activeSessionForEquipment(
  dataset: AppDataset,
  equipmentId: string,
  excludingSessionId?: string,
  now: Date = new Date()
): AttendanceSession | undefined {
  const today = todayVN(now);
  return dataset.sessions.find(
    (s) => !s.deletedAt && s.state === 'active' && s.workDate >= today && s.equipmentId === equipmentId && s.id !== excludingSessionId
  );
}

export function activeSessionForWorker(
  dataset: AppDataset,
  workerId: string,
  excludingSessionId?: string,
  now: Date = new Date()
): AttendanceSession | undefined {
  const today = todayVN(now);
  return dataset.sessions.find(
    (s) => !s.deletedAt && s.state === 'active' && s.workDate >= today && s.workerId === workerId && s.id !== excludingSessionId
  );
}

export function isEquipmentAvailable(dataset: AppDataset, equipmentId: string, now: Date = new Date()): boolean {
  return !activeSessionForEquipment(dataset, equipmentId, undefined, now);
}

/**
 * Resolves the canonical legacy Site (originally "Trịnh Xá") using its immutable `isLegacyDefault`
 * marker so legacy historical sessions (`siteId == null`) remain permanently owned by the original
 * Site across rename, archive, restore, synchronization, reinstall, and former-name reuse.
 * Historical identity is strictly separate from operational workspace selection (`findDefaultSiteId`).
 */
export function canonicalLegacyDefaultSiteId(dataset: Pick<AppDataset, 'sites'>): string | null {
  const liveSites = dataset.sites.filter((s) => !s.deletedAt);
  const anchored = liveSites.find((s) => s.isLegacyDefault === true);
  if (anchored) return anchored.id;
  const folded = foldVietnamese('Trịnh Xá');
  const match = liveSites.find((s) => foldVietnamese(s.name || s.normalizedName) === folded);
  return match ? match.id : null;
}

export function sessionMatchesSite(
  session: Pick<AttendanceSession, 'siteId'>,
  siteId: string | null,
  legacyDefaultSiteId: string | null
): boolean {
  if (!siteId) return true;
  if (session.siteId) return session.siteId === siteId;
  return Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId;
}

/**
 * Selects the default OPERATIONAL workspace Site: ALWAYS exists, is active (`isActive === true`),
 * and is not deleted (`!deletedAt`). Never returns an archived or deleted Site even if it is
 * the canonical legacy historical Site.
 */
export function findDefaultSiteId(dataset: Pick<AppDataset, 'sites'>): string | null {
  const activeSites = dataset.sites.filter((s) => !s.deletedAt && s.isActive);
  if (activeSites.length === 0) return null;
  const legacyId = canonicalLegacyDefaultSiteId(dataset);
  if (legacyId) {
    const activeLegacy = activeSites.find((s) => s.id === legacyId);
    if (activeLegacy) return activeLegacy.id;
  }
  const sorted = [...activeSites].sort((a, b) => a.name.localeCompare(b.name, 'vi'));
  return sorted[0]?.id ?? null;
}

export function buildCreateWorkerOps(
  dataset: AppDataset,
  input: {
    fullName: string;
    birthYearText?: string;
    cccdText?: string;
    identifierText?: string;
    notes?: string;
    siteId?: string | null;
  }
): { worker: Worker; ops: SyncPushOperation[] } {
  const fullName = normalizeWorkerNameOnSave(input.fullName);
  if (!fullName) throw new DomainValidationError('Họ và tên không được để trống.');

  let birthYear: number | null = null;
  let cccd: string | null = null;
  if (input.birthYearText !== undefined || input.cccdText !== undefined) {
    const parsedYear = parseBirthYear(input.birthYearText ?? '');
    if (!parsedYear.ok) throw new DomainValidationError(parsedYear.error);
    const parsedCccd = parseCCCD(input.cccdText ?? '');
    if (!parsedCccd.ok) throw new DomainValidationError(parsedCccd.error);
    birthYear = parsedYear.value;
    cccd = parsedCccd.value;
  } else {
    const parsed = parseWorkerIdentifier(input.identifierText ?? '');
    if (!parsed.ok) throw new DomainValidationError(parsed.error);
    birthYear = parsed.value.kind === 'birthYear' ? parsed.value.birthYear : null;
    cccd = parsed.value.kind === 'cccd' ? parsed.value.cccd : null;
  }
  const targetSiteId = input.siteId ?? null;
  assertOperationalSite(dataset, targetSiteId);

  const nowIso = new Date().toISOString();

  if (cccd) {
    // Site-local CCCD uniqueness: independent across Sites, unique within the same Site,
    // and restores a soft-deleted identity within the same Site rather than duplicating.
    const activeExisting = dataset.workers.find(
      (w) => !w.deletedAt && (w.siteId ?? null) === targetSiteId && w.cccd === cccd
    );
    if (activeExisting) {
      throw new DomainValidationError(`Số CCCD ${maskCCCD(cccd)} đã thuộc về nhân công ${activeExisting.fullName} trong Site này.`);
    }
    const deletedExisting = dataset.workers.find(
      (w) => Boolean(w.deletedAt) && (w.siteId ?? null) === targetSiteId && w.cccd === cccd
    );
    if (deletedExisting) {
      const restored: Worker = {
        ...deletedExisting,
        fullName,
        birthYear: birthYear ?? deletedExisting.birthYear ?? null,
        notes: (input.notes || '').trim() || deletedExisting.notes || '',
        deletedAt: null,
        isActive: true,
        lastUsedAt: nowIso,
        updatedAt: nowIso,
        revision: deletedExisting.revision + 1
      };
      return {
        worker: restored,
        ops: [
          {
            operationId: newUUID(),
            entity: 'worker',
            entityId: restored.id,
            baseRevision: deletedExisting.revision,
            payload: { worker: restored }
          }
        ]
      };
    }
  }

  const worker: Worker = {
    id: newUUID(),
    fullName,
    birthYear,
    cccd,
    siteId: targetSiteId,
    notes: (input.notes || '').trim(),
    isActive: true,
    lastUsedAt: nowIso,
    createdAt: nowIso,
    updatedAt: nowIso,
    deletedAt: null,
    revision: 1
  };

  return {
    worker,
    ops: [{ operationId: newUUID(), entity: 'worker', entityId: worker.id, baseRevision: 0, payload: { worker } }]
  };
}

export function buildAssignUnassignedWorkerSiteOps(
  dataset: AppDataset,
  worker: Worker,
  toSiteId: string
): SyncPushOperation[] {
  if (worker.deletedAt) throw new DomainValidationError('Không thể gán Site cho nhân công đã xóa.');
  const destSite = dataset.sites.find((s) => s.id === toSiteId && !s.deletedAt && s.isActive);
  if (!destSite) throw new DomainValidationError('Site đích không tồn tại.');
  if ((worker.siteId ?? null) === toSiteId) return [];
  if (worker.siteId) throw new DomainValidationError('Nhân công đã thuộc một Site khác.');

  if (worker.cccd) {
    const dup = dataset.workers.find((w) => w.id !== worker.id && (w.siteId ?? null) === toSiteId && w.cccd === worker.cccd);
    if (dup) {
      throw new DomainValidationError(`Số CCCD ${maskCCCD(worker.cccd)} đã thuộc về nhân công ${dup.fullName} trong Site ${destSite.name}.`);
    }
  }

  const nowIso = new Date().toISOString();
  const updated: Worker = {
    ...worker,
    siteId: toSiteId,
    updatedAt: nowIso,
    revision: worker.revision + 1
  };
  return [
    {
      operationId: newUUID(),
      entity: 'worker',
      entityId: updated.id,
      baseRevision: worker.revision,
      payload: { worker: updated }
    }
  ];
}

export function buildAssignUnassignedEquipmentSiteOps(
  dataset: AppDataset,
  equipment: Equipment,
  toSiteId: string
): SyncPushOperation[] {
  if (equipment.deletedAt) throw new DomainValidationError('Không thể gán Site cho mã máy đã xóa.');
  const destSite = dataset.sites.find((s) => s.id === toSiteId && !s.deletedAt && s.isActive);
  if (!destSite) throw new DomainValidationError('Site đích không tồn tại.');
  if ((equipment.siteId ?? null) === toSiteId) return [];
  if (equipment.siteId) throw new DomainValidationError('Mã máy đã thuộc một Site khác.');

  const canonical = normalizeEquipmentCode(equipment.code);
  const dup = dataset.equipment.find(
    (e) => e.id !== equipment.id && (e.siteId ?? null) === toSiteId && normalizeEquipmentCode(e.code) === canonical
  );
  if (dup) {
    throw new DomainValidationError(`Mã máy ${canonical} đã tồn tại trong Site ${destSite.name}.`);
  }

  const nowIso = new Date().toISOString();
  const updated: Equipment = {
    ...equipment,
    siteId: toSiteId,
    updatedAt: nowIso,
    revision: equipment.revision + 1
  };
  return [
    {
      operationId: newUUID(),
      entity: 'equipment',
      entityId: updated.id,
      baseRevision: equipment.revision,
      payload: { equipment: updated }
    }
  ];
}

export function buildUpdateWorkerOps(
  dataset: AppDataset,
  existing: Worker,
  input: {
    fullName: string;
    birthYearText?: string;
    cccdText?: string;
    identifierText?: string;
    notes: string;
    isActive: boolean;
  }
): { worker: Worker; ops: SyncPushOperation[] } {
  const fullName = normalizeWorkerNameOnSave(input.fullName);
  if (!fullName) throw new DomainValidationError('Họ và tên không được để trống.');

  let birthYear: number | null = null;
  let cccd: string | null = null;
  if (input.birthYearText !== undefined || input.cccdText !== undefined) {
    const parsedYear = parseBirthYear(input.birthYearText ?? '');
    if (!parsedYear.ok) throw new DomainValidationError(parsedYear.error);
    const parsedCccd = parseCCCD(input.cccdText ?? '');
    if (!parsedCccd.ok) throw new DomainValidationError(parsedCccd.error);
    birthYear = parsedYear.value;
    cccd = parsedCccd.value;
  } else {
    const parsed = parseWorkerIdentifier(input.identifierText ?? '');
    if (!parsed.ok) throw new DomainValidationError(parsed.error);
    if (parsed.value.kind === 'birthYear') {
      birthYear = parsed.value.birthYear;
      cccd = null;
    } else if (parsed.value.kind === 'cccd') {
      // Preserve existing birthYear when adding/updating CCCD on an existing worker
      birthYear = existing.birthYear ?? null;
      cccd = parsed.value.cccd;
    }
  }

  if (cccd) {
    const existingSiteId = existing.siteId ?? null;
    const dup = dataset.workers.find(
      (w) => w.id !== existing.id && (w.siteId ?? null) === existingSiteId && w.cccd === cccd
    );
    if (dup) {
      const suffix = dup.deletedAt ? ' (trong danh sách đã xóa của Site này)' : ' trong Site này';
      throw new DomainValidationError(`Số CCCD ${maskCCCD(cccd)} đã thuộc về nhân công ${dup.fullName}${suffix}.`);
    }
  }

  const nowIso = new Date().toISOString();
  const updated: Worker = {
    ...existing,
    fullName,
    birthYear,
    cccd,
    notes: input.notes.trim(),
    isActive: input.isActive,
    updatedAt: nowIso,
    revision: existing.revision + 1
  };

  return {
    worker: updated,
    ops: [
      {
        operationId: newUUID(),
        entity: 'worker',
        entityId: updated.id,
        baseRevision: existing.revision,
        payload: { worker: updated }
      }
    ]
  };
}

export function buildSoftDeleteWorkerOps(dataset: AppDataset, existing: Worker): SyncPushOperation[] {
  const nowIso = new Date().toISOString();
  const ops: SyncPushOperation[] = [];

  // Release any active sessions cleanly without inventing checkout times
  for (const s of dataset.sessions) {
    if (!s.deletedAt && s.workerId === existing.id && s.state === 'active') {
      const nextS: AttendanceSession = {
        ...s,
        state: 'incomplete',
        validationIssue: 'Chưa chốt giờ ra (nhân công đã xóa khỏi danh sách)',
        updatedAt: nowIso,
        revision: s.revision + 1
      };
      ops.push({ operationId: newUUID(), entity: 'session', entityId: s.id, baseRevision: s.revision, payload: { session: nextS } });
      const openAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === s.id && !a.returnedAt);
      if (openAssign) {
        const nextA: EquipmentAssignment = {
          ...openAssign,
          returnedAt: nowIso,
          notes: openAssign.notes || 'Giải phóng khóa máy',
          updatedAt: nowIso,
          revision: openAssign.revision + 1
        };
        ops.push({
          operationId: newUUID(),
          entity: 'equipmentAssignment',
          entityId: openAssign.id,
          baseRevision: openAssign.revision,
          payload: { equipmentAssignment: nextA }
        });
      }
    }
  }

  const updated: Worker = {
    ...existing,
    deletedAt: nowIso,
    isActive: false,
    updatedAt: nowIso,
    revision: existing.revision + 1
  };
  ops.push({ operationId: newUUID(), entity: 'worker', entityId: updated.id, baseRevision: existing.revision, payload: { worker: updated } });
  return ops;
}

export function buildRestoreWorkerOps(existing: Worker): SyncPushOperation[] {
  const nowIso = new Date().toISOString();
  const updated: Worker = {
    ...existing,
    deletedAt: null,
    isActive: true,
    updatedAt: nowIso,
    revision: existing.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'worker', entityId: updated.id, baseRevision: existing.revision, payload: { worker: updated } }];
}

export function buildFindOrCreateEquipmentOps(
  dataset: AppDataset,
  rawCode: string,
  siteId?: string | null
): { equipment: Equipment; ops: SyncPushOperation[]; reused: boolean } {
  const trimmed = rawCode.trim();
  if (trimmed.includes(',') || trimmed.includes(';')) {
    throw new DomainValidationError('Mã máy không được chứa dấu phẩy hoặc chấm phẩy.');
  }
  const canonical = normalizeEquipmentCode(trimmed);
  if (!canonical) throw new DomainValidationError('Mã máy không được để trống.');
  assertOperationalSite(dataset, siteId ?? null);
  const targetSiteId = siteId ?? null;

  // Site-local equipment uniqueness: reuse active or restore deleted record ONLY within the same Site.
  const activeExisting = dataset.equipment.find(
    (e) => !e.deletedAt && (e.siteId ?? null) === targetSiteId && normalizeEquipmentCode(e.code) === canonical
  );
  if (activeExisting) {
    return { equipment: activeExisting, ops: [], reused: true };
  }

  const deletedExisting = dataset.equipment.find(
    (e) => Boolean(e.deletedAt) && (e.siteId ?? null) === targetSiteId && normalizeEquipmentCode(e.code) === canonical
  );
  const nowIso = new Date().toISOString();
  if (deletedExisting) {
    const restored: Equipment = {
      ...deletedExisting,
      code: canonical,
      normalizedCode: canonical,
      siteId: targetSiteId,
      deletedAt: null,
      isActive: true,
      lastUsedAt: nowIso,
      updatedAt: nowIso,
      revision: deletedExisting.revision + 1
    };
    return {
      equipment: restored,
      ops: [{ operationId: newUUID(), entity: 'equipment', entityId: restored.id, baseRevision: deletedExisting.revision, payload: { equipment: restored } }],
      reused: true
    };
  }

  const created: Equipment = {
    id: newUUID(),
    code: canonical,
    normalizedCode: canonical,
    siteId: targetSiteId,
    notes: '',
    isActive: true,
    lastUsedAt: nowIso,
    createdAt: nowIso,
    updatedAt: nowIso,
    deletedAt: null,
    revision: 1
  };
  return {
    equipment: created,
    ops: [{ operationId: newUUID(), entity: 'equipment', entityId: created.id, baseRevision: 0, payload: { equipment: created } }],
    reused: false
  };
}

export function buildSoftDeleteEquipmentOps(dataset: AppDataset, eq: Equipment): SyncPushOperation[] {
  const holderSession = activeSessionForEquipment(dataset, eq.id);
  if (holderSession) {
    const holder = dataset.workers.find((w) => w.id === holderSession.workerId);
    throw new DomainValidationError(
      `Mã máy ${eq.code} đang được ${holder ? workerDisplayName(holder) : 'nhân công khác'} sử dụng.`
    );
  }
  const nowIso = new Date().toISOString();
  const updated: Equipment = { ...eq, deletedAt: nowIso, isActive: false, updatedAt: nowIso, revision: eq.revision + 1 };
  return [{ operationId: newUUID(), entity: 'equipment', entityId: eq.id, baseRevision: eq.revision, payload: { equipment: updated } }];
}

export function buildRestoreEquipmentOps(dataset: AppDataset, eq: Equipment): SyncPushOperation[] {
  const canonical = normalizeEquipmentCode(eq.code);
  const eqSite = eq.siteId ?? null;
  const conflict = dataset.equipment.find(
    (e) => e.id !== eq.id && !e.deletedAt && (e.siteId ?? null) === eqSite && normalizeEquipmentCode(e.code) === canonical
  );
  if (conflict) {
    throw new DomainValidationError(`Mã máy ${canonical} đã tồn tại trong danh sách đang hoạt động của Site này.`);
  }
  const nowIso = new Date().toISOString();
  const updated: Equipment = {
    ...eq,
    code: canonical,
    normalizedCode: canonical,
    deletedAt: null,
    isActive: true,
    updatedAt: nowIso,
    revision: eq.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'equipment', entityId: eq.id, baseRevision: eq.revision, payload: { equipment: updated } }];
}

export interface SiteUsageStats {
  activeWorkersCount: number;
  activeEquipmentCount: number;
  activeSessionsCount: number;
  activeCustodyCount: number;
  totalHistoricalReferences: number;
  otherActiveSitesCount: number;
  hasActiveBlockers: boolean;
  isGenuinelyEmpty: boolean;
  canArchive: boolean;
  canDeleteEmpty: boolean;
}

export function assertOperationalSite(dataset: AppDataset, siteId: string | null | undefined): void {
  if (dataset.sites.length === 0) return;
  const effectiveId = siteId || canonicalLegacyDefaultSiteId(dataset);
  if (!effectiveId) return;
  const site = dataset.sites.find((s) => s.id === effectiveId && !s.deletedAt);
  if (!site) {
    throw new DomainValidationError('Site đã chọn không tồn tại hoặc đã bị xóa.');
  }
  if (!site.isActive) {
    throw new DomainValidationError(
      `Site "${site.name}" đã được lưu trữ. Vui lòng khôi phục Site trước khi chấm công hoặc thêm mới.`
    );
  }
}

export function getSiteUsageStats(dataset: AppDataset, siteId: string): SiteUsageStats {
  const isLegacyDefault = canonicalLegacyDefaultSiteId(dataset) === siteId;

  const activeWorkersCount = dataset.workers.filter(
    (w) => !w.deletedAt && w.isActive && (w.siteId === siteId || (isLegacyDefault && !w.siteId))
  ).length;
  const activeEquipmentCount = dataset.equipment.filter(
    (e) => !e.deletedAt && e.isActive && (e.siteId === siteId || (isLegacyDefault && !e.siteId))
  ).length;

  const allWorkerIds = new Set(
    dataset.workers.filter((w) => w.siteId === siteId || (isLegacyDefault && !w.siteId)).map((w) => w.id)
  );
  const allEquipmentIds = new Set(
    dataset.equipment.filter((e) => e.siteId === siteId || (isLegacyDefault && !e.siteId)).map((e) => e.id)
  );
  const allSessionIds = new Set(
    dataset.sessions.filter((s) => s.siteId === siteId || (isLegacyDefault && !s.siteId)).map((s) => s.id)
  );
  const allAssignments = dataset.equipmentAssignments.filter(
    (a) =>
      (a.sessionId && allSessionIds.has(a.sessionId)) ||
      allEquipmentIds.has(a.equipmentId) ||
      a.siteId === siteId ||
      (isLegacyDefault && !a.siteId && allWorkerIds.has(a.workerId))
  );
  const allPaymentsCount = dataset.payments.filter((p) => allWorkerIds.has(p.workerId)).length;

  const activeSessionsCount = dataset.sessions.filter(
    (s) => !s.deletedAt && s.state === 'active' && (s.siteId === siteId || (isLegacyDefault && !s.siteId))
  ).length;
  const activeCustodyCount = allAssignments.filter((a) => !a.deletedAt && !a.returnedAt).length;
  const otherActiveSitesCount = dataset.sites.filter((s) => !s.deletedAt && s.isActive && s.id !== siteId).length;
  const totalHistoricalReferences =
    allWorkerIds.size + allEquipmentIds.size + allSessionIds.size + allAssignments.length + allPaymentsCount;

  const hasActiveBlockers = activeSessionsCount > 0 || activeCustodyCount > 0;
  const isGenuinelyEmpty = totalHistoricalReferences === 0 && !hasActiveBlockers;

  return {
    activeWorkersCount,
    activeEquipmentCount,
    activeSessionsCount,
    activeCustodyCount,
    totalHistoricalReferences,
    otherActiveSitesCount,
    hasActiveBlockers,
    isGenuinelyEmpty,
    canArchive: !hasActiveBlockers && otherActiveSitesCount > 0,
    canDeleteEmpty: isGenuinelyEmpty && otherActiveSitesCount > 0
  };
}

export function buildCreateSiteOps(dataset: AppDataset, rawName: string): { site: WorkSite; ops: SyncPushOperation[] } {
  const name = rawName.trim();
  if (!name) throw new DomainValidationError('Tên Site không được để trống.');
  if (name.includes(',') || name.includes(';')) {
    throw new DomainValidationError('Tên Site không được chứa dấu phẩy hoặc chấm phẩy.');
  }
  const normalizedName = foldVietnamese(name);
  const existing = dataset.sites.find((s) => !s.deletedAt && s.normalizedName === normalizedName);
  if (existing) {
    if (!existing.isActive) {
      throw new DomainValidationError(
        `Site "${existing.name}" đang được lưu trữ. Vui lòng khôi phục trong Quản lý Site.`
      );
    }
    return { site: existing, ops: [] };
  }

  const nowIso = new Date().toISOString();
  const created: WorkSite = {
    id: newUUID(),
    name,
    normalizedName,
    isActive: true,
    lastUsedAt: nowIso,
    createdAt: nowIso,
    updatedAt: nowIso,
    deletedAt: null,
    revision: 1
  };
  return {
    site: created,
    ops: [{ operationId: newUUID(), entity: 'workSite', entityId: created.id, baseRevision: 0, payload: { workSite: created } }]
  };
}

export function buildRenameSiteOps(
  dataset: AppDataset,
  site: WorkSite,
  rawNewName: string
): { site: WorkSite; ops: SyncPushOperation[] } {
  if (site.deletedAt) throw new DomainValidationError('Không thể đổi tên Site đã bị xóa.');
  const name = rawNewName.trim();
  if (!name) throw new DomainValidationError('Tên Site không được để trống.');
  if (name.includes(',') || name.includes(';')) {
    throw new DomainValidationError('Tên Site không được chứa dấu phẩy hoặc chấm phẩy.');
  }
  const normalizedName = foldVietnamese(name);
  if (!normalizedName) throw new DomainValidationError('Tên Site không được để trống.');
  const dup = dataset.sites.find((s) => !s.deletedAt && s.id !== site.id && s.normalizedName === normalizedName);
  if (dup) {
    throw new DomainValidationError(`Tên Site "${name}" đã tồn tại.`);
  }
  if (site.name === name && site.normalizedName === normalizedName) {
    return { site, ops: [] };
  }
  const nowIso = new Date().toISOString();
  const isLegacy = site.isLegacyDefault === true || canonicalLegacyDefaultSiteId(dataset) === site.id;
  const updated: WorkSite = {
    ...site,
    name,
    normalizedName,
    ...(isLegacy ? { isLegacyDefault: true } : {}),
    updatedAt: nowIso,
    revision: site.revision + 1
  };
  return {
    site: updated,
    ops: [{ operationId: newUUID(), entity: 'workSite', entityId: updated.id, baseRevision: site.revision, payload: { workSite: updated } }]
  };
}

export function buildArchiveSiteOps(dataset: AppDataset, site: WorkSite): SyncPushOperation[] {
  if (site.deletedAt) throw new DomainValidationError('Site đã bị xóa.');
  if (!site.isActive) return [];
  const stats = getSiteUsageStats(dataset, site.id);
  if (stats.hasActiveBlockers) {
    throw new DomainValidationError(
      `Không thể lưu trữ Site "${site.name}" khi còn ${stats.activeSessionsCount} phiên đang làm hoặc ${stats.activeCustodyCount} máy đang giao. Vui lòng chốt ca và thu hồi máy trước.`
    );
  }
  if (stats.otherActiveSitesCount === 0) {
    throw new DomainValidationError('Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.');
  }
  const nowIso = new Date().toISOString();
  const isLegacy = site.isLegacyDefault === true || canonicalLegacyDefaultSiteId(dataset) === site.id;
  const updated: WorkSite = {
    ...site,
    isActive: false,
    ...(isLegacy ? { isLegacyDefault: true } : {}),
    updatedAt: nowIso,
    revision: site.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'workSite', entityId: updated.id, baseRevision: site.revision, payload: { workSite: updated } }];
}

export function buildRestoreSiteOps(dataset: AppDataset, site: WorkSite): SyncPushOperation[] {
  if (site.deletedAt) throw new DomainValidationError('Site đã bị xóa vĩnh viễn nên không thể khôi phục.');
  if (site.isActive) return [];
  const dup = dataset.sites.find((s) => !s.deletedAt && s.id !== site.id && s.normalizedName === site.normalizedName);
  if (dup) throw new DomainValidationError(`Đã có Site khác trùng tên "${site.name}".`);
  const nowIso = new Date().toISOString();
  const isLegacy = site.isLegacyDefault === true || canonicalLegacyDefaultSiteId(dataset) === site.id;
  const updated: WorkSite = {
    ...site,
    isActive: true,
    ...(isLegacy ? { isLegacyDefault: true } : {}),
    explicitRestore: true,
    updatedAt: nowIso,
    revision: site.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'workSite', entityId: updated.id, baseRevision: site.revision, payload: { workSite: updated } }];
}

export function buildDeleteEmptySiteOps(dataset: AppDataset, site: WorkSite): SyncPushOperation[] {
  if (site.deletedAt) return [];
  const stats = getSiteUsageStats(dataset, site.id);
  if (stats.hasActiveBlockers) {
    throw new DomainValidationError(`Không thể xóa Site "${site.name}" khi còn phiên đang làm hoặc máy đang giao.`);
  }
  if (!stats.isGenuinelyEmpty) {
    throw new DomainValidationError(
      `Site "${site.name}" đã có dữ liệu lịch sử nên không thể xóa. Hãy dùng Lưu trữ để bảo toàn dữ liệu.`
    );
  }
  if (site.isActive && stats.otherActiveSitesCount === 0) {
    throw new DomainValidationError('Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.');
  }
  const nowIso = new Date().toISOString();
  const updated: WorkSite = {
    ...site,
    isActive: false,
    deletedAt: nowIso,
    updatedAt: nowIso,
    revision: site.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'workSite', entityId: updated.id, baseRevision: site.revision, payload: { workSite: updated } }];
}

function validateNoWorkerTimeOverlap(
  dataset: AppDataset,
  workerId: string,
  workDate: string,
  startMinute: number,
  endMinute: number | null,
  excludingSessionId?: string
) {
  const sameDay = dataset.sessions.filter((s) => !s.deletedAt && s.workerId === workerId && s.workDate === workDate && s.id !== excludingSessionId);
  for (const s of sameDay) {
    if (s.startMinute == null) continue;
    // Match backend sync.mjs & Swift SessionTextParser.findOverlap: incomplete sessions lacking an end time
    // must NOT be treated as running until midnight (1440), otherwise active+incomplete workers cannot check out.
    if (s.state !== 'completed' && s.state !== 'active') continue;
    const sEnd = s.state === 'active' ? 1440 : s.endMinute;
    if (sEnd == null || sEnd <= s.startMinute) continue;
    const newEnd = endMinute ?? 1440;
    if (startMinute < sEnd && newEnd > s.startMinute) {
      throw new DomainValidationError(
        `Khoảng giờ bị trùng với phiên ${formatClockColon(s.startMinute)}–${s.state === 'active' ? 'Đang làm' : formatClockColon(sEnd)}.`
      );
    }
  }
}

export function buildUpdateSiteShiftConfigOps(
  _dataset: AppDataset,
  site: WorkSite,
  shiftConfig: SiteShiftConfig
): SyncPushOperation[] {
  const err = validateSiteShiftConfig(shiftConfig);
  if (err) {
    throw new DomainValidationError(err);
  }
  const nowIso = new Date().toISOString();
  const updated: WorkSite = {
    ...site,
    shiftConfig: {
      morning: { ...shiftConfig.morning },
      afternoon: { ...shiftConfig.afternoon },
      evening: { ...shiftConfig.evening }
    },
    updatedAt: nowIso,
    revision: site.revision + 1
  };
  return [
    {
      operationId: newUUID(),
      entity: 'workSite',
      entityId: site.id,
      baseRevision: site.revision,
      payload: { workSite: updated }
    }
  ];
}

export function buildRecordSessionOps(
  dataset: AppDataset,
  input: {
    workerId: string;
    workDate: string;
    startMinute: number;
    endMinute: number | null; // null => active
    equipmentId: string | null;
    siteId: string | null;
    shift?: WorkShiftId | null;
    shiftWindowOverride?: { startMinute: number; endMinute: number } | null;
    allowLegacyUnclassified?: boolean;
    notes?: string;
    transferOccupiedEquipment?: boolean;
    allowFutureStartToday?: boolean;
    now?: Date;
  }
): SyncPushOperation[] {
  const worker = dataset.workers.find((w) => w.id === input.workerId && !w.deletedAt);
  const effectiveSiteId = input.siteId ?? worker?.siteId ?? null;
  assertOperationalSite(dataset, effectiveSiteId);

  let resolvedShift: WorkShiftId | null = null;
  let shiftWindowStartMinute: number | null = null;
  let shiftWindowEndMinute: number | null = null;
  if (input.shift != null) {
    if (!isValidWorkShiftId(input.shift)) {
      throw new DomainValidationError('Ca làm việc không hợp lệ.');
    }
    resolvedShift = input.shift;
    const siteObj = effectiveSiteId ? dataset.sites.find((s) => s.id === effectiveSiteId && !s.deletedAt) : null;
    const shiftRange = input.shiftWindowOverride ?? resolveSiteShiftConfig(siteObj)[resolvedShift];
    const boundErr = validateShiftBounds(input.startMinute, input.endMinute, resolvedShift, shiftRange, true);
    if (boundErr) {
      throw new DomainValidationError(boundErr);
    }
    shiftWindowStartMinute = shiftRange.startMinute;
    shiftWindowEndMinute = shiftRange.endMinute;
  } else if (!input.allowLegacyUnclassified) {
    throw new DomainValidationError('Chấm công mới phải thuộc một trong ba ca cố định (Ca sáng, Ca chiều, Ca tối).');
  }

  const now = input.now ?? new Date();
  const today = todayVN(now);
  if (input.workDate > today) {
    throw new DomainValidationError('Không thể chấm công cho ngày trong tương lai.');
  }

  const isToday = input.workDate === today;
  const nowMin = nowMinuteOfDayVN(now);

  if (input.startMinute < 0 || input.startMinute > 1439) {
    throw new DomainValidationError('Giờ vào không hợp lệ.');
  }

  const isScheduledFuture =
    isToday && input.endMinute !== null && input.endMinute > nowMin;
  const isActive = input.endMinute === null || isScheduledFuture;
  const isSameDayFutureStart = isToday && input.startMinute > nowMin;
  if (input.endMinute === null && !isToday) {
    throw new DomainValidationError('Phiên ngày quá khứ cần có giờ ra cụ thể.');
  }
  if (input.endMinute !== null) {
    if (input.endMinute <= input.startMinute) {
      throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
    }
    if (input.endMinute > 23 * 60 + 55) {
      throw new DomainValidationError('Giờ ra muộn nhất là 23h55 trong ngày.');
    }
  }
  if (isSameDayFutureStart) {
    if (input.endMinute !== null && !isScheduledFuture) {
      throw new DomainValidationError(
        `Chưa đến giờ vào ca (${formatClockColon(input.startMinute)}). Không thể ra ca trước giờ vào.`
      );
    }
    if (!input.allowFutureStartToday) {
      throw new DomainValidationError(
        `Giờ vào không được lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`,
        'future_start_today',
        { startMinute: input.startMinute, nowMinute: nowMin }
      );
    }
  }
  if (isActive && !input.equipmentId) {
    throw new DomainValidationError('Vui lòng chọn mã máy trước khi bắt đầu phiên đang làm.');
  }

  validateNoWorkerTimeOverlap(dataset, input.workerId, input.workDate, input.startMinute, input.endMinute);

  const nowIso = now.toISOString();
  const ops: SyncPushOperation[] = [];

  if (isActive) {
    // Handle existing active session for this worker
    const existingActive = activeSessionForWorker(dataset, input.workerId);
    if (existingActive) {
      if (existingActive.workDate === input.workDate) {
        const w = dataset.workers.find((x) => x.id === input.workerId);
        throw new DomainValidationError(`${w ? w.fullName : 'Nhân công'} đang có phiên làm việc chưa kết thúc.`);
      }
      // Transition stale previous-day active session to .incomplete (no fabricated end time!)
      const staleUpdated: AttendanceSession = {
        ...existingActive,
        state: 'incomplete',
        validationIssue: 'Chưa chốt giờ ra từ ngày trước',
        updatedAt: nowIso,
        revision: existingActive.revision + 1
      };
      ops.push({
        operationId: newUUID(),
        entity: 'session',
        entityId: staleUpdated.id,
        baseRevision: existingActive.revision,
        payload: { session: staleUpdated }
      });
      const staleAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === existingActive.id && !a.returnedAt);
      if (staleAssign) {
        const returnedStale: EquipmentAssignment = {
          ...staleAssign,
          returnedAt: nowIso,
          releaseReason: 'auto_day_rollover',
          notes: 'Tự động giải phóng khóa máy qua ngày (chưa chốt giờ ra)',
          updatedAt: nowIso,
          revision: staleAssign.revision + 1
        };
        ops.push({
          operationId: newUUID(),
          entity: 'equipmentAssignment',
          entityId: returnedStale.id,
          baseRevision: staleAssign.revision,
          payload: { equipmentAssignment: returnedStale }
        });
      }
    }

    // Check active physical custody of equipment
    if (input.equipmentId) {
      const eqHolder = activeSessionForEquipment(dataset, input.equipmentId, existingActive?.id);
      if (eqHolder) {
        const eq = dataset.equipment.find((e) => e.id === input.equipmentId);
        const holder = dataset.workers.find((w) => w.id === eqHolder.workerId);
        if (!input.transferOccupiedEquipment) {
          throw new DomainValidationError(
            `Mã máy ${eq?.code || ''} đang được ${holder ? workerDisplayName(holder) : 'nhân công khác'} sử dụng.`,
            'equipment_occupied',
            { equipmentCode: eq?.code || '', holderName: holder ? workerDisplayName(holder) : 'Nhân công khác' }
          );
        }
        // Explicit transfer: detach equipment from holder without fabricating checkout time!
        const detachedSession: AttendanceSession = {
          ...eqHolder,
          equipmentId: null,
          notes: [eqHolder.notes, `Đã chuyển máy ${eq?.code || ''}`].filter(Boolean).join(' · '),
          updatedAt: nowIso,
          revision: eqHolder.revision + 1
        };
        ops.push({
          operationId: newUUID(),
          entity: 'session',
          entityId: detachedSession.id,
          baseRevision: eqHolder.revision,
          payload: { session: detachedSession }
        });
        const holderAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === eqHolder.id && !a.returnedAt);
        if (holderAssign) {
          const returnedHolder: EquipmentAssignment = {
            ...holderAssign,
            returnedAt: nowIso,
            releaseReason: 'equipment_transfer',
            notes: 'Chuyển máy sang nhân công khác',
            updatedAt: nowIso,
            revision: holderAssign.revision + 1
          };
          ops.push({
            operationId: newUUID(),
            entity: 'equipmentAssignment',
            entityId: returnedHolder.id,
            baseRevision: holderAssign.revision,
            payload: { equipmentAssignment: returnedHolder }
          });
        }
      }
    }
  }

  const sessionId = newUUID();
  const session: AttendanceSession = {
    id: sessionId,
    workerId: input.workerId,
    workDate: input.workDate,
    startMinute: input.startMinute,
    endMinute: isActive ? null : input.endMinute,
    state: isActive ? 'active' : 'completed',
    ...(resolvedShift
      ? {
          shift: resolvedShift,
          shiftDate: input.workDate,
          shiftWindowStartMinute,
          shiftWindowEndMinute
        }
      : {}),
    equipmentId: input.equipmentId,
    siteId: input.siteId,
    notes: (input.notes || '').trim(),
    source: 'server',
    ...(input.workDate === today && isActive && input.allowFutureStartToday ? { allowFutureStartToday: true } : {}),
    ...(isScheduledFuture
      ? { scheduledEndMinute: input.endMinute!, scheduledCheckoutAt: nowIso }
      : {}),
    createdAt: nowIso,
    updatedAt: nowIso,
    deletedAt: null,
    revision: 1
  };
  ops.push({ operationId: newUUID(), entity: 'session', entityId: sessionId, baseRevision: 0, payload: { session } });

  if (input.equipmentId) {
    const assignment: EquipmentAssignment = {
      id: newUUID(),
      equipmentId: input.equipmentId,
      workerId: input.workerId,
      workDate: input.workDate,
      sessionId,
      assignedAt: nowIso,
      returnedAt: isActive ? null : nowIso,
      siteId: input.siteId,
      notes: '',
      updatedAt: nowIso,
      deletedAt: null,
      revision: 1
    };
    ops.push({
      operationId: newUUID(),
      entity: 'equipmentAssignment',
      entityId: assignment.id,
      baseRevision: 0,
      payload: { equipmentAssignment: assignment }
    });
  }

  return ops;
}

export function isScheduledCheckoutTarget(
  workDate: string,
  targetEndMinute: number,
  now: Date = new Date()
): boolean {
  const today = todayVN(now);
  const nowMin = nowMinuteOfDayVN(now);
  return workDate === today && targetEndMinute > nowMin;
}

export function buildCancelScheduledCheckoutOps(
  session: AttendanceSession,
  now: Date = new Date()
): SyncPushOperation[] {
  if (session.state !== 'active') {
    throw new DomainValidationError('Phiên này không ở trạng thái đang làm.');
  }
  if (
    isValidWorkShiftId(session.shift) &&
    typeof session.shiftWindowStartMinute === 'number' &&
    typeof session.shiftWindowEndMinute === 'number'
  ) {
    throw new DomainValidationError('Phiên ca cố định đang làm phải giữ giờ kết thúc dự kiến (không thể hủy sang không giới hạn).');
  }
  if (session.scheduledEndMinute == null) {
    return [];
  }
  const nowIso = now.toISOString();
  const updatedSession: AttendanceSession = {
    ...session,
    scheduledEndMinute: null,
    scheduledCheckoutAt: null,
    updatedAt: nowIso,
    revision: session.revision + 1
  };
  return [
    {
      operationId: newUUID(),
      entity: 'session',
      entityId: session.id,
      baseRevision: session.revision,
      payload: { session: updatedSession }
    }
  ];
}

export function buildCheckoutSessionOps(
  dataset: AppDataset,
  session: AttendanceSession,
  endMinute: number,
  now: Date = new Date()
): SyncPushOperation[] {
  if (session.state !== 'active' || session.startMinute == null) {
    throw new DomainValidationError('Phiên này không ở trạng thái đang làm.');
  }
  const today = todayVN(now);
  const nowMin = nowMinuteOfDayVN(now);
  if (session.workDate > today) {
    throw new DomainValidationError(
      `Chưa đến giờ vào ca (${formatClockColon(session.startMinute)}). Không thể ra ca trước giờ vào.`
    );
  }
  if (endMinute <= session.startMinute) {
    throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
  }
  if (endMinute > 23 * 60 + 55) {
    throw new DomainValidationError('Giờ ra muộn nhất là 23h55 trong ngày.');
  }
  if (
    isValidWorkShiftId(session.shift) &&
    typeof session.shiftWindowStartMinute === 'number' &&
    typeof session.shiftWindowEndMinute === 'number'
  ) {
    const boundErr = validateShiftBounds(
      session.startMinute,
      endMinute,
      session.shift,
      { startMinute: session.shiftWindowStartMinute, endMinute: session.shiftWindowEndMinute },
      true
    );
    if (boundErr) {
      throw new DomainValidationError(boundErr);
    }
  }
  validateNoWorkerTimeOverlap(dataset, session.workerId, session.workDate, session.startMinute, endMinute, session.id);

  const nowIso = now.toISOString();
  // Future same-day checkout (`endMinute > nowMin` on today): save durable Scheduled Checkout,
  // keep session `.active` and equipment custody occupied until `endMinute` arrives!
  // Permitted even when `nowMin < session.startMinute` (scheduling future end on an authorized future shift).
  if (session.workDate === today && endMinute > nowMin) {
    const scheduledSession: AttendanceSession = {
      ...session,
      endMinute: null,
      state: 'active',
      scheduledEndMinute: endMinute,
      scheduledCheckoutAt: nowIso,
      validationIssue: null,
      updatedAt: nowIso,
      revision: session.revision + 1
    };
    return [
      {
        operationId: newUUID(),
        entity: 'session',
        entityId: session.id,
        baseRevision: session.revision,
        payload: { session: scheduledSession }
      }
    ];
  }

  // Immediate completion BEFORE recorded start time remains strictly prohibited!
  if (session.workDate === today && nowMin < session.startMinute) {
    throw new DomainValidationError(
      `Chưa đến giờ vào ca (${formatClockColon(session.startMinute)}). Không thể ra ca trước giờ vào.`
    );
  }

  // Immediate checkout (`endMinute <= nowMin` or historical date): complete & release equipment immediately!
  const updatedSession: AttendanceSession = {
    ...session,
    endMinute,
    state: 'completed',
    scheduledEndMinute: null,
    scheduledCheckoutAt: null,
    validationIssue: null,
    updatedAt: nowIso,
    revision: session.revision + 1
  };
  const ops: SyncPushOperation[] = [
    { operationId: newUUID(), entity: 'session', entityId: session.id, baseRevision: session.revision, payload: { session: updatedSession } }
  ];

  // Immediately release physical equipment custody (returnedAt = nowIso)
  const openAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === session.id && !a.returnedAt);
  if (openAssign) {
    const updatedAssign: EquipmentAssignment = {
      ...openAssign,
      returnedAt: nowIso,
      updatedAt: nowIso,
      revision: openAssign.revision + 1
    };
    ops.push({
      operationId: newUUID(),
      entity: 'equipmentAssignment',
      entityId: openAssign.id,
      baseRevision: openAssign.revision,
      payload: { equipmentAssignment: updatedAssign }
    });
  }

  return ops;
}

export function buildUpdateSessionOps(
  dataset: AppDataset,
  session: AttendanceSession,
  input: {
    startMinute: number;
    endMinute: number | null;
    equipmentId: string | null;
    siteId: string | null;
    notes: string;
    shift?: WorkShiftId | null;
    allowFutureStartToday?: boolean;
    now?: Date;
  }
): SyncPushOperation[] {
  const now = input.now ?? new Date();
  const today = todayVN(now);
  const isToday = session.workDate === today;
  const nowMin = nowMinuteOfDayVN(now);

  // Authoritative fixed-shift boundary protection on updates (v2.12.1):
  // - Existing shift-bound sessions retain their original shift & snapshotted bounds (unless switching to another valid shift)
  //   and cannot cancel their concrete end/scheduled end while remaining active.
  // - Legacy unclassified or windowless classified sessions remain editable without retroactive shift clamping.
  const existingHasBounds =
    isValidWorkShiftId(session.shift) &&
    typeof session.shiftWindowStartMinute === 'number' &&
    typeof session.shiftWindowEndMinute === 'number';
  if (existingHasBounds && input.shift === null) {
    throw new DomainValidationError('Không thể bỏ ca làm việc của phiên ca cố định.');
  }
  const targetShift: WorkShiftId | null =
    input.shift !== undefined
      ? (isValidWorkShiftId(input.shift) ? input.shift : null)
      : (isValidWorkShiftId(session.shift) ? session.shift : null);
  let targetWinStart = session.shiftWindowStartMinute ?? null;
  let targetWinEnd = session.shiftWindowEndMinute ?? null;
  if (targetShift !== null) {
    const switchingShift = targetShift !== session.shift;
    if (switchingShift) {
      const siteObj = (input.siteId ?? session.siteId)
        ? dataset.sites.find((s) => s.id === (input.siteId ?? session.siteId) && !s.deletedAt)
        : null;
      const win = resolveSiteShiftConfig(siteObj)[targetShift];
      const boundErr = validateShiftBounds(input.startMinute, input.endMinute, targetShift, win, true);
      if (boundErr) throw new DomainValidationError(boundErr);
      targetWinStart = win.startMinute;
      targetWinEnd = win.endMinute;
    } else if (existingHasBounds) {
      const boundErr = validateShiftBounds(
        input.startMinute,
        input.endMinute,
        targetShift,
        { startMinute: session.shiftWindowStartMinute!, endMinute: session.shiftWindowEndMinute! },
        true
      );
      if (boundErr) throw new DomainValidationError(boundErr);
    }
  }

  const isScheduledFuture =
    isToday && input.endMinute !== null && input.endMinute > nowMin;
  const isActive = input.endMinute === null || isScheduledFuture;

  if (isActive) {
    const worker = dataset.workers.find((w) => w.id === session.workerId);
    assertOperationalSite(dataset, input.siteId ?? session.siteId ?? worker?.siteId ?? null);
  }

  const startUnchanged = session.startMinute === input.startMinute;
  const isSameDayFutureStart = isToday && input.startMinute > nowMin;
  if (input.endMinute === null && !isToday) {
    throw new DomainValidationError('Không thể đặt trạng thái Đang làm cho ngày trước hôm nay. Hãy nhập giờ ra để hoàn tất phiên ngày cũ.');
  }
  if (input.endMinute !== null) {
    if (input.endMinute <= input.startMinute) {
      throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
    }
    if (input.endMinute > 23 * 60 + 55) {
      throw new DomainValidationError('Giờ ra muộn nhất là 23h55 trong ngày.');
    }
    if (isScheduledFuture && session.state === 'completed') {
      throw new DomainValidationError('Không thể ghi nhận giờ ra tương lai trên phiên đã hoàn tất.');
    }
  }
  if (isSameDayFutureStart) {
    if (input.endMinute !== null && !isScheduledFuture) {
      throw new DomainValidationError(
        `Chưa đến giờ vào ca (${formatClockColon(input.startMinute)}). Không thể ra ca trước giờ vào.`
      );
    }
    if (!startUnchanged && !input.allowFutureStartToday) {
      throw new DomainValidationError(
        `Giờ vào không được lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`,
        'future_start_today',
        { startMinute: input.startMinute, nowMinute: nowMin }
      );
    }
  }
  validateNoWorkerTimeOverlap(dataset, session.workerId, session.workDate, input.startMinute, input.endMinute, session.id);

  if (isActive) {
    const otherActive = activeSessionForWorker(dataset, session.workerId, session.id);
    if (otherActive) {
      throw new DomainValidationError('Nhân công đã có một phiên đang làm khác.');
    }
    if (input.equipmentId) {
      const holder = activeSessionForEquipment(dataset, input.equipmentId, session.id);
      if (holder) {
        const eq = dataset.equipment.find((e) => e.id === input.equipmentId);
        const hw = dataset.workers.find((w) => w.id === holder.workerId);
        throw new DomainValidationError(`Mã máy ${eq?.code || ''} đang được ${hw ? workerDisplayName(hw) : 'nhân công khác'} sử dụng.`);
      }
    }
  }

  const nowIso = now.toISOString();
  const updatedSession: AttendanceSession = {
    ...session,
    startMinute: input.startMinute,
    endMinute: isActive ? null : input.endMinute,
    state: isActive ? 'active' : 'completed',
    shift: targetShift,
    shiftWindowStartMinute: targetWinStart,
    shiftWindowEndMinute: targetWinEnd,
    scheduledEndMinute: isScheduledFuture ? input.endMinute! : null,
    scheduledCheckoutAt: isScheduledFuture ? nowIso : null,
    validationIssue: null,
    equipmentId: input.equipmentId,
    siteId: input.siteId,
    notes: input.notes.trim(),
    ...(session.workDate === today && isActive && (input.allowFutureStartToday || (isSameDayFutureStart && startUnchanged))
      ? { allowFutureStartToday: true }
      : {}),
    updatedAt: nowIso,
    revision: session.revision + 1
  };

  const ops: SyncPushOperation[] = [
    { operationId: newUUID(), entity: 'session', entityId: session.id, baseRevision: session.revision, payload: { session: updatedSession } }
  ];

  // Keep EquipmentAssignment consistent in place
  const linkedAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === session.id);
  if (input.equipmentId) {
    if (linkedAssign) {
      const updatedAssign: EquipmentAssignment = {
        ...linkedAssign,
        equipmentId: input.equipmentId,
        siteId: input.siteId,
        returnedAt: isActive ? null : (linkedAssign.returnedAt || nowIso),
        updatedAt: nowIso,
        revision: linkedAssign.revision + 1
      };
      ops.push({
        operationId: newUUID(),
        entity: 'equipmentAssignment',
        entityId: linkedAssign.id,
        baseRevision: linkedAssign.revision,
        payload: { equipmentAssignment: updatedAssign }
      });
    } else {
      const newAssign: EquipmentAssignment = {
        id: newUUID(),
        equipmentId: input.equipmentId,
        workerId: session.workerId,
        workDate: session.workDate,
        sessionId: session.id,
        assignedAt: nowIso,
        returnedAt: isActive ? null : nowIso,
        siteId: input.siteId,
        notes: '',
        updatedAt: nowIso,
        deletedAt: null,
        revision: 1
      };
      ops.push({
        operationId: newUUID(),
        entity: 'equipmentAssignment',
        entityId: newAssign.id,
        baseRevision: 0,
        payload: { equipmentAssignment: newAssign }
      });
    }
  } else if (linkedAssign) {
    const closedAssign: EquipmentAssignment = {
      ...linkedAssign,
      returnedAt: linkedAssign.returnedAt || nowIso,
      deletedAt: nowIso,
      updatedAt: nowIso,
      revision: linkedAssign.revision + 1
    };
    ops.push({
      operationId: newUUID(),
      entity: 'equipmentAssignment',
      entityId: linkedAssign.id,
      baseRevision: linkedAssign.revision,
      payload: { equipmentAssignment: closedAssign }
    });
  }

  return ops;
}

export function buildDeleteSessionOps(dataset: AppDataset, session: AttendanceSession): SyncPushOperation[] {
  const nowIso = new Date().toISOString();
  const ops: SyncPushOperation[] = [];
  // ALWAYS soft-delete parent session BEFORE its linked equipmentAssignment so parent-session
  // custody coherence validation on the server sees the deleted parent first.
  const deletedSession: AttendanceSession = {
    ...session,
    deletedAt: nowIso,
    updatedAt: nowIso,
    revision: session.revision + 1
  };
  ops.push({
    operationId: newUUID(),
    entity: 'session',
    entityId: session.id,
    baseRevision: session.revision,
    payload: { session: deletedSession }
  });
  const linkedAssign = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === session.id);
  if (linkedAssign) {
    const deletedAssign: EquipmentAssignment = {
      ...linkedAssign,
      returnedAt: linkedAssign.returnedAt || nowIso,
      deletedAt: nowIso,
      updatedAt: nowIso,
      revision: linkedAssign.revision + 1
    };
    ops.push({
      operationId: newUUID(),
      entity: 'equipmentAssignment',
      entityId: linkedAssign.id,
      baseRevision: linkedAssign.revision,
      payload: { equipmentAssignment: deletedAssign }
    });
  }
  return ops;
}

export function buildQuickTextSaveOps(
  dataset: AppDataset,
  input: {
    workerId: string;
    workDate: string;
    text: string;
    defaultEquipmentId: string | null;
    defaultSiteId: string | null;
    expectedBaselineRevisions: Record<string, number>;
    allowFutureStartToday?: boolean;
    now?: Date;
  }
): SyncPushOperation[] {
  const previous = dataset.sessions
    .filter((s) => !s.deletedAt && s.workerId === input.workerId && s.workDate === input.workDate)
    .sort((a, b) => (a.startMinute ?? 9999) - (b.startMinute ?? 9999));

  // Build 17 stale quick-text protection
  const currentRevMap: Record<string, number> = {};
  for (const s of previous) currentRevMap[s.id] = s.revision;
  const expectedKeys = Object.keys(input.expectedBaselineRevisions).sort();
  const currentKeys = Object.keys(currentRevMap).sort();
  const sameBaseline =
    expectedKeys.length === currentKeys.length &&
    expectedKeys.every((k, i) => k === currentKeys[i] && input.expectedBaselineRevisions[k] === currentRevMap[k]);
  if (!sameBaseline) {
    throw new DomainValidationError(
      'Dữ liệu chấm công ngày này đã thay đổi sau khi mở Nhập nhanh (do đồng bộ hoặc chỉnh sửa khác). Nội dung bạn đang nhập vẫn được giữ lại — vui lòng kiểm tra hoặc tải lại giờ mới nhất trước khi lưu.',
      'stale_quick_text'
    );
  }

  const parsed = parseQuickSessionsText(input.text);
  if (parsed.errors.length > 0) {
    throw new DomainValidationError(parsed.errors.join('\n'));
  }

  const hasScheduledExisting = previous.some((p) => p.state === 'active' && p.scheduledEndMinute != null);
  if (hasScheduledExisting && parsed.tokens.length > 0 && parsed.tokens.length !== previous.length) {
    throw new DomainValidationError(
      'Ngày này đang có phiên đặt lịch tự ra ca. Hãy dùng Thêm phiên mới, sửa hoặc xóa trực tiếp từng phiên để giữ nguyên lịch tự ra ca và mã máy.'
    );
  }

  const distinctEq = new Set(previous.map((s) => s.equipmentId || ''));
  const distinctSites = new Set(previous.map((s) => s.siteId || ''));
  const hasHeterogeneous = distinctEq.size > 1 || distinctSites.size > 1;
  if (hasHeterogeneous && parsed.tokens.length > 0 && parsed.tokens.length !== previous.length) {
    throw new DomainValidationError(
      'Ngày này có nhiều mã máy hoặc Site khác nhau. Hãy sửa trực tiếp từng phiên để bảo toàn lịch sử thiết bị.'
    );
  }

  const worker = dataset.workers.find((w) => w.id === input.workerId && !w.deletedAt);
  const effectiveSiteId = input.defaultSiteId ?? worker?.siteId ?? null;
  assertOperationalSite(dataset, effectiveSiteId);

  const now = input.now ?? new Date();
  const today = todayVN(now);
  if (input.workDate > today) {
    throw new DomainValidationError('Không thể chấm công cho ngày trong tương lai.');
  }
  const isToday = input.workDate === today;
  const nowMin = nowMinuteOfDayVN(now);
  const maxEnd = maxAuthorizedEndMinuteForToday(now);

  const isScheduledFutureTok = (tok: (typeof parsed.tokens)[number]): boolean =>
    isToday && tok.startMinute != null && tok.endMinute != null && tok.endMinute > tok.startMinute && tok.endMinute > nowMin && tok.endMinute <= 23 * 60 + 55;

  for (const tok of parsed.tokens) {
    const scheduledFuture = isScheduledFutureTok(tok);
    const isCompletedTok = tok.startMinute != null && tok.endMinute != null && !scheduledFuture;
    if (isToday && tok.startMinute != null && tok.startMinute > nowMin) {
      if (isCompletedTok) {
        throw new DomainValidationError(
          `Chưa đến giờ vào ca (${formatClockColon(tok.startMinute)}). Không thể ra ca trước giờ vào.`
        );
      }
      const matchesUnchangedPrev = previous.some(
        (p) => p.state === 'active' && p.startMinute === tok.startMinute && p.endMinute == null
      );
      if (!matchesUnchangedPrev && !input.allowFutureStartToday) {
        throw new DomainValidationError(
          `Giờ vào ${formatClockColon(tok.startMinute)} không được lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`,
          'future_start_today',
          { startMinute: tok.startMinute, nowMinute: nowMin }
        );
      }
    }
    if (isToday && tok.endMinute != null && tok.endMinute > 23 * 60 + 55) {
      throw new DomainValidationError(`Giờ ra ${formatClockColon(tok.endMinute)} muộn nhất là 23h55 trong ngày.`);
    }
    if (isToday && isCompletedTok && tok.endMinute != null && tok.endMinute > maxEnd) {
      throw new DomainValidationError(`Giờ ra ${formatClockColon(tok.endMinute)} vượt quá giờ cho phép (${formatClockColon(maxEnd)}).`);
    }
  }

  // Order-independent exact match first, then unambiguous single-edit match
  const matchedByTokIdx = new Map<number, AttendanceSession>();
  const usedPrevIds = new Set<string>();
  const tokenState = (t: (typeof parsed.tokens)[number], matchedPrev?: AttendanceSession): 'active' | 'completed' | 'incomplete' => {
    if (isScheduledFutureTok(t)) return 'active';
    if (t.startMinute != null && t.endMinute != null) return 'completed';
    if (t.isExplicitIncomplete || t.startMinute == null) return 'incomplete';
    if (t.isExplicitActive || isToday || matchedPrev?.state === 'active') return 'active';
    return 'incomplete';
  };

  for (let i = 0; i < parsed.tokens.length; i++) {
    const t = parsed.tokens[i];
    const tokScheduled = isScheduledFutureTok(t);
    const exact = previous.find((p) => {
      if (usedPrevIds.has(p.id)) return false;
      if (tokScheduled) {
        return p.state === 'active' && p.startMinute === t.startMinute && (p.scheduledEndMinute ?? null) === t.endMinute;
      }
      if (t.startMinute != null && t.endMinute != null) {
        return p.state === 'completed' && p.startMinute === t.startMinute && p.endMinute === t.endMinute;
      }
      if (t.startMinute != null && t.endMinute == null) {
        if (t.isExplicitIncomplete) {
          return p.state === 'incomplete' && p.startMinute === t.startMinute && p.endMinute == null;
        }
        return (
          p.state === 'active' &&
          p.startMinute === t.startMinute &&
          p.endMinute == null &&
          (p.scheduledEndMinute ?? null) == null
        );
      }
      return p.startMinute === t.startMinute && p.endMinute === t.endMinute;
    });
    if (exact) {
      matchedByTokIdx.set(i, exact);
      usedPrevIds.add(exact.id);
    }
  }

  const unmatchedTokIdxs = parsed.tokens.map((_, i) => i).filter((i) => !matchedByTokIdx.has(i));
  const unmatchedPrevs = previous.filter((p) => !usedPrevIds.has(p.id));

  const sessionEffEnd = (p: AttendanceSession): number | null =>
    p.endMinute ?? (p.state === 'active' ? (p.scheduledEndMinute ?? null) : null);

  const isCredibleQuickMatch = (t: (typeof parsed.tokens)[number], p: AttendanceSession): boolean => {
    const pEnd = sessionEffEnd(p);
    const sameStart = t.startMinute != null && t.startMinute === p.startMinute;
    const sameEnd = t.endMinute != null && pEnd != null && t.endMinute === pEnd;
    if (sameStart || sameEnd) return true;
    if (t.startMinute != null && t.endMinute == null && p.endMinute == null) return true;
    if (t.startMinute != null && p.startMinute != null) {
      const tEnd = t.endMinute ?? 1440;
      const effPEnd = pEnd ?? 1440;
      if (t.startMinute < effPEnd && p.startMinute < tEnd) return true;
    }
    return false;
  };

  if (unmatchedTokIdxs.length === 1 && unmatchedPrevs.length === 1) {
    const t = parsed.tokens[unmatchedTokIdxs[0]];
    const p = unmatchedPrevs[0];
    if (previous.length === 1 || isCredibleQuickMatch(t, p)) {
      matchedByTokIdx.set(unmatchedTokIdxs[0], p);
      usedPrevIds.add(p.id);
    } else {
      throw new DomainValidationError(
        'Không thể xác định chắc chắn phiên tương ứng để giữ đúng mã máy và lịch tự ra ca. Hãy sửa trực tiếp từng phiên.'
      );
    }
  } else if ((hasHeterogeneous || hasScheduledExisting) && unmatchedTokIdxs.length > 0 && parsed.tokens.length === previous.length) {
    throw new DomainValidationError(
      'Không thể xác định chính xác phiên tương ứng khi sửa nhiều phiên cùng lúc. Hãy sửa trực tiếp từng phiên để tránh nhầm mã máy hoặc lịch tự ra ca.'
    );
  }

  const ops: SyncPushOperation[] = [];
  const nowIso = new Date().toISOString();

  // Delete removed previous sessions (not matched)
  for (const p of previous) {
    if (!usedPrevIds.has(p.id)) {
      ops.push(...buildDeleteSessionOps(dataset, p));
    }
  }

  // Update matched sessions (only if actually changed!) or create new ones
  for (let i = 0; i < parsed.tokens.length; i++) {
    const tok = parsed.tokens[i];
    const matched = matchedByTokIdx.get(i);
    const nextState = tokenState(tok, matched);

    const scheduledFuture = isScheduledFutureTok(tok);
    const targetEndMin = scheduledFuture ? null : tok.endMinute;
    const targetSchedEnd = scheduledFuture ? tok.endMinute! : null;

    if (matched) {
      const matchedHasBounds =
        isValidWorkShiftId(matched.shift) &&
        typeof matched.shiftWindowStartMinute === 'number' &&
        typeof matched.shiftWindowEndMinute === 'number';
      if (matchedHasBounds) {
        const plannedEnd = nextState === 'completed' ? targetEndMin : targetSchedEnd;
        const boundErr = validateShiftBounds(
          tok.startMinute ?? -1,
          plannedEnd,
          matched.shift as WorkShiftId,
          { startMinute: matched.shiftWindowStartMinute!, endMinute: matched.shiftWindowEndMinute! },
          true
        );
        if (boundErr) {
          throw new DomainValidationError(boundErr);
        }
      }
      if (
        matched.startMinute === tok.startMinute &&
        matched.endMinute === targetEndMin &&
        (matched.scheduledEndMinute ?? null) === targetSchedEnd &&
        matched.state === nextState
      ) {
        continue; // Unchanged (e.g. reordered lines or equivalent notation) -> no-op!
      }
      const isFutureActive = isToday && nextState === 'active' && tok.startMinute != null && tok.startMinute > nowMin;
      const updated: AttendanceSession = {
        ...matched,
        startMinute: tok.startMinute,
        endMinute: targetEndMin,
        scheduledEndMinute: targetSchedEnd,
        scheduledCheckoutAt: scheduledFuture ? nowIso : null,
        state: nextState,
        validationIssue: nextState === 'incomplete' ? 'Chưa chốt giờ' : null,
        ...(isFutureActive && input.allowFutureStartToday ? { allowFutureStartToday: true } : {}),
        updatedAt: nowIso,
        revision: matched.revision + 1
      };
      ops.push({ operationId: newUUID(), entity: 'session', entityId: updated.id, baseRevision: matched.revision, payload: { session: updated } });
      const linked = dataset.equipmentAssignments.find((a) => !a.deletedAt && a.sessionId === matched.id);
      if (linked && nextState === 'completed' && !linked.returnedAt) {
        const ret: EquipmentAssignment = { ...linked, returnedAt: nowIso, updatedAt: nowIso, revision: linked.revision + 1 };
        ops.push({ operationId: newUUID(), entity: 'equipmentAssignment', entityId: ret.id, baseRevision: linked.revision, payload: { equipmentAssignment: ret } });
      }
    } else {
      const eqId = input.defaultEquipmentId;
      const siteId = input.defaultSiteId;
      const plannedEnd = nextState === 'completed' ? targetEndMin : targetSchedEnd;
      if (tok.startMinute == null || plannedEnd == null) {
        throw new DomainValidationError('Phiên mới nhập nhanh phải có đủ giờ vào và giờ kết thúc cụ thể trong khung ca cố định.');
      }
      const siteObj = siteId ? dataset.sites.find((s) => s.id === siteId && !s.deletedAt) : null;
      const siteCfg = resolveSiteShiftConfig(siteObj);
      const enclosingShift = (['morning', 'afternoon', 'evening'] as WorkShiftId[]).find(
        (sh) => tok.startMinute! >= siteCfg[sh].startMinute && plannedEnd <= siteCfg[sh].endMinute
      );
      if (!enclosingShift) {
        throw new DomainValidationError(
          'Phiên mới nhập nhanh phải nằm gọn trong khung Ca sáng, Ca chiều hoặc Ca tối của Site (hãy dùng Thêm phiên mới nếu cần chọn ca).'
        );
      }
      const enclosingWin = siteCfg[enclosingShift];
      if (nextState === 'active' && !eqId) {
        throw new DomainValidationError('Phiên đang làm mới cần chọn mã máy mặc định hoặc dùng Thêm phiên mới.');
      }
      const sid = newUUID();
      const isFutureActive = isToday && nextState === 'active' && tok.startMinute != null && tok.startMinute > nowMin;
      const created: AttendanceSession = {
        id: sid,
        workerId: input.workerId,
        workDate: input.workDate,
        startMinute: tok.startMinute,
        endMinute: targetEndMin,
        scheduledEndMinute: targetSchedEnd,
        scheduledCheckoutAt: scheduledFuture ? nowIso : null,
        state: nextState,
        shift: enclosingShift,
        shiftWindowStartMinute: enclosingWin.startMinute,
        shiftWindowEndMinute: enclosingWin.endMinute,
        equipmentId: eqId,
        siteId,
        notes: '',
        source: 'server',
        ...(isFutureActive && input.allowFutureStartToday ? { allowFutureStartToday: true } : {}),
        createdAt: nowIso,
        updatedAt: nowIso,
        deletedAt: null,
        revision: 1
      };
      ops.push({ operationId: newUUID(), entity: 'session', entityId: sid, baseRevision: 0, payload: { session: created } });
      if (eqId) {
        const a: EquipmentAssignment = {
          id: newUUID(),
          equipmentId: eqId,
          workerId: input.workerId,
          workDate: input.workDate,
          sessionId: sid,
          assignedAt: nowIso,
          returnedAt: nextState === 'active' ? null : nowIso,
          siteId,
          notes: '',
          updatedAt: nowIso,
          deletedAt: null,
          revision: 1
        };
        ops.push({ operationId: newUUID(), entity: 'equipmentAssignment', entityId: a.id, baseRevision: 0, payload: { equipmentAssignment: a } });
      }
    }
  }

  return ops;
}

export function buildRecordPaymentOps(input: {
  dataset?: AppDataset;
  workerId: string;
  weekStart: string;
  amountVND: number;
  note: string;
  siteId?: string | null;
  expectedOutstandingVND?: number;
}): SyncPushOperation[] {
  const amount = Math.round(Number(input.amountVND));
  if (!Number.isFinite(amount) || amount <= 0) {
    throw new DomainValidationError('Số tiền thanh toán phải lớn hơn 0.');
  }
  const cycleStart = input.weekStart;
  const cycleEnd = cycleEndISO(cycleStart);
  let allocations: PaymentRecord['allocations'] = null;
  let confirmedExpectedOutstanding = input.expectedOutstandingVND;
  if (input.dataset) {
    const legacySite = canonicalLegacyDefaultSiteId(input.dataset);
    const worker = input.dataset.workers.find((w) => w.id === input.workerId);
    const computed = computeOldestDayFirstAllocations(
      input.workerId,
      cycleStart,
      amount,
      input.dataset.sessions,
      input.dataset.payments,
      input.dataset.payrollRules,
      input.siteId ?? worker?.siteId ?? null,
      legacySite
    );
    if (input.expectedOutstandingVND != null && input.expectedOutstandingVND !== computed.currentOutstandingVND) {
      throw new DomainValidationError(
        `Số tiền còn phải trả đã thay đổi (${computed.currentOutstandingVND.toLocaleString('vi-VN')}đ thay vì ${input.expectedOutstandingVND.toLocaleString('vi-VN')}đ). Vui lòng tải lại bảng lương trước khi xác nhận.`
      );
    }
    if (computed.currentOutstandingVND <= 0) {
      throw new DomainValidationError('Nhân công đã được thanh toán đủ cho kỳ lương này.');
    }
    if (amount > computed.currentOutstandingVND) {
      throw new DomainValidationError(`Số tiền thanh toán vượt quá số dư còn nợ (${computed.currentOutstandingVND.toLocaleString('vi-VN')}đ).`);
    }
    const allocSum = computed.allocations.reduce((s, a) => s + a.amountVND, 0);
    if (computed.allocations.length === 0 || allocSum !== amount) {
      throw new DomainValidationError('Không thể phân bổ chính xác số tiền thanh toán theo từng ngày còn nợ.');
    }
    allocations = computed.allocations;
    if (confirmedExpectedOutstanding == null) {
      confirmedExpectedOutstanding = computed.currentOutstandingVND;
    }
  }

  const nowIso = new Date().toISOString();
  const id = newUUID();
  const payment: PaymentRecord = {
    id,
    workerId: input.workerId,
    weekStart: cycleStart,
    cycleEnd,
    amountVND: amount,
    paidAt: nowIso,
    note: input.note.trim(),
    idempotencyKey: `web-${id}`,
    allocations,
    ...(confirmedExpectedOutstanding != null ? { expectedOutstandingVND: confirmedExpectedOutstanding } : {}),
    isVoided: false,
    voidedAt: null,
    voidReason: null,
    createdAt: nowIso,
    updatedAt: nowIso,
    revision: 1
  };
  return [{ operationId: newUUID(), entity: 'payment', entityId: id, baseRevision: 0, payload: { payment } }];
}

export function buildBulkPayGroups(input: {
  dataset: AppDataset;
  weekStart: string;
  siteId: string | null;
  entries: Array<{ workerId: string; workerName: string; expectedOutstandingVND: number }>;
  note?: string;
}): SyncOperationGroup[] {
  const note = (input.note ?? 'Trả lương tiền mặt').trim();
  return input.entries.map((entry) => ({
    workerId: entry.workerId,
    label: entry.workerName,
    operations: buildRecordPaymentOps({
      dataset: input.dataset,
      workerId: entry.workerId,
      weekStart: input.weekStart,
      amountVND: entry.expectedOutstandingVND,
      note,
      siteId: input.siteId,
      expectedOutstandingVND: entry.expectedOutstandingVND
    })
  }));
}

export function buildVoidPaymentOps(payment: PaymentRecord, reason: string): SyncPushOperation[] {
  const nowIso = new Date().toISOString();
  const updated: PaymentRecord = {
    ...payment,
    isVoided: true,
    voidedAt: nowIso,
    voidReason: reason.trim() || 'Hủy khoản chi trên web',
    updatedAt: nowIso,
    revision: payment.revision + 1
  };
  return [{ operationId: newUUID(), entity: 'payment', entityId: payment.id, baseRevision: payment.revision, payload: { payment: updated } }];
}

// ============================================================
// Authoritative Grouped Draft Reconciliation (Bulk Check-In / Check-Out)
// ============================================================

export interface BulkCheckInDraftState {
  selectedMap: Record<string, string>;
  customStartMap: Record<string, number>;
  customEndMap: Record<string, number | null>;
}

export interface BulkGroupFailureItem {
  key: string;
  label: string;
  reason: string;
}

export interface BulkDraftReconciliation<TDraft> {
  nextDraft: TDraft;
  succeededKeys: string[];
  failedItems: BulkGroupFailureItem[];
  succeededCount: number;
  failedCount: number;
  totalCount: number;
  shouldClose: boolean;
  summaryMessage: string | null;
}

/**
 * Reconciles the unified `Vào ca` multi-worker draft strictly from authoritative server
 * `groupResults` (never inferred merely from whether a worker disappears from the available list).
 * - Committed groups (`ok === true`): removed from selection, equipment map, and time overrides.
 * - Failed groups (`ok === false`): retained with their exact equipment & individual time overrides.
 * - Network / transport errors (`networkError` or empty `groupResults`): entire draft preserved safely.
 */
export function reconcileBulkCheckInDraft(
  draft: BulkCheckInDraftState,
  submittedGroups: Array<{ workerId: string; label: string }>,
  outcome: GroupedCommitOutcome
): BulkDraftReconciliation<BulkCheckInDraftState> {
  const totalCount = submittedGroups.length;
  if (outcome.networkError || outcome.groupResults.length === 0) {
    return {
      nextDraft: {
        selectedMap: { ...draft.selectedMap },
        customStartMap: { ...draft.customStartMap },
        customEndMap: { ...draft.customEndMap }
      },
      succeededKeys: [],
      failedItems: [],
      succeededCount: 0,
      failedCount: totalCount,
      totalCount,
      shouldClose: false,
      summaryMessage:
        outcome.networkError || 'Mất kết nối mạng. Danh sách đã chọn vẫn được giữ nguyên — bạn có thể thử lại an toàn.'
    };
  }

  const nextSelected: Record<string, string> = { ...draft.selectedMap };
  const nextCustomStart: Record<string, number> = { ...draft.customStartMap };
  const nextCustomEnd: Record<string, number | null> = { ...draft.customEndMap };
  const succeededKeys: string[] = [];
  const failedItems: BulkGroupFailureItem[] = [];

  submittedGroups.forEach((grp, idx) => {
    const res =
      outcome.groupResults[idx]?.workerId === grp.workerId
        ? outcome.groupResults[idx]
        : outcome.groupResults.find((r) => r.workerId === grp.workerId) || outcome.groupResults[idx];

    if (res?.ok) {
      succeededKeys.push(grp.workerId);
      delete nextSelected[grp.workerId];
      delete nextCustomStart[grp.workerId];
      delete nextCustomEnd[grp.workerId];
    } else {
      failedItems.push({
        key: grp.workerId,
        label: res?.label || grp.label,
        reason: res?.reason || 'Không thể lưu do xung đột dữ liệu trên máy chủ.'
      });
    }
  });

  const succeededCount = succeededKeys.length;
  const failedCount = failedItems.length;
  const shouldClose = failedCount === 0 && succeededCount === totalCount && totalCount > 0;

  let summaryMessage: string | null = null;
  if (failedCount > 0 && succeededCount > 0) {
    summaryMessage = `Đã lưu ${succeededCount}/${totalCount} nhân công. Còn ${failedCount} nhân công cần xử lý.`;
  } else if (failedCount > 0) {
    summaryMessage = `Chưa lưu được nhân công nào (0/${totalCount}). Vui lòng kiểm tra và thử lại.`;
  }

  return {
    nextDraft: {
      selectedMap: nextSelected,
      customStartMap: nextCustomStart,
      customEndMap: nextCustomEnd
    },
    succeededKeys,
    failedItems,
    succeededCount,
    failedCount,
    totalCount,
    shouldClose,
    summaryMessage
  };
}

export interface BulkCheckoutDraftState {
  selectedIds: string[];
  customEndMap: Record<string, number>;
}

/**
 * Reconciles the `Ra ca` grouped checkout draft strictly from authoritative server `groupResults`.
 */
export function reconcileBulkCheckoutDraft(
  draft: BulkCheckoutDraftState,
  submittedGroups: Array<{ sessionId: string; workerId: string; label: string }>,
  outcome: GroupedCommitOutcome
): BulkDraftReconciliation<BulkCheckoutDraftState> {
  const totalCount = submittedGroups.length;
  if (outcome.networkError || outcome.groupResults.length === 0) {
    return {
      nextDraft: {
        selectedIds: [...draft.selectedIds],
        customEndMap: { ...draft.customEndMap }
      },
      succeededKeys: [],
      failedItems: [],
      succeededCount: 0,
      failedCount: totalCount,
      totalCount,
      shouldClose: false,
      summaryMessage:
        outcome.networkError || 'Mất kết nối mạng. Danh sách ra ca vẫn được giữ nguyên — bạn có thể thử lại an toàn.'
    };
  }

  const succeededSet = new Set<string>();
  const succeededKeys: string[] = [];
  const failedItems: BulkGroupFailureItem[] = [];

  submittedGroups.forEach((grp, idx) => {
    const res =
      outcome.groupResults[idx]?.workerId === grp.workerId
        ? outcome.groupResults[idx]
        : outcome.groupResults.find((r) => r.workerId === grp.workerId) || outcome.groupResults[idx];

    if (res?.ok) {
      succeededSet.add(grp.sessionId);
      succeededKeys.push(grp.sessionId);
    } else {
      failedItems.push({
        key: grp.sessionId,
        label: res?.label || grp.label,
        reason: res?.reason || 'Không thể ra ca do xung đột dữ liệu trên máy chủ.'
      });
    }
  });

  const nextSelectedIds = draft.selectedIds.filter((sid) => !succeededSet.has(sid));
  const nextCustomEnd: Record<string, number> = { ...draft.customEndMap };
  for (const sid of succeededKeys) {
    delete nextCustomEnd[sid];
  }

  const succeededCount = succeededKeys.length;
  const failedCount = failedItems.length;
  const shouldClose = failedCount === 0 && succeededCount === totalCount && totalCount > 0;

  let summaryMessage: string | null = null;
  if (failedCount > 0 && succeededCount > 0) {
    summaryMessage = `Đã lưu ${succeededCount}/${totalCount} nhân công. Còn ${failedCount} nhân công cần xử lý.`;
  } else if (failedCount > 0) {
    summaryMessage = `Chưa ra ca được nhân công nào (0/${totalCount}). Vui lòng kiểm tra và thử lại.`;
  }

  return {
    nextDraft: {
      selectedIds: nextSelectedIds,
      customEndMap: nextCustomEnd
    },
    succeededKeys,
    failedItems,
    succeededCount,
    failedCount,
    totalCount,
    shouldClose,
    summaryMessage
  };
}

// ============================================================
// Unresolved Grouped Submission Replay Planners (Post-Commit Response Loss)
// ============================================================

export interface UnresolvedCheckInGroup {
  workerId: string;
  label: string;
  sessionId: string;
  /** Intent fingerprint includes workDate, times, equipment, site, shift & shift window snapshot so shift changes invalidate replay. */
  intentFingerprint: string;
  approvedFutureStartToday: boolean;
  workDate: string;
  shift?: WorkShiftId | null;
  shiftWindowStartMinute?: number | null;
  shiftWindowEndMinute?: number | null;
  startMinute: number;
  endMinute: number | null;
  equipmentId: string | null;
  operations: SyncPushOperation[];
}

export interface UnresolvedCheckoutGroup {
  sessionId: string;
  workerId: string;
  label: string;
  targetEnd: number;
  baseRevision: number;
  startMinute: number | null;
  equipmentId?: string | null;
  equipmentCode: string | null;
  assignmentId?: string | null;
  assignmentBaseRevision?: number | null;
  operations: SyncPushOperation[];
}

/**
 * Pure attendance-intent fingerprint for check-in idempotency.
 * Deliberately excludes `allowFutureStartToday` and current clock time so an approved
 * future-start submission (e.g. 16:00 approved at 15:55) reuses its exact original
 * operation IDs when retried either before or after 16:00.
 */
export function buildCheckInIntentFingerprint(input: {
  workDate: string;
  startMinute: number;
  endMinute: number | null;
  equipmentId: string | null;
  siteId: string | null;
  shift?: WorkShiftId | null;
  shiftWindowStartMinute?: number | null;
  shiftWindowEndMinute?: number | null;
}): string {
  const shiftPart = input.shift ?? '';
  const winPart =
    typeof input.shiftWindowStartMinute === 'number' && typeof input.shiftWindowEndMinute === 'number'
      ? `${input.shiftWindowStartMinute}-${input.shiftWindowEndMinute}`
      : '';
  return `${input.workDate}|${input.startMinute}|${input.endMinute ?? 'active'}|${input.equipmentId ?? ''}|${input.siteId ?? ''}|${shiftPart}|${winPart}`;
}

export type CheckInRetryPlan =
  | {
      mode: 'replay_unresolved';
      group: SyncOperationGroup;
      approvedFutureStartToday: boolean;
      alreadyCommittedOnServer: boolean;
    }
  | { mode: 'need_refresh' }
  | { mode: 'build_fresh'; clearUnresolved: boolean };

/**
 * Determines how to submit a worker inside `Vào ca` when an earlier submission may have an unknown outcome.
 * - Unchanged intent: always replays the exact original operations & operationIds (preserving authorization).
 * - Materially edited intent while unresolved: requires an authoritative `freshDataset` check first.
 *   - If the original sessionId already exists in `freshDataset`, replays the original op (returns `duplicate` -> `ok: true`)
 *     instead of fabricating a second session.
 *   - If the original sessionId does NOT exist in `freshDataset`, the earlier submission never committed,
 *     so it is safe to discard it and build a fresh mutation (without manufacturing future-start approval).
 */
export function planBulkCheckInGroupRetry(input: {
  workerId: string;
  currentIntentFingerprint: string;
  unresolved?: UnresolvedCheckInGroup;
  freshDataset?: AppDataset | null;
}): CheckInRetryPlan {
  const { unresolved, currentIntentFingerprint, freshDataset } = input;
  if (!unresolved) {
    return { mode: 'build_fresh', clearUnresolved: false };
  }
  if (unresolved.intentFingerprint === currentIntentFingerprint) {
    return {
      mode: 'replay_unresolved',
      group: {
        workerId: unresolved.workerId,
        label: unresolved.label,
        operations: unresolved.operations
      },
      approvedFutureStartToday: unresolved.approvedFutureStartToday,
      alreadyCommittedOnServer: false
    };
  }
  if (!freshDataset) {
    return { mode: 'need_refresh' };
  }
  const alreadyCommitted = freshDataset.sessions.some((s) => s.id === unresolved.sessionId);
  if (alreadyCommitted) {
    return {
      mode: 'replay_unresolved',
      group: {
        workerId: unresolved.workerId,
        label: unresolved.label,
        operations: unresolved.operations
      },
      approvedFutureStartToday: unresolved.approvedFutureStartToday,
      alreadyCommittedOnServer: true
    };
  }
  return { mode: 'build_fresh', clearUnresolved: true };
}

export type CheckoutRetryPlan =
  | {
      mode: 'replay_unresolved';
      group: SyncOperationGroup;
      meta: { sessionId: string; workerId: string; label: string };
    }
  | { mode: 'need_refresh' }
  | {
      mode: 'already_confirmed';
      sessionId: string;
      workerId: string;
      label: string;
    }
  | {
      mode: 'reconcile_conflict';
      sessionId: string;
      workerId: string;
      label: string;
      reason: string;
    }
  | {
      mode: 'build_fresh';
      clearUnresolved: boolean;
      session: AttendanceSession;
      worker: Worker;
    }
  | { mode: 'missing_session' };

/**
 * Determines how to submit a selected session inside `Ra ca` when an earlier checkout submission
 * may have an unknown outcome — even if best-effort refresh removed the session from `activeItems`.
 * - Unchanged checkout target: ALWAYS replays the exact original operations & operationIds.
 *   - Server returns `duplicate` (`ok: true`) if our checkout committed.
 *   - Server returns `applied` (`ok: true`) if our checkout never reached the server and session is untouched.
 *   - Server returns `conflict` (`ok: false`) if another device independently modified the session.
 * - Explicitly edited checkout time while unresolved: requires an authoritative `freshDataset` check first.
 *   - NEVER reuses the original operation IDs for a different targetEnd.
 *   - If already completed with our original targetEnd and newer revision -> `already_confirmed` (zero duplicate push).
 *   - If completed by another device, deleted, rolled over to incomplete, or edited remotely
 *     (`revision !== baseRevision`, `startMinute` changed, or `equipmentId` changed) -> `reconcile_conflict`.
 *   - ONLY if still active, untouched at `baseRevision`, same `startMinute` & `equipmentId` -> `build_fresh`
 *     with `clearUnresolved: true` (so fresh brand-new operation IDs are minted for the changed intent).
 */
export function planBulkCheckoutGroupRetry(input: {
  sessionId: string;
  targetEnd: number;
  unresolved?: UnresolvedCheckoutGroup;
  activeItem?: { session: AttendanceSession; worker: Worker };
  freshDataset?: AppDataset | null;
}): CheckoutRetryPlan {
  const { sessionId, targetEnd, unresolved, activeItem, freshDataset } = input;
  if (unresolved) {
    if (targetEnd === unresolved.targetEnd) {
      return {
        mode: 'replay_unresolved',
        group: {
          workerId: unresolved.workerId,
          label: unresolved.label,
          operations: unresolved.operations
        },
        meta: {
          sessionId: unresolved.sessionId,
          workerId: unresolved.workerId,
          label: unresolved.label
        }
      };
    }
    if (!freshDataset) {
      return { mode: 'need_refresh' };
    }
    const freshSession = freshDataset.sessions.find((s) => s.id === sessionId);
    const freshWorker = freshDataset.workers.find((w) => w.id === unresolved.workerId);
    if (!freshSession || freshSession.deletedAt) {
      return {
        mode: 'reconcile_conflict',
        sessionId,
        workerId: unresolved.workerId,
        label: unresolved.label,
        reason: 'Phiên chấm công đã bị xóa trên máy chủ. Không thể gửi giờ ra mới.'
      };
    }
    if (freshSession.state === 'completed') {
      if (freshSession.endMinute === unresolved.targetEnd && freshSession.revision > unresolved.baseRevision) {
        return {
          mode: 'already_confirmed',
          sessionId,
          workerId: unresolved.workerId,
          label: unresolved.label
        };
      }
      const endText = freshSession.endMinute != null ? formatClockColon(freshSession.endMinute) : '?';
      return {
        mode: 'reconcile_conflict',
        sessionId,
        workerId: unresolved.workerId,
        label: unresolved.label,
        reason: `Phiên đã được chốt giờ ra lúc ${endText} trên máy chủ. Không thể ghi đè giờ ra mới.`
      };
    }
    if (freshSession.state === 'incomplete') {
      return {
        mode: 'reconcile_conflict',
        sessionId,
        workerId: unresolved.workerId,
        label: unresolved.label,
        reason: 'Phiên đã chuyển sang Chưa chốt giờ. Hãy bổ sung trong Chi tiết chấm công.'
      };
    }
    if (
      freshSession.state === 'active' &&
      freshSession.scheduledEndMinute === unresolved.targetEnd &&
      freshSession.revision > unresolved.baseRevision
    ) {
      return {
        mode: 'already_confirmed',
        sessionId,
        workerId: unresolved.workerId,
        label: unresolved.label
      };
    }
    const eqMatches =
      unresolved.equipmentId === undefined || freshSession.equipmentId === unresolved.equipmentId;
    const startMatches =
      unresolved.startMinute === null || freshSession.startMinute === unresolved.startMinute;
    const freshActiveAssign = freshDataset.equipmentAssignments.find(
      (a) => !a.deletedAt && a.returnedAt == null && a.sessionId === sessionId
    );
    const assignIdMatches =
      unresolved.assignmentId === undefined || (freshActiveAssign?.id ?? null) === unresolved.assignmentId;
    const assignRevMatches =
      unresolved.assignmentBaseRevision === undefined ||
      unresolved.assignmentBaseRevision === null ||
      freshActiveAssign?.revision === unresolved.assignmentBaseRevision;
    if (
      freshWorker &&
      freshSession.state === 'active' &&
      freshSession.revision === unresolved.baseRevision &&
      startMatches &&
      eqMatches &&
      assignIdMatches &&
      assignRevMatches
    ) {
      return {
        mode: 'build_fresh',
        clearUnresolved: true,
        session: freshSession,
        worker: freshWorker
      };
    }
    return {
      mode: 'reconcile_conflict',
      sessionId,
      workerId: unresolved.workerId,
      label: unresolved.label,
      reason: 'Phiên đã bị thay đổi từ thiết bị khác sau lần gửi trước. Hãy kiểm tra lại dữ liệu mới nhất trước khi ra ca.'
    };
  }
  if (activeItem) {
    return {
      mode: 'build_fresh',
      clearUnresolved: false,
      session: activeItem.session,
      worker: activeItem.worker
    };
  }
  return { mode: 'missing_session' };
}
