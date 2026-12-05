#!/usr/bin/env bash
# Verify that the dedicated authorization-enabled MongoDB (oelite-mongo-auth,
# port 27100) actually ENFORCES authorization — in BOTH directions:
#
#   1. authenticated root can run an admin command (listDatabases)
#   2. an unauthenticated client is REFUSED the same command
#
# Value-free: credentials are read from the container's environment and never
# printed. Exits 0 only when both directions hold; any other outcome is a
# loud FAIL (fail closed). Requires the instance to be running:
#   ./oelite-stack.sh mongo-auth up
set -euo pipefail

CONTAINER="${OELITE_MONGO_AUTH_CONTAINER:-oelite-mongo-auth}"
PORT="${OELITE_MONGO_AUTH_PORT:-27100}"

if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
  echo "FAIL: container '$CONTAINER' does not exist (run: ./oelite-stack.sh mongo-auth up)" >&2
  exit 1
fi

# 1. Root authentication must succeed. The auth check runs INSIDE the container
#    (mongosh reads process.env.MONGO_ROOT_USER/PASSWORD), so no credential is
#    placed on any host command line.
if ! docker exec "$CONTAINER" mongosh --quiet --host 127.0.0.1 --port "$PORT" admin --eval \
  'if (!db.auth(process.env.MONGO_ROOT_USER, process.env.MONGO_ROOT_PASSWORD)) { quit(2) }' >/dev/null 2>&1; then
  echo "FAIL: root authentication was rejected by '$CONTAINER' (port $PORT)" >&2
  exit 1
fi
echo "PASS: root authentication succeeded"

if ! docker exec "$CONTAINER" mongosh --quiet --host 127.0.0.1 --port "$PORT" admin --eval \
  'if (!db.auth(process.env.MONGO_ROOT_USER, process.env.MONGO_ROOT_PASSWORD)) { quit(2) } if (!db.adminCommand({ listDatabases: 1 }).ok) { quit(3) }' >/dev/null 2>&1; then
  echo "FAIL: authenticated listDatabases was rejected by '$CONTAINER'" >&2
  exit 1
fi
echo "PASS: authenticated listDatabases allowed"

# 2. The SAME command without credentials must be REFUSED. Any success means the
#    instance does not enforce authorization and the least-privilege control
#    could not be proven.
if docker exec "$CONTAINER" mongosh --quiet --host 127.0.0.1 --port "$PORT" admin --eval \
  'db.adminCommand({ listDatabases: 1 })' >/dev/null 2>&1; then
  echo "FAIL: unauthenticated listDatabases SUCCEEDED — authorization is NOT enforced" >&2
  exit 1
fi
echo "PASS: unauthenticated listDatabases refused"

echo "OK: '$CONTAINER' enforces authorization (root allowed, anonymous admin command refused)"