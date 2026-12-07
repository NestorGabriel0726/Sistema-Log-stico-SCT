// Mandatory attestation challenge store: pre-issued, bound, expiring, single-use.
//
// Atomicity / persistence classes (C10) — do not conflate these:
// 1. in-process atomicity: single Node event-loop Map + promise chain
// 2. process-restart persistence: optional JSON file (rename replace)
// 3. multi-process atomicity: NOT provided by JSON file I/O
// 4. production transactional persistence: see TransactionalAttestationChallengeStore (I8)
//    Production acceptance remains blocked by I6_PRODUCTION_ACCEPTANCE (CRL + HW + gate).
//
// process-local JSON is never equivalent to a distributed transactional store.
import {randomBytes} from 'node:crypto';
import {existsSync, readFileSync, renameSync, writeFileSync, mkdirSync} from 'node:fs';
import {dirname} from 'node:path';

export const CHALLENGE_STORE_PERSISTENCE = Object.freeze({
  MEMORY: 'memory',
  PROCESS_LOCAL_JSON: 'process-local-json',
  TRANSACTIONAL: 'transactional',
});

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function requireNonEmptyString(value, label, {max = 128, pattern} = {}) {
  if (typeof value !== 'string') denied(`${label} required`);
  const trimmed = value.trim();
  if (trimmed.length < 1 || trimmed.length > max) denied(`${label} required`);
  if (/[\u0000-\u001f\u007f]/.test(trimmed)) denied(`${label} format`);
  if (pattern && !pattern.test(trimmed)) denied(`${label} format`);
  return trimmed;
}

const INSTALLATION_UUID =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/**
 * Unambiguous binding identity: canonical JSON object (not '|' concatenation).
 * Pipe-joining is ambiguous for values that contain '|'.
 */
export function canonicalBindingIdentity(fields) {
  return JSON.stringify({
    accountId: fields.accountId,
    environmentId: fields.environmentId,
    installationId: fields.installationId,
    sessionId: fields.sessionId,
    publicKeyHex: fields.publicKeyHex,
  });
}

export function bindingKeyFrom(binding) {
  if (!binding || typeof binding !== 'object') denied('binding required');
  const accountId = requireNonEmptyString(binding.accountId, 'accountId');
  const environmentId = requireNonEmptyString(binding.environmentId, 'environmentId');
  const installationId = requireNonEmptyString(binding.installationId, 'installationId', {
    pattern: INSTALLATION_UUID,
  }).toLowerCase();
  const sessionId = requireNonEmptyString(binding.sessionId, 'sessionId');
  const publicKeyHex = requireNonEmptyString(binding.publicKeyHex, 'publicKeyHex', {
    max: 130,
    pattern: /^[0-9a-f]{130}$/i,
  }).toLowerCase();
  const fields = {accountId, environmentId, installationId, sessionId, publicKeyHex};
  return {
    ...fields,
    key: canonicalBindingIdentity(fields),
  };
}

/**
 * Server-authoritative challenge store.
 * issue() must run before verify; verify consumes with in-process atomicity.
 * `now` must be the server-authoritative clock (tests may inject).
 */
export class AttestationChallengeStore {
  /**
   * @param {{path?: string}} [opts] path enables process-local JSON persistence only
   */
  constructor(opts = {}) {
    this.path = opts.path || null;
    /** @type {Map<string, object>} */
    this._entries = new Map();
    this._lock = Promise.resolve();
    if (this.path) this._load();
  }

  /** True for any on-disk path; does NOT imply transactional durability. */
  get durable() {
    return Boolean(this.path);
  }

  /**
   * Persistence class for production gating.
   * JSON file → process-local-json (never transactional).
   */
  get persistenceClass() {
    if (!this.path) return CHALLENGE_STORE_PERSISTENCE.MEMORY;
    return CHALLENGE_STORE_PERSISTENCE.PROCESS_LOCAL_JSON;
  }

  _load() {
    if (!this.path || !existsSync(this.path)) return;
    let raw;
    try {
      raw = JSON.parse(readFileSync(this.path, 'utf8'));
    } catch {
      denied('challenge store corrupt');
    }
    if (!raw || typeof raw !== 'object' || raw.version !== 1 || !Array.isArray(raw.entries)) {
      denied('challenge store corrupt');
    }
    this._entries.clear();
    for (const e of raw.entries) {
      if (!e || typeof e.challengeHex !== 'string') denied('challenge store corrupt');
      this._entries.set(e.challengeHex, {
        challengeHex: e.challengeHex,
        challenge: Buffer.from(e.challengeHex, 'hex'),
        expiresAtMs: Number(e.expiresAtMs),
        consumed: Boolean(e.consumed),
        binding: e.binding,
      });
    }
  }

  _persist() {
    if (!this.path) return;
    mkdirSync(dirname(this.path), {recursive: true, mode: 0o700});
    const payload = {
      version: 1,
      persistenceClass: CHALLENGE_STORE_PERSISTENCE.PROCESS_LOCAL_JSON,
      // Explicit: not multi-process atomic / not transactional.
      multiProcessAtomic: false,
      transactional: false,
      entries: [...this._entries.values()].map((e) => ({
        challengeHex: e.challengeHex,
        expiresAtMs: e.expiresAtMs,
        consumed: e.consumed,
        binding: e.binding,
      })),
    };
    const tmp = `${this.path}.tmp`;
    writeFileSync(tmp, `${JSON.stringify(payload)}\n`, {mode: 0o600});
    renameSync(tmp, this.path);
  }

  issue({
    challenge,
    binding,
    ttlMs = 5 * 60 * 1000,
    now = new Date(),
  } = {}) {
    const bound = bindingKeyFrom(binding);
    const ch = Buffer.from(challenge ?? randomBytes(32));
    if (ch.length < 16 || ch.length > 128) denied('challenge length');
    const challengeHex = ch.toString('hex');
    if (this._entries.has(challengeHex)) denied('challenge collision');
    const base = now instanceof Date ? now.getTime() : Number(now);
    if (!Number.isFinite(base)) denied('server clock');
    const ttl = Number(ttlMs);
    if (!Number.isFinite(ttl) || ttl < 1 || ttl > 24 * 3600 * 1000) denied('challenge ttl');
    const expiresAtMs = base + ttl;
    const entry = {
      challengeHex,
      challenge: Buffer.from(ch),
      expiresAtMs,
      consumed: false,
      binding: {
        accountId: bound.accountId,
        environmentId: bound.environmentId,
        installationId: bound.installationId,
        sessionId: bound.sessionId,
        publicKeyHex: bound.publicKeyHex,
        key: bound.key,
      },
    };
    this._entries.set(challengeHex, entry);
    this._persist();
    return {
      challenge: Buffer.from(ch),
      challengeHex,
      expiresAt: new Date(expiresAtMs),
      binding: {...entry.binding},
    };
  }

  /** In-process serialization for concurrent async consumers (not multi-process). */
  async consumeAsync(challengeHex, binding, now = new Date()) {
    const run = this._lock.then(() => this.consumeSync(challengeHex, binding, now));
    this._lock = run.then(
      () => undefined,
      () => undefined,
    );
    return run;
  }

  consumeSync(challengeHex, binding, now = new Date()) {
    const hex = String(challengeHex || '').toLowerCase();
    if (!/^[0-9a-f]{32,256}$/.test(hex)) denied('challenge hex');
    const bound = bindingKeyFrom(binding);
    const entry = this._entries.get(hex);
    if (!entry) denied('challenge unknown');
    if (entry.consumed) denied('replay');
    const t = now instanceof Date ? now.getTime() : Number(now);
    if (!Number.isFinite(t)) denied('server clock');
    if (t > entry.expiresAtMs) denied('challenge expired');
    if (entry.binding.key !== bound.key) denied('binding mismatch');
    entry.consumed = true;
    this._persist();
    return {
      challenge: Buffer.from(entry.challenge),
      binding: {...entry.binding},
    };
  }
}
