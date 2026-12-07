#!/usr/bin/env node
// I16: consolidated secret/credential scan for R3.6-F4 tip.
// Coverage: application/source, supabase/, lib/, android/, tool/ci/,
// .github/workflows & configs, docs, and other text files in the tip tree.
// Companion workflow also scans pertinent branch history patch (+) lines.
// Artifacts/logs generated only on runners are not in-tree; CI logs must not
// echo secrets (scanner findings never print matched values).
// Reports rule id + path + line number only — never prints matched secret values.

import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep } from 'node:path';

const ROOT = process.cwd();
const MAX_FILE_BYTES = 1_500_000;

const SKIP_DIR = new Set([
  '.git',
  'node_modules',
  '.dart_tool',
  'build',
  '.idea',
  '.vscode',
  'Pods',
  'DerivedData',
  'coverage',
  'android/.gradle',
  'android/app/build',
]);

const SKIP_EXT = new Set([
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.ico',
  '.jar',
  '.aar',
  '.apk',
  '.aab',
  '.so',
  '.dylib',
  '.bin',
  '.pdf',
  '.zip',
  '.gz',
  '.ttf',
  '.otf',
  '.woff',
  '.woff2',
  '.lock',
]);

/** High-confidence credential patterns. */
const RULES = [
  {
    id: 'PEM_PRIVATE_KEY',
    re: /-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----/,
  },
  {
    id: 'AWS_ACCESS_KEY_ID',
    re: /\bAKIA[0-9A-Z]{16}\b/,
  },
  {
    id: 'GITHUB_PAT',
    re: /\bghp_[A-Za-z0-9]{36}\b/,
  },
  {
    id: 'GITHUB_FINE_GRAINED',
    re: /\bgithub_pat_[A-Za-z0-9_]{20,}\b/,
  },
  {
    id: 'SLACK_TOKEN',
    re: /\bxox[baprs]-[A-Za-z0-9-]{10,}\b/,
  },
  {
    id: 'STRIPE_LIVE_KEY',
    re: /\bsk_live_[A-Za-z0-9]{16,}\b/,
  },
  {
    id: 'GOOGLE_API_KEY',
    re: /\bAIza[0-9A-Za-z_-]{35}\b/,
  },
  {
    id: 'JWT_WITH_SECRETISH',
    // Full JWT only when payload looks like a real token dump (three base64url parts, long).
    re: /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{20,}\b/,
  },
  {
    id: 'SUPABASE_SERVICE_ROLE_JWT',
    // service_role JWT often starts with eyJ and contains role claim — flag long assigned literals.
    re: /service_role["'\s:=]+eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}/i,
  },
  {
    id: 'GENERIC_ASSIGNED_SECRET',
    re: /(?:api[_-]?key|secret[_-]?key|private[_-]?key|access[_-]?token)\s*[:=]\s*["'][A-Za-z0-9\/+=_\-]{24,}["']/i,
  },
];

/**
 * Documentation / fixture lines that mention forbidden concepts without embedding live secrets.
 * Matched by path suffix + rule id + line hash of the *raw line* (not the secret).
 */
const ALLOWLIST = new Set([
  // Intentionally empty at bootstrap — populate only with line hashes after review.
]);

function shouldSkipDir(rel) {
  const parts = rel.split(sep);
  if (parts.some((p) => SKIP_DIR.has(p))) return true;
  if (rel.startsWith('android' + sep + '.gradle')) return true;
  // Large binary JSON screenshots from prior sessions
  if (rel.startsWith('cdp-response-')) return true;
  return false;
}

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    const abs = join(dir, name);
    const rel = relative(ROOT, abs);
    let st;
    try {
      st = statSync(abs);
    } catch {
      continue;
    }
    if (st.isDirectory()) {
      if (shouldSkipDir(rel)) continue;
      walk(abs, out);
      continue;
    }
    if (!st.isFile()) continue;
    if (st.size > MAX_FILE_BYTES) continue;
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.slice(dot).toLowerCase() : '';
    if (SKIP_EXT.has(ext)) continue;
    out.push(abs);
  }
  return out;
}

function lineFingerprint(rel, ruleId, lineNo, line) {
  return createHash('sha256')
    .update(`${rel}|${ruleId}|${lineNo}|${line.trim()}`)
    .digest('hex')
    .slice(0, 16);
}

function scanFile(abs) {
  const rel = relative(ROOT, abs).split(sep).join('/');
  let text;
  try {
    text = readFileSync(abs, 'utf8');
  } catch {
    return [];
  }
  // Skip obvious binary.
  if (text.includes('\u0000')) return [];
  const findings = [];
  const lines = text.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    // Skip allowlist comment markers in docs that discuss patterns.
    if (line.includes('I16_SECRET_SCAN_IGNORE')) continue;
    for (const rule of RULES) {
      if (!rule.re.test(line)) continue;
      const fp = lineFingerprint(rel, rule.id, i + 1, line);
      if (ALLOWLIST.has(fp)) continue;
      findings.push({
        rule: rule.id,
        path: rel,
        line: i + 1,
        fingerprint: fp,
      });
    }
  }
  return findings;
}

function selfTest() {
  // Synthetic values assembled from fragments so this source file itself
  // does not contain contiguous high-confidence credential literals.
  const samples = [
    ['PEM_PRIVATE_KEY', ['-----BEGIN ', 'RSA ', 'PRIVATE KEY-----'].join('')],
    ['AWS_ACCESS_KEY_ID', 'id=' + 'AKIA' + 'IOSFODNN7EXAMPLE'],
    ['GITHUB_PAT', 'token=' + 'ghp_' + '0'.repeat(36)],
    ['GOOGLE_API_KEY', 'key=' + 'AIza' + 'SyAabcdefghijklmnopqrstuvwxyz012345'],
    ['STRIPE_LIVE_KEY', 'sk_' + 'live_' + '0123456789abcdef'],
  ];
  let failed = 0;
  for (const [id, sample] of samples) {
    const rule = RULES.find((r) => r.id === id);
    if (!rule || !rule.re.test(sample)) {
      console.error(`SELFTEST_MISS rule=${id}`);
      failed++;
    }
  }
  if (failed) {
    console.error('FAIL: R3.6-F4 I16 secret scan self-test');
    process.exit(1);
  }
  console.log('PASS: R3.6-F4 I16 secret scan self-test (SELFTEST_OK)');
}

function main() {
  if (process.argv.includes('--self-test')) {
    selfTest();
    return;
  }

  const files = walk(ROOT);
  const findings = [];
  for (const f of files) findings.push(...scanFile(f));

  // Deduplicate identical rule/path/line
  const seen = new Set();
  const unique = [];
  for (const f of findings) {
    const k = `${f.rule}|${f.path}|${f.line}`;
    if (seen.has(k)) continue;
    seen.add(k);
    unique.push(f);
  }

  // Sort for stable CI logs
  unique.sort((a, b) =>
    a.path === b.path
      ? a.line - b.line || a.rule.localeCompare(b.rule)
      : a.path.localeCompare(b.path),
  );

  console.log(`I16 secret scan: files=${files.length} findings=${unique.length}`);
  for (const f of unique) {
    // Never print the secret value — only metadata.
    console.log(`FINDING rule=${f.rule} path=${f.path} line=${f.line} fp=${f.fingerprint}`);
  }

  if (unique.length > 0) {
    console.error('FAIL: R3.6-F4 I16 secret scan found high-confidence credential patterns');
    process.exit(1);
  }
  console.log('PASS: R3.6-F4 I16 secret scan clean (no high-confidence credentials reported)');
}

main();
