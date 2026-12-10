#!/usr/bin/env bash
# Pin, verify and extract Node.js 24.24.0 linux-x64 for R3.6-F4 native transport CI.
# Integrity: official SHASUMS256.txt + detached PGP signature from Node.js releasers.
set -euo pipefail
umask 077

VERSION='24.24.0'
ARTIFACT="node-v${VERSION}-linux-x64.tar.xz"
EXPECTED_TAR_SHA256='e18f625c59096773a08eabc889e41a9b44a265478ca3ad36441b66f8216dde17'
RELEASER_FPR='5BE8A3F6C8A5C01D106C0AD820B1A390B168D356'
DIST="https://nodejs.org/dist/v${VERSION}"
OUT="${1:-${RUNNER_TEMP:-/tmp}/sct-node24}"
WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/sct-node24-bootstrap.XXXXXX")"
cleanup(){ rm -rf -- "$WORKDIR"; }
trap cleanup EXIT

mkdir -m 700 "$WORKDIR/gnupg"
export GNUPGHOME="$WORKDIR/gnupg"

curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 60 \
  -o "$WORKDIR/SHASUMS256.txt" "$DIST/SHASUMS256.txt"
curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 60 \
  -o "$WORKDIR/SHASUMS256.txt.sig" "$DIST/SHASUMS256.txt.sig"
curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 180 \
  -o "$WORKDIR/$ARTIFACT" "$DIST/$ARTIFACT"

# Two independent sources for the same fingerprint (Node release-keys + keys.openpgp.org).
curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 60 \
  -o "$WORKDIR/releaser.asc" \
  "https://raw.githubusercontent.com/nodejs/release-keys/main/keys/${RELEASER_FPR}.asc"
curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 60 \
  -o "$WORKDIR/openpgp.asc" \
  "https://keys.openpgp.org/vks/v1/by-fingerprint/${RELEASER_FPR}"

fpr_of(){ gpg --with-colons --import-options show-only --import "$1" 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}'; }
F1="$(fpr_of "$WORKDIR/releaser.asc")"
F2="$(fpr_of "$WORKDIR/openpgp.asc")"
test "$F1" = "$RELEASER_FPR"
test "$F2" = "$RELEASER_FPR"

gpg --import "$WORKDIR/releaser.asc" >/dev/null 2>&1
# Keep verification diagnostics on stderr so stdout remains only the node binary path.
gpg --verify "$WORKDIR/SHASUMS256.txt.sig" "$WORKDIR/SHASUMS256.txt" >/dev/null
(
  cd "$WORKDIR"
  grep "  ${ARTIFACT}\$" SHASUMS256.txt | sha256sum -c - >&2
)
test "$(sha256sum "$WORKDIR/$ARTIFACT" | awk '{print $1}')" = "$EXPECTED_TAR_SHA256"

rm -rf -- "$OUT"
mkdir -m 700 "$OUT"
tar -xJf "$WORKDIR/$ARTIFACT" -C "$OUT" --strip-components=1
BIN="$OUT/bin/node"
test -x "$BIN"
test "$("$BIN" --version)" = "v${VERSION}"
# Path only on stdout so callers can capture SCT_F4_NODE24_BIN="$(…bootstrap…)"
echo "PASS: R3.6-F4 Node.js ${VERSION} linux-x64 integrity verified and extracted" >&2
printf '%s\n' "$BIN"
