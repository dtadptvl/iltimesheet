import type {
  AppDataset,
  AttendanceSession,
  Equipment,
  EquipmentAssignment,
  PaymentRecord,
  PayrollRule,
  SyncOperationGroup,
  SyncPullResponse,
  SyncPushOperation,
  SyncPushResponse,
  Worker,
  WorkerDayBaseline,
  WorkSite
} from './types';
import { DEFAULT_PAYROLL_RULE } from './payroll.ts';

export class ApiError extends Error {
  status: number;
  code: string;
  retryAfterSeconds?: number;
  constructor(status: number, code: string, message: string, retryAfterSeconds?: number) {
    super(message);
    this.status = status;
    this.code = code;
    this.retryAfterSeconds = retryAfterSeconds;
  }
}

async function parseJsonSafe(resp: Response): Promise<Record<string, unknown>> {
  try {
    return (await resp.json()) as Record<string, unknown>;
  } catch {
    return {};
  }
}

export async function checkWebSession(): Promise<{ authenticated: boolean; csrfToken?: string; expiresAt?: string }> {
  const resp = await fetch('/api/web/auth/session', {
    method: 'GET',
    credentials: 'same-origin',
    cache: 'no-store'
  });
  const data = await parseJsonSafe(resp);
  if (!resp.ok) {
    throw new ApiError(resp.status, String(data.error || 'session_error'), String(data.message || 'Không thể kiểm tra phiên đăng nhập.'));
  }
  return {
    authenticated: Boolean(data.authenticated),
    csrfToken: typeof data.csrfToken === 'string' ? data.csrfToken : undefined,
    expiresAt: typeof data.expiresAt === 'string' ? data.expiresAt : undefined
  };
}

export async function loginWithPasscode(passcode: string): Promise<{ csrfToken: string; expiresAt: string }> {
  const resp = await fetch('/api/web/auth/login', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ passcode })
  });
  const data = await parseJsonSafe(resp);
  if (!resp.ok) {
    throw new ApiError(
      resp.status,
      String(data.error || 'login_failed'),
      String(data.message || 'Đăng nhập thất bại.'),
      typeof data.retryAfterSeconds === 'number' ? data.retryAfterSeconds : undefined
    );
  }
  return {
    csrfToken: String(data.csrfToken || ''),
    expiresAt: String(data.expiresAt || '')
  };
}

export async function logoutWeb(csrfToken: string): Promise<void> {
  await fetch('/api/web/auth/logout', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'X-CSRF-Token': csrfToken }
  });
}

export async function pullWebDataset(sinceSeq = 0): Promise<SyncPullResponse> {
  const resp = await fetch(`/api/web/sync/pull?since=${Math.max(0, Math.floor(sinceSeq))}`, {
    method: 'GET',
    credentials: 'same-origin',
    cache: 'no-store'
  });
  const data = await parseJsonSafe(resp);
  if (!resp.ok) {
    throw new ApiError(resp.status, String(data.error || 'pull_failed'), String(data.message || 'Không thể tải dữ liệu.'));
  }
  return data as unknown as SyncPullResponse;
}

export async function pushWebOperations(
  csrfToken: string,
  operations: SyncPushOperation[],
  options?: { atomic?: boolean; workerDayBaseline?: WorkerDayBaseline; groups?: SyncOperationGroup[] }
): Promise<SyncPushResponse> {
  const payload = options?.groups
    ? { groups: options.groups }
    : {
        operations,
        atomic: options?.atomic !== false,
        ...(options?.workerDayBaseline ? { workerDayBaseline: options.workerDayBaseline } : {})
      };
  const resp = await fetch('/api/web/sync/push', {
    method: 'POST',
    credentials: 'same-origin',
    headers: {
      'Content-Type': 'application/json',
      'X-CSRF-Token': csrfToken
    },
    body: JSON.stringify(payload)
  });
  const data = await parseJsonSafe(resp);
  if (!resp.ok) {
    throw new ApiError(resp.status, String(data.error || 'push_failed'), String(data.message || 'Không thể lưu dữ liệu.'));
  }
  return data as unknown as SyncPushResponse;
}

function upsertById<T extends { id: string }>(arr: T[], item: T): T[] {
  const idx = arr.findIndex((x) => x.id === item.id);
  if (idx >= 0) {
    const copy = arr.slice();
    copy[idx] = item;
    return copy;
  }
  return [...arr, item];
}

export function applyPullToDataset(prev: AppDataset | null, pull: SyncPullResponse): AppDataset {
  if (pull.fullSnapshot && pull.snapshot) {
    return {
      workers: pull.snapshot.workers || [],
      equipment: pull.snapshot.equipment || [],
      equipmentAssignments: pull.snapshot.equipmentAssignments || [],
      sites: pull.snapshot.sites || [],
      sessions: pull.snapshot.sessions || [],
      payments: pull.snapshot.payments || [],
      payrollRules: (pull.snapshot.payrollRules && pull.snapshot.payrollRules.length > 0)
        ? pull.snapshot.payrollRules
        : [DEFAULT_PAYROLL_RULE],
      latestSeq: pull.latestSeq
    };
  }

  const base: AppDataset = prev || {
    workers: [],
    equipment: [],
    equipmentAssignments: [],
    sites: [],
    sessions: [],
    payments: [],
    payrollRules: [DEFAULT_PAYROLL_RULE],
    latestSeq: 0
  };

  let workers = base.workers;
  let equipment = base.equipment;
  let equipmentAssignments = base.equipmentAssignments;
  let sites = base.sites;
  let sessions = base.sessions;
  let payments = base.payments;
  let payrollRules = base.payrollRules;

  for (const ch of pull.changes || []) {
    const p = ch.payload || {};
    if (ch.entity === 'worker' && p.worker) workers = upsertById(workers, p.worker as Worker);
    if (ch.entity === 'equipment' && p.equipment) equipment = upsertById(equipment, p.equipment as Equipment);
    if (ch.entity === 'equipmentAssignment' && p.equipmentAssignment) {
      equipmentAssignments = upsertById(equipmentAssignments, p.equipmentAssignment as EquipmentAssignment);
    }
    if (ch.entity === 'workSite' && p.workSite) sites = upsertById(sites, p.workSite as WorkSite);
    if (ch.entity === 'session' && p.session) sessions = upsertById(sessions, p.session as AttendanceSession);
    if (ch.entity === 'payment' && p.payment) payments = upsertById(payments, p.payment as PaymentRecord);
    if (ch.entity === 'payrollRule' && p.payrollRule) payrollRules = upsertById(payrollRules, p.payrollRule as PayrollRule);
  }

  return {
    workers,
    equipment,
    equipmentAssignments,
    sites,
    sessions,
    payments,
    payrollRules: payrollRules.length > 0 ? payrollRules : [DEFAULT_PAYROLL_RULE],
    latestSeq: Math.max(base.latestSeq, pull.latestSeq)
  };
}

export function newUUID(): string {
  return crypto.randomUUID().toUpperCase();
}
