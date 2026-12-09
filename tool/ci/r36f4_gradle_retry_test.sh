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
else
  printf 'Compilation failed\n' >&2
fi
exit 7
SH
chmod 700 "$work/bin/sleep" "$work/mock"
export PATH="$work/bin:$PATH"
for mode in success recover exhausted compilation; do
  printf '0' > "$TEST_STATE"
  : > "$TEST_SLEEP"
  status=0
  bash "$helper" "$work/mock" "$mode" > "$work/result" || status=$?
  case "$mode" in
    success) test "$status" = 0; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
    recover) test "$status" = 0; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'15\n45' ;;
    exhausted) test "$status" = 7; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'15\n45' ;;
    compilation) test "$status" = 7; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
  esac
  if grep -Eq 'fixture-only-private-diagnostic|https://' "$work/result"; then exit 1; fi
  printf 'PASS: Gradle retry fixture %s\n' "$mode"
done
printf 'PASS: R3.6-F4 bounded Gradle 429 retry and sanitized failure contracts verified\n'
