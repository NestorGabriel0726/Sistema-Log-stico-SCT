#!/usr/bin/env bash
# Disposable CI only. Never emit raw dependency/build logs or command arguments.
set -euo pipefail
umask 077
if (( $# == 0 )); then exit 64; fi
log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
for attempt in 1 2 3; do
  if "$@" >"$log" 2>&1; then
    printf 'PASS: Gradle command completed attempt=%s\n' "$attempt"
    exit 0
  else
    status=$?
  fi
  if grep -Eq "Could not GET 'https://(repo\.maven\.apache\.org|plugins\.gradle\.org|dl\.google\.com)/[^']*'\. Received status code 429 from server" "$log"; then
    printf 'CI_GRADLE attempt=%s classification=repository_http_429 exit=%s\n' "$attempt" "$status"
    if (( attempt == 3 )); then exit "$status"; fi
    delay=15
    if (( attempt == 2 )); then delay=45; fi
    printf 'CI_GRADLE retry_delay_seconds=%s\n' "$delay"
    sleep "$delay"
  else
    # Fixed categories only: no raw URLs, arguments, environment or log excerpts.
    category=other_failure
    if grep -Eqi 'certificate|PKIX|SSLHandshakeException' "$log"; then
      category=tls_or_certificate_failure
    elif grep -Eqi 'Could not resolve|Could not GET' "$log"; then
      category=dependency_resolution_failure
    elif grep -Eqi 'Compilation failed|Compilation error|Error: |BUILD FAILED' "$log"; then
      category=build_failure
    fi
    printf 'CI_GRADLE attempt=%s classification=%s exit=%s\n' "$attempt" "$category" "$status"
    exit "$status"
  fi
done
exit 1
