#!/usr/bin/env bash
set -euo pipefail
umask 077
source "$(dirname "$0")/r21_rpc_readiness.sh"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GITHUB_ACTIONS=true RUNNER_TEMP="$work" TEST_STATE="$work/count" TEST_SLEEP="$work/delays"
mkdir "$work/bin"
cat > "$work/bin/docker" <<'SH'
#!/usr/bin/env bash
set -eu
if [[ "$1" == inspect ]]; then echo healthy; exit 0; fi
[[ "$1" == exec && "$2" == supabase_realtime_fixture && "$3" == /app/bin/realtime && "$4" == rpc && "$5" == 'IO.puts("R21 runtime_rpc_probe=ready")' ]]
n=$(cat "$TEST_STATE"); n=$((n+1)); echo "$n" > "$TEST_STATE"
case "$TEST_MODE" in
  ready) echo 'R21 runtime_rpc_probe=ready'; exit 0 ;;
  recover) if (( n == 3 )); then echo 'R21 runtime_rpc_probe=ready'; exit 0; fi ;;
  missing) echo 'untrusted-output-fixture'; exit 0 ;;
  denied) echo 'permission denied: untrusted-output-fixture'; exit 9 ;;
  exhausted) ;;
esac
printf '%s\n' 'Could not contact remote node untrusted-output-fixture, reason: :nodedown.' >&2
exit 7
SH
cat > "$work/bin/sleep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$TEST_SLEEP"
SH
chmod 700 "$work/bin/"*
export PATH="$work/bin:$PATH"
for mode in ready recover exhausted denied missing; do
  export TEST_MODE="$mode"
  echo 0 > "$TEST_STATE"; : > "$TEST_SLEEP"
  status=0
  # Invoke the probe as a standalone Bash process, not in an if condition:
  # preserve the fail-closed semantics of set -e inside the probe.
  bash -c 'source "$1"; r21_probe_ready supabase_realtime_fixture' bash "$(dirname "$0")/r21_rpc_readiness.sh" > "$work/result" || status=$?
  case "$mode" in
    ready) test "$status" = 0; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
    recover) test "$status" = 0; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'2\n5' ;;
    exhausted) test "$status" = 7; test "$(cat "$TEST_STATE")" = 3; test "$(cat "$TEST_SLEEP")" = $'2\n5' ;;
    denied) test "$status" = 9; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
    missing) test "$status" = 1; test "$(cat "$TEST_STATE")" = 1; test ! -s "$TEST_SLEEP" ;;
  esac
  if grep -Fq 'untrusted-output-fixture' "$work/result"; then exit 1; fi
  if compgen -G "$work/r21-rpc-probe.*" >/dev/null; then exit 1; fi
  printf 'PASS: R21 RPC readiness fixture %s\n' "$mode"
done
printf '%s\n' 'R21 runtime_update=ok' 'RPC failed with reason :nodedown' > "$work/result"
test "$(r21_rpc_classify 7 "$work/result")" = runtime_contract_failure
printf 'PASS: R21 RPC readiness bounded and fail-closed contracts verified\n'
