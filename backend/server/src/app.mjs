import Fastify from 'fastify';
import { openDatabase, checkDatabaseReady, SCHEMA_VERSION } from './db.mjs';
import {
  authenticateBearerToken,
  exchangePairingCode,
  revokeDeviceToken,
  PairingRateLimiter
} from './auth.mjs';
import { applyPushOperations, pullSince } from './sync.mjs';

export function buildApp({
  dbPath = process.env.DB_PATH || '/app/data/il_timesheet.db',
  logger = false,
  pairingMaxAttempts = 12,
  pairingWindowMs = 15 * 60 * 1000
} = {}) {
  const db = openDatabase(dbPath);
  const rateLimiter = new PairingRateLimiter({ maxAttempts: pairingMaxAttempts, windowMs: pairingWindowMs });

  const app = Fastify({
    logger,
    bodyLimit: 2 * 1024 * 1024,
    trustProxy: true
  });

  app.decorate('db', db);

  app.addHook('onSend', async (_req, reply, payload) => {
    reply.header('X-Content-Type-Options', 'nosniff');
    reply.header('X-Frame-Options', 'DENY');
    reply.header('Cache-Control', 'no-store');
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

  // Health & readiness probes (no sensitive business data)
  app.get('/health/live', async () => ({
    ok: true,
    service: 'il-timesheet',
    version: '1.0.0'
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
        version: '1.0.0',
        schemaVersion: SCHEMA_VERSION
      };
    } catch {
      return reply.code(503).send({ ok: false, db: 'error' });
    }
  });

  // Device pairing (exchanges single-use short-lived pairing code for revocable bearer token)
  app.post('/api/v1/auth/pair', async (request, reply) => {
    const clientIp = request.headers['cf-connecting-ip'] || request.ip || 'unknown';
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

  // Authenticated device identity check
  app.get('/api/v1/auth/me', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;
    return device;
  });

  // Revoke current or specified device token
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

  // Transactional, idempotent outbox push
  app.post('/api/v1/sync/push', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;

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

    const response = applyPushOperations(db, device.deviceId, operations);
    return response;
  });

  // Authoritative delta or full-snapshot pull
  app.get('/api/v1/sync/pull', async (request, reply) => {
    const device = requireDeviceAuth(request, reply);
    if (!device) return;

    const since = request.query?.since ?? 0;
    const rawCaps = String(request.query?.capabilities || request.headers['x-il-capabilities'] || '');
    const capSet = new Set(
      rawCaps
        .split(',')
        .map((c) => c.trim().toLowerCase())
        .filter(Boolean)
    );
    const includeShiftSchedules =
      capSet.has('shift_schedules') ||
      String(request.query?.includeShiftSchedules || '').toLowerCase() === '1' ||
      String(request.query?.includeShiftSchedules || '').toLowerCase() === 'true';
    const backfillShiftSchedules =
      String(request.query?.backfillShiftSchedules || '').toLowerCase() === '1' ||
      String(request.query?.backfillShiftSchedules || '').toLowerCase() === 'true';

    return pullSince(db, since, { includeShiftSchedules, backfillShiftSchedules });
  });

  // Reject any unexpected routes cleanly (no web admin UI)
  app.setNotFoundHandler((_request, reply) => {
    reply.code(404).send({
      error: 'not_found',
      message: 'Endpoint not found.'
    });
  });

  return app;
}
