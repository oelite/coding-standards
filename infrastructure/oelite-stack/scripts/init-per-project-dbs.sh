#!/bin/bash
# OElite MongoDB per-project database setup (project-level onboarding).
# Creates or repairs a database user and verifies the emitted SCRAM connection.
#
# FAIL-CLOSED (#193, TASK-186a remediation of the #186 family, Maya 129030):
# the project password is required from the environment as
# MONGO_PROJECT_PASSWORD; no derived `<user>_dev` or other default is
# constructed. When it is absent or empty the script exits 1 with a NAME-ONLY
# error before any Docker/mongosh call. Every credential reaches `docker exec`
# through the environment (`-e NAME`, never `-e NAME=value`) and admin auth is
# performed inside the mongosh script (`db.auth` from `process.env`), so no
# credential value is placed on any command line. The connection string is
# never printed; only the database and user names are.
set -euo pipefail

PROJECT_DB="${1:-}"
REPO_PATH="${2:-}"
STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -z "$PROJECT_DB" ]; then
  echo "ERROR: project database name required" >&2
  echo "Usage: $0 <project-db-name> [gitlab-path]" >&2
  exit 1
fi

load_env_value() {
  local key="$1"
  if [ -n "${!key:-}" ]; then
    return
  fi
  if [ -f "$STACK_DIR/.env" ]; then
    while IFS='=' read -r env_key env_value; do
      if [ "$env_key" = "$key" ]; then
        printf -v "$key" '%s' "$env_value"
        export "$key"
        return
      fi
    done < "$STACK_DIR/.env"
  fi
}

load_env_value MONGO_ROOT_USER
load_env_value MONGO_ROOT_PASSWORD
load_env_value MONGO_PROJECT_PASSWORD
MONGO_ROOT_USER="${MONGO_ROOT_USER:-admin}"
if [ -z "${MONGO_ROOT_PASSWORD:-}" ]; then
  echo "ERROR: MONGO_ROOT_PASSWORD is required; load the shared stack .env first." >&2
  exit 1
fi

# Fail-closed project credential. Explicit non-empty test (not ${VAR:?}) so the
# exit status is always 1; a name-only message is printed and NO derived value
# is constructed for any caller.
if [ -z "${MONGO_PROJECT_PASSWORD:-}" ]; then
  echo "ERROR: MONGO_PROJECT_PASSWORD is required for this project (no default is constructed; set it in the shared stack .env)" >&2
  exit 1
fi

MONGO_HOST="${OELITE_MONGO_HOST:-localhost}"
MONGO_PORT="${OELITE_MONGO_PORT:-27017}"
PROJECT_USER="oelite_${PROJECT_DB}"
PROJECT_PASS="$MONGO_PROJECT_PASSWORD"

# Every credential travels to Docker through the environment. `-e NAME`
# inherits the exported value, so `docker exec` argv stays value-free.
export MONGO_ADMIN_USER="$MONGO_ROOT_USER"
export MONGO_ADMIN_PASS="$MONGO_ROOT_PASSWORD"
export MONGO_PROJECT_DB="$PROJECT_DB"
export MONGO_PROJECT_USER="$PROJECT_USER"
export MONGO_PROJECT_PASS="$PROJECT_PASS"

mongo_exec() {
  docker exec \
    -e MONGO_ADMIN_USER \
    -e MONGO_ADMIN_PASS \
    -e MONGO_PROJECT_DB \
    -e MONGO_PROJECT_USER \
    -e MONGO_PROJECT_PASS \
    oelite-mongos mongosh --quiet --host "$MONGO_HOST" --port "$MONGO_PORT" "$@"
}

# The admin credential is authenticated inside the mongosh script (from the
# environment), never via `-u/-p` on the command line.
mongo_auth_exec() {
  mongo_exec -e MONGO_AUTHENTICATE=1 "$@"
}

echo "============================================================"
echo "  OElite MongoDB per-project database setup: $PROJECT_DB"
echo "============================================================"
echo ""

if ! mongo_exec --eval 'db.adminCommand({ ping: 1 }).ok' >/dev/null; then
  echo "ERROR: mongos is not reachable; run ./oelite-stack.sh up and ./oelite-stack.sh init first." >&2
  exit 1
fi

ensure_project_user() {
  local script
  script=$(cat <<'EOF'
var adminDb = db.getSiblingDB("admin");
if (process.env.MONGO_AUTHENTICATE === "1") {
  try { adminDb.auth(process.env.MONGO_ADMIN_USER, process.env.MONGO_ADMIN_PASS); }
  catch (authError) { throw new Error("admin authentication failed"); }
}
var root = adminDb.getUser(process.env.MONGO_ADMIN_USER);
if (root) {
  adminDb.updateUser(process.env.MONGO_ADMIN_USER, { pwd: process.env.MONGO_ADMIN_PASS });
} else {
  adminDb.createUser({ user: process.env.MONGO_ADMIN_USER, pwd: process.env.MONGO_ADMIN_PASS, roles: ["root"] });
}
var projectDb = db.getSiblingDB(process.env.MONGO_PROJECT_DB);
try { projectDb.createCollection("_init_marker"); } catch (error) { if (!/already exists/i.test(error.message)) throw error; }
var projectUser = projectDb.getUser(process.env.MONGO_PROJECT_USER);
if (!projectUser) {
  projectDb.createUser({ user: process.env.MONGO_PROJECT_USER, pwd: process.env.MONGO_PROJECT_PASS, roles: [{ role: "readWrite", db: process.env.MONGO_PROJECT_DB }] });
} else {
  projectDb.updateUser(process.env.MONGO_PROJECT_USER, { pwd: process.env.MONGO_PROJECT_PASS, roles: [{ role: "readWrite", db: process.env.MONGO_PROJECT_DB }] });
}
EOF
)
  if ! mongo_auth_exec --eval "$script" >/dev/null 2>&1; then
    if ! mongo_exec --eval "$script" >/dev/null; then
      echo "ERROR: MongoDB onboarding failed; root credentials were rejected and trusted reconciliation was unavailable." >&2
      exit 1
    fi
    echo "Root password reconciled to the shared stack .env over the trusted local connection."
  fi
}

ensure_project_user

# Verify the project user can authenticate via SCRAM on the project DB.
# No connection string is printed; only DB/user names are printed below.
if ! mongo_exec --eval 'var projectDb = db.getSiblingDB(process.env.MONGO_PROJECT_DB);
var authResult = projectDb.auth(process.env.MONGO_PROJECT_USER, process.env.MONGO_PROJECT_PASS);
if (authResult !== 1) {
  throw new Error("project user authentication failed");
}
projectDb.getCollection("_init_marker").findOne();' >/dev/null 2>&1; then
  echo "ERROR: MongoDB project-user SCRAM verification failed; connection string was not emitted." >&2
  exit 1
fi

echo ""
echo "MongoDB project database provisioned: $PROJECT_DB (user: $PROJECT_USER)"
echo "Connection string was NOT emitted; build it from MONGO_PROJECT_* in the"
echo "project's own gitignored secrets. The script never prints a credential."
