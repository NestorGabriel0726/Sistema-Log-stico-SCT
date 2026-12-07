// Mandatory attestation challenge store: pre-issued, bound, expiring, single-use.
// In-memory is allowed for experimental tests. Durable persistence is required
// before production acceptance (see I6_PRODUCTION_ACCEPTANCE).
import {randomBytes} from 'node:crypto';
import {existsSync, readFileSync, renameSync, writeFileSync, mkdirSync} from 'node:fs';
import {dirname} from 'node:path';

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function requireNonEmptyString(value, label) {
  if (typeof value !== 'string' || value.trim().length < 1) denied(`${label} required`);
  return value.trim();
}

function bindingKeyFrom(binding) {
  if (!binding || typeof binding !== 'object') denied('binding required');
  const accountId = requireNonEmptyString(binding.accountId, 'accountId');
  const environmentId = requireNonEmptyString(binding.environmentId, 'environmentId');
  const installationId = requireNonEmptyString(binding.installationId, 'installationId');
  const sessionId = requireNonEmptyString(binding.sessionId, 'sessionId');
  const publicKeyHex = requireNonEmptyString(binding.publicKeyHex, 'publicKeyHex');
  if (!/^[0-9a-f]{130}$/.test(publicKeyHex)) denied('publicKeyHex');
  return {
    accountId,
    environmentId,
    installationId,
    sessionId,
    publicKeyHex,
    key: [accountId, environmentId, installationId, sessionId, publicKeyHex].join('|'),
  };
}

/**
 * Server-authoritative challenge store.
 * issue() must run before verify; verify consumes atomically.
 */
export class AttestationChallengeStore {
  /**
   * @param {{path?: string}} [opts] path enables durable JSON persistence
   */
  constructor(opts = {}) {
    this.path = opts.path || null;
    /** @type {Map<string, object>} */
    this._entries = new Map();
    this._lock = Promise.resolve();
    if (this.path) this._load();
  }

  get durable() {
    return Boolean(this.path);
  }

  _load() {
    if (!this.path || !existsSync(this.path)) return;
    const raw = JSON.parse(readFileSync(this.path, 'utf8'));
    if (!raw || typeof raw !== 'object' || !Array.isArray(raw.entries)) {
      denied('challenge store corrupt');
    }
    this._entries.clear();
    for (const e of raw.entries) {
      this._entries.set(e.challengeHex, {
        ...e,
        challenge: Buffer.from(e.challengeHex, 'hex'),
        expiresAtMs: Number(e.expiresAtMs),
        consumed: Boolean(e.consumed),
      });
    }
  }

  _persist() {
    if (!this.path) return;
    mkdirSync(dirname(this.path), {recursive: true});
    const payload = {
      version: 1,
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

  /**
   * Issue a challenge bound to F3 identity context before attestation verify.
   */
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
    const expiresAtMs = (now instanceof Date ? now.getTime() : Number(now)) + Number(ttlMs);
    if (!Number.isFinite(expiresAtMs) || ttlMs < 1) denied('challenge ttl');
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

  /**
   * Atomically validate binding/expiry and mark consumed.
   * Serialized via promise chain for concurrent callers.
   */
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

export {bindingKeyFrom};
