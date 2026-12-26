import type {
  AppDataset,
  AttendanceSession,
  Equipment,
  EquipmentAssignment,
  PaymentRecord,
  SyncPushOperation,
  Worker,
  WorkSite
} from './types';
import { newUUID } from './api.ts';
import {
  foldVietnamese,
  maskCCCD,
  normalizeEquipmentCode,
  normalizeWorkerNameOnSave,
  parseWorkerIdentifier,
  workerDisplayName
} from './vietnamese.ts';
import {
  formatClockColon,
  maxAuthorizedEndMinuteForToday,
  nowMinuteOfDayVN,
  parseQuickSessionsText,
  todayVN,
  weekStartMondayISO
} from './time.ts';

export class DomainValidationError extends Error {
  code: string;
  meta?: Record<string, unknown>;
  constructor(message: string, code = 'invalid_input', meta?: Record<string, unknown>) {
    super(message);
    this.code = code;
    this.meta = meta;
  }
}

export function activeSessionForEquipment(dataset: AppDataset, equipmentId: string, excludingSessionId?: string): AttendanceSession | undefined {
  return dataset.sessions.find(
    (s) => !s.deletedAt && s.state === 'active' && s.equipmentId === equipmentId && s.id !== excludingSessionId
  );
}

export function activeSessionForWorker(dataset: AppDataset, workerId: string, excludingSessionId?: string): AttendanceSession | undefined {
  return dataset.sessions.find(
    (s) => !s.deletedAt && s.state === 'active' && s.workerId === workerId && s.id !== excludingSessionId
  );
}

export function isEquipmentAvailable(dataset: AppDataset, equipmentId: string): boolean {
  return !activeSessionForEquipment(dataset, equipmentId);
}

export function canonicalLegacyDefaultSiteId(dataset: Pick<AppDataset, 'sites'>): string | null {
  const folded = foldVietnamese('Trịnh Xá');
  const match = dataset.sites.find((s) => !s.deletedAt && foldVietnamese(s.name || s.normalizedName) === folded);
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

export function findDefaultSiteId(dataset: AppDataset): string | null {
  const legacy = canonicalLegacyDefaultSiteId(dataset);
  if (legacy) return legacy;
  const firstActive = dataset.sites.find((s) => !s.deletedAt && s.isActive);
  return firstActive ? firstActive.id : null;
}

export function buildCreateWorkerOps(
  dataset: AppDataset,
  input: { fullName: string; identifierText: string; notes?: string; siteId?: string | null }
): { worker: Worker; ops: SyncPushOperation[] } {
  const fullName = normalizeWorkerNameOnSave(input.fullName);
  if (!fullName) throw new DomainValidationError('Họ và tên không được để trống.');

  const parsed = parseWorkerIdentifier(input.identifierText);
  if (!parsed.ok) throw new DomainValidationError(parsed.error);

  const birthYear = parsed.value.kind === 'birthYear' ? parsed.value.birthYear : null;
  const cccd = parsed.value.kind === 'cccd' ? parsed.value.cccd : null;
  const targetSiteId = input.siteId ?? null;

  if (cccd) {
    const existing = dataset.workers.find((w) => w.cccd === cccd);
    if (existing) {
      if (!existing.deletedAt && existing.siteId && targetSiteId && existing.siteId !== targetSiteId) {
        const otherSiteName = dataset.sites.find((s) => s.id === existing.siteId)?.name || 'Site khác';
        throw new DomainValidationError(
          `Nhân công ${existing.fullName} (cùng CCCD) hiện đang thuộc Site ${otherSiteName}. Hãy dùng Chuyển Site thay vì tạo trùng.`,
          'worker_in_other_site',
          { workerId: existing.id, workerName: existing.fullName, siteName: otherSiteName }
        );
      }
      const suffix = existing.deletedAt ? ' (trong danh sách đã xóa)' : '';
      throw new DomainValidationError(`Số CCCD ${maskCCCD(cccd)} đã thuộc về nhân công ${existing.fullName}${suffix}.`);
    }
  }

  const nowIso = new Date().toISOString();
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

export function buildTransferWorkerSiteOps(
  dataset: AppDataset,
  worker: Worker,
  toSiteId: string
): SyncPushOperation[] {
  if (worker.deletedAt) throw new DomainValidationError('Không thể chuyển Site cho nhân công đã xóa.');
  const destSite = dataset.sites.find((s) => s.id === toSiteId && !s.deletedAt && s.isActive);
  if (!destSite) throw new DomainValidationError('Site đích không tồn tại.');
  if ((worker.siteId ?? null) === toSiteId) return [];

  if (activeSessionForWorker(dataset, worker.id)) {
    throw new DomainValidationError(
      `Không thể chuyển Site khi ${worker.fullName} đang có phiên làm việc chưa kết thúc. Hãy kết thúc phiên trước.`
    );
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

export function buildTransferEquipmentSiteOps(
  dataset: AppDataset,
  equipment: Equipment,
  toSiteId: string
): SyncPushOperation[] {
  if (equipment.deletedAt) throw new DomainValidationError('Không thể chuyển Site cho mã máy đã xóa.');
  const destSite = dataset.sites.find((s) => s.id === toSiteId && !s.deletedAt && s.isActive);
  if (!destSite) throw new DomainValidationError('Site đích không tồn tại.');
  if ((equipment.siteId ?? null) === toSiteId) return [];

  const holderSess = activeSessionForEquipment(dataset, equipment.id);
  if (holderSess) {
    const holderName = dataset.workers.find((w) => w.id === holderSess.workerId)?.fullName || 'nhân công khác';
    throw new DomainValidationError(
      `Không thể chuyển Site khi mã máy ${equipment.code} đang được ${holderName} sử dụng. Hãy trả máy trước.`
    );
  }
  const activeAssign = dataset.equipmentAssignments.find(
    (a) => !a.deletedAt && !a.returnedAt && a.equipmentId === equipment.id
  );
  if (activeAssign) {
    throw new DomainValidationError(`Không thể chuyển Site khi mã máy ${equipment.code} chưa được trả về kho.`);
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
  input: { fullName: string; identifierText: string; notes: string; isActive: boolean }
): { worker: Worker; ops: SyncPushOperation[] } {
  const fullName = normalizeWorkerNameOnSave(input.fullName);
  if (!fullName) throw new DomainValidationError('Họ và tên không được để trống.');

  const parsed = parseWorkerIdentifier(input.identifierText);
  if (!parsed.ok) throw new DomainValidationError(parsed.error);

  let birthYear: number | null = null;
  let cccd: string | null = null;
  if (parsed.value.kind === 'birthYear') {
    birthYear = parsed.value.birthYear;
    cccd = null;
  } else if (parsed.value.kind === 'cccd') {
    // Preserve existing birthYear when adding/updating CCCD on an existing worker
    birthYear = existing.birthYear ?? null;
    cccd = parsed.value.cccd;
  }

  if (cccd) {
    const dup = dataset.workers.find((w) => w.id !== existing.id && w.cccd === cccd);
    if (dup) {
      const suffix = dup.deletedAt ? ' (trong danh sách đã xóa)' : '';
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
  const targetSiteId = siteId ?? null;

  const activeExisting = dataset.equipment.find((e) => !e.deletedAt && normalizeEquipmentCode(e.code) === canonical);
  if (activeExisting) {
    if (activeExisting.siteId && targetSiteId && activeExisting.siteId !== targetSiteId) {
      const otherSiteName = dataset.sites.find((s) => s.id === activeExisting.siteId)?.name || 'Site khác';
      throw new DomainValidationError(
        `Mã máy ${activeExisting.code} hiện đang thuộc Site ${otherSiteName}. Hãy dùng Chuyển Site thay vì tạo trùng.`,
        'equipment_in_other_site',
        { equipmentId: activeExisting.id, equipmentCode: activeExisting.code, siteName: otherSiteName }
      );
    }
    if (!activeExisting.siteId && targetSiteId) {
      const nowIso = new Date().toISOString();
      const updated: Equipment = {
        ...activeExisting,
        code: canonical,
        normalizedCode: canonical,
        siteId: targetSiteId,
        updatedAt: nowIso,
        revision: activeExisting.revision + 1
      };
      return {
        equipment: updated,
        ops: [{ operationId: newUUID(), entity: 'equipment', entityId: updated.id, baseRevision: activeExisting.revision, payload: { equipment: updated } }],
        reused: true
      };
    }
    return { equipment: activeExisting, ops: [], reused: true };
  }

  const deletedExisting = dataset.equipment.find((e) => !!e.deletedAt && normalizeEquipmentCode(e.code) === canonical);
  const nowIso = new Date().toISOString();
  if (deletedExisting) {
    const restored: Equipment = {
      ...deletedExisting,
      code: canonical,
      normalizedCode: canonical,
      siteId: targetSiteId ?? deletedExisting.siteId ?? null,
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
  const conflict = dataset.equipment.find((e) => e.id !== eq.id && !e.deletedAt && normalizeEquipmentCode(e.code) === canonical);
  if (conflict) {
    throw new DomainValidationError(`Mã máy ${canonical} đã tồn tại trong danh sách đang hoạt động.`);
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

export function buildCreateSiteOps(dataset: AppDataset, rawName: string): { site: WorkSite; ops: SyncPushOperation[] } {
  const name = rawName.trim();
  if (!name) throw new DomainValidationError('Tên Site không được để trống.');
  const normalizedName = foldVietnamese(name);
  const existing = dataset.sites.find((s) => !s.deletedAt && s.normalizedName === normalizedName);
  if (existing) return { site: existing, ops: [] };

  const nowIso = new Date().toISOString();
  const deleted = dataset.sites.find((s) => !!s.deletedAt && s.normalizedName === normalizedName);
  if (deleted) {
    const restored: WorkSite = { ...deleted, name, normalizedName, deletedAt: null, isActive: true, updatedAt: nowIso, revision: deleted.revision + 1 };
    return {
      site: restored,
      ops: [{ operationId: newUUID(), entity: 'workSite', entityId: restored.id, baseRevision: deleted.revision, payload: { workSite: restored } }]
    };
  }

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
    const sEnd = s.endMinute ?? 1440;
    const newEnd = endMinute ?? 1440;
    if (startMinute < sEnd && newEnd > s.startMinute) {
      throw new DomainValidationError(
        `Khoảng giờ bị trùng với phiên ${formatClockColon(s.startMinute)}–${s.endMinute != null ? formatClockColon(s.endMinute) : 'Đang làm'}.`
      );
    }
  }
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
    notes?: string;
    transferOccupiedEquipment?: boolean;
  }
): SyncPushOperation[] {
  const today = todayVN();
  if (input.workDate > today) {
    throw new DomainValidationError('Không thể chấm công cho ngày trong tương lai.');
  }

  const isToday = input.workDate === today;
  const nowMin = nowMinuteOfDayVN();
  const maxEnd = maxAuthorizedEndMinuteForToday();

  if (input.startMinute < 0 || input.startMinute > 1439) {
    throw new DomainValidationError('Giờ vào không hợp lệ.');
  }
  if (isToday && input.startMinute > nowMin) {
    throw new DomainValidationError(`Giờ vào không được lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`);
  }

  const isActive = input.endMinute === null;
  if (isActive && !isToday) {
    throw new DomainValidationError('Phiên ngày quá khứ cần có giờ ra cụ thể.');
  }
  if (!isActive) {
    if (input.endMinute! <= input.startMinute) {
      throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
    }
    if (isToday && input.endMinute! > maxEnd) {
      throw new DomainValidationError(`Giờ ra tối đa hiện tại là ${formatClockColon(maxEnd)}.`);
    }
  } else if (!input.equipmentId) {
    throw new DomainValidationError('Vui lòng chọn mã máy trước khi bắt đầu phiên đang làm.');
  }

  validateNoWorkerTimeOverlap(dataset, input.workerId, input.workDate, input.startMinute, input.endMinute);

  const nowIso = new Date().toISOString();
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
          notes: 'Giải phóng khóa máy từ phiên cũ chưa chốt giờ',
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
    endMinute: input.endMinute,
    state: isActive ? 'active' : 'completed',
    equipmentId: input.equipmentId,
    siteId: input.siteId,
    notes: (input.notes || '').trim(),
    source: 'server',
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

export function buildCheckoutSessionOps(
  dataset: AppDataset,
  session: AttendanceSession,
  endMinute: number
): SyncPushOperation[] {
  if (session.state !== 'active' || session.startMinute == null) {
    throw new DomainValidationError('Phiên này không ở trạng thái đang làm.');
  }
  if (endMinute <= session.startMinute) {
    throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
  }
  const today = todayVN();
  if (session.workDate === today) {
    const maxEnd = maxAuthorizedEndMinuteForToday();
    if (endMinute > maxEnd) {
      throw new DomainValidationError(`Giờ ra tối đa hiện tại là ${formatClockColon(maxEnd)}.`);
    }
  }
  validateNoWorkerTimeOverlap(dataset, session.workerId, session.workDate, session.startMinute, endMinute, session.id);

  const nowIso = new Date().toISOString();
  const updatedSession: AttendanceSession = {
    ...session,
    endMinute,
    state: 'completed',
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
  }
): SyncPushOperation[] {
  const today = todayVN();
  const isToday = session.workDate === today;
  const nowMin = nowMinuteOfDayVN();
  const maxEnd = maxAuthorizedEndMinuteForToday();

  if (isToday && input.startMinute > nowMin) {
    throw new DomainValidationError(`Giờ vào không được lớn hơn giờ hiện tại (${formatClockColon(nowMin)}).`);
  }
  const isActive = input.endMinute === null;
  if (isActive && !isToday && session.state !== 'active') {
    throw new DomainValidationError('Phiên ngày quá khứ cần có giờ ra cụ thể.');
  }
  if (!isActive) {
    if (input.endMinute! <= input.startMinute) {
      throw new DomainValidationError('Giờ ra phải lớn hơn giờ vào.');
    }
    if (isToday && input.endMinute! > maxEnd) {
      throw new DomainValidationError(`Giờ ra tối đa hiện tại là ${formatClockColon(maxEnd)}.`);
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

  const nowIso = new Date().toISOString();
  const updatedSession: AttendanceSession = {
    ...session,
    startMinute: input.startMinute,
    endMinute: input.endMinute,
    state: isActive ? 'active' : 'completed',
    validationIssue: null,
    equipmentId: input.equipmentId,
    siteId: input.siteId,
    notes: input.notes.trim(),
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

  const distinctEq = new Set(previous.map((s) => s.equipmentId || ''));
  const distinctSites = new Set(previous.map((s) => s.siteId || ''));
  const hasHeterogeneous = distinctEq.size > 1 || distinctSites.size > 1;
  if (hasHeterogeneous && parsed.tokens.length > 0 && parsed.tokens.length !== previous.length) {
    throw new DomainValidationError(
      'Ngày này có nhiều mã máy hoặc Site khác nhau. Hãy sửa trực tiếp từng phiên để bảo toàn lịch sử thiết bị.'
    );
  }

  const today = todayVN();
  const isToday = input.workDate === today;
  const nowMin = nowMinuteOfDayVN();
  const maxEnd = maxAuthorizedEndMinuteForToday();

  for (const tok of parsed.tokens) {
    if (isToday && tok.startMinute != null && tok.startMinute > nowMin) {
      throw new DomainValidationError(`Giờ vào ${formatClockColon(tok.startMinute)} không được lớn hơn giờ hiện tại.`);
    }
    if (isToday && tok.endMinute != null && tok.endMinute > maxEnd) {
      throw new DomainValidationError(`Giờ ra ${formatClockColon(tok.endMinute)} vượt quá giờ cho phép (${formatClockColon(maxEnd)}).`);
    }
  }

  // Order-independent exact match first, then unambiguous single-edit match
  const matchedByTokIdx = new Map<number, AttendanceSession>();
  const usedPrevIds = new Set<string>();
  const tokenState = (t: (typeof parsed.tokens)[number], matchedPrev?: AttendanceSession): 'active' | 'completed' | 'incomplete' => {
    if (t.startMinute != null && t.endMinute != null) return 'completed';
    if (t.isExplicitIncomplete || t.startMinute == null) return 'incomplete';
    if (t.isExplicitActive || isToday || matchedPrev?.state === 'active') return 'active';
    return 'incomplete';
  };

  for (let i = 0; i < parsed.tokens.length; i++) {
    const t = parsed.tokens[i];
    const exact = previous.find(
      (p) => !usedPrevIds.has(p.id) && p.startMinute === t.startMinute && p.endMinute === t.endMinute
    );
    if (exact) {
      matchedByTokIdx.set(i, exact);
      usedPrevIds.add(exact.id);
    }
  }

  const unmatchedTokIdxs = parsed.tokens.map((_, i) => i).filter((i) => !matchedByTokIdx.has(i));
  const unmatchedPrevs = previous.filter((p) => !usedPrevIds.has(p.id));

  if (unmatchedTokIdxs.length === 1 && unmatchedPrevs.length === 1) {
    matchedByTokIdx.set(unmatchedTokIdxs[0], unmatchedPrevs[0]);
    usedPrevIds.add(unmatchedPrevs[0].id);
  } else if (hasHeterogeneous && unmatchedTokIdxs.length > 0 && parsed.tokens.length === previous.length) {
    throw new DomainValidationError(
      'Không thể xác định chính xác phiên tương ứng khi sửa nhiều phiên cùng lúc. Hãy sửa trực tiếp từng phiên để tránh nhầm mã máy.'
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

    if (matched) {
      if (matched.startMinute === tok.startMinute && matched.endMinute === tok.endMinute && matched.state === nextState) {
        continue; // Unchanged (e.g. reordered lines or equivalent notation) -> no-op!
      }
      const updated: AttendanceSession = {
        ...matched,
        startMinute: tok.startMinute,
        endMinute: tok.endMinute,
        state: nextState,
        validationIssue: nextState === 'incomplete' ? 'Chưa chốt giờ' : null,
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
      if (nextState === 'active' && !eqId) {
        throw new DomainValidationError('Phiên đang làm mới cần chọn mã máy mặc định hoặc dùng Thêm phiên mới.');
      }
      const sid = newUUID();
      const created: AttendanceSession = {
        id: sid,
        workerId: input.workerId,
        workDate: input.workDate,
        startMinute: tok.startMinute,
        endMinute: tok.endMinute,
        state: nextState,
        equipmentId: eqId,
        siteId,
        notes: '',
        source: 'server',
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
  workerId: string;
  weekStart: string;
  amountVND: number;
  note: string;
}): SyncPushOperation[] {
  const amount = Math.round(Number(input.amountVND));
  if (!Number.isFinite(amount) || amount <= 0) {
    throw new DomainValidationError('Số tiền thanh toán phải lớn hơn 0.');
  }
  const nowIso = new Date().toISOString();
  const id = newUUID();
  const payment: PaymentRecord = {
    id,
    workerId: input.workerId,
    weekStart: weekStartMondayISO(input.weekStart),
    amountVND: amount,
    paidAt: nowIso,
    note: input.note.trim(),
    idempotencyKey: `web-${id}`,
    isVoided: false,
    voidedAt: null,
    voidReason: null,
    updatedAt: nowIso,
    revision: 1
  };
  return [{ operationId: newUUID(), entity: 'payment', entityId: id, baseRevision: 0, payload: { payment } }];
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
