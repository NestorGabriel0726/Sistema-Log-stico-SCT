#!/usr/bin/env bash
set -euo pipefail
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
test -c /dev/kvm
sudo chmod a+rw /dev/kvm
SDK="$ANDROID_HOME/cmdline-tools/latest/bin"
"$SDK/sdkmanager" "platform-tools" "emulator" "system-images;android-35;default;x86_64"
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
  rm -f "$RUNNER_TEMP/f4-keystore-vector.json"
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
timeout 120 "$ADB" -s "$SERIAL" install build/app/outputs/flutter-apk/app-debug.apk
TEST_APK="$(find build/app/outputs -type f -name '*androidTest.apk' -print -quit)"
test -s "$TEST_APK"
timeout 120 "$ADB" -s "$SERIAL" install "$TEST_APK"
PACKAGE=com.projeto_nestor.transport_logistics
timeout 120 "$ADB" -s "$SERIAL" shell am instrument -w "$PACKAGE.test/$PACKAGE.FidKeyStoreInstrumentation" | tee "$RUNNER_TEMP/f4-instrumentation.log"
grep -Fq 'PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration' "$RUNNER_TEMP/f4-instrumentation.log"
grep -Fq 'INSTRUMENTATION_CODE: -1' "$RUNNER_TEMP/f4-instrumentation.log"
"$ADB" -s "$SERIAL" exec-out run-as "$PACKAGE" cat files/f4-keystore-vector.json > "$RUNNER_TEMP/f4-keystore-vector.json"
node tool/ci/r36f4_android_interop.mjs "$RUNNER_TEMP/f4-keystore-vector.json"
echo 'PASS: R3.6-F4 mandatory Android Keystore and F3 interop gates verified'
