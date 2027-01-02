export type SessionState = 'active' | 'completed' | 'incomplete';
export type RecordSource = 'ios_app' | 'server' | 'xlsx_import' | 'google_sheets';
export type WorkShiftId = 'morning' | 'afternoon' | 'evening';

export interface ShiftTimeRange {
  startMinute: number;
  endMinute: number;
}

export interface SiteShiftConfig {
  morning: ShiftTimeRange;
  afternoon: ShiftTimeRange;
  evening: ShiftTimeRange;
}

export interface Worker {
  id: string;
  fullName: string;
  birthYear: number | null;
  cccd: string | null;
  siteId?: string | null;
  notes: string;
  isActive: boolean;
  lastUsedAt?: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt?: string | null;
  revision: number;
}

export interface Equipment {
  id: string;
  code: string;
  normalizedCode: string;
  siteId?: string | null;
  notes: string;
  isActive: boolean;
  lastUsedAt?: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt?: string | null;
  revision: number;
}

export interface WorkSite {
  id: string;
  name: string;
  normalizedName: string;
  isActive: boolean;
  isLegacyDefault?: boolean;
  shiftConfig?: SiteShiftConfig | null;
  explicitRestore?: boolean; // Transient operator restore authorization validated & stripped by server
  lastUsedAt?: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt?: string | null;
  revision: number;
}

export interface PayrollRule {
  id: string;
  effectiveFrom: string; // YYYY-MM-DD
  thresholdMinutes: number;
  rateBelowThresholdVND: number;
  rateAtOrAboveThresholdVND: number;
  roundingStepVND: number;
  revision: number;
  updatedAt: string;
}

export interface AttendanceSession {
  id: string;
  workerId: string;
  workDate: string; // YYYY-MM-DD
  startMinute: number | null;
  endMinute: number | null;
  state: SessionState;
  equipmentId: string | null;
  siteId: string | null;
  shift?: WorkShiftId | string | null;
  shiftDate?: string | null;
  shiftWindowStartMinute?: number | null;
  shiftWindowEndMinute?: number | null;
  splitGroupId?: string | null;
  validationIssue?: string | null;
  notes: string;
  source: string;
  allowFutureStartToday?: boolean; // Transient operator approval validated & stripped by server
  scheduledEndMinute?: number | null;
  scheduledCheckoutAt?: string | null;
  scheduledCheckoutExecutedAt?: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt?: string | null;
  revision: number;
}

export interface EquipmentAssignment {
  id: string;
  equipmentId: string;
  workerId: string;
  workDate: string;
  sessionId: string | null;
  assignedAt: string;
  returnedAt: string | null;
  releaseReason?: string | null;
  siteId: string | null;
  notes: string;
  updatedAt: string;
  deletedAt?: string | null;
  revision: number;
}

export interface PaymentDayAllocation {
  workDate: string; // YYYY-MM-DD
  amountVND: number;
}

export interface PaymentRecord {
  id: string;
  workerId: string;
  weekStart: string; // YYYY-MM-DD (exact 7-day cycle start — Sun-Sat default, custom, or preserved legacy Mon-Sun)
  cycleEnd?: string | null; // YYYY-MM-DD (weekStart + 6 days)
  amountVND: number;
  paidAt: string;
  note: string;
  idempotencyKey: string;
  allocations?: PaymentDayAllocation[] | null;
  expectedOutstandingVND?: number; // Transient client guard validated & stripped by server
  isVoided: boolean;
  voidedAt?: string | null;
  voidReason?: string | null;
  createdAt?: string;
  updatedAt: string;
  revision: number;
}

export interface AppDataset {
  workers: Worker[];
  equipment: Equipment[];
  equipmentAssignments: EquipmentAssignment[];
  sites: WorkSite[];
  sessions: AttendanceSession[];
  payments: PaymentRecord[];
  payrollRules: PayrollRule[];
  latestSeq: number;
}

export type SyncEntity =
  | 'worker'
  | 'equipment'
  | 'equipmentAssignment'
  | 'workSite'
  | 'session'
  | 'payment'
  | 'payrollRule'
  | 'shiftSchedule';

export interface SyncPushOperation {
  operationId: string;
  entity: SyncEntity;
  entityId: string;
  baseRevision: number;
  payload: Record<string, unknown>;
}

export interface SyncPushOperationResult {
  operationId: string;
  entity: SyncEntity;
  entityId: string;
  status: 'applied' | 'duplicate' | 'conflict';
  conflictKind?: string | null;
  conflictingEntityId?: string | null;
  serverRevision: number;
  reason?: string | null;
  serverPayload?: Record<string, unknown> | null;
}

export interface WorkerDayBaseline {
  workerId: string;
  workDate: string;
  expectedRevisions: Record<string, number>;
}

export interface SyncOperationGroup {
  workerId?: string;
  label?: string;
  operations: SyncPushOperation[];
  workerDayBaseline?: WorkerDayBaseline;
}

export interface SyncGroupResult {
  workerId?: string | null;
  label?: string | null;
  ok: boolean;
  rolledBack: boolean;
  reason?: string | null;
  results: SyncPushOperationResult[];
}

export interface GroupedCommitOutcome {
  allSucceeded: boolean;
  groupResults: SyncGroupResult[];
  succeededCount: number;
  failedCount: number;
  totalCount: number;
  networkError?: string | null;
}

export interface SingleCommitOutcome {
  ok: boolean;
  networkError: string | null;
  conflictReason: string | null;
}

export interface CommitOptions {
  workerDayBaseline?: WorkerDayBaseline;
  groups?: SyncOperationGroup[];
  onGroupOutcome?: (outcome: GroupedCommitOutcome) => void;
  onSingleOutcome?: (outcome: SingleCommitOutcome) => void;
}

export type CommitFn = (
  ops: SyncPushOperation[],
  toastMessage?: string,
  options?: CommitOptions
) => Promise<boolean>;

export interface SyncPushResponse {
  results: SyncPushOperationResult[];
  rolledBack?: boolean;
  groupResults?: SyncGroupResult[];
  latestSeq: number;
  serverTime: string;
}

export interface SyncPullResponse {
  fullSnapshot: boolean;
  snapshot: {
    workers: Worker[];
    equipment: Equipment[];
    equipmentAssignments: EquipmentAssignment[];
    sites: WorkSite[];
    sessions: AttendanceSession[];
    payments: PaymentRecord[];
    payrollRules: PayrollRule[];
  } | null;
  changes: Array<{
    seq: number;
    entity: SyncEntity;
    entityId: string;
    revision: number;
    payload: Record<string, unknown>;
  }>;
  latestSeq: number;
  serverTime: string;
  syncEpoch?: string;
}
