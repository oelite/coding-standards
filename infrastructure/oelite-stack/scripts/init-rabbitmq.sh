#!/bin/sh
# OElite RabbitMQ vhost setup for a SINGLE project (project-level onboarding).
# Creates one vhost + dedicated user on the shared RabbitMQ. Idempotent.
#
# This is NOT run by `oelite-stack.sh init`. Each project invokes it during its
# own onboarding, passing its project slug:
#   ./scripts/init-rabbitmq.sh origin-auth
# or via the stack manager repair path (same script, host-reachable by default):
#   ./oelite-stack.sh repair-rabbitmq <project-slug>
#
# The shared stack exposes only the superuser (RABBITMQ_DEFAULT_USER/PASS).
# Per-project credentials/namespaces are the project's responsibility.
# Re-running this script repairs a project's vhost/user and re-syncs the
# password to RABBITMQ_PROJECT_PASSWORD.
#
# FAIL-CLOSED (#186, task-181 remediation / origin-auth #1960 §3.4):
# no password default is constructed for any caller. RABBITMQ_DEFAULT_USER,
# RABBITMQ_DEFAULT_PASS and RABBITMQ_PROJECT_PASSWORD must be present in the
# environment (the stack manager exports them from the stack `.env`); the
# script exits 1 with a NAME-ONLY error when any is absent or empty. The
# project password reaches the management API via stdin (`--data-binary @-`),
# never via argv, and no credential value is ever echoed.
set -eu

PROJECT_NAME="${1:-}"
if [ -z "$PROJECT_NAME" ]; then
  echo "ERROR: project slug required"
  echo "Usage: $0 <project-slug>   e.g. $0 origin-auth"
  exit 1
fi

# Fail-closed checks. Explicit non-empty tests (not ${VAR:?}) so the exit
# status is always 1 across /bin/sh implementations; a name-only message is
# printed and NO fallback value is constructed for any caller.
if [ -z "${RABBITMQ_DEFAULT_USER:-}" ]; then
  echo "ERROR: RABBITMQ_DEFAULT_USER is required (no default is constructed; run via ./oelite-stack.sh repair-rabbitmq, which sources the stack .env)" >&2
  exit 1
fi
if [ -z "${RABBITMQ_DEFAULT_PASS:-}" ]; then
  echo "ERROR: RABBITMQ_DEFAULT_PASS is required (no default is constructed; run via ./oelite-stack.sh repair-rabbitmq, which sources the stack .env)" >&2
  exit 1
fi
if [ -z "${RABBITMQ_PROJECT_PASSWORD:-}" ]; then
  echo "ERROR: RABBITMQ_PROJECT_PASSWORD is required for this project (no default is constructed; set it in the stack .env)" >&2
  exit 1
fi

RABBIT_HOST="${RABBIT_HOST:-localhost}"
RABBIT_PORT="${RABBIT_PORT:-15672}"
RABBIT_USER="$RABBITMQ_DEFAULT_USER"
RABBIT_PASS="$RABBITMQ_DEFAULT_PASS"

echo "============================================================"
echo "  OElite RabbitMQ vhost setup for: $PROJECT_NAME"
echo "============================================================"

# Wait for RabbitMQ management API
for i in $(seq 1 30); do
  if curl -sf -u "$RABBIT_USER:$RABBIT_PASS" "http://$RABBIT_HOST:$RABBIT_PORT/api/overview" >/dev/null 2>&1; then
    break
  fi
  echo "Waiting for RabbitMQ..."
  sleep 2
done

if ! curl -sf -u "$RABBIT_USER:$RABBIT_PASS" "http://$RABBIT_HOST:$RABBIT_PORT/api/overview" >/dev/null 2>&1; then
  echo "ERROR: RabbitMQ management API not reachable after 60s"
  exit 1
fi

AUTH="-u $RABBIT_USER:$RABBIT_PASS"
BASE="http://$RABBIT_HOST:$RABBIT_PORT/api"
VHOST="/oelite/$PROJECT_NAME"
USER="oelite_$PROJECT_NAME"
PASS="$RABBITMQ_PROJECT_PASSWORD"
VHOST_ENC="$(printf '%s' "$VHOST" | sed 's|/|%2F|g')"

# Create vhost (PUT is idempotent). Every management-API PUT body travels on
# stdin via --data-binary @- (no request body on the curl argv).
if printf '{}' | curl -sf $AUTH -X PUT -H 'content-type:application/json' --data-binary @- "$BASE/vhosts/$VHOST_ENC" >/dev/null 2>&1; then
  echo "  vhost: $VHOST"
else
  echo "  vhost exists or error: $VHOST"
fi

# Create user (PUT is idempotent). The JSON body is piped on stdin so the
# project password never appears on the curl argv.
if printf '{"password":"%s","tags":""}' "$PASS" |
     curl -sf $AUTH -X PUT -H 'content-type:application/json' --data-binary @- \
       "$BASE/users/$USER" >/dev/null 2>&1; then
  echo "    user: $USER"
else
  echo "    user exists or error: $USER"
fi

# Grant permissions (configure/write/read) on the vhost
if ! printf '{"configure":".*","write":".*","read":".*"}' |
     curl -sf $AUTH -X PUT -H 'content-type:application/json' --data-binary @- \
       "$BASE/permissions/$VHOST_ENC/$USER" >/dev/null 2>&1; then
  echo "ERROR: failed to grant permissions on $VHOST for $USER" >&2
  exit 1
fi

echo ""
echo "Project RabbitMQ identity provisioned: vhost $VHOST, user $USER."
echo "The credential is the stack .env RABBITMQ_PROJECT_PASSWORD value"
echo "(required, fail-closed) — values are never printed by this script."
echo ""
