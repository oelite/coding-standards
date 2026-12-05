#!/bin/bash
# OElite MongoDB per-project database setup (project-level onboarding).
# Creates or repairs a database user, verifies SCRAM authentication, and emits
# the project connection URI that integration-test consumers parse (#272).
#
# FAIL-CLOSED (#193, TASK-186a remediation of the #186 family, Maya 129030):
# the project password is required from the environment as
# MONGO_PROJECT_PASSWORD; no derived `<user>_dev` or other default is
# constructed. When it is absent or empty the script exits 1 with a NAME-ONLY
# error before any Docker/mongosh call. Every credential reaches `docker exec`
# through the environment (`-e NAME`, never `-e NAME=value`) and admin auth is
# performed inside the mongosh script (`db.auth` from `process.env`), so no
# credential value is placed on any command line.
#
# OUTPUT CONTRACT (#272): after a successful SCRAM verification the script
# prints exactly one line:
#   <project-db>: mongodb://<user>:<password>@<host>:<port>/<db>?authSource=<db>
# The canonical Apex runner (scripts/run-shared-integration-tests.py) and the
# C# SharedStackTestConfiguration fixture both parse that line. Callers MUST
# capture stdout privately and MUST NOT log it. Pass --no-uri for an
# interactive run where the URI must not be emitted.
set -euo pipefail

PROJECT_DB=""
EMIT_URI=true
for arg in "$@"; do
  case "$arg" in
    --no-uri) EMIT_URI=false ;;
    -*)
      echo "ERROR: unknown option: $arg" >&2
      echo "Usage: $0 <project-db-name> [gitlab-path] [--no-uri]" >&2
      exit 1
      ;;
    *)
      if [ -z "$PROJECT_DB" ]; then
        PROJECT_DB="$arg"
      fi
      ;;
  esac
done

STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -z "$PROJECT_DB" ]; then
  echo "ERROR: project database name required" >&2
  echo "Usage: $0 <project-db-name> [gitlab-path] [--no-uri]" >&2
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
# The URI printer reads the host/port from the container environment too, so no
# value needs to be interpolated into an eval string.
export OELITE_MONGO_HOST="$MONGO_HOST"
export OELITE_MONGO_PORT="$MONGO_PORT"

mongo_exec() {
  docker exec \
    -e MONGO_ADMIN_USER \
    -e MONGO_ADMIN_PASS \
    -e MONGO_PROJECT_DB \
    -e MONGO_PROJECT_USER \
    -e MONGO_PROJECT_PASS \
    -e OELITE_MONGO_HOST \
    -e OELITE_MONGO_PORT \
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

# Verify the project user can authenticate via SCRAM on the project DB.
#
# mongosh 2.x (MongoDB 8.x images) returns an OBJECT from db.auth():
#   { ok: 1 }  on success, or it THROWS MongoServerError on failure.
# The legacy mongo shell returned the number 1. Comparing with `!== 1`
# therefore always throws on mongosh 2.x — the #272 defect. We capture the
# serialized result and accept BOTH shapes explicitly; a genuine failure
# still throws (non-zero exit) or yields an ok that is not 1.
verify_project_auth() {
  local auth_output
  if ! auth_output=$(mongo_exec --eval 'var projectDb = db.getSiblingDB(process.env.MONGO_PROJECT_DB);
var authResult = projectDb.auth(process.env.MONGO_PROJECT_USER, process.env.MONGO_PROJECT_PASS);
print("AUTH_RESULT=" + JSON.stringify(authResult));' 2>/dev/null); then
    return 1
  fi
  # Accept the legacy numeric shape ("AUTH_RESULT=1") and the mongosh object
  # shape ("AUTH_RESULT={"ok":1}" or {"ok":1,"code":...}), tolerating key order
  # and whitespace. A non-1 ok (e.g. {"ok":0}) never matches.
  local result="${auth_output#AUTH_RESULT=}"
  if [ "$result" = "1" ]; then
    return 0
  fi
  printf '%s' "$result" | grep -qE '^\{.*"ok"[[:space:]]*:[[:space:]]*1[[:space:]]*(,.*)?\}$'
}

# #302: create or reconcile the project user BEFORE verifying it. The
# function existed but was never invoked, so onboarding a NEW project DB
# always failed SCRAM verification (the user was never created) and the
# connection string was never emitted; existing DBs only worked because an
# earlier script revision had created their user. Idempotent: an existing
# user is updated to the same readWrite grant and password, so existing
# project DBs see no change.
ensure_project_user

if ! verify_project_auth; then
  echo "ERROR: MongoDB project-user SCRAM verification failed; connection string was not emitted." >&2
  exit 1
fi

echo ""
echo "MongoDB project database provisioned: $PROJECT_DB (user: $PROJECT_USER)"

if [ "$EMIT_URI" = true ]; then
  # The password is URL-encoded inside mongosh (encodeURIComponent) and only
  # ever reaches it through the container environment. This line is the
  # documented consumer contract (#272); the script itself never logs it.
  mongo_exec --eval 'var u = encodeURIComponent(process.env.MONGO_PROJECT_USER);
var p = encodeURIComponent(process.env.MONGO_PROJECT_PASS);
var d = encodeURIComponent(process.env.MONGO_PROJECT_DB);
print(d + ": mongodb://" + u + ":" + p + "@" + process.env.OELITE_MONGO_HOST + ":" + process.env.OELITE_MONGO_PORT + "/" + d + "?authSource=" + d);'
else
  echo "Connection string was NOT emitted (--no-uri); build it from MONGO_PROJECT_*"
  echo "in the project's own gitignored secrets. The script never prints a credential"
  echo "unless the caller asks for the consumer URI line."
fi
