#!/usr/bin/env bash
set -euo pipefail
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
test -c /dev/kvm
sudo chmod a+rw /dev/kvm
SDK="$ANDROID_HOME/cmdline-tools/latest/bin"
"$SDK/sdkmanager" "platform-tools" "emulator" "build-tools;35.0.0" "system-images;android-35;default;x86_64"
export ANDROID_AVD_HOME="$RUNNER_TEMP/f4-avd"
mkdir -p "$ANDROID_AVD_HOME"
printf 'no\n' | "$SDK/avdmanager" create avd --force --name sct-f4 --package "system-images;android-35;default;x86_64"
ADB="$ANDROID_HOME/platform-tools/adb"
EMULATOR="$ANDROID_HOME/emulator/emulator"
LOG="$RUNNER_TEMP/f4-emulator.log"
SERIAL=emulator-5554
# Verify native loader and KVM before launching; preserve diagnostics on failure.
if ! "$EMULATOR" -version; then
  echo "::error::Android emulator native loader failed"
  ldd "$ANDROID_HOME/emulator/qemu/linux-x86_64/qemu-system-x86_64" || true
  exit 1
fi
"$EMULATOR" -accel-check
"$EMULATOR" -list-avds | grep -Fx sct-f4
"$ADB" start-server
EMU=
SIGN_DIR=
cleanup() {
  local rc=$?
  trap - EXIT
  if [ "$rc" -ne 0 ]; then
    echo "::group::Disposable emulator startup/test diagnostics"
    "$ADB" devices -l || true
    if [ -n "$EMU" ]; then ps -p "$EMU" -o pid,stat,etime,comm || true; fi
    if [ -f "$LOG" ]; then tail -n 100 "$LOG"; fi
    echo "::endgroup::"
  fi
  if [ -n "$EMU" ]; then kill "$EMU" 2>/dev/null || true; wait "$EMU" 2>/dev/null || true; fi
  if [ -n "$SIGN_DIR" ]; then rm -rf -- "$SIGN_DIR"; fi
  rm -f "$RUNNER_TEMP/f4-keystore-vector.json" "$RUNNER_TEMP/f4-i14-pending-vector.json"
  exit "$rc"
}
trap cleanup EXIT
"$EMULATOR" -avd sct-f4 -port 5554 -accel on -no-window -no-audio -no-boot-anim -no-snapshot -wipe-data -gpu swiftshader -no-metrics -cores 2 -memory 2048 >"$LOG" 2>&1 </dev/null &
EMU=$!
echo "Waiting for disposable emulator $SERIAL (pid=$EMU)"
booted=0
for i in $(seq 1 240); do
  if ! kill -0 "$EMU" 2>/dev/null; then echo "::error::Emulator exited before boot"; exit 1; fi
  state="$(timeout 5 "$ADB" -s "$SERIAL" get-state 2>/dev/null || true)"
  if [ "$state" = device ]; then
    boot="$(timeout 5 "$ADB" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
    if [ "$boot" = 1 ]; then booted=1; break; fi
  fi
  if (( i % 20 == 0 )); then echo "Emulator boot poll $i (state=${state:-unavailable})"; fi
  sleep 2
done
test "$booted" = 1
echo 'PASS: R3.6-F4 disposable Android emulator boot completed'
# Instrumentation and target must share exactly one signer. Re-sign only
# disposable copies, never the normal build output or a distribution APK.
APP_APK=build/app/outputs/flutter-apk/app-debug.apk
TEST_APK="$(find build/app/outputs -type f -name '*androidTest.apk' -print -quit)"
test -s "$APP_APK"
test -s "$TEST_APK"
APKSIGNER="$ANDROID_HOME/build-tools/35.0.0/apksigner"
test -x "$APKSIGNER"
SIGN_DIR="$(mktemp -d "$RUNNER_TEMP/f4-sign.XXXXXXXX")"
chmod 700 "$SIGN_DIR"
export F4_SIGN_PASS="$(openssl rand -hex 32)"
keytool -genkeypair -alias fixture -keyalg RSA -keysize 2048 -validity 2 \
  -dname 'CN=SCT disposable instrumentation fixture' -storetype PKCS12 \
  -keystore "$SIGN_DIR/fixture.p12" -storepass:env F4_SIGN_PASS -noprompt
# Bind verification to the generated fixture certificate, not merely two equal values.
keytool -exportcert -alias fixture -keystore "$SIGN_DIR/fixture.p12" -storepass:env F4_SIGN_PASS |
  sha256sum | cut -d ' ' -f 1 > "$SIGN_DIR/expected.digest"
grep -Eq '^[0-9a-f]{64}$' "$SIGN_DIR/expected.digest"
echo "Using pinned Android build-tools 35.0.0 apksigner"
for kind in app test; do
  if [ "$kind" = app ]; then source_apk="$APP_APK"; else source_apk="$TEST_APK"; fi
  echo "Signing disposable $kind APK"
  if ! "$APKSIGNER" sign --ks "$SIGN_DIR/fixture.p12" --ks-key-alias fixture \
    --ks-pass env:F4_SIGN_PASS --key-pass env:F4_SIGN_PASS \
    --out "$SIGN_DIR/$kind.apk" "$source_apk"; then
    echo "::error::Disposable $kind APK signing failed"; exit 1
  fi
  echo "Verifying disposable $kind APK"
  if ! "$APKSIGNER" verify --verbose --print-certs "$SIGN_DIR/$kind.apk" > "$SIGN_DIR/$kind.verify"; then
    echo "::error::Disposable $kind APK cryptographic verification failed"; exit 1
  fi
  # Only public signer metadata, never key material or passphrases.
  grep -E '^Number of signers:|^Signer.*certificate SHA-256 digest:|^Verified using' "$SIGN_DIR/$kind.verify" || true
  if ! grep -Fxq 'Number of signers: 1' "$SIGN_DIR/$kind.verify"; then
    echo "::error::Expected exactly one signer for $kind"; exit 1
  fi
  if [ "$(grep -cE '^Signer #[0-9]+ certificate SHA-256 digest: ' "$SIGN_DIR/$kind.verify" || true)" != 1 ]; then
    echo "::error::Unexpected signer digest format or count for $kind"; exit 1
  fi
  sed -n 's/^Signer #1 certificate SHA-256 digest: //p' "$SIGN_DIR/$kind.verify" | tr 'A-F' 'a-f' > "$SIGN_DIR/$kind.digest"
  if ! grep -Eq '^[0-9a-f]{64}$' "$SIGN_DIR/$kind.digest"; then
    echo "::error::Malformed signer SHA-256 digest for $kind"; exit 1
  fi
  if ! cmp -s "$SIGN_DIR/expected.digest" "$SIGN_DIR/$kind.digest"; then
    echo "::error::Signer differs from generated fixture for $kind"; exit 1
  fi
  echo "Verified $kind APK against generated fixture certificate"
done
unset F4_SIGN_PASS
rm -f "$SIGN_DIR/fixture.p12"
cmp "$SIGN_DIR/app.digest" "$SIGN_DIR/test.digest"
echo 'PASS: R3.6-F4 disposable target and instrumentation APK signatures match'
timeout 120 "$ADB" -s "$SERIAL" install "$SIGN_DIR/app.apk"
timeout 120 "$ADB" -s "$SERIAL" install "$SIGN_DIR/test.apk"
PACKAGE=com.projeto_nestor.transport_logistics
INSTR_LOG="$RUNNER_TEMP/f4-instrumentation.log"
# A fresh, independently generated diagnostic challenge precedes native key generation.
I14_NONCE="$(openssl rand -hex 32)"
[[ "$I14_NONCE" =~ ^[0-9a-f]{64}$ ]]
# Raw mode (-r) keeps INSTRUMENTATION_RESULT/CODE parseable. Wrap am so a
# RESULT_OK (-1 → 255) exit cannot truncate protocol lines under adb/pipefail.
set +e
timeout 120 "$ADB" -s "$SERIAL" shell \
  "am instrument -w -r -e sct_i14_nonce ${I14_NONCE} ${PACKAGE}.test/${PACKAGE}.FidKeyStoreInstrumentation; echo SCT_AM_EXIT:\$?" \
  >"$INSTR_LOG" 2>&1
ADB_WRAP_RC=$?
set -e
cat "$INSTR_LOG"
if [ "$ADB_WRAP_RC" -ne 0 ]; then
  echo "::error::adb/timeout wrapper failed while running instrumentation (rc=$ADB_WRAP_RC)"
  exit 1
fi
bash tool/ci/r36f4_assert_instrumentation_log.sh "$INSTR_LOG"
echo 'PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration'
# I6 probe is informational: emulator/Software chains are not production trust.
if grep -qE 'INSTRUMENTATION_RESULT: sct_attestation_probe=' "$INSTR_LOG"; then
  echo "NOTE: R3.6-F4 I6 emulator attestation probe recorded (not production hardware attestation)"
fi
if ! "$ADB" -s "$SERIAL" exec-out run-as "$PACKAGE" cat files/f4-keystore-vector.json > "$RUNNER_TEMP/f4-keystore-vector.json"; then
  echo "::error::Failed to extract f4-keystore-vector.json via run-as"
  exit 1
fi
test -s "$RUNNER_TEMP/f4-keystore-vector.json"
node tool/ci/r36f4_android_interop.mjs "$RUNNER_TEMP/f4-keystore-vector.json"
# Require the additional I14 diagnostic independently of the existing I5 gate.
test "$(grep -Fxc 'INSTRUMENTATION_RESULT: sct_i14_pending=PASS' "$INSTR_LOG" | tr -d '\r')" = 1 || {
  # Some adb builds append CR to result lines.
  test "$(tr -d '\r' < "$INSTR_LOG" | grep -Fxc 'INSTRUMENTATION_RESULT: sct_i14_pending=PASS')" = 1
}
"$ADB" -s "$SERIAL" exec-out run-as "$PACKAGE" cat files/f4-i14-pending-vector.json > "$RUNNER_TEMP/f4-i14-pending-vector.json"
test -s "$RUNNER_TEMP/f4-i14-pending-vector.json"
node tool/ci/r36f4_i14_native_binding.mjs "$RUNNER_TEMP/f4-i14-pending-vector.json" "$I14_NONCE"
echo 'PASS: R3.6-F4 mandatory Android Keystore and F3 interop gates verified'
