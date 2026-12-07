// I8 — transactional attestation challenge store (Postgres-backed).
// persistenceClass === transactional. Production acceptance remains gated by
// I6_PRODUCTION_ACCEPTANCE (CRL + physical HW still required).
import {
  AttestationChallengeStore,
  CHALLENGE_STORE_PERSISTENCE,
  bindingKeyFrom,
} from './attestation_challenge_store.mjs';
import {randomBytes} from 'node:crypto';

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function sqlLiteral(v) {
  if (v === null || v === undefined) return 'NULL';
  if (typeof v === 'number' && Number.isFinite(v)) return String(v);
  if (typeof v === 'boolean') return v ? 'TRUE' : 'FALSE';
  if (v instanceof Date) return `'${v.toISOString()}'::timestamptz`;
  return `'${String(v).replace(/'/g, "''")}'`;
}

function mapConsumeError(e) {
  const msg = String(e?.reason || e?.message || '');
  if (/replay|consumed/i.test(msg)) denied('replay');
  if (/expired/i.test(msg)) denied('challenge expired');
  if (/binding/i.test(msg)) denied('binding mismatch');
  if (/unknown|collision/i.test(msg)) denied(/collision/i.test(msg) ? 'challenge collision' : 'challenge unknown');
  denied('challenge consume');
}

/**
 * @param {{
 *   query: (sql: string) => string|Promise<string|null>,
 *   asyncQuery?: boolean,
 * }} opts
 *   Sync query enables consumeSync/issue (unit fixtures).
 *   Live Postgres must set asyncQuery:true so sync methods fail closed
 *   without starting the SQL (avoids thenable race / accidental consume).
 */
export class TransactionalAttestationChallengeStore extends AttestationChallengeStore {
  constructor(opts = {}) {
    super({});
    if (typeof opts.query !== 'function') denied('transactional query required');
    this._query = opts.query;
    this._asyncQuery = opts.asyncQuery === true;
    this._entries = null;
  }

  _requireAsync() {
    if (this._asyncQuery) denied('use async issueAsync/consumeAsync for async query');
  }

  get durable() {
    return true;
  }

  get persistenceClass() {
    return CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL;
  }

  _load() {
    denied('transactional store has no JSON load');
  }

  _persist() {
    denied('transactional store has no JSON persist');
  }

  _issueSql(challengeHex, bound, ttl) {
    return (
      `SELECT sct_attestation_private.issue_challenge(` +
      `${sqlLiteral(challengeHex)},` +
      `${sqlLiteral(bound.accountId)},` +
      `${sqlLiteral(bound.environmentId)},` +
      `${sqlLiteral(bound.installationId)}::uuid,` +
      `${sqlLiteral(bound.sessionId)},` +
      `${sqlLiteral(bound.publicKeyHex)},` +
      `${sqlLiteral(bound.key)},` +
      `${sqlLiteral(ttl)}` +
      `)::text`
    );
  }

  _consumeSql(hex, bound, t) {
    return (
      `SELECT sct_attestation_private.consume_challenge(` +
      `${sqlLiteral(hex)},` +
      `${sqlLiteral(bound.key)},` +
      `${sqlLiteral(t)}` +
      `)::text`
    );
  }

  _result(ch, bound, expiresAt) {
    return {
      challenge: Buffer.from(ch),
      challengeHex: Buffer.from(ch).toString('hex'),
      expiresAt,
      binding: {
        accountId: bound.accountId,
        environmentId: bound.environmentId,
        installationId: bound.installationId,
        sessionId: bound.sessionId,
        publicKeyHex: bound.publicKeyHex,
        key: bound.key,
      },
    };
  }

  issue({challenge, binding, ttlMs = 5 * 60 * 1000, now = new Date()} = {}) {
    this._requireAsync();
    const bound = bindingKeyFrom(binding);
    const ch = Buffer.from(challenge ?? randomBytes(32));
    if (ch.length < 16 || ch.length > 128) denied('challenge length');
    const challengeHex = ch.toString('hex');
    const ttl = Number(ttlMs);
    if (!Number.isFinite(ttl) || ttl < 1 || ttl > 24 * 3600 * 1000) denied('challenge ttl');
    void now;
    let expText;
    try {
      expText = this._query(this._issueSql(challengeHex, bound, ttl));
    } catch (e) {
      const msg = String(e?.reason || e?.message || '');
      if (/collision/i.test(msg)) denied('challenge collision');
      denied('challenge issue');
    }
    if (expText && typeof expText.then === 'function') denied('use issueAsync for async query');
    const expiresAt = new Date(String(expText).trim());
    if (!Number.isFinite(expiresAt.getTime())) denied('challenge issue');
    return this._result(ch, bound, expiresAt);
  }

  async issueAsync(args) {
    const bound = bindingKeyFrom(args.binding);
    const ch = Buffer.from(args.challenge ?? randomBytes(32));
    if (ch.length < 16 || ch.length > 128) denied('challenge length');
    const challengeHex = ch.toString('hex');
    const ttl = Number(args.ttlMs ?? 5 * 60 * 1000);
    if (!Number.isFinite(ttl) || ttl < 1 || ttl > 24 * 3600 * 1000) denied('challenge ttl');
    let expText;
    try {
      expText = await this._query(this._issueSql(challengeHex, bound, ttl));
    } catch (e) {
      const msg = String(e?.reason || e?.message || '');
      if (/collision/i.test(msg)) denied('challenge collision');
      denied('challenge issue');
    }
    const expiresAt = new Date(String(expText).trim());
    if (!Number.isFinite(expiresAt.getTime())) denied('challenge issue');
    return this._result(ch, bound, expiresAt);
  }

  consumeSync(challengeHex, binding, now = new Date()) {
    this._requireAsync();
    const hex = String(challengeHex || '').toLowerCase();
    if (!/^[0-9a-f]{32,256}$/.test(hex)) denied('challenge hex');
    const bound = bindingKeyFrom(binding);
    const t = now instanceof Date ? now : new Date(Number(now));
    if (!Number.isFinite(t.getTime())) denied('server clock');
    let out;
    try {
      out = this._query(this._consumeSql(hex, bound, t));
    } catch (e) {
      mapConsumeError(e);
    }
    if (out && typeof out.then === 'function') denied('use consumeAsync for async query');
    if (String(out).trim() !== 'true' && String(out).trim() !== 't') denied('challenge consume');
    return {
      challenge: Buffer.from(hex, 'hex'),
      binding: {
        accountId: bound.accountId,
        environmentId: bound.environmentId,
        installationId: bound.installationId,
        sessionId: bound.sessionId,
        publicKeyHex: bound.publicKeyHex,
        key: bound.key,
      },
    };
  }

  async consumeAsync(challengeHex, binding, now = new Date()) {
    const hex = String(challengeHex || '').toLowerCase();
    if (!/^[0-9a-f]{32,256}$/.test(hex)) denied('challenge hex');
    const bound = bindingKeyFrom(binding);
    const t = now instanceof Date ? now : new Date(Number(now));
    if (!Number.isFinite(t.getTime())) denied('server clock');
    let out;
    try {
      out = await this._query(this._consumeSql(hex, bound, t));
    } catch (e) {
      mapConsumeError(e);
    }
    if (String(out).trim() !== 'true' && String(out).trim() !== 't') denied('challenge consume');
    return {
      challenge: Buffer.from(hex, 'hex'),
      binding: {
        accountId: bound.accountId,
        environmentId: bound.environmentId,
        installationId: bound.installationId,
        sessionId: bound.sessionId,
        publicKeyHex: bound.publicKeyHex,
        key: bound.key,
      },
    };
  }
}

/**
 * Sync in-process backend mirroring SQL CAS for unit tests (single process).
 * Live multi-connection homologation still requires disposable Postgres.
 */
export function createFixtureTransactionalQuery() {
  /** @type {Map<string, object>} */
  const rows = new Map();

  return (sql) => {
    const issue = sql.match(
      /issue_challenge\(\s*'([0-9a-f]+)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'::uuid\s*,\s*'([^']*)'\s*,\s*'([0-9a-f]+)'\s*,\s*'([^']*)'\s*,\s*(\d+)\s*\)/i,
    );
    if (issue) {
      const [, chal, account, env, install, session, pub, bindingKey, ttl] = issue;
      const now = Date.now();
      for (const [k, row] of [...rows.entries()]) {
        if (!row.consumedAt && row.expiresAtMs <= now) rows.delete(k);
      }
      if (rows.has(chal)) {
        const err = new Error('ATTESTATION_DENIED');
        err.reason = 'challenge collision';
        throw err;
      }
      const expiresAtMs = now + Number(ttl);
      rows.set(chal, {
        challengeHex: chal,
        bindingKey,
        accountId: account,
        environmentId: env,
        installationId: install,
        sessionId: session,
        publicKeyHex: pub,
        expiresAtMs,
        consumedAt: null,
      });
      return new Date(expiresAtMs).toISOString();
    }

    const consume = sql.match(
      /consume_challenge\(\s*'([0-9a-f]+)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'::timestamptz\s*\)/i,
    );
    if (consume) {
      const [, chal, bindingKey, nowIso] = consume;
      const t = Date.parse(nowIso);
      const row = rows.get(chal);
      if (!row) {
        const err = new Error('ATTESTATION_DENIED');
        err.reason = 'challenge unknown';
        throw err;
      }
      if (row.consumedAt) {
        const err = new Error('ATTESTATION_DENIED');
        err.reason = 'replay';
        throw err;
      }
      if (row.expiresAtMs <= t) {
        const err = new Error('ATTESTATION_DENIED');
        err.reason = 'challenge expired';
        throw err;
      }
      if (row.bindingKey !== bindingKey) {
        const err = new Error('ATTESTATION_DENIED');
        err.reason = 'binding mismatch';
        throw err;
      }
      row.consumedAt = t;
      return 'true';
    }

    denied('unsupported transactional sql');
  };
}
