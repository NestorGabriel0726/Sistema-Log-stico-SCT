#!/usr/bin/env bash
set -euo pipefail
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
test -e /dev/kvm
sudo chmod a+rw /dev/kvm
SDK="$ANDROID_HOME/cmdline-tools/latest/bin"
"$SDK/sdkmanager" "platform-tools" "emulator" "system-images;android-35;default;x86_64"
echo no | "$SDK/avdmanager" create avd --force --name sct-f4 --package "system-images;android-35;default;x86_64"
ADB="$ANDROID_HOME/platform-tools/adb"
"$ANDROID_HOME/emulator/emulator" -avd sct-f4 -no-window -no-audio -no-boot-anim -no-snapshot -wipe-data -gpu swiftshader_indirect -no-metrics >"$RUNNER_TEMP/f4-emulator.log" 2>&1 &
EMU=$!
trap 'kill "$EMU" 2>/dev/null || true' EXIT
timeout 180 "$ADB" wait-for-device
for i in $(seq 1 180); do
  if [ "$("$ADB" shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; then break; fi
  kill -0 "$EMU"
  sleep 2
done
test "$("$ADB" shell getprop sys.boot_completed | tr -d '\r')" = 1
"$ADB" install build/app/outputs/flutter-apk/app-debug.apk
TEST_APK="$(find build/app/outputs -type f -name '*androidTest.apk' | head -n 1)"
test -s "$TEST_APK"
"$ADB" install "$TEST_APK"
PACKAGE=com.projeto_nestor.transport_logistics
timeout 120 "$ADB" shell am instrument -w "$PACKAGE.test/$PACKAGE.FidKeyStoreInstrumentation" | tee "$RUNNER_TEMP/f4-instrumentation.log"
grep -Fq 'PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration' "$RUNNER_TEMP/f4-instrumentation.log"
grep -Fq 'INSTRUMENTATION_CODE: -1' "$RUNNER_TEMP/f4-instrumentation.log"
"$ADB" exec-out run-as "$PACKAGE" cat files/f4-keystore-vector.json > "$RUNNER_TEMP/f4-keystore-vector.json"
node tool/ci/r36f4_android_interop.mjs "$RUNNER_TEMP/f4-keystore-vector.json"
rm -f "$RUNNER_TEMP/f4-keystore-vector.json"
echo 'PASS: R3.6-F4 mandatory Android Keystore and F3 interop gates verified'
