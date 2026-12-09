#!/usr/bin/env bash
# CI-only, read-only release RPC probe; never print the raw RPC output.
r21_rpc_classify() {
  local status="$1" log="$2"
  if grep -Eq '^R21 runtime_(admin_failed|admin_api=available|before |update=ok|after )|^R21 cache_invalidation=ok' "$log"; then
    printf '%s\n' runtime_contract_failure
  elif grep -Eqi 'Invalid challenge reply|invalid cookie|authentication failed|permission denied' "$log"; then
    printf '%s\n' authorization_failure
  elif grep -Eqi 'Could not contact remote node.*reason: :(nodedown|noconnection)|RPC failed with reason :(nodedown|noconnection)' "$log"; then
    printf '%s\n' rpc_unreachable
  elif grep -Eq "Protocol 'inet_tcp': the name .* seems to be in use by another Erlang node" "$log"; then
    printf '%s\n' rpc_name_conflict
  elif [[ "$status" == 124 ]]; then
    printf '%s\n' timeout
  elif grep -Eqi 'Failed to create (scheduler|dirty|aux).*thread|Resource temporarily unavailable' "$log"; then
    printf '%s\n' runtime_resource_failure
  else
    printf '%s\n' unclassified_failure
  fi
}

r21_probe_ready() (
  set -euo pipefail
  umask 077
  local name="$1" log attempt status category
  [[ "${GITHUB_ACTIONS:-}" == true && "$name" =~ ^supabase_realtime_[a-zA-Z0-9_.-]+$ ]]
  log=$(mktemp "${RUNNER_TEMP:?}/r21-rpc-probe.XXXXXX")
  trap 'rm -f -- "$log"' EXIT
  for attempt in 1 2 3; do
    test "$(docker inspect --format '{{.State.Health.Status}}' "$name")" = healthy
    if timeout 15 docker exec "$name" /app/bin/realtime rpc 'IO.puts("R21 runtime_rpc_probe=ready")' > "$log" 2>&1; then
      if [[ "$(grep -Fxc 'R21 runtime_rpc_probe=ready' "$log" || true)" != 1 ]]; then
        echo 'R21 rpc_probe classification=missing_or_duplicate_marker'
        exit 1
      fi
      printf 'R21 runtime_rpc_probe=ready attempt=%s\n' "$attempt"
      exit 0
    else
      status=$?
    fi
    category=$(r21_rpc_classify "$status" "$log")
    printf 'R21 rpc_probe attempt=%s classification=%s exit=%s\n' "$attempt" "$category" "$status"
    case "$category" in
      rpc_unreachable|rpc_name_conflict|timeout) ;;
      *) exit "$status" ;;
    esac
    if (( attempt == 3 )); then exit "$status"; fi
    if (( attempt == 1 )); then sleep 2; else sleep 5; fi
  done
  exit 1
)
