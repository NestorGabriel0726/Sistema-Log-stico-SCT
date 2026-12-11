#!/usr/bin/env bash
# Exact four-branch GITHUB_REF allowlist for disposable R4 CI identity checks.
# No wildcards, no prefix matches, no additional refs without an explicit edit.
case "${GITHUB_REF:-}" in
  refs/heads/sct/android-web-windows|refs/heads/cursor/r36f4-native-transport-9b59|refs/heads/sct/beta-inapp-only|refs/heads/sct/r5-integrated) ;;
  *)
    printf '%s\n' '::error::GITHUB_REF outside authorized SCT allowlist' >&2
    exit 1
    ;;
esac
