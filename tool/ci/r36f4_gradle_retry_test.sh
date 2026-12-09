#!/usr/bin/env bash
set -euo pipefail
umask 077
helper=$(cd "$(dirname "$0")" && pwd)/r36f4_gradle_retry.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export TEST_STATE="$work/count" TEST_SLEEP="$work/delays"
mkdir "$work/bin"
cat > "$work/bin/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$TEST_SLEEP"
SH
cat > "$work/mock" <<'SH'
#!/usr/bin/env bash
set -eu
n=$(cat "$TEST_STATE")
n=$((n+1))
printf '%s' "$n" > "$TEST_STATE"
if [[ "$1" == success || ( "$1" == recover && "$n" == 3 ) ]]; then exit 0; fi
printf 'fixture-only-private-diagnostic\n' >&2
if [[ "$1" == recover || "$1" == exhausted ]]; then
  printf "Could not GET 'https://repo.maven.apache.org/maven2/example.pom'. Received status code 429 from server: Too Many Requests\n" >&2
elif [[ "$1" == release_r8 ]]; then
  printf "Execution failed for task ':app:minifyReleaseWithR8'.\nERROR: R8: Missing class private.fixture.Class\n" >&2
elif [[ "$1" == release_lint ]]; then
  printf "Execution failed for task ':privateModule:lintVitalRelease'.\nLint found fatal errors\n" >&2
elif [[ "$1" == release_memory ]]; then
  printf 'java.lang.OutOfMemoryError: Metaspace\nGradle build daemon disappeared unexpectedly\n' >&2
elif [[ "$1" == release_lint_internal ]]; then
  printf "Execution failed for task ':jni:lintVitalAnalyzeRelease'.\nA failure occurred while executing AndroidLintWorkAction\nCaused by: java.lang.NoSuchMethodError: private.fixture.Method\nUnexpected failure during lint analysis\n" >&2
else
  printf 'Compilation failed\n' >&2
fi
exit 7
SH
chmod 700 "$work/bin/sleep" "$work/mock"
export PATH="$work/bin:$PATH"
for mode in success recover exhausted compilation release_r8 release_lint release_memory release_lint_internal; do
  printf '0' > "$TEST_STATE"
  : > "$TEST_SLEEP"
  status=0
  bash "$helper" "$work/mock" "$mode" > "$work/result" || status=$?
  case "$mode" in
    success) test "$status" = 0; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
    recover) test "$status" = 0; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'15\n45' ;;
    exhausted) test "$status" = 7; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'15\n45' ;;
    compilation|release_r8|release_lint|release_memory|release_lint_internal) test "$status" = 7; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
  esac
  case "$mode" in
    release_r8) grep -Fxq 'CI_GRADLE_FAILURE phase=r8' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE reason=missing_classes' "$work/result" ;;
    release_lint) grep -Fxq 'CI_GRADLE_FAILURE phase=lint' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE reason=lint_fatal' "$work/result" ;;
    release_memory) grep -Fxq 'CI_GRADLE_FAILURE reason=metaspace' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE reason=daemon' "$work/result" ;;
    release_lint_internal) grep -Fxq 'CI_GRADLE_FAILURE phase=lint' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE task=jni_lint_vital_analyze' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE task=lint_worker' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE reason=missing_method' "$work/result"; grep -Fxq 'CI_GRADLE_FAILURE reason=lint_internal' "$work/result" ;;
    *) if grep -Fq 'CI_GRADLE_FAILURE' "$work/result"; then exit 1; fi ;;
  esac
  if grep -Eq 'fixture-only-private-diagnostic|https://|private\.fixture|privateModule|Execution failed for task' "$work/result"; then exit 1; fi
  printf 'PASS: Gradle retry fixture %s\n' "$mode"
done
printf 'PASS: R3.6-F4 bounded Gradle 429 retry and sanitized failure contracts verified\n'
