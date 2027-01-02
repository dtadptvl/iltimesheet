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
import { DEFAULT_PAYROLL_RULE, ensuringDefaultPayrollRules } from './payroll.ts';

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

export async function checkWebSession(): Promise<{
  authenticated: boolean;
  csrfToken?: string;
  expiresAt?: string;
  operatorScopeId?: string;
  recoveryKey?: string;
}> {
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
    expiresAt: typeof data.expiresAt === 'string' ? data.expiresAt : undefined,
    operatorScopeId: typeof data.operatorScopeId === 'string' ? data.operatorScopeId : undefined,
    recoveryKey: typeof data.recoveryKey === 'string' ? data.recoveryKey : undefined
  };
}

export async function loginWithPasscode(passcode: string): Promise<{
  csrfToken: string;
  expiresAt: string;
  operatorScopeId?: string;
  recoveryKey?: string;
}> {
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
    expiresAt: String(data.expiresAt || ''),
    operatorScopeId: typeof data.operatorScopeId === 'string' ? data.operatorScopeId : undefined,
    recoveryKey: typeof data.recoveryKey === 'string' ? data.recoveryKey : undefined
  };
}

export async function logoutWeb(csrfToken: string): Promise<void> {
  await fetch('/api/web/auth/logout', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'X-CSRF-Token': csrfToken }
  });
}

export async function pullWebDataset(sinceSeq = 0, syncEpoch: string | null = null): Promise<SyncPullResponse> {
  const params = new URLSearchParams();
  params.set('since', String(Math.max(0, Math.floor(sinceSeq))));
  params.set('epoch', syncEpoch ? syncEpoch.trim() : '');
  const resp = await fetch(`/api/web/sync/pull?${params.toString()}`, {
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
  if (!Array.isArray(data.results) && !Array.isArray(data.groupResults)) {
    throw new ApiError(0, 'incomplete_response', 'Phản hồi máy chủ bị gián đoạn trước khi hoàn tất.');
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

const KNOWN_WEB_SYNC_ENTITIES = new Set([
  'worker',
  'equipment',
  'equipmentAssignment',
  'workSite',
  'session',
  'payment',
  'payrollRule',
  'shiftSchedule'
]);

/**
 * Detects whether an incremental pull contains any non-canonical/unrecognized entity
 * so the Web client can trigger an authoritative full snapshot rather than silently
 * advancing its cursor past skipped entries.
 */
export function hasUnrecognizedPullEntity(pull: SyncPullResponse): boolean {
  if (pull.fullSnapshot || !Array.isArray(pull.changes)) return false;
  return pull.changes.some((ch) => !KNOWN_WEB_SYNC_ENTITIES.has(ch.entity));
}

export function applyPullToDataset(prev: AppDataset | null, pull: SyncPullResponse): AppDataset {
  if (typeof pull?.latestSeq !== 'number' || !Number.isFinite(pull.latestSeq)) {
    throw new Error('Phản hồi đồng bộ thiếu mốc đồng bộ hợp lệ.');
  }

  if (pull.fullSnapshot) {
    if (!pull.snapshot || typeof pull.snapshot !== 'object') {
      throw new Error('Phản hồi đồng bộ đầy đủ bị thiếu dữ liệu.');
    }
    return {
      workers: pull.snapshot.workers || [],
      equipment: pull.snapshot.equipment || [],
      equipmentAssignments: pull.snapshot.equipmentAssignments || [],
      sites: pull.snapshot.sites || [],
      sessions: pull.snapshot.sessions || [],
      payments: pull.snapshot.payments || [],
      payrollRules: ensuringDefaultPayrollRules(pull.snapshot.payrollRules),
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
    payrollRules: ensuringDefaultPayrollRules(payrollRules),
    latestSeq: Math.max(base.latestSeq, pull.latestSeq)
  };
}

export interface WebSyncApplyResult {
  applied: boolean;
  superseded: boolean;
  fullSnapshot: boolean;
  dataset: AppDataset | null;
}

/**
 * Per-tab Web synchronization state coordinator:
 * - Advances `latestSeq` and `syncEpoch` ONLY AFTER `applyPullToDataset` succeeds.
 * - Preserves recoverable cursor/epoch state when a pull fails, is interrupted, or throws during apply.
 * - Rejects out-of-order older responses from overlapping requests so stale data never overwrites newer state.
 * - Triggers authoritative full-snapshot recovery if an incremental pull ever carries an unrecognized entity.
 */
export class WebSyncTabController {
  dataset: AppDataset | null = null;
  latestSeq = 0;
  syncEpoch: string | null = null;
  private requestSeq = 0;
  private lastAppliedReqSeq = 0;

  constructor(initial?: { dataset?: AppDataset | null; latestSeq?: number; syncEpoch?: string | null }) {
    if (initial) {
      this.dataset = initial.dataset ?? null;
      this.latestSeq = initial.latestSeq ?? (initial.dataset?.latestSeq ?? 0);
      this.syncEpoch = initial.syncEpoch ?? null;
    }
  }

  reset(): void {
    this.lastAppliedReqSeq = ++this.requestSeq;
    this.dataset = null;
    this.latestSeq = 0;
    this.syncEpoch = null;
  }

  async pullAndApply(
    pullFn: (sinceSeq: number, syncEpoch: string | null) => Promise<SyncPullResponse>,
    options?: { full?: boolean }
  ): Promise<WebSyncApplyResult> {
    const full = options?.full === true;
    const reqId = ++this.requestSeq;
    const since = full ? 0 : this.latestSeq;
    const epochToSend = full ? null : this.syncEpoch;

    let pull = await pullFn(since, epochToSend);
    if (reqId < this.lastAppliedReqSeq) {
      return { applied: false, superseded: true, fullSnapshot: Boolean(pull.fullSnapshot), dataset: this.dataset };
    }

    if (!full && !pull.fullSnapshot && hasUnrecognizedPullEntity(pull)) {
      // Defensive recovery: never silently skip unrecognized sync entities while advancing cursor.
      pull = await pullFn(0, null);
      if (reqId < this.lastAppliedReqSeq) {
        return { applied: false, superseded: true, fullSnapshot: Boolean(pull.fullSnapshot), dataset: this.dataset };
      }
    }

    // Apply BEFORE updating cursor or syncEpoch so failed/truncated responses leave state recoverable.
    const next = applyPullToDataset(full || pull.fullSnapshot ? null : this.dataset, pull);
    if (reqId < this.lastAppliedReqSeq) {
      return { applied: false, superseded: true, fullSnapshot: Boolean(pull.fullSnapshot), dataset: this.dataset };
    }

    this.lastAppliedReqSeq = reqId;
    this.dataset = next;
    this.latestSeq = next.latestSeq;
    if (typeof pull.syncEpoch === 'string' && pull.syncEpoch.trim()) {
      this.syncEpoch = pull.syncEpoch.trim();
    }
    return {
      applied: true,
      superseded: false,
      fullSnapshot: Boolean(pull.fullSnapshot),
      dataset: next
    };
  }
}

export function newUUID(): string {
  return crypto.randomUUID().toUpperCase();
}

export interface WebConnectionCheckReport {
  isSuccess: boolean;
  title: string;
  message: string;
  failureKind?: 'networkUnavailable' | 'serverError' | 'databaseNotReady' | 'authenticationInvalid';
  serverVersion?: string;
}

/**
 * Strictly read-only connection & readiness verification for Web:
 * 1. Verifies HTTPS reachability, backend & SQLite readiness (`GET /health/ready`),
 * 2. Verifies authenticated Web session (`GET /api/web/auth/session`).
 * Never triggers data mutations or discards session state.
 */
export async function checkWebConnectionReadiness(): Promise<WebConnectionCheckReport> {
  let readyResp: Response;
  try {
    readyResp = await fetch('/health/ready', { method: 'GET', cache: 'no-store' });
  } catch {
    return {
      isSuccess: false,
      title: 'Không thể kết nối máy chủ',
      message: 'Không thể truy cập máy chủ qua HTTPS. Kiểm tra kết nối mạng hoặc trạng thái máy chủ.',
      failureKind: 'networkUnavailable'
    };
  }
  const readyData = await parseJsonSafe(readyResp);
  const version = typeof readyData.version === 'string' ? readyData.version : undefined;
  if (readyResp.status === 503 || (readyResp.ok && (readyData.ok !== true || readyData.db !== 'ok'))) {
    return {
      isSuccess: false,
      title: 'Cơ sở dữ liệu chưa sẵn sàng',
      message: `Máy chủ phản hồi nhưng cơ sở dữ liệu hiện không sẵn sàng (HTTP ${readyResp.status}).`,
      failureKind: 'databaseNotReady',
      serverVersion: version
    };
  }
  if (!readyResp.ok) {
    return {
      isSuccess: false,
      title: 'Máy chủ gặp sự cố',
      message: `Máy chủ trả về lỗi HTTP ${readyResp.status}.`,
      failureKind: 'serverError'
    };
  }

  let authResp: Response;
  try {
    authResp = await fetch('/api/web/auth/session', { method: 'GET', credentials: 'same-origin', cache: 'no-store' });
  } catch {
    return {
      isSuccess: false,
      title: 'Không thể kết nối máy chủ',
      message: 'Mất kết nối trong khi xác minh phiên đăng nhập.',
      failureKind: 'networkUnavailable'
    };
  }
  const authData = await parseJsonSafe(authResp);
  if (authResp.status === 401 || authResp.status === 403 || !authData.authenticated) {
    return {
      isSuccess: false,
      title: 'Phiên đăng nhập không hợp lệ',
      message: 'Phiên đăng nhập đã hết hạn hoặc bị khóa. Vui lòng đăng nhập lại.',
      failureKind: 'authenticationInvalid',
      serverVersion: version
    };
  }
  if (!authResp.ok) {
    return {
      isSuccess: false,
      title: 'Máy chủ gặp sự cố',
      message: `Không thể xác minh phiên đăng nhập (HTTP ${authResp.status}).`,
      failureKind: 'serverError'
    };
  }

  return {
    isSuccess: true,
    title: 'Kết nối thành công',
    message: 'Máy chủ và cơ sở dữ liệu sẵn sàng.',
    serverVersion: version
  };
}

/**
 * Strictly read-only Cash Payment Sheet download (PDF or XLSX) with real HTTP error detection.
 */
export async function downloadPaymentSheet(
  format: 'pdf' | 'xlsx',
  cycleStart: string,
  siteId: string | null
): Promise<string> {
  const params = new URLSearchParams({ cycleStart });
  if (siteId) params.set('siteId', siteId);
  const url = `/api/web/export/payment-sheet/${format}?${params.toString()}`;
  let resp: Response;
  try {
    resp = await fetch(url, { method: 'GET', credentials: 'same-origin', cache: 'no-store' });
  } catch {
    throw new Error('Không thể kết nối máy chủ để xuất bảng ký nhận.');
  }
  if (!resp.ok) {
    const errData = await parseJsonSafe(resp);
    throw new Error(String(errData.message || `Không thể xuất bảng ký nhận (HTTP ${resp.status}).`));
  }
  const blob = await resp.blob();
  const cd = resp.headers.get('content-disposition') || '';
  const match = /filename="?([^"]+)"?/i.exec(cd);
  const filename = match?.[1] || `Bang_Ky_Nhan_${cycleStart}.${format}`;
  const objectUrl = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = objectUrl;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  window.setTimeout(() => URL.revokeObjectURL(objectUrl), 10_000);
  return filename;
}
