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

function upsertById<T extends { id: string; revision?: number }>(arr: T[], item: T): T[] {
  const idx = arr.findIndex((x) => x.id === item.id);
  if (idx >= 0) {
    const existingRev = typeof arr[idx].revision === 'number' ? arr[idx].revision : -1;
    const incomingRev = typeof item.revision === 'number' ? item.revision : -1;
    // Never allow an older record revision to regress an already-applied higher revision.
    if (existingRev >= 0 && incomingRev >= 0 && incomingRev < existingRev) {
      return arr;
    }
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

const REQUIRED_SNAPSHOT_COLLECTIONS = [
  'workers',
  'equipment',
  'equipmentAssignments',
  'sites',
  'sessions',
  'payments',
  'payrollRules'
] as const;

function validateSyncPullResponse(pull: SyncPullResponse): void {
  if (!pull || typeof pull !== 'object') {
    throw new Error('Phản hồi đồng bộ không hợp lệ.');
  }
  if (typeof pull.latestSeq !== 'number' || !Number.isFinite(pull.latestSeq) || pull.latestSeq < 0) {
    throw new Error('Phản hồi đồng bộ thiếu mốc đồng bộ hợp lệ.');
  }
  if (pull.fullSnapshot) {
    if (!pull.snapshot || typeof pull.snapshot !== 'object') {
      throw new Error('Phản hồi đồng bộ đầy đủ bị thiếu dữ liệu.');
    }
    const snap = pull.snapshot as Record<string, unknown>;
    for (const key of REQUIRED_SNAPSHOT_COLLECTIONS) {
      if (!Array.isArray(snap[key])) {
        throw new Error(`Phản hồi đồng bộ đầy đủ thiếu hoặc sai định dạng danh sách ${key}.`);
      }
    }
    if (snap.shiftSchedules !== undefined && !Array.isArray(snap.shiftSchedules)) {
      throw new Error('Phản hồi đồng bộ đầy đủ có trường shiftSchedules không hợp lệ.');
    }
  } else if (!Array.isArray(pull.changes)) {
    throw new Error('Phản hồi đồng bộ tăng dần thiếu danh sách thay đổi hợp lệ.');
  }
}

export function applyPullToDataset(prev: AppDataset | null, pull: SyncPullResponse): AppDataset {
  validateSyncPullResponse(pull);

  if (pull.fullSnapshot) {
    // Never replace a newer already-applied dataset with an older full snapshot.
    if (prev !== null && pull.latestSeq < prev.latestSeq) {
      return prev;
    }
    const snap = pull.snapshot!;
    return {
      workers: snap.workers || [],
      equipment: snap.equipment || [],
      equipmentAssignments: snap.equipmentAssignments || [],
      sites: snap.sites || [],
      sessions: snap.sessions || [],
      payments: snap.payments || [],
      payrollRules: ensuringDefaultPayrollRules(snap.payrollRules),
      latestSeq: pull.latestSeq
    };
  }

  // Never regress a newer dataset with a stale incremental response from an older server sequence.
  if (prev !== null && pull.latestSeq < prev.latestSeq) {
    return prev;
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

type WebPullFn = (sinceSeq: number, syncEpoch: string | null) => Promise<SyncPullResponse>;

interface PendingSyncFollowUp {
  full: boolean;
  pullFn: WebPullFn;
  waiters: Array<{
    lifecycle: number;
    resolve: (res: WebSyncApplyResult) => void;
    reject: (err: unknown) => void;
  }>;
}

/**
 * Per-tab Web synchronization state coordinator:
 * - Single-flight serialization with one bounded coalesced follow-up slot:
 *   prevents concurrent pulls from racing on the server (eliminating reverse server-processing
 *   order), while ensuring a post-mutation refresh triggered during an older pull always runs
 *   a fresh pull strictly AFTER the in-flight pull completes.
 * - Authoritative sequence & revision monotonicity: rejects strictly older server responses
 *   (`pull.latestSeq < this.latestSeq`) and never lets lower record revisions regress higher ones.
 * - Advances `latestSeq` and `syncEpoch` ONLY AFTER response validation and `applyPullToDataset`
 *   succeed; preserves recoverable state on network drops or malformed/truncated payloads.
 * - Triggers authoritative full-snapshot recovery on unrecognized entities without advancing cursor.
 * - Invalidates in-flight and queued pulls immediately on logout/session expiration via `reset()`.
 */
export class WebSyncTabController {
  dataset: AppDataset | null = null;
  latestSeq = 0;
  syncEpoch: string | null = null;
  private lifecycleEpoch = 0;
  private inFlight = false;
  private pendingFollowUp: PendingSyncFollowUp | null = null;

  constructor(initial?: { dataset?: AppDataset | null; latestSeq?: number; syncEpoch?: string | null }) {
    if (initial) {
      this.dataset = initial.dataset ?? null;
      this.latestSeq = initial.latestSeq ?? (initial.dataset?.latestSeq ?? 0);
      this.syncEpoch = initial.syncEpoch ?? null;
    }
  }

  reset(): void {
    this.lifecycleEpoch++;
    this.dataset = null;
    this.latestSeq = 0;
    this.syncEpoch = null;
    const queued = this.pendingFollowUp;
    this.pendingFollowUp = null;
    if (queued) {
      for (const w of queued.waiters) {
        w.resolve({ applied: false, superseded: true, fullSnapshot: false, dataset: null });
      }
    }
  }

  pullAndApply(pullFn: WebPullFn, options?: { full?: boolean }): Promise<WebSyncApplyResult> {
    const full = options?.full === true;
    const startLifecycle = this.lifecycleEpoch;

    if (this.inFlight) {
      return new Promise<WebSyncApplyResult>((resolve, reject) => {
        if (!this.pendingFollowUp) {
          this.pendingFollowUp = {
            full,
            pullFn,
            waiters: [{ lifecycle: startLifecycle, resolve, reject }]
          };
        } else {
          this.pendingFollowUp.full = this.pendingFollowUp.full || full;
          this.pendingFollowUp.pullFn = pullFn;
          this.pendingFollowUp.waiters.push({ lifecycle: startLifecycle, resolve, reject });
        }
      });
    }

    return this.runSingleFlightTurn(pullFn, full, startLifecycle);
  }

  private async runSingleFlightTurn(
    pullFn: WebPullFn,
    full: boolean,
    turnLifecycle: number
  ): Promise<WebSyncApplyResult> {
    this.inFlight = true;
    try {
      return await this.executePullOnce(pullFn, full, turnLifecycle);
    } finally {
      this.inFlight = false;
      this.scheduleNextFollowUpIfNeeded();
    }
  }

  private scheduleNextFollowUpIfNeeded(): void {
    if (this.inFlight || !this.pendingFollowUp) return;
    const batch = this.pendingFollowUp;
    this.pendingFollowUp = null;

    const activeWaiters = batch.waiters.filter((w) => w.lifecycle === this.lifecycleEpoch);
    for (const stale of batch.waiters) {
      if (stale.lifecycle !== this.lifecycleEpoch) {
        stale.resolve({ applied: false, superseded: true, fullSnapshot: false, dataset: null });
      }
    }
    if (activeWaiters.length === 0) return;

    const turnLifecycle = this.lifecycleEpoch;
    this.runSingleFlightTurn(batch.pullFn, batch.full, turnLifecycle).then(
      (res) => {
        for (const w of activeWaiters) {
          if (w.lifecycle !== this.lifecycleEpoch) {
            w.resolve({ applied: false, superseded: true, fullSnapshot: false, dataset: null });
          } else {
            w.resolve(res);
          }
        }
      },
      (err) => {
        for (const w of activeWaiters) {
          if (w.lifecycle !== this.lifecycleEpoch) {
            w.resolve({ applied: false, superseded: true, fullSnapshot: false, dataset: null });
          } else {
            w.reject(err);
          }
        }
      }
    );
  }

  private async executePullOnce(
    pullFn: WebPullFn,
    full: boolean,
    turnLifecycle: number
  ): Promise<WebSyncApplyResult> {
    if (turnLifecycle !== this.lifecycleEpoch) {
      return { applied: false, superseded: true, fullSnapshot: false, dataset: null };
    }

    const since = full ? 0 : this.latestSeq;
    const epochToSend = full ? null : this.syncEpoch;

    let pull = await pullFn(since, epochToSend);
    if (turnLifecycle !== this.lifecycleEpoch) {
      return { applied: false, superseded: true, fullSnapshot: Boolean(pull?.fullSnapshot), dataset: null };
    }

    if (!full && !pull?.fullSnapshot && hasUnrecognizedPullEntity(pull)) {
      // Defensive recovery: never silently skip unrecognized sync entities while advancing cursor.
      pull = await pullFn(0, null);
      if (turnLifecycle !== this.lifecycleEpoch) {
        return { applied: false, superseded: true, fullSnapshot: Boolean(pull?.fullSnapshot), dataset: null };
      }
      if (!pull?.fullSnapshot) {
        throw new Error('Phản hồi khôi phục đồng bộ phải là bản chụp đầy đủ hợp lệ.');
      }
    }

    if (full && !pull?.fullSnapshot) {
      throw new Error('Yêu cầu đồng bộ đầy đủ không nhận được bản chụp đầy đủ hợp lệ.');
    }

    validateSyncPullResponse(pull);

    const incomingEpoch =
      typeof pull.syncEpoch === 'string' && pull.syncEpoch.trim() ? pull.syncEpoch.trim() : null;
    const isEpochUpgradeSnapshot = Boolean(
      pull.fullSnapshot && incomingEpoch && incomingEpoch !== this.syncEpoch
    );

    // Authoritative sequence monotonicity: never regress a newer dataset or cursor with an older server response.
    if (this.dataset !== null && pull.latestSeq < this.latestSeq && !isEpochUpgradeSnapshot) {
      return {
        applied: false,
        superseded: true,
        fullSnapshot: Boolean(pull.fullSnapshot),
        dataset: this.dataset
      };
    }

    // Apply BEFORE advancing cursor or syncEpoch so validation/application errors keep state recoverable.
    const baseForApply = isEpochUpgradeSnapshot ? null : this.dataset;
    const next = applyPullToDataset(full || pull.fullSnapshot ? (isEpochUpgradeSnapshot ? null : baseForApply) : this.dataset, pull);
    if (turnLifecycle !== this.lifecycleEpoch) {
      return { applied: false, superseded: true, fullSnapshot: Boolean(pull.fullSnapshot), dataset: null };
    }

    this.dataset = next;
    this.latestSeq = next.latestSeq;
    if (incomingEpoch) {
      this.syncEpoch = incomingEpoch;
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
