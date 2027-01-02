import crypto from 'node:crypto';
import { sha256Hex } from './auth.mjs';

export const WEB_SESSION_COOKIE_NAME = 'il_session';

const SCRYPT_N = 16384;
const SCRYPT_R = 8;
const SCRYPT_P = 1;
const SCRYPT_KEYLEN = 64;

/**
 * Hashes a passcode with scrypt and a 16-byte random salt.
 * Output format: scrypt$N$r$p$saltHex$hashHex
 */
export function hashWebPasscode(passcode) {
  const raw = String(passcode ?? '');
  if (!raw) {
    throw new Error('Passcode cannot be empty');
  }
  const salt = crypto.randomBytes(16);
  const derived = crypto.scryptSync(raw, salt, SCRYPT_KEYLEN, {
    N: SCRYPT_N,
    r: SCRYPT_R,
    p: SCRYPT_P,
    maxmem: 64 * 1024 * 1024
  });
  return `scrypt$${SCRYPT_N}$${SCRYPT_R}$${SCRYPT_P}$${salt.toString('hex')}$${derived.toString('hex')}`;
}

/**
 * Verifies a submitted passcode against a stored scrypt hash using constant-time comparison.
 */
export function verifyWebPasscode(passcode, storedHash) {
  if (typeof passcode !== 'string' || typeof storedHash !== 'string' || !storedHash) {
    return false;
  }
  const parts = storedHash.trim().split('$');
  if (parts.length !== 6 || parts[0] !== 'scrypt') {
    return false;
  }
  const N = Number(parts[1]);
  const r = Number(parts[2]);
  const p = Number(parts[3]);
  if (!Number.isInteger(N) || !Number.isInteger(r) || !Number.isInteger(p) || N < 1024) {
    return false;
  }
  try {
    const salt = Buffer.from(parts[4], 'hex');
    const expected = Buffer.from(parts[5], 'hex');
    if (salt.length < 8 || expected.length < 16) return false;
    const derived = crypto.scryptSync(passcode, salt, expected.length, {
      N,
      r,
      p,
      maxmem: 128 * 1024 * 1024
    });
    if (derived.length !== expected.length) return false;
    return crypto.timingSafeEqual(derived, expected);
  } catch {
    return false;
  }
}

function hashClientIp(ip) {
  return sha256Hex(`ip:${String(ip || 'unknown').trim().toLowerCase()}`);
}

/**
 * Enforces both per-IP and global sliding-window brute-force limits in SQLite
 * so distributed multi-IP attacks against a 6-digit passcode are blocked and persist across restarts.
 */
export function checkWebLoginRateLimit(
  db,
  clientIp,
  { perIpMax = 5, globalMax = 15, windowMs = 15 * 60 * 1000, nowMs = Date.now() } = {}
) {
  const cutoff = nowMs - windowMs;
  db.prepare('DELETE FROM web_login_failures WHERE created_at < ?').run(cutoff);

  const ipHash = hashClientIp(clientIp);
  const ipStats = db.prepare(`
    SELECT COUNT(*) AS count, MIN(created_at) AS oldest
    FROM web_login_failures
    WHERE ip_hash = ? AND created_at >= ?
  `).get(ipHash, cutoff);

  if (Number(ipStats?.count || 0) >= perIpMax) {
    const retryAfterSeconds = Math.max(1, Math.ceil((Number(ipStats.oldest) + windowMs - nowMs) / 1000));
    return { allowed: false, scope: 'ip', retryAfterSeconds };
  }

  const globalStats = db.prepare(`
    SELECT COUNT(*) AS count, MIN(created_at) AS oldest
    FROM web_login_failures
    WHERE created_at >= ?
  `).get(cutoff);

  if (Number(globalStats?.count || 0) >= globalMax) {
    const retryAfterSeconds = Math.max(1, Math.ceil((Number(globalStats.oldest) + windowMs - nowMs) / 1000));
    return { allowed: false, scope: 'global', retryAfterSeconds };
  }

  return { allowed: true, scope: null, retryAfterSeconds: 0 };
}

export function recordWebLoginFailure(db, clientIp, { nowMs = Date.now() } = {}) {
  const ipHash = hashClientIp(clientIp);
  db.prepare('INSERT INTO web_login_failures (ip_hash, created_at) VALUES (?, ?)').run(ipHash, nowMs);
}

export function clearWebLoginFailuresForIp(db, clientIp) {
  const ipHash = hashClientIp(clientIp);
  db.prepare('DELETE FROM web_login_failures WHERE ip_hash = ?').run(ipHash);
}

export function createWebSession(
  db,
  { clientIp = 'unknown', userAgent = '', maxAgeMs = 12 * 60 * 60 * 1000, now = new Date() } = {}
) {
  const token = crypto.randomBytes(32).toString('base64url');
  const tokenHash = sha256Hex(token);
  const csrfToken = crypto.randomBytes(32).toString('base64url');
  const nowIso = now.toISOString();
  const expiresAt = new Date(now.getTime() + maxAgeMs).toISOString();
  const ipHint = hashClientIp(clientIp).slice(0, 16);
  const uaHash = sha256Hex(String(userAgent || '').slice(0, 256)).slice(0, 16);

  // Prune expired/revoked old sessions periodically
  db.prepare('DELETE FROM web_sessions WHERE expires_at < ? OR revoked_at IS NOT NULL').run(nowIso);

  db.prepare(`
    INSERT INTO web_sessions (token_hash, csrf_token, created_at, last_seen_at, expires_at, revoked_at, ip_hint, ua_hash)
    VALUES (?, ?, ?, ?, ?, NULL, ?, ?)
  `).run(tokenHash, csrfToken, nowIso, nowIso, expiresAt, ipHint, uaHash);

  return { token, tokenHash, csrfToken, createdAt: nowIso, expiresAt };
}

export function parseCookieHeader(cookieHeader) {
  const result = Object.create(null);
  if (!cookieHeader || typeof cookieHeader !== 'string') return result;
  for (const part of cookieHeader.split(';')) {
    const idx = part.indexOf('=');
    if (idx <= 0) continue;
    const key = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    if (key && key !== '__proto__' && key !== 'constructor' && key !== 'prototype') {
      try {
        result[key] = decodeURIComponent(val);
      } catch {
        result[key] = val;
      }
    }
  }
  return result;
}

export function authenticateWebSession(
  db,
  cookieHeader,
  { idleTimeoutMs = 4 * 60 * 60 * 1000, now = new Date() } = {}
) {
  const cookies = parseCookieHeader(cookieHeader);
  const rawToken = cookies[WEB_SESSION_COOKIE_NAME];
  if (!rawToken || rawToken.length < 24) {
    return null;
  }

  const tokenHash = sha256Hex(rawToken);
  const row = db.prepare(`
    SELECT token_hash, csrf_token, created_at, last_seen_at, expires_at, revoked_at, reconciled_repair_seq
    FROM web_sessions
    WHERE token_hash = ?
  `).get(tokenHash);

  if (!row || row.revoked_at) {
    return null;
  }

  const nowMs = now.getTime();
  const expiresMs = Date.parse(row.expires_at);
  const lastSeenMs = Date.parse(row.last_seen_at);
  if (!Number.isFinite(expiresMs) || nowMs >= expiresMs) {
    revokeWebSession(db, tokenHash, now);
    return null;
  }
  if (Number.isFinite(lastSeenMs) && nowMs - lastSeenMs > idleTimeoutMs) {
    revokeWebSession(db, tokenHash, now);
    return null;
  }

  const nowIso = now.toISOString();
  db.prepare('UPDATE web_sessions SET last_seen_at = ? WHERE token_hash = ?').run(nowIso, tokenHash);

  return {
    tokenHash: row.token_hash,
    csrfToken: row.csrf_token,
    createdAt: row.created_at,
    lastSeenAt: nowIso,
    expiresAt: row.expires_at,
    reconciledRepairSeq: Number(row.reconciled_repair_seq || 0)
  };
}

export function markWebSessionReconciledRepairSeq(db, tokenHash, seq) {
  if (!tokenHash) return 0;
  const target = Math.max(0, Math.floor(Number(seq || 0)));
  const info = db
    .prepare(
      'UPDATE web_sessions SET reconciled_repair_seq = MAX(COALESCE(reconciled_repair_seq, 0), ?) WHERE token_hash = ?'
    )
    .run(target, tokenHash);
  return info.changes;
}

export function revokeWebSession(db, tokenHash, now = new Date()) {
  if (!tokenHash) return 0;
  const info = db.prepare('UPDATE web_sessions SET revoked_at = ? WHERE token_hash = ? AND revoked_at IS NULL')
    .run(now.toISOString(), tokenHash);
  return info.changes;
}

export function verifyCsrfToken(session, submittedToken) {
  if (!session?.csrfToken || typeof submittedToken !== 'string' || !submittedToken) {
    return false;
  }
  const a = Buffer.from(session.csrfToken, 'utf8');
  const b = Buffer.from(submittedToken, 'utf8');
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

export function buildWebSessionCookie(token, { secure = true, clear = false, maxAgeSeconds = 12 * 60 * 60 } = {}) {
  const attrs = [
    `${WEB_SESSION_COOKIE_NAME}=${clear ? '' : encodeURIComponent(token)}`,
    'Path=/',
    'HttpOnly',
    'SameSite=Strict'
  ];
  if (secure) {
    attrs.push('Secure');
  }
  if (clear) {
    attrs.push('Max-Age=0');
  } else if (Number.isFinite(maxAgeSeconds) && maxAgeSeconds > 0) {
    attrs.push(`Max-Age=${Math.floor(maxAgeSeconds)}`);
  }
  return attrs.join('; ');
}

/**
 * Derives a non-reversible operator storage scope ID and an authenticated-only AES-256-GCM
 * recovery key from the configured server-side passcode hash so unresolved Web operations
 * can survive logout encrypted at rest while remaining strictly isolated per operator identity.
 * Never exposes the passcode, hash, or session credentials.
 */
export function deriveWebOperatorRecoveryContext(passcodeHash) {
  const clean = String(passcodeHash || '').trim();
  if (!clean) return null;
  const operatorScopeId = crypto
    .createHmac('sha256', clean)
    .update('il-timesheet:web-operator-scope:v1')
    .digest('hex')
    .slice(0, 24);
  const recoveryKey = crypto
    .createHmac('sha256', clean)
    .update('il-timesheet:web-unresolved-recovery-aes256:v1')
    .digest('base64');
  return { operatorScopeId, recoveryKey };
}
