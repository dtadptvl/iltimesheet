import crypto from 'node:crypto';

const PAIRING_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

export function sha256Hex(value) {
  return crypto.createHash('sha256').update(value, 'utf8').digest('hex');
}

export function normalizePairingCode(raw) {
  return String(raw || '')
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '');
}

export function generatePairingCode(db, { ttlMinutes = 30, label = '' } = {}) {
  const bytes = crypto.randomBytes(8);
  let raw = '';
  for (let i = 0; i < 8; i++) {
    raw += PAIRING_ALPHABET[bytes[i] % PAIRING_ALPHABET.length];
  }
  const formatted = `${raw.slice(0, 4)}-${raw.slice(4, 8)}`;
  const now = new Date();
  const expiresAt = new Date(now.getTime() + ttlMinutes * 60 * 1000);

  db.prepare(`
    INSERT INTO pairing_codes (code_hash, label, created_at, expires_at)
    VALUES (?, ?, ?, ?)
  `).run(sha256Hex(raw), label, now.toISOString(), expiresAt.toISOString());

  return {
    pairingCode: formatted,
    expiresAt: expiresAt.toISOString(),
    label
  };
}

export function exchangePairingCode(db, { pairingCode, deviceName }) {
  const normalized = normalizePairingCode(pairingCode);
  if (normalized.length < 6) {
    return { ok: false, error: 'invalid_pairing_code', message: 'Mã ghép nối không hợp lệ.' };
  }

  const codeHash = sha256Hex(normalized);
  const nowIso = new Date().toISOString();

  const tx = db.transaction(() => {
    const row = db.prepare('SELECT * FROM pairing_codes WHERE code_hash = ?').get(codeHash);
    if (!row) {
      return { ok: false, error: 'invalid_pairing_code', message: 'Mã ghép nối không đúng.' };
    }
    if (row.consumed_at) {
      return { ok: false, error: 'pairing_code_used', message: 'Mã ghép nối đã được sử dụng.' };
    }
    if (row.expires_at < nowIso) {
      return { ok: false, error: 'pairing_code_expired', message: 'Mã ghép nối đã hết hạn. Hãy tạo mã mới trên máy chủ.' };
    }

    const deviceId = crypto.randomUUID();
    const token = `ilt_${crypto.randomBytes(32).toString('base64url')}`;
    const tokenHash = sha256Hex(token);
    const cleanName = String(deviceName || 'iPhone').trim().slice(0, 120) || 'iPhone';

    db.prepare(`
      INSERT INTO device_tokens (device_id, device_name, token_hash, created_at, last_seen_at)
      VALUES (?, ?, ?, ?, ?)
    `).run(deviceId, cleanName, tokenHash, nowIso, nowIso);

    db.prepare(`
      UPDATE pairing_codes
      SET consumed_at = ?, consumed_by_device_id = ?
      WHERE code_hash = ?
    `).run(nowIso, deviceId, codeHash);

    return {
      ok: true,
      deviceId,
      deviceName: cleanName,
      token,
      createdAt: nowIso
    };
  });

  return tx();
}

export function authenticateBearerToken(db, authorizationHeader) {
  if (!authorizationHeader || typeof authorizationHeader !== 'string') {
    return null;
  }
  const match = authorizationHeader.match(/^Bearer\s+(.+)$/i);
  if (!match) return null;

  const rawToken = match[1].trim();
  if (!rawToken) return null;

  const tokenHash = sha256Hex(rawToken);
  const device = db.prepare(`
    SELECT device_id, device_name, created_at, last_seen_at, revoked_at
    FROM device_tokens
    WHERE token_hash = ?
  `).get(tokenHash);

  if (!device || device.revoked_at) {
    return null;
  }

  const nowIso = new Date().toISOString();
  db.prepare('UPDATE device_tokens SET last_seen_at = ? WHERE device_id = ?').run(nowIso, device.device_id);

  return {
    deviceId: device.device_id,
    deviceName: device.device_name,
    createdAt: device.created_at,
    lastSeenAt: nowIso
  };
}

export function revokeDeviceToken(db, deviceId) {
  const nowIso = new Date().toISOString();
  if (deviceId === 'all') {
    const info = db.prepare('UPDATE device_tokens SET revoked_at = ? WHERE revoked_at IS NULL').run(nowIso);
    return info.changes;
  }
  const info = db.prepare('UPDATE device_tokens SET revoked_at = ? WHERE device_id = ? AND revoked_at IS NULL').run(nowIso, deviceId);
  return info.changes;
}

export function listDeviceTokens(db) {
  return db.prepare(`
    SELECT device_id AS deviceId, device_name AS deviceName, created_at AS createdAt, last_seen_at AS lastSeenAt, revoked_at AS revokedAt
    FROM device_tokens
    ORDER BY created_at DESC
  `).all();
}

/**
 * Simple in-memory sliding-window rate limiter for pairing endpoint.
 */
export class PairingRateLimiter {
  constructor({ maxAttempts = 12, windowMs = 15 * 60 * 1000 } = {}) {
    this.maxAttempts = maxAttempts;
    this.windowMs = windowMs;
    this.buckets = new Map();
  }

  checkAndConsume(ip) {
    const now = Date.now();
    const key = String(ip || 'unknown');
    const cutoff = now - this.windowMs;
    const recent = (this.buckets.get(key) || []).filter((ts) => ts > cutoff);
    if (recent.length >= this.maxAttempts) {
      this.buckets.set(key, recent);
      return false;
    }
    recent.push(now);
    this.buckets.set(key, recent);
    return true;
  }
}
