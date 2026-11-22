#!/bin/zsh
# oelite-hermes-e2e-env.sh
# Source this file at local E2E run start to load Hermes credentials from
# macOS Keychain into the current shell session.
#
# Values are never persisted by this script and are never printed or logged.
# Keychain account: oelite
# Rotation/revocation: rotate and remove both entries no later than 2026-12-19,
# or immediately if disclosure is suspected.
#
# Usage:
#   source scripts/oelite-hermes-e2e-env.sh
#   source scripts/oelite-hermes-e2e-env.sh --help

emulate -L zsh

_oelite_hermes_e2e_usage() {
  cat >&2 <<'EOF'
Usage: source scripts/oelite-hermes-e2e-env.sh [--help]

Loads these macOS Keychain generic-password entries for account "oelite":
  service oelite-hermes-e2e-api-key       -> HERMES_TEST_API_KEY
  service oelite-hermes-e2e-admin-password -> E2E_ADMIN_PASSWORD

The credentials are exported only into the current shell session. Values are
never printed, logged, or written to a file. Rotate and revoke both entries
no later than 2026-12-19, or immediately if disclosure is suspected.
EOF
}

_oelite_hermes_e2e_fail() {
  unset HERMES_TEST_API_KEY E2E_ADMIN_PASSWORD
  echo "[ERROR] Hermes E2E Keychain credentials unavailable; no credentials exported." >&2
  return 1 2>/dev/null || exit 1
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  _oelite_hermes_e2e_usage
  unset -f _oelite_hermes_e2e_usage _oelite_hermes_e2e_fail
  return 0 2>/dev/null || exit 0
fi

if [[ -n "${1:-}" ]]; then
  echo "[ERROR] Unknown option. Use --help for usage." >&2
  _oelite_hermes_e2e_fail
  return 1 2>/dev/null || exit 1
fi

if ! command -v security >/dev/null 2>&1; then
  echo "[ERROR] macOS security command is unavailable." >&2
  _oelite_hermes_e2e_fail
  return 1 2>/dev/null || exit 1
fi

_hermes_api_key=""
_hermes_admin_password=""
_hermes_api_key=$(security find-generic-password \
  -s "oelite-hermes-e2e-api-key" -a "oelite" -w 2>/dev/null) || _hermes_api_key=""
_hermes_admin_password=$(security find-generic-password \
  -s "oelite-hermes-e2e-admin-password" -a "oelite" -w 2>/dev/null) || _hermes_admin_password=""

if [[ -z "$_hermes_api_key" || -z "$_hermes_admin_password" ]]; then
  unset _hermes_api_key _hermes_admin_password
  _oelite_hermes_e2e_fail
  return 1 2>/dev/null || exit 1
fi

export HERMES_TEST_API_KEY="$_hermes_api_key"
export E2E_ADMIN_PASSWORD="$_hermes_admin_password"
unset _hermes_api_key _hermes_admin_password
unset -f _oelite_hermes_e2e_usage _oelite_hermes_e2e_fail

return 0 2>/dev/null || exit 0
