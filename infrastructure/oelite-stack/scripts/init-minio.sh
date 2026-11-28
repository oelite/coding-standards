#!/bin/sh
# OElite MinIO bucket setup for a SINGLE project (project-level onboarding).
# Creates one bucket for the project on the shared MinIO instance. Idempotent.
#
# This is NOT run by `oelite-stack.sh init`. Each project invokes it during its
# own onboarding, passing its bucket name:
#   ./scripts/init-minio.sh oelite-origin-auth
#
# The shared stack exposes only the superuser (MINIO_ROOT_USER/PASSWORD).
# Per-project buckets/keys are the project's responsibility.
#
# FAIL-CLOSED (#193, TASK-186a remediation of the #186 family, Maya 129030):
# no password default is constructed for any caller. MINIO_ROOT_PASSWORD must
# be present in the environment (load the shared stack `.env` first); the
# script exits 1 with a NAME-ONLY error when it is absent or empty, before any
# connection attempt or bucket operation. The credential reaches `mc` through
# a temporary 0600 config file (`--config-dir`) — never on an mc command line
# or in a URL — and the temporary config is removed on exit. No credential
# value is ever echoed.
set -eu

BUCKET="${1:-}"
if [ -z "$BUCKET" ]; then
  echo "ERROR: bucket name required"
  echo "Usage: $0 <bucket-name>   e.g. $0 oelite-origin-auth"
  exit 1
fi

MINIO_HOST="${MINIO_HOST:-oelite-minio}"
MINIO_PORT="${MINIO_PORT:-9000}"
MC_ALIAS="oelite"
MC_USER="${MINIO_ROOT_USER:-oelite}"

# Fail-closed check. Explicit non-empty test (not ${VAR:?}) so the exit status
# is always 1 across /bin/sh implementations; a name-only message is printed
# and NO fallback value is constructed for any caller.
if [ -z "${MINIO_ROOT_PASSWORD:-}" ]; then
  echo "ERROR: MINIO_ROOT_PASSWORD is required (no default is constructed; load the shared stack .env first)" >&2
  exit 1
fi
MC_PASS="$MINIO_ROOT_PASSWORD"

# Write the alias to a throw-away mc config directory instead of using
# `mc alias set` (which would put the secret on argv) or an MC_HOST_* URL
# (which would embed it in a URL). The file is 0600 and removed on exit.
# The config file carries the superuser secret, so its permissions are part of
# the contract: the directory is created 0700 by mktemp -d (and umask 077), the
# file is created 0600 from its first byte, and the explicit chmod 600 makes the
# guarantee independent of the caller's umask (#193 / #254 review).
MC_CONFIG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oelite-mc.XXXXXX")"
cleanup() { rm -rf "$MC_CONFIG_DIR"; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

# Escape a value for a JSON string literal (structural escaping only; the
# value itself is never printed).
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# Create the file 0600 from its first byte (umask 077), then chmod 600 as the
# explicit guarantee. Neither the fs mode at creation nor the caller's umask can
# produce a group/other-readable window.
(
  umask 077
  {
    printf '{\n'
    printf '  "version": "10",\n'
    printf '  "aliases": {\n'
    printf '    "%s": {\n' "$MC_ALIAS"
    printf '      "url": "http://%s:%s",\n' "$MINIO_HOST" "$MINIO_PORT"
    printf '      "accessKey": "%s",\n' "$(json_escape "$MC_USER")"
    printf '      "secretKey": "%s",\n' "$(json_escape "$MC_PASS")"
    printf '      "api": "S3v4",\n'
    printf '      "path": "auto"\n'
    printf '    }\n'
    printf '  }\n'
    printf '}\n'
  } > "$MC_CONFIG_DIR/config.json"
)
chmod 600 "$MC_CONFIG_DIR/config.json"

mc_run() {
  mc --config-dir "$MC_CONFIG_DIR" "$@"
}

echo "============================================================"
echo "  OElite MinIO bucket setup for: $BUCKET"
echo "============================================================"

# Wait for MinIO to be ready
for i in $(seq 1 30); do
  mc_run ls "$MC_ALIAS" >/dev/null 2>&1 && break
  echo "Waiting for MinIO..."
  sleep 2
done

result=$(mc_run ls "$MC_ALIAS/$BUCKET" 2>&1)
ret=$?
if [ $ret -eq 0 ]; then
  echo "  exists:  $BUCKET"
elif echo "$result" | grep -q "does not exist"; then
  err=$(mc_run mb "$MC_ALIAS/$BUCKET" 2>&1)
  if [ $? -eq 0 ]; then
    echo "  created: $BUCKET"
  else
    echo "  ERROR: $BUCKET — mc mb failed: $err" >&2
    exit 1
  fi
else
  echo "  ERROR: $BUCKET — mc ls failed: $result" >&2
  exit 1
fi

echo ""
echo "============================================================"
echo "  Done. Console: http://localhost:9001"
echo "  Bucket: $BUCKET"
echo "============================================================"
