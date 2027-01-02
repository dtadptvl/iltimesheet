import fs from 'node:fs';
import path from 'node:path';
import Fastify from 'fastify';
import { openDatabase, checkDatabaseReady, SCHEMA_VERSION } from './db.mjs';
import {
  authenticateBearerToken,
  exchangePairingCode,
  revokeDeviceToken,
  PairingRateLimiter
} from './auth.mjs';
import { applyPushOperations, applyPushOperationGroups, pullSince, reconcileStalePreviousDayActiveSessions } from './sync.mjs';
import {
  verifyWebPasscode,
  checkWebLoginRateLimit,
  recordWebLoginFailure,
  clearWebLoginFailuresForIp,
  createWebSession,
  authenticateWebSession,
  revokeWebSession,
  verifyCsrfToken,
  buildWebSessionCookie,
  deriveWebOperatorRecoveryContext
} from './webAuth.mjs';
import { getWebSyncReconcileWindow, buildWebSyncEpoch } from './migrations/repairSyncChangeLogAndClassify1581.mjs';
import { generateCSV, generateXLSX } from './export.mjs';
import { generateCashPaymentSheetPDF, generateCashPaymentSheetXLSX } from './paymentSheet.mjs';
import { defaultPayrollCycleStartISO } from './payroll.mjs';

const STATIC_MIME_TYPES = Object.freeze({
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.woff2': 'font/woff2',
  '.woff': 'font/woff',
  '.txt': 'text/plain; charset=utf-8'
});

const CSP_HEADER = [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data:",
  "font-src 'self' data:",
  "connect-src 'self'",
  "object-src 'none'",
  "frame-ancestors 'none'",
  "base-uri 'self'",
  "form-action 'self'"
].join('; ');

function resolveConfiguredPasscodeHash({ webPasscodeHash, webPasscodeHashFile }) {
  if (webPasscodeHashFile && fs.existsSync(webPasscodeHashFile)) {
    try {
      const fromFile = fs.readFileSync(webPasscodeHashFile, 'utf8').trim();
      if (fromFile) return fromFile;
    } catch {
      // fall through to env value
    }
  }
  return String(webPasscodeHash || '').trim();
}

function isRequestSecure(request, forceSecureCookie) {
  if (typeof forceSecureCookie === 'boolean') return forceSecureCookie;
  const proto = String(request.headers['x-forwarded-proto'] || request.protocol || '').split(',')[0].trim().toLowerCase();
  if (proto === 'https') return true;
  if (process.env.NODE_ENV === 'production') return true;
  return false;
}

function isSameOriginMutationAllowed(request) {
  const secFetchSite = String(request.headers['sec-fetch-site'] || '').trim().toLowerCase();
  if (secFetchSite && !['same-origin', 'none'].includes(secFetchSite)) {
    return false;
  }
  const origin = String(request.headers.origin || '').trim();
  if (!origin) return true;
  const host = String(request.headers['x-forwarded-host'] || request.headers.host || '').split(',')[0].trim();
  if (!host) return false;
  try {
    const parsed = new URL(origin);
    return parsed.host.toLowerCase() === host.toLowerCase();
  } catch {
    return false;
  }
}

export function buildApp({
  dbPath = process.env.DB_PATH || '/app/data/il_timesheet.db',
  logger = false,
  pairingMaxAttempts = 12,
  pairingWindowMs = 15 * 60 * 1000,
  webPasscodeHash = process.env.WEB_PASSCODE_HASH || '',
  webPasscodeHashFile = process.env.WEB_PASSCODE_HASH_FILE || '/app/secrets/web_passcode.hash',
  webLoginPerIpMax = 5,
  webLoginGlobalMax = 15,
  webLoginWindowMs = 15 * 60 * 1000,
  webLoginFailureDelayMs = 200,
  webSessionIdleMs = 4 * 60 * 60 * 1000,
  webSessionMaxAgeMs = 12 * 60 * 60 * 1000,
  forceSecureCookie = undefined,
  nowProvider = () => new Date(),
  enableScheduledCheckoutTimer = true,
  scheduledCheckoutIntervalMs = 15_000,
  staticDir = process.env.WEB_DIST_DIR || path.resolve(import.meta.dirname, '../public'),
  /** Constructor-only hook for pre-v2.12.0 historical test suites; NEVER set in production or readable from HTTP/env. */
  allowLegacyFreeformForPreV2120Tests = false
} = {}) {
  const db = openDatabase(dbPath);
  try {
    reconcileStalePreviousDayActiveSessions(db, { now: nowProvider(), deviceId: 'system-startup-reconcile' });
  } catch {
    // non-fatal if opened read-only in diagnostics
  }
  const rateLimiter = new PairingRateLimiter({ maxAttempts: pairingMaxAttempts, windowMs: pairingWindowMs });
  const resolvedStaticDir = staticDir ? path.resolve(staticDir) : null;

  const app = Fastify({
    logger,
    bodyLimit: 2 * 1024 * 1024,
    trustProxy: true
  });

  app.decorate('db', db);

  // Autonomous backend scheduled-checkout & midnight rollover monitor:
  // executes due scheduled checkouts independently of any connected iOS/Web client.
  let scheduledTimer = null;
  if (enableScheduledCheckoutTimer && scheduledCheckoutIntervalMs > 0) {
    scheduledTimer = setInterval(() => {
      try {
        reconcileStalePreviousDayActiveSessions(db, {
          now: nowProvider(),
          deviceId: 'system-scheduled-checkout'
        });
      } catch {
        // non-fatal background tick
      }
    }, scheduledCheckoutIntervalMs);
    if (typeof scheduledTimer.unref === 'function') {
      scheduledTimer.unref();
    }
  }
  app.addHook('onClose', async () => {
    if (scheduledTimer) {
      clearInterval(scheduledTimer);
      scheduledTimer = null;
    }
  });

  app.addHook('onSend', async (request, reply, payload) => {
    reply.header('X-Content-Type-Options', 'nosniff');
    reply.header('X-Frame-Options', 'DENY');
    reply.header('Referrer-Policy', 'no-referrer');
    reply.header('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
    reply.header('Content-Security-Policy', CSP_HEADER);
    if (isRequestSecure(request, forceSecureCookie)) {
      reply.header('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
    }
    if (!reply.getHeader('Cache-Control')) {
      reply.header('Cache-Control', 'no-store, private');
    }
    return payload;
  });

  app.addHook('onClose', async () => {
    try {
      db.pragma('wal_checkpoint(PASSIVE)');
      db.close();
    } catch {
      // ignore close errors during shutdown
    }
  });

  function getClientIp(request) {
    return String(request.headers['cf-connecting-ip'] || request.ip || 'unknown');
  }

  function requireDeviceAuth(request, reply) {
    const device = authenticateBearerToken(db, request.headers.authorization);
    if (!device) {
      reply.code(401).send({
        error: 'unauthorized',
        message: 'Phiên đăng nhập không hợp lệ hoặc thiết bị đã bị thu hồi.'
      });
      return null;
    }
    return device;
  }

  function requireWebAuth(request, reply, { requireCsrf = false } = {}) {
    const session = authenticateWebSession(db, request.headers.cookie, {
      idleTimeoutMs: webSessionIdleMs
    });
    if (!session) {
      reply.code(401).send({
        error: 'unauthorized',
        message: 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.'
      });
      return null;
    }
    if (requireCsrf) {
      if (!isSameOriginMutationAllowed(request)) {
        reply.code(403).send({
          error: 'csrf_origin_mismatch',
          message: 'Yêu cầu không hợp lệ (nguồn gốc không khớp).'
        });
        return null;
      }
      const submittedCsrf = String(request.headers['x-csrf-token'] || '');
      if (!verifyCsrfToken(session, submittedCsrf)) {
        reply.code(403).send({
          error: 'csrf_invalid',
          message: 'Phiên bảo mật không hợp lệ. Vui lòng tải lại trang.'
        });
        return null;
      }
    }
    return session;
  }

  function extractCapabilities(request) {
    const rawParts = [
      request.headers['x-il-capabilities'],
      request.query?.capabilities,
      Array.isArray(request.body?.capabilities) ? request.body.capabilities.join(',') : request.body?.capabilities
    ];
    const capSet = new Set();
    for (const part of rawParts) {
      if (!part) continue;
      for (const token of String(part).split(',')) {
        const trimmed = token.trim().toLowerCase();
        if (trimmed) capSet.add(trimmed);
      }
    }
    return capSet;
  }

  function requireIndependentSitesCapability(request, reply) {
    const capSet = extractCapabilities(request);
    if (!capSet.has('independent_sites') || !capSet.has('flexible_payroll') || !capSet.has('fixed_shifts')) {
      reply.code(426).send({
        error: 'upgrade_required',
        minVersion: '2.12.0',
        requiredCapability: 'fixed_shifts',
        message: 'Phiên bản IL Timesheet hiện tại đã cũ và chưa hỗ trợ chấm công 3 ca cố định & chu kỳ lương Thứ 2–Chủ nhật (gồm kỳ chuyển tiếp 8 ngày). Vui lòng cập nhật lên bản mới nhất để tiếp tục đồng bộ (dữ liệu và thay đổi trên máy vẫn được giữ nguyên).'
      });
      return null;
    }
    return capSet;
  }

  // Health & readiness probes (no sensitive business data)
  app.get('/health/live', async () => ({
    ok: true,
    service: 'il-timesheet',
    version: '2.12.5'
  }));

  app.get('/health/ready', async (_request, reply) => {
    try {
      const ready = checkDatabaseReady(db);
      if (!ready) {
        return reply.code(503).send({ ok: false, db: 'unavailable' });
      }
      return {
        ok: true,
        db: 'ok',
        service: 'il-timesheet',
        version: '2.12.5',
        schemaVersion: SCHEMA_VERSION
      };
    } catch {
      return reply.code(503).send({ ok: false, db: 'error' });
    }
  });

  // ============================================================
  // Native iOS API (/api/v1/*) — Unchanged Bearer Token Auth
  // ============================================================

  app.post('/api/v1/auth/pair', async (request, reply) => {
    const clientIp = getClientIp(request);
    if (!rateLimiter.checkAndConsume(clientIp)) {
      return reply.code(429).send({
        error: 'rate_limited',
        message: 'Quá nhiều lần nhập mã ghép nối. Vui lòng thử lại sau ít phút.'
      });
    }

    const body = request.body || {};
    const result = exchangePairingCode(db, {
      pairingCode: body.pairingCode,
      deviceName: body.deviceName
    });

    if (!result.ok) {
      return reply.code(401).send({
        error: result.error,
        message: result.message
      });
    }

    return {
      deviceId: result.deviceId,
      deviceName: result.deviceName,
      token: result.token,
      createdAt: result.createdAt
    };
  });

  app.get('/api/v1/auth/me', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;
    return device;
  });

  app.post('/api/v1/auth/revoke', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;
    const targetDeviceId = request.body?.deviceId || device.deviceId;
    const revokedCount = revokeDeviceToken(db, targetDeviceId);
    return {
      revoked: revokedCount > 0,
      deviceId: targetDeviceId
    };
  });

  app.post('/api/v1/sync/push', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;
    const capSet = requireIndependentSitesCapability(request, reply);
    if (!capSet) return;

    const body = request.body || {};
    const operations = Array.isArray(body.operations) ? body.operations : null;
    if (!operations) {
      return reply.code(400).send({
        error: 'invalid_request',
        message: 'Danh sách operations không hợp lệ.'
      });
    }
    if (operations.length > 500) {
      return reply.code(400).send({
        error: 'batch_too_large',
        message: 'Mỗi lần đồng bộ tối đa 500 thao tác.'
      });
    }

    return applyPushOperations(db, device.deviceId, operations, {
      atomic: false,
      now: nowProvider(),
      supportsScheduledCheckout: capSet.has('scheduled_checkout'),
      trustedImport: allowLegacyFreeformForPreV2120Tests === true
    });
  });

  app.get('/api/v1/sync/pull', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;
    const capSet = requireIndependentSitesCapability(request, reply);
    if (!capSet) return;

    const since = request.query?.since ?? 0;
    const includeShiftSchedules =
      capSet.has('shift_schedules') ||
      String(request.query?.includeShiftSchedules || '').toLowerCase() === '1' ||
      String(request.query?.includeShiftSchedules || '').toLowerCase() === 'true';
    const backfillShiftSchedules =
      String(request.query?.backfillShiftSchedules || '').toLowerCase() === '1' ||
      String(request.query?.backfillShiftSchedules || '').toLowerCase() === 'true';
    const backfillSiteOwnership =
      String(request.query?.backfillSiteOwnership || '').toLowerCase() === '1' ||
      String(request.query?.backfillSiteOwnership || '').toLowerCase() === 'true';

    return pullSince(db, since, { includeShiftSchedules, backfillShiftSchedules, backfillSiteOwnership, now: nowProvider() });
  });

  // ============================================================
  // Web Application API (/api/web/*) — HttpOnly Cookie + CSRF
  // ============================================================

  app.get('/api/web/auth/session', async (request) => {
    const session = authenticateWebSession(db, request.headers.cookie, {
      idleTimeoutMs: webSessionIdleMs
    });
    if (!session) {
      return { authenticated: false };
    }
    const activeHash = resolveConfiguredPasscodeHash({ webPasscodeHash, webPasscodeHashFile });
    const recovery = deriveWebOperatorRecoveryContext(activeHash);
    return {
      authenticated: true,
      csrfToken: session.csrfToken,
      expiresAt: session.expiresAt,
      ...(recovery ? { operatorScopeId: recovery.operatorScopeId, recoveryKey: recovery.recoveryKey } : {})
    };
  });

  app.post('/api/web/auth/login', async (request, reply) => {
    if (!isSameOriginMutationAllowed(request)) {
      return reply.code(403).send({
        error: 'csrf_origin_mismatch',
        message: 'Yêu cầu đăng nhập không hợp lệ.'
      });
    }

    const activeHash = resolveConfiguredPasscodeHash({ webPasscodeHash, webPasscodeHashFile });
    if (!activeHash) {
      return reply.code(503).send({
        error: 'web_auth_not_configured',
        message: 'Chưa cấu hình mật khẩu web trên máy chủ.'
      });
    }

    const clientIp = getClientIp(request);
    const limit = checkWebLoginRateLimit(db, clientIp, {
      perIpMax: webLoginPerIpMax,
      globalMax: webLoginGlobalMax,
      windowMs: webLoginWindowMs
    });
    if (!limit.allowed) {
      reply.header('Retry-After', String(limit.retryAfterSeconds));
      const waitMin = Math.max(1, Math.ceil(limit.retryAfterSeconds / 60));
      return reply.code(429).send({
        error: 'rate_limited',
        retryAfterSeconds: limit.retryAfterSeconds,
        message: `Quá nhiều lần nhập sai mật khẩu. Vui lòng thử lại sau ${waitMin} phút.`
      });
    }

    const submitted = typeof request.body?.passcode === 'string' ? request.body.passcode.trim() : '';
    const valid = submitted.length > 0 && submitted.length <= 128 && verifyWebPasscode(submitted, activeHash);
    if (!valid) {
      recordWebLoginFailure(db, clientIp);
      if (webLoginFailureDelayMs > 0) {
        await new Promise((resolve) => setTimeout(resolve, webLoginFailureDelayMs));
      }
      return reply.code(401).send({
        error: 'invalid_credentials',
        message: 'Mật khẩu không đúng.'
      });
    }

    // Rotate any prior session cookie cleanly on login
    const prior = authenticateWebSession(db, request.headers.cookie, { idleTimeoutMs: webSessionIdleMs });
    if (prior) {
      revokeWebSession(db, prior.tokenHash);
    }
    clearWebLoginFailuresForIp(db, clientIp);

    const session = createWebSession(db, {
      clientIp,
      userAgent: request.headers['user-agent'] || '',
      maxAgeMs: webSessionMaxAgeMs
    });
    const secure = isRequestSecure(request, forceSecureCookie);
    reply.header(
      'Set-Cookie',
      buildWebSessionCookie(session.token, {
        secure,
        clear: false,
        maxAgeSeconds: Math.floor(webSessionMaxAgeMs / 1000)
      })
    );

    const recovery = deriveWebOperatorRecoveryContext(activeHash);
    return {
      authenticated: true,
      csrfToken: session.csrfToken,
      expiresAt: session.expiresAt,
      ...(recovery ? { operatorScopeId: recovery.operatorScopeId, recoveryKey: recovery.recoveryKey } : {})
    };
  });

  app.post('/api/web/auth/logout', async (request, reply) => {
    const session = requireWebAuth(request, reply, { requireCsrf: true });
    if (!session) return;
    revokeWebSession(db, session.tokenHash);
    const secure = isRequestSecure(request, forceSecureCookie);
    reply.header('Set-Cookie', buildWebSessionCookie('', { secure, clear: true }));
    return { ok: true, authenticated: false };
  });

  app.get('/api/web/sync/pull', async (request, reply) => {
    const session = requireWebAuth(request, reply);
    if (!session) return;
    const rawSince = Number(request.query?.since ?? 0);
    const parsedSince = Number.isFinite(rawSince) && rawSince > 0 ? Math.floor(rawSince) : 0;
    const queryObj = request.query && typeof request.query === 'object' ? request.query : {};
    const hasEpochParam = Object.prototype.hasOwnProperty.call(queryObj, 'epoch');
    const rawEpoch = typeof queryObj.epoch === 'string' ? queryObj.epoch.trim() : '';
    const reconcileWin = getWebSyncReconcileWindow(db);
    const serverEpoch = reconcileWin ? buildWebSyncEpoch(reconcileWin) : null;

    // Strictly stateless, read-only reconciliation check (zero mutation to shared `web_sessions`):
    // - Lost responses never consume recovery eligibility.
    // - Multiple browser tabs sharing the same auth cookie recover independently.
    // - v2.12.5+ tabs pass `epoch=<appliedEpoch>`; any cursor >= minRepairedSeq without the
    //   matching `serverEpoch` receives an authoritative full snapshot (even when
    //   `since > reconcileThroughSeq` or `latestSeq === reconcileThroughSeq`), and returns to
    //   incremental sync as soon as the tab echoes `serverEpoch` after applying the snapshot.
    // - Pre-hotfix tabs (no `epoch` query param) recover statelessly whenever
    //   `minRepairedSeq <= since <= reconcileThroughSeq`, returning to incremental sync once
    //   they apply the snapshot and advance `since` beyond `reconcileThroughSeq`.
    let effectiveSince = parsedSince;
    if (reconcileWin && parsedSince > 0) {
      if (hasEpochParam) {
        if (parsedSince >= reconcileWin.minRepairedSeq && rawEpoch !== serverEpoch) {
          effectiveSince = 0;
        }
      } else if (
        parsedSince >= reconcileWin.minRepairedSeq &&
        parsedSince <= reconcileWin.reconcileThroughSeq
      ) {
        effectiveSince = 0;
      }
    }

    const result = pullSince(db, effectiveSince, {
      includeShiftSchedules: true,
      backfillShiftSchedules: false,
      now: nowProvider()
    });
    if (serverEpoch) {
      result.syncEpoch = serverEpoch;
    }
    return result;
  });

  app.post('/api/web/sync/push', async (request, reply) => {
    const session = requireWebAuth(request, reply, { requireCsrf: true });
    if (!session) return;

    const body = request.body || {};
    const now = nowProvider();

    if (Array.isArray(body.groups)) {
      const totalOps = body.groups.reduce((acc, g) => acc + (Array.isArray(g?.operations) ? g.operations.length : 0), 0);
      if (totalOps > 500) {
        return reply.code(400).send({
          error: 'batch_too_large',
          message: 'Mỗi lần lưu tối đa 500 thao tác.'
        });
      }
      return applyPushOperationGroups(db, 'web-operator', body.groups, {
        now,
        supportsScheduledCheckout: true,
        trustedImport: allowLegacyFreeformForPreV2120Tests === true
      });
    }

    const operations = Array.isArray(body.operations) ? body.operations : null;
    if (!operations) {
      return reply.code(400).send({
        error: 'invalid_request',
        message: 'Danh sách operations không hợp lệ.'
      });
    }
    if (operations.length > 500) {
      return reply.code(400).send({
        error: 'batch_too_large',
        message: 'Mỗi lần lưu tối đa 500 thao tác.'
      });
    }

    return applyPushOperations(db, 'web-operator', operations, {
      atomic: true,
      workerDayBaseline: body.workerDayBaseline || null,
      now,
      supportsScheduledCheckout: true,
      trustedImport: allowLegacyFreeformForPreV2120Tests === true
    });
  });

  function parseExportQuery(query) {
    const mode = query?.mode === 'weekly' ? 'weekly' : 'period';
    const isoRe = /^\d{4}-\d{2}-\d{2}$/;
    const todayVN = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Ho_Chi_Minh' }).format(new Date());
    const startDate = isoRe.test(String(query?.startDate || '')) ? String(query.startDate) : todayVN;
    const endDate = isoRe.test(String(query?.endDate || '')) ? String(query.endDate) : startDate;
    const weekStart = isoRe.test(String(query?.weekStart || '')) ? String(query.weekStart) : startDate;
    const siteId = typeof query?.siteId === 'string' && query.siteId.trim() ? query.siteId.trim() : null;
    const workerId = typeof query?.workerId === 'string' && query.workerId.trim() ? query.workerId.trim() : null;
    const includeFullCccd = String(query?.includeFullCccd || '') === '1' || String(query?.includeFullCccd || '').toLowerCase() === 'true';
    return { mode, startDate, endDate, weekStart, siteId, workerId, includeFullCccd };
  }

  app.get('/api/web/export/csv', async (request, reply) => {
    const session = requireWebAuth(request, reply);
    if (!session) return;
    reconcileStalePreviousDayActiveSessions(db, { now: nowProvider() });
    const params = parseExportQuery(request.query || {});
    const buf = generateCSV(db, params);
    const filename = params.mode === 'weekly'
      ? `IL_Timesheet_Tuan_${params.weekStart}.csv`
      : `IL_Timesheet_${params.startDate}_${params.endDate}.csv`;
    reply.header('Content-Type', 'text/csv; charset=utf-8');
    reply.header('Content-Disposition', `attachment; filename="${filename}"`);
    reply.header('Cache-Control', 'no-store, private');
    return reply.send(buf);
  });

  app.get('/api/web/export/xlsx', async (request, reply) => {
    const session = requireWebAuth(request, reply);
    if (!session) return;
    reconcileStalePreviousDayActiveSessions(db, { now: nowProvider() });
    const params = parseExportQuery(request.query || {});
    const buf = generateXLSX(db, params);
    const filename = params.mode === 'weekly'
      ? `IL_Timesheet_Ky_${params.weekStart}.xlsx`
      : `IL_Timesheet_${params.startDate}_${params.endDate}.xlsx`;
    reply.header('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    reply.header('Content-Disposition', `attachment; filename="${filename}"`);
    reply.header('Cache-Control', 'no-store, private');
    return reply.send(buf);
  });

  function parsePaymentSheetQuery(query) {
    const isoRe = /^\d{4}-\d{2}-\d{2}$/;
    const todayVN = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Ho_Chi_Minh' }).format(new Date());
    const cycleStart = isoRe.test(String(query?.cycleStart || query?.weekStart || ''))
      ? String(query.cycleStart || query.weekStart)
      : defaultPayrollCycleStartISO(todayVN);
    const siteId = typeof query?.siteId === 'string' && query.siteId.trim() ? query.siteId.trim() : null;
    return { cycleStart, siteId };
  }

  app.get('/api/web/export/payment-sheet/pdf', async (request, reply) => {
    const session = requireWebAuth(request, reply);
    if (!session) return;
    reconcileStalePreviousDayActiveSessions(db, { now: nowProvider() });
    const params = parsePaymentSheetQuery(request.query || {});
    const buf = await generateCashPaymentSheetPDF(db, params);
    const filename = `Bang_Ky_Nhan_${params.cycleStart}.pdf`;
    reply.header('Content-Type', 'application/pdf');
    reply.header('Content-Disposition', `attachment; filename="${filename}"`);
    reply.header('Cache-Control', 'no-store, private');
    return reply.send(buf);
  });

  app.get('/api/web/export/payment-sheet/xlsx', async (request, reply) => {
    const session = requireWebAuth(request, reply);
    if (!session) return;
    reconcileStalePreviousDayActiveSessions(db, { now: nowProvider() });
    const params = parsePaymentSheetQuery(request.query || {});
    const buf = generateCashPaymentSheetXLSX(db, params);
    const filename = `Bang_Ky_Nhan_${params.cycleStart}.xlsx`;
    reply.header('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    reply.header('Content-Disposition', `attachment; filename="${filename}"`);
    reply.header('Cache-Control', 'no-store, private');
    return reply.send(buf);
  });

  // ============================================================
  // Static Responsive Web Frontend (Served from backend/server/public)
  // ============================================================

  function tryServeStatic(request, reply) {
    if (!resolvedStaticDir) return false;
    const indexPath = path.join(resolvedStaticDir, 'index.html');
    if (!fs.existsSync(indexPath)) return false;

    const rawUrl = String(request.url || '/').split('?')[0];
    let decodedPath = '/';
    try {
      decodedPath = decodeURIComponent(rawUrl);
    } catch {
      return false;
    }

    const relPath = decodedPath.replace(/^\/+/, '');
    if (relPath && !relPath.includes('\0')) {
      const candidate = path.resolve(resolvedStaticDir, relPath);
      if (candidate.startsWith(resolvedStaticDir + path.sep) && fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
        const ext = path.extname(candidate).toLowerCase();
        reply.header('Content-Type', STATIC_MIME_TYPES[ext] || 'application/octet-stream');
        if (relPath.startsWith('assets/')) {
          reply.header('Cache-Control', 'public, max-age=31536000, immutable');
        } else {
          reply.header('Cache-Control', 'no-store, private');
        }
        reply.send(fs.readFileSync(candidate));
        return true;
      }
    }

    // SPA fallback for client-side routes (never for /api/* or /health/* or missing /assets/*)
    if (decodedPath.startsWith('/assets/')) {
      return false;
    }
    reply.header('Content-Type', 'text/html; charset=utf-8');
    reply.header('Cache-Control', 'no-store, private');
    reply.send(fs.readFileSync(indexPath));
    return true;
  }

  app.setNotFoundHandler((request, reply) => {
    const pathname = String(request.url || '/').split('?')[0];
    if (request.method === 'GET' && !pathname.startsWith('/api/') && !pathname.startsWith('/health/')) {
      if (tryServeStatic(request, reply)) {
        return;
      }
    }
    reply.code(404).send({
      error: 'not_found',
      message: 'Endpoint not found.'
    });
  });

  return app;
}
