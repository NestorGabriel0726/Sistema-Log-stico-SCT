// Build isolated experimental Android Key Attestation certificate chains.
// These are NEVER production trust anchors. Requires openssl on PATH.
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash, generateKeyPairSync} from 'node:crypto';
import {
  encodeKeyDescription,
  SECURITY_LEVEL,
  VERIFIED_BOOT_STATE,
} from './attestation_asn1.mjs';

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, {encoding: 'utf8', ...opts});
  if (r.status !== 0) {
    throw new Error(`openssl failed: ${cmd} ${args.join(' ')}\n${r.stderr || r.stdout}`);
  }
  return r.stdout;
}

function pemToDer(pem) {
  const b64 = pem.replace(/-----BEGIN CERTIFICATE-----/, '')
    .replace(/-----END CERTIFICATE-----/, '')
    .replace(/\s+/g, '');
  return Buffer.from(b64, 'base64');
}

export function createExperimentalAttestationFixture({
  challenge,
  packageName = 'com.sct.fixture',
  signingCertDigest = createHash('sha256').update('sct-fixture-signer').digest(),
  attestationSecurityLevel = SECURITY_LEVEL.Software,
  keymasterSecurityLevel = SECURITY_LEVEL.Software,
  validityDays = 30,
  leafSubject = '/CN=Android Keystore Key',
  mutateExtension,
  skipLeafExtension = false,
  softwareEnforced: softwareEnforcedOverride,
  teeEnforced: teeEnforcedOverride,
  leafSerial = '2',
  /** @type {'leaf'|'intermediate'} */
  placeExtensionOn = 'leaf',
} = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'sct-attest-'));
  try {
    const challengeBuf = Buffer.from(challenge);
    const softwareEnforced = softwareEnforcedOverride ?? {
      purposes: [2],
      algorithm: 3,
      keySize: 256,
      digests: [4],
      ecCurve: 1,
      origin: 0,
      packageName,
      signatureDigest: signingCertDigest,
    };
    const defaultTee =
      attestationSecurityLevel >= SECURITY_LEVEL.TrustedEnvironment
        ? {
            purposes: [2],
            algorithm: 3,
            keySize: 256,
            digests: [4],
            ecCurve: 1,
            origin: 0,
            rootOfTrust: {
              verifiedBootKey: Buffer.alloc(32, 0x42),
              deviceLocked: true,
              verifiedBootState: VERIFIED_BOOT_STATE.Verified,
              // attestationVersion default 200 (≥3) requires verifiedBootHash.
              verifiedBootHash: Buffer.alloc(32, 0x43),
            },
          }
        : null;
    const teeEnforced =
      teeEnforcedOverride !== undefined ? teeEnforcedOverride : defaultTee;
    let extensionDer = encodeKeyDescription({
      attestationSecurityLevel,
      keymasterSecurityLevel,
      attestationChallenge: challengeBuf,
      softwareEnforced,
      teeEnforced,
    });
    if (mutateExtension) extensionDer = mutateExtension(Buffer.from(extensionDer));

    run('openssl', ['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', join(dir, 'root.key')]);
    // Root must satisfy openssl -x509_strict: critical CA basicConstraints + keyUsage.
    run('openssl', [
      'req', '-new', '-x509', '-key', join(dir, 'root.key'), '-out', join(dir, 'root.pem'),
      '-days', '3650', '-subj', '/CN=SCT Experimental Attestation Root',
      '-addext', 'basicConstraints=critical,CA:TRUE',
      '-addext', 'keyUsage=critical,keyCertSign,cRLSign',
    ]);
    run('openssl', ['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', join(dir, 'int.key')]);
    run('openssl', [
      'req', '-new', '-key', join(dir, 'int.key'), '-out', join(dir, 'int.csr'),
      '-subj', '/CN=SCT Experimental Attestation Intermediate',
    ]);
    const intExtLines = [
      'basicConstraints=critical,CA:TRUE,pathlen:0',
      'keyUsage=critical,keyCertSign,cRLSign',
    ];
    if (placeExtensionOn === 'intermediate' && !skipLeafExtension) {
      intExtLines.push(`1.3.6.1.4.1.11129.2.1.17=DER:${extensionDer.toString('hex')}`);
    }
    writeFileSync(join(dir, 'int.ext'), `${intExtLines.join('\n')}\n`);
    run('openssl', [
      'x509', '-req', '-in', join(dir, 'int.csr'), '-CA', join(dir, 'root.pem'),
      '-CAkey', join(dir, 'root.key'), '-CAcreateserial', '-out', join(dir, 'int.pem'),
      '-days', '1825', '-extfile', join(dir, 'int.ext'),
    ]);

    // Leaf key = application key under SCT F3/I5 binding.
    const {privateKey, publicKey} = generateKeyPairSync('ec', {namedCurve: 'P-256'});
    writeFileSync(join(dir, 'leaf.key'), privateKey.export({type: 'pkcs8', format: 'pem'}));
    const jwk = publicKey.export({format: 'jwk'});
    const pubRaw = Buffer.concat([
      Buffer.from([0x04]),
      Buffer.from(jwk.x, 'base64url'),
      Buffer.from(jwk.y, 'base64url'),
    ]);

    run('openssl', [
      'req', '-new', '-key', join(dir, 'leaf.key'), '-out', join(dir, 'leaf.csr'),
      '-subj', leafSubject,
    ]);

    const extLines = [
      'keyUsage=digitalSignature',
      'extendedKeyUsage=clientAuth',
    ];
    if (!skipLeafExtension && placeExtensionOn === 'leaf') {
      extLines.push(`1.3.6.1.4.1.11129.2.1.17=DER:${extensionDer.toString('hex')}`);
    }
    writeFileSync(join(dir, 'leaf.ext'), `${extLines.join('\n')}\n`);

    run('openssl', [
      'x509', '-req', '-in', join(dir, 'leaf.csr'), '-CA', join(dir, 'int.pem'),
      '-CAkey', join(dir, 'int.key'), '-CAcreateserial', '-out', join(dir, 'leaf.pem'),
      '-extfile', join(dir, 'leaf.ext'),
      '-set_serial', String(leafSerial),
      '-days', String(Math.max(1, validityDays)),
    ]);

    const leafPem = readFileSync(join(dir, 'leaf.pem'), 'utf8');
    const intPem = readFileSync(join(dir, 'int.pem'), 'utf8');
    const rootPem = readFileSync(join(dir, 'root.pem'), 'utf8');
    const chainPem = [leafPem, intPem, rootPem];

    return {
      chainPem,
      rootPem,
      extensionDer: Buffer.from(extensionDer),
      publicKeyRaw: pubRaw,
      packageName,
      signingCertDigest: Buffer.from(signingCertDigest),
      leafDer: pemToDer(leafPem),
      // openssl -serial is hex; never reinterpret digit-only values as decimal.
      leafSerialHex: (() => {
        const serial = run('openssl', [
          'x509', '-in', join(dir, 'leaf.pem'), '-noout', '-serial',
        ]).trim().split('=')[1].toLowerCase();
        if (!/^[0-9a-f]+$/.test(serial)) throw new Error('ambiguous leaf serial');
        return serial.replace(/^0+/, '') || '0';
      })(),
      attestationSecurityLevel,
      keymasterSecurityLevel,
    };
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

export function corruptSignature(chainPem) {
  // Flip a byte in the leaf PEM body without changing length.
  const leaf = chainPem[0];
  const lines = leaf.trim().split('\n');
  const body = lines.slice(1, -1).join('');
  const buf = Buffer.from(body, 'base64');
  buf[buf.length - 8] ^= 0x5a;
  const b64 = buf.toString('base64').match(/.{1,64}/g).join('\n');
  const corrupted = `${lines[0]}\n${b64}\n${lines[lines.length - 1]}\n`;
  return [corrupted, ...chainPem.slice(1)];
}
