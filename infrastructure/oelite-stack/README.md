# OElite Shared Local Infrastructure Stack

One-time machine setup. A **singleton** Docker Compose stack providing MongoDB (sharded replica set), Redis, ClickHouse, Kafka, RabbitMQ, MinIO, OpenSearch, and Mailpit, shared across **all** OElite repos and worktrees on this machine.

Per-project isolation is achieved via **namespaces** (databases, buckets, vhosts), **not** separate container instances.

## Why Singleton?

| Problem | Solution |
|---|---|
| Every worktree spawns its own MongoDB → 9+ duplicates | One machine-wide MongoDB |
| Per-repo `docker-compose.dev.yml` port conflicts | Fixed canonical ports (27017, 6379, 9092, ...) |
| OElite.Restme change streams require replica set | Real sharded RS (configsvr×3 + shard1 + mongos) |
| Production-only bugs (sharding, chunk migration) | Local dev matches production topology |

## 🚨 Do NOT create a second instance of a shared service

If a service below is **stopped, unhealthy, or missing**, the only correct action is to
**restart this shared stack** — never to start a replacement container.

| Service | Image used here |
|---|---|
| MongoDB | `mongo:8.0` |
| Redis | `redis:8.8-alpine` |
| ClickHouse | `clickhouse/clickhouse-server:26.5` |
| Kafka | `confluentinc/cp-kafka:8.3.0` |
| RabbitMQ | `rabbitmq:4.3-management-alpine` |
| MinIO | `cgr.dev/chainguard/minio:latest` (Chainguard; zero-CVE, AGPL, no license required) |
| OpenSearch | `opensearchproject/opensearch:3.7.0` |
| Mailpit | `axllent/mailpit:v1.30.2` |

Prohibited (enforced by `oelite-guard.sh` Gate E, exit code 2):

- a `docker-compose*.yml` in an app repo declaring any of the services above
- `docker run mongo:8.0 ...` (or any shared-service image, including `axllent/mailpit`) outside this directory
- a Testcontainers fixture that starts its own MongoDB/Redis/etc.

App-only compose files (your app image, nginx, an app-specific UI) are unaffected.
Mailpit is a shared service — never run a per-repo Mailpit container; point your
app's SMTP settings at `localhost:1025` and your tests at `http://localhost:8025`.

## Quick Start

```bash
cd infrastructure/oelite-stack

# 1. Start all services
./oelite-stack.sh up

# 2. Initialize sharding + per-project DBs + buckets (once)
./oelite-stack.sh init

# 3. Verify
./oelite-stack.sh health
```

## Recovering a Down Service

```bash
cd infrastructure/oelite-stack

./oelite-stack.sh health   # 1. which service is down?
./oelite-stack.sh up       # 2. start/restart the shared stack (idempotent)
./oelite-stack.sh init     # 3. one-time sharding + namespaces (idempotent)
./oelite-stack.sh health   # 4. re-verify
```

`up` and `init` are both idempotent — re-run them freely. If the stack still will not
come up (image pull failure, port conflict, corrupt volume), open a GitLab issue on
`oelite/coding-standards` for **Ethan (DevOps)**. Do **not** work around it by starting
a per-repo container.

## Connection Strings

All app code connects to these **fixed canonical endpoints**:

| Service | Endpoint | Notes |
|---|---|---|
| MongoDB | `mongodb://localhost:27017/?directConnection=true` | via mongos (sharded) |
| MongoDB (auth-enabled) | `mongodb://localhost:27100/?authSource=admin` | opt-in profile `mongo-auth` (least-privilege tests only) |
| Redis | `localhost:6379` | SELECT db number per project |
| Redis | `localhost:6379` | SELECT db number per project |
| ClickHouse | `localhost:8123` (HTTP) | Native TCP 9000 internal-only |
| Kafka | `localhost:9092` | KRaft mode (no ZK) |
| RabbitMQ | `localhost:5672` (AMQP), `15672` (UI) | User + pass in `.env` |
| MinIO | `localhost:9000` (API), `9001` (Console) | User + pass in `.env` |
| OpenSearch | `https://localhost:9200` | Single-node; admin credentials are in `.env` (`OPENSEARCH_PASSWORD`) |
| Mailpit | `localhost:1025` (SMTP), `http://localhost:8025` (UI/API) | Shared test mailbox — filter by recipient |

### Dedicated authorization-enabled MongoDB (least-privilege tests)

The singleton sharded cluster on `27017` does **not** enforce authorization
(an unauthenticated client can read everything). A small class of security tests
must prove that a least-privilege principal is refused *by the database itself*
— e.g. `jupiter/apex` #1121 AC-A / #954 AC-T4, where an insert-only audit
principal may `insert` but must not `find`/`count`/`update`/`delete`. Those
tests require a server that actually enforces `auth` + `keyFile`; on a
non-enforcing instance the control is unprovable and the test fails loudly.

Enabling auth on the sharded replica set is invasive (keyFile across all
config servers + the shard + mongos, plus replSet reconfiguration) and would
risk every consumer of the singleton. Instead, the stack ships a **dedicated,
opt-in, authorization-enabled single-node** `mongod` on a non-default port with
its own volume and a keyFile generated inside that volume. It is defined in the
canonical `docker-compose.shared.yml` (never a per-repo compose, never
`docker run`) and is gated behind the `mongo-auth` compose profile, so a normal
`./oelite-stack.sh up` does **not** start it.

| Property | Value |
|---|---|
| Service / container | `oelite-mongo-auth` (`oelite-mongo-auth`) |
| Port | `27100` |
| Admin identity | `MONGO_ROOT_USER` from `.env` (role `root` on `admin`) |
| Database created on first init | `apex_it` |
| KeyFile | generated once inside the `oelite-mongo-auth-data` volume; never committed |
| Isolation | **not** connected to the sharded cluster; does not touch `27017` |

**Admin URI shape** (the password is in `.env`; never commit or echo it):

```
mongodb://<root-user>:<root-pass>@localhost:27100/?authSource=admin
```

The Apex least-privilege test reads this value from
`APEX_TEST_MONGODB_ADMIN_CONNECTION_STRING`. To use it locally, export the
real value (from `.env`) into that variable, then run the test — the dedicated
instance must be up:

```bash
./oelite-stack.sh mongo-auth up      # starts + waits for auth-enabled health + verifies
./oelite-stack.sh mongo-auth env     # prints the URI shape (placeholders only)
./oelite-stack.sh mongo-auth status  # show the dedicated container(s)
./oelite-stack.sh mongo-auth down    # stop; volume (users/keys) is preserved
```

`./oelite-stack.sh mongo-auth up` runs `tests/test-mongo-auth.sh` as a hard
verification: it asserts root auth succeeds **and** an unauthenticated
`listDatabases` is refused. Any other outcome is a loud failure (fail closed).

> This instance exists for least-privilege / authorization-enforcement tests
> only. App code still connects to the sharded cluster on `27017` per the
> standard. See standard 16 § "MongoDB Is a Sharded Replica Set" and #299.

### Per-Project Onboarding

The shared stack exposes only superuser credentials (in `.env`). Each project
creates its own database, vhost, bucket, and per-project credentials during
onboarding. Run the project-level init scripts from the project's own
`.gitlab-ci.yml` or a project-local setup script:

```bash
# MongoDB — project DB + dedicated user (scoped to that DB only)
#   ⚠️ Requires MONGO_ROOT_PASSWORD and MONGO_PROJECT_PASSWORD in the
#      environment (set -a; source .env; set +a). No default or derived
#      password is constructed (fail-closed, #193).
./scripts/init-per-project-dbs.sh origin_auth

# RabbitMQ — vhost + dedicated user
# ⚠️ From the HOST machine (outside Docker) you must ensure RABBIT_HOST is set
#    to 'localhost' — the script now defaults to 'localhost' (MR !79), but if your
#    host environment has a legacy config pointing to the Docker-internal
#    'oelite-rabbitmq' hostname, override it explicitly:
#      set -a; source .env; set +a
#      RABBIT_HOST=localhost ./scripts/init-rabbitmq.sh <project-slug>
./scripts/init-rabbitmq.sh origin-auth

# MinIO — project bucket + service-account key
#   ⚠️ Requires MINIO_ROOT_PASSWORD in the environment (load .env first).
#      No default is constructed (fail-closed, #193).
./scripts/init-minio.sh oelite-origin-auth
```

**Canonical RabbitMQ slug.** The canonical identity pair is the hyphen pair:
project user `oelite_origin-auth` on vhost `/oelite/origin-auth` — that is what
`init-rabbitmq.sh` actually provisions, so docs are corrected to the code, never
the reverse. The legacy vhost `/oelite/origin_auth` is retained untouched for
historical data only and must not be used by new consumers (#184).

The scripts are idempotent and accept the project slug as the only argument.
The MongoDB onboarding script reads the shared root credentials, creates or repairs
the project user, and verifies SCRAM authentication through mongos. Authentication
or provisioning errors stop the script.

**MongoDB connection-URI output contract (#272).** After a successful SCRAM
verification the MongoDB script prints exactly one line on stdout:

```
<project-db>: mongodb://<user>:<password>@<host>:<port>/<db>?authSource=<db>
```

That line is parsed by the canonical Apex integration runner
(`scripts/run-shared-integration-tests.py --provision-local`) and by the
`SharedStackTestConfiguration` C# fixture, so it is the supported programmatic
contract — one contract, not two. Callers must capture stdout privately and must
not log it. The password is URL-encoded and only ever reaches `mongosh` through
the container environment, never the command line. Run with `--no-uri` for an
interactive session that must not print the URI. The SCRAM check accepts both
the legacy numeric `1` and the mongosh 2.x `{ ok: 1 }` return shape; a wrong
credential still throws and the script exits non-zero without emitting a URI. Project credentials are stored in the
project's own gitignored secrets (`appsettings.init.json`, `.env`, etc.) —
**never** in the shared `infrastructure/oelite-stack/.env` — except the
required per-project password names (`MONGO_PROJECT_PASSWORD`,
`RABBITMQ_PROJECT_PASSWORD`) that the stack init scripts consume and that are
never derived from a slug.

#### MongoDB credential mapping rule (no derived password)

The shared `.env` carries the **root** identity (`MONGO_ROOT_USER` /
`MONGO_ROOT_PASSWORD`) — stack administration only — plus the **per-project**
password (`MONGO_PROJECT_PASSWORD`). `init-per-project-dbs.sh` requires both
**non-empty**; it constructs no default and no derived `<user>_dev` value and
exits non-zero with a name-only error when either is absent (#193). The
project database user is `oelite_<project-db>` and its credential is the stack
`.env` `MONGO_PROJECT_PASSWORD` value.

Re-running the script is the idempotent repair path: it re-syncs the project
user's password to the current `.env` value (no derived value is
reintroduced). Deployments that were provisioned with the legacy derived
password must set `MONGO_PROJECT_PASSWORD` to the intended new value, re-run
`./scripts/init-per-project-dbs.sh <project-db>`, then update the project's own
secrets. Never point an application at the root identity.

#### MinIO credential mapping rule (no value echo)

The MinIO superuser (`MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD`) is for bucket
administration only. `init-minio.sh` requires `MINIO_ROOT_PASSWORD` non-empty
(no default is constructed; it exits non-zero with a name-only error when
absent — fail-closed, #193) and never prints the credential. The value travels
to `mc` through a temporary 0600 config file (`--config-dir`), never on the
command line or in a URL.

#### RabbitMQ credential mapping rule (avoid ACCESS_REFUSED)

The shared `.env` carries the **superuser** pair
(`RABBITMQ_DEFAULT_USER` / `RABBITMQ_DEFAULT_PASS`) — for stack administration
and the management UI only, **never** for an application — plus the
**project** pair (`RABBITMQ_PROJECT_USER` / `RABBITMQ_PROJECT_PASSWORD`) that
project harnesses consume. Each project connects with its own per-project
identity, provisioned by `init-rabbitmq.sh`:

| Item | Value |
|---|---|
| Vhost | `/oelite/<project-slug>` |
| User | `oelite_<project-slug>` |
| Password | `RABBITMQ_PROJECT_PASSWORD` from the stack `.env` — **required; no default is constructed (fail-closed, #186)** |
| Connection string | built at runtime from `RABBITMQ_PROJECT_USER` / `RABBITMQ_PROJECT_PASSWORD` — never commit the derived value |

If a project's app fails to connect with `ACCESS_REFUSED` (wrong password after
broker re-provisioning, rotated credentials, or a superuser password wired into
the app config), repair the project identity — never rotate the superuser for
this purpose:

```bash
./oelite-stack.sh repair-rabbitmq <project-slug>
# e.g. ./oelite-stack.sh repair-rabbitmq hermes
```

This is the idempotent repair path: it (re-)creates the vhost, re-syncs the
`oelite_<slug>` user password to the stack `.env` `RABBITMQ_PROJECT_PASSWORD`
value (fail-closed when absent — no derived default is constructed, #186),
re-grants `configure/write/read` on the vhost, and prints identity names only
(never the credential). It is safe to re-run at any time and never touches
other projects' vhosts. Then export the per-project credentials from the stack
`.env` in the project's environment (`RABBITMQ_PROJECT_USER` /
`RABBITMQ_PROJECT_PASSWORD`; OElite apps map them to `RABBITMQ_USERNAME` /
`RABBITMQ_PASSWORD` / `RABBITMQ_VHOST`) — not the stack superuser values.

#### RabbitMQ post-provisioning health check

`init-rabbitmq.sh <slug>` provisions the vhost + user and prints the identity
NAMES only — never the credential. The password is the stack `.env`
`RABBITMQ_PROJECT_PASSWORD` value and is **required** (no default is
constructed; the script exits non-zero with a name-only error when it is
absent — fail-closed, #186).

Verify the vhost + user really exist before wiring them into app config
(idempotent, safe to re-run):

```bash
set -a; source .env; set +a
curl -sf -u "$RABBITMQ_DEFAULT_USER:$RABBITMQ_DEFAULT_PASS" \
  "http://localhost:15672/api/vhosts" | grep '"name":"/oelite/<slug>"'
curl -sf -u "$RABBITMQ_DEFAULT_USER:$RABBITMQ_DEFAULT_PASS" \
  "http://localhost:15672/api/users"   | grep '"name":"oelite_<slug>"'
```

> **Detecting the guest:guest fallback in app logs**: if an app starts with
> `queue.enabled` (or its project equivalent, e.g. `oelite:rabbitmq.enabled=true`)
> but NO project connection string, it falls back to
> `amqp://guest:guest@localhost:5672`. The shared broker rejects guest
> credentials, the provider silently resolves to null, and fail-closed audit
> paths (e.g. origin-auth BR-23-050) start throwing at runtime. Watch for the
> app-specific startup warning (origin-auth emits `[TASK-1383]`) and for
> `amqp://guest:guest` in connection logs.

The shared `.env` provides `CLICKHOUSE_ADMIN_USER` and `CLICKHOUSE_ADMIN_PASSWORD`.
Compose passes these to the container as `CLICKHOUSE_USER` and
`CLICKHOUSE_PASSWORD`. With `CLICKHOUSE_SKIP_USER_SETUP=1`, these variables
supply client credentials but do not provision the SQL user. On an empty data
volume they also authenticate the entrypoint's initdb client, which cannot
succeed until the SQL user is seeded — see the fresh-first-init bootstrap pass
under § ClickHouse admin user storage migration below. Run
`./scripts/init-clickhouse-users.sh` during stack initialization to verify the
configured credentials. Existing stacks with
conflicting legacy ClickHouse user storage must be repaired through the approved
credential-rotation procedure; this check never deletes volumes or access data.

### ClickHouse admin user storage and credential rotation (#37)

**The rotation procedure depends on the user's storage.** The
`clickhouse/clickhouse-server:26.5` entrypoint normally writes
`/etc/clickhouse-server/users.d/default-user.xml` from `CLICKHOUSE_USER` and
`CLICKHOUSE_PASSWORD` on every start, defining the admin in `users_xml`. XML
users are read-only from SQL, so `ALTER USER` fails; recreating the container
regenerates the XML user from its environment.

- **Before `CLICKHOUSE_SKIP_USER_SETUP=1` migration (`users_xml` storage) only:**
  update `CLICKHOUSE_ADMIN_PASSWORD` in `.env`, then run
  `docker compose -f docker-compose.shared.yml up -d --force-recreate
  oelite-clickhouse`. A plain `docker restart` reuses the old environment and
  does not rotate the password. The named data volume is untouched. Never print
  the password; compare SHA-256 fingerprints before and after.
- **After migration (`local_directory` storage): do not use the declarative
  recreate procedure above.** The account and password are stored on the data
  volume; changing `.env` and recreating the container does not change the SQL
  password. Use the loopback-only `default` bootstrap account from inside the
  ClickHouse container, or the temporary `oelite_admin` break-glass account
  while it still exists (see the migration steps below). Before starting,
  confirm the loopback override is mounted and keep a recovery session open
  until the new login is verified. Derive the SHA-256 hex digest from the new
  password's exact bytes (no trailing newline) via protected stdin. Treat the
  digest as sensitive, too. Start an interactive client with query history
  disabled:
  ```bash
  docker exec -it oelite-clickhouse env -u CLICKHOUSE_USER -u CLICKHOUSE_PASSWORD \
    clickhouse-client --host 127.0.0.1 --port 9000 --history_file /dev/null --user default
  ```
  The bootstrap `default` account has an empty password. For the temporary
  `oelite_admin` account, replace `--user default` with
  `--user oelite_admin --ask-password` and enter its password at the prompt.
  Confirm `SELECT name, storage FROM system.users WHERE name = 'oelite';`
  returns exactly one row in `local_directory`. Stop if it does not. Run:
  ```sql
  ALTER USER oelite IDENTIFIED WITH sha256_hash BY '<64 hex digits of the new password SHA-256>';
  ```
  Only the hash goes in SQL. After `ALTER USER` succeeds, immediately set
  `CLICKHOUSE_ADMIN_PASSWORD` in the gitignored `.env` to the same new password
  using a secure editor. Do not put it in shell history or a command argument.
  From the stack directory with no stale `CLICKHOUSE_ADMIN_*` shell overrides,
  run `./scripts/init-clickhouse-users.sh` to verify authenticated `SELECT 1`
  with the new `.env` value. Stop on failure and reconcile SQL and `.env` via
  the recovery session before recreating anything.

  The running container's healthcheck still has its old environment. After
  authentication succeeds, refresh that environment by recreating only
  ClickHouse with the skip flag and the named data volume intact:
  ```bash
  docker compose -f docker-compose.shared.yml up -d --no-deps --force-recreate oelite-clickhouse
  ```
  This recreate does not rotate or reset the SQL credential. Once ClickHouse
  has restarted, rerun `./scripts/init-clickhouse-users.sh` and
  `./oelite-stack.sh health`; require both to pass before ending the window.
- For SQL using a pre-computed hash, the correct syntax on 26.5 is
  `IDENTIFIED WITH sha256_hash BY '<sha256 hex hash>'` (not
  `sha256_hex_password`; accepted keywords include `SHA256_PASSWORD` and
  `SHA256_HASH`).

### ClickHouse admin user storage migration — users_xml → local_directory (#37 Phase 3)

With `CLICKHOUSE_SKIP_USER_SETUP: "1"` (compose, verified against the 26.5
entrypoint) the entrypoint skips the per-start XML seeding entirely, so the
admin lives in `local_directory` access-control data persisted on the
`oelite-clickhouse-data` volume and survives recreates. The stock `users.xml`
`default` bootstrap account keeps `access_management=1` and is held to loopback
by `config/clickhouse/users.d/98-default-loopback.xml` (mounted for the dev
stack only; K8s instances use their own secret-based admin and do not mount it).

Migration procedure for an existing stack (operator window, ~5 minutes):

1. Before flipping the flag, create a break-glass SQL admin from the current
   XML admin, authenticated by the CURRENT `.env` value (fingerprints only,
   never the value):
   ```sql
   CREATE USER oelite_admin IDENTIFIED WITH sha256_hash BY '<sha256hex of .env CLICKHOUSE_ADMIN_PASSWORD>';
   GRANT CURRENT GRANTS ON *.* TO oelite_admin WITH GRANT OPTION;
   GRANT CREATE USER, ALTER USER, DROP USER, CREATE ROLE, ALTER ROLE, DROP ROLE, IMPERSONATE ON * TO oelite_admin WITH GRANT OPTION;
   GRANT ACCESS MANAGEMENT ON *.* TO oelite_admin;
   ```
   (Bare `GRANT ALL ON *.*` is refused to the XML admin — it lacks
   `NAMED COLLECTION ADMIN` itself; `GRANT CURRENT GRANTS` mirrors its grant
   set exactly. Verify parity: `SHOW GRANTS FOR oelite` vs
   `SHOW GRANTS FOR oelite_admin` with the username normalized.)
2. Ensure `CLICKHOUSE_SKIP_USER_SETUP: "1"` is in the compose service (merged
   #37 Phase 3 MR), then `docker compose -f docker-compose.shared.yml up -d
   --force-recreate oelite-clickhouse`. No XML user is generated; the
   `users_xml` `oelite` disappears; `oelite_admin` (and any prior
   `local_directory` users) persist via the data volume. The compose
   healthcheck reports unhealthy during this interim (the in-container client
   rides `CLICKHOUSE_USER`/`CLICKHOUSE_PASSWORD` from env, and `oelite` does
   not exist yet) — bounded to the minutes until step 3 completes.
3. Recreate `oelite` in `local_directory`, authenticated by the `.env` value
   (via the break-glass admin, or the loopback `default` bootstrap account —
   both hold access management):
   ```sql
   CREATE USER oelite IDENTIFIED WITH sha256_hash BY '<sha256hex of .env CLICKHOUSE_ADMIN_PASSWORD>';
   GRANT CURRENT GRANTS ON *.* TO oelite WITH GRANT OPTION;
   GRANT CREATE USER, ALTER USER, DROP USER, CREATE ROLE, ALTER ROLE, DROP ROLE, IMPERSONATE ON * TO oelite WITH GRANT OPTION;
   GRANT ACCESS MANAGEMENT ON *.* TO oelite;
   ```
   Derive the hex inside the container or pipe it via stdin; never place the
   password on a command line.
4. Verify the end state, then clean up:
   ```bash
   docker exec oelite-clickhouse clickhouse-client --query \
     "SELECT name, storage FROM system.users"   # exactly one oelite → local_directory
   ./scripts/init-clickhouse-users.sh           # green against the .env value
   ./oelite-stack.sh health                     # all OK incl. drift check
   ```
   then `DROP USER oelite_admin;` (break-glass no longer needed).
5. Rollback: remove/revert the flag and force-recreate — the XML `oelite`
   returns on the `.env` value (the pre-migration working shape). Never try to
   `ALTER` the XML copy (readonly); if a duplicate `oelite` ever coexists
   (XML + local_directory), keep the break-glass admin alive until the SQL
   copy is verified, then resolve the duplicate through a recreate rather
   than in-place edits.

**Which path applies when** (26.5 entrypoint, verified for #37 Phase 3
review F1 / MR !206): the initdb phase — which runs only when
`/var/lib/clickhouse/data` is absent, i.e. an **empty data volume** — executes
the `/docker-entrypoint-initdb.d` scripts and the `CLICKHOUSE_DB` create
through `clickhouse-client -u "$CLICKHOUSE_USER" --password
"$CLICKHOUSE_PASSWORD"`. Compose resolves that to
`oelite`/`$CLICKHOUSE_ADMIN_PASSWORD`, which does not exist in
`local_directory` access data on an empty volume: client auth failure → the
entrypoint aborts (`set -e`) → the container exits before the server starts →
`./oelite-stack.sh init` fails inside `./scripts/init-clickhouse-users.sh`
(a `docker exec` into the now-dead container). **Fresh first-init under the
flag therefore requires a bootstrap pass (below).** An **existing data
volume** (`/var/lib/clickhouse/data` present → `DATABASE_ALREADY_EXISTS`) is
unaffected: initdb is skipped entirely, no entrypoint client call is made,
and every later start just works. (Without the skip flag, a fresh init seeds
the XML `oelite` user normally and can then be migrated via the procedure
above.)

Fresh-first-init bootstrap pass for an empty data volume (placeholders only —
no secret values on a command line; `.env` must already exist, i.e.
`./scripts/generate-secrets.sh` has run; a crashed `oelite-clickhouse` from a
failed first `up` does not block this — the one-off shares only the volume):

1. Start a one-off bootstrap container with the client credentials emptied so
   the initdb client authenticates as the stock `default` bootstrap account
   (loopback-only via the mounted `98-default-loopback.xml`, empty password,
   `access_management=1` — the entrypoint falls back to `-u default` when
   `CLICKHOUSE_USER` is empty). `docker compose run` reuses the service's
   volume, mounts and `CLICKHOUSE_SKIP_USER_SETUP=1`, does not publish ports,
   and `--name` keeps it distinct from the real container:
   ```bash
   docker compose -f docker-compose.shared.yml run --rm -d \
     -e CLICKHOUSE_USER= -e CLICKHOUSE_PASSWORD= -e CLICKHOUSE_DB= \
     --name oelite-clickhouse-bootstrap oelite-clickhouse
   ```
2. Seed `oelite` from the `.env` value via the loopback `default` account —
   the same statements as migration step 3; derive the digest from stdin and
   type the raw password only at a non-echoing prompt:
   ```bash
   read -rs CLICKHOUSE_PW   # paste the .env CLICKHOUSE_ADMIN_PASSWORD; not echoed
   DIGEST=$(printf '%s' "$CLICKHOUSE_PW" | \
     docker exec -i oelite-clickhouse-bootstrap sha256sum | cut -d' ' -f1)
   unset CLICKHOUSE_PW
   docker exec oelite-clickhouse-bootstrap clickhouse-client --user default \
     --query "CREATE USER oelite IDENTIFIED WITH sha256_hash BY '$DIGEST'"
   docker exec oelite-clickhouse-bootstrap clickhouse-client --user default \
     --multiquery --query "
     GRANT CURRENT GRANTS ON *.* TO oelite WITH GRANT OPTION;
     GRANT CREATE USER, ALTER USER, DROP USER, CREATE ROLE, ALTER ROLE, DROP ROLE, IMPERSONATE ON * TO oelite WITH GRANT OPTION;
     GRANT ACCESS MANAGEMENT ON *.* TO oelite;"
   unset DIGEST
   ```
3. Stop the bootstrap container (`--rm` removes it; the seeded access data
   persists on the `oelite-clickhouse-data` volume), then run the stack
   normally — the data directory now exists, the entrypoint logs
   `ClickHouse Database directory appears to contain a database; Skipping
   initialization`, and init succeeds:
   ```bash
   docker stop oelite-clickhouse-bootstrap
   ./oelite-stack.sh init    # ./scripts/init-clickhouse-users.sh → green
   ./oelite-stack.sh health
   ```

## Debug / Monitoring UIs

The stack wrapper enables `--profile ui` **by default**. Use `--no-ui` to omit the
four additional UI containers, reducing the sum of memory limits by 1.75 GiB.
The built-in RabbitMQ, MinIO, and Mailpit UIs remain available.

```bash
./oelite-stack.sh up --no-ui
```

| Service | URL | Tool | Description |
|---|---|---|---|
| Redis | http://localhost:5540 | RedisInsight | Key browser, CLI, slowlog, memory analyzer |
| Kafka | http://localhost:8080 | Kafka UI | Topics, consumer groups, lag, message browser |
| MongoDB | http://localhost:3141 | MongoStudio | Schema, collections, aggregation builder |
| RabbitMQ | http://localhost:15672 | *(built-in management UI)* | Queues, exchanges, vhosts, message inspector |
| MinIO | http://localhost:9001 | *(built-in console)* | Bucket browser, object inspector |
| OpenSearch | http://localhost:5601 | OpenSearch Dashboards | Index browser, Dev Tools console, visualizations; sign in as `admin` using `OPENSEARCH_PASSWORD` |
| Mailpit | http://localhost:8025 | *(built-in web UI)* | Captured SMTP messages, attachments, REST API — starts with the core stack (not `--profile ui`) |

> **Mailpit mailbox is shared across all projects.** It has no per-project
> namespaces — isolate test data by using unique recipient addresses
> (e.g. `to:apex-test-<guid>@example.test`) and filtering the
> [REST API](http://localhost:8025/api/v1/messages) by recipient.

### Connecting UIs to Services

- **RedisInsight**: Auto-discovers the Redis instance. If prompted, connect to `oelite-redis:6379` with password from `.env` (`REDIS_PASSWORD`).
- **Kafka UI**: Cluster `oelite` is auto-configured in `docker-compose.shared.yml`.
- **MongoStudio**: Connects to `oelite-mongos:27017` using root credentials from `.env`.
  Set `MONGODB_ADMIN_ACCESS_KEY` in `.env` for admin access (generated on first `oelite-stack.sh up`).

## Secrets Management

**No credentials are committed to the repo.** Each developer generates random
credentials on first `up` and stores them in a per-machine, gitignored file.

| File | Committed? | Purpose |
|---|---|---|
| `.env.example` | yes | Schema + key names only (no values) |
| `.env` | **no** (gitignored) | Real random credentials for THIS machine |
| `.mongo.key` | **no** (gitignored) | MongoDB cluster auth key (binary, 756 bytes) |

### How it works

1. **First run** (`./oelite-stack.sh up` on a fresh clone):
   - `./scripts/generate-secrets.sh` creates `.env` with random passwords
     for: MongoDB root, ClickHouse admin, Redis, RabbitMQ, MinIO, OpenSearch.
   - `chmod 600` is applied (owner read/write only).
2. **Subsequent runs** — existing `.env` is preserved; credentials are NOT
   regenerated unless you ask. This means your password stays the same across
   restarts.
3. **Per-service consumption** — every service container mounts `.env`
   via `env_file: .env` in `docker-compose.shared.yml`.

### Common operations

```bash
# View current credentials (SENSITIVE — do not share or commit)
./scripts/generate-secrets.sh --print

# --rotate makes no changes. It prints the live-rotation runbook (Security
# REST API, exact .env update, Dashboards recreate, health verification).
./scripts/generate-secrets.sh --rotate

# Existing .env with an EMPTY OpenSearch value is refused even with this flag.
# For a NON-EMPTY legacy password recovered from the first-init-seeded live
# admin, this flag accepts/preserves that supplied value after recovery. It
# never invents or regenerates an OpenSearch password.
./scripts/generate-secrets.sh --confirm-opensearch-rotation

# Full reset (DESTROYS volumes AND credentials; last resort)
./oelite-stack.sh clean && ./oelite-stack.sh up && ./oelite-stack.sh init
```

### OpenSearch admin credential drift

The OpenSearch admin password is seeded into the data volume on **first init**
(`OPENSEARCH_INITIAL_ADMIN_PASSWORD` is only consumed when the volume is
empty). Editing `.env` afterwards does **not** rotate the live admin password.
`generate-secrets.sh` preserves an existing compliant password on ordinary runs.
If an existing value is empty or non-compliant, it stops with a warning rather
than silently regenerating it; after recovering the actual live value, use the
explicit `--confirm-opensearch-rotation` flag to accept/preserve the supplied
value. `--rotate` refuses before writing any secret and prints the live
rotation steps; it does not rotate credentials by itself. The confirmation flag
is only for a nonempty, non-compliant legacy password recovered from the live
seeded admin; it preserves that exact supplied value. Empty OpenSearch values
are always rejected before any credential write, even with confirmation.
Offline behavior is covered by
`scripts/tests/test-generate-secrets-opensearch.sh`.
Symptoms: `./oelite-stack.sh health` reports `401 unauthorized` for OpenSearch,
OpenSearch Dashboards loops on `[ResponseError]` and serves 503 on 5601, while
the OpenSearch container itself still reports `healthy` (its own healthcheck
expands the credential from the container's boot-time env).

Recovery:

```bash
# Option A — resync .env to the seeded admin (keeps all OpenSearch data).
# The live admin password only exists inside the container env; write it back
# to the gitignored .env, then recreate Dashboards so it re-reads the
# corrected credential. (ENVIRON is used instead of awk -v so backslash
# sequences in the password are never interpreted.)
cd infrastructure/oelite-stack
PW="$(docker exec oelite-opensearch printenv OPENSEARCH_PASSWORD)" \
  awk '{ if ($0 ~ /^OPENSEARCH_PASSWORD=/) print "OPENSEARCH_PASSWORD=" ENVIRON["PW"]; else print }' \
  .env > .env.tmp && mv .env.tmp .env && chmod 600 .env && unset PW
docker compose -f docker-compose.shared.yml --profile ui up -d oelite-opensearch-dashboards

# Option B — full reset (DESTROYS OpenSearch data volumes, then reseeds from .env):
./oelite-stack.sh clean && ./oelite-stack.sh up && ./oelite-stack.sh init
```

### Per-service credential overlap & replacement (#123)

Data-preserving credential replacement for Mongo project identities, Redis ACL
identities, ClickHouse application users, RabbitMQ project identities, MinIO
service accounts, and MongoStudioUI operator credentials is runbook-driven:
`docs/CREDENTIAL-OVERLAP-RUNBOOK.md`. The runbook requires a **distinct
replacement identity** (a same-user password rewrite is never recorded as
rotation), preserves all named data volumes (no `clean`, no volume deletion),
and defines owner-confirmed consumer inventory inputs, maintenance-window
gates, secret-manager backup/restore rollback, redacted fingerprint evidence,
stop conditions, and per-service fresh-connection vs existing-connection
invalidation semantics.

The offline gate helper refuses to proceed — naming every missing
prerequisite — when the consumer inventory, owner confirmations, approved
backup reference, per-service evidence, or maintenance-window confirmation is
absent. It never contacts a service and never handles secret values:

```bash
# Validate prerequisites (refuses, naming gaps, before anything else)
./scripts/credential-overlap.sh gates --service mongo \
  --inventory ./overlap/inventory.txt --evidence-dir ./overlap/evidence \
  --maintenance-window-approved

# Print the ordered procedure summary (cutover order, stop conditions,
# rollback semantics); mutates nothing
./scripts/credential-overlap.sh plan --service mongo --inventory ./overlap/inventory.txt

# Redacted evidence: record a timestamped fingerprint only (value on stdin,
# never echoed)
./scripts/credential-overlap.sh fingerprint <<< "<value>"

# Offline regression suites (no service contact, synthetic values)
bash scripts/tests/test-credential-overlap.sh
bash scripts/tests/test-credential-fingerprint.sh
```

MongoStudioUI operator credentials fail closed until the owner records the
auth backend, alternate operator access, persistent-data backup/recovery
evidence, and documented session/token invalidation behavior; unknown session
behavior blocks execution. Redis overlap requires the ACL dual-identity path;
without that evidence execution is blocked. Full procedure and evidence
format: `docs/CREDENTIAL-OVERLAP-RUNBOOK.md`.

### Health-check credential attestation

`./oelite-stack.sh health` compares SHA-256 fingerprints internally without
printing credentials or digests. The checker reads `.env` from the stack
directory; from a Git worktree without its own `.env`, it resolves the main
checkout's stack `.env` through Git's common directory. Redis and MinIO are
checked against Docker's boot-time `Config.Env`, not the live credential store.
Redis is additionally checked against its `--requirepass` command argument.
For Chainguard MinIO the checker never falls back to `.Config.Cmd` tokens (#156).

A mismatch is reported as `[DRIFT]`. Missing metadata or a failed digest is
reported as unverifiable. If neither `shasum` nor `sha256sum` is on `PATH`,
credential drift checks are skipped with a warning; the rest of the health check
still runs. To restore attestation, install `sha256sum` from GNU coreutils or
`shasum` from Perl Digest::SHA. Do not use `generate-secrets.sh --print` in
evidence or shared output.

RabbitMQ application login remains **unverifiable** (#153 AC-3, owner: Ethan).
`rabbitmq-diagnostics ping` checks node liveness using an Erlang cookie, and
`Config.Env` cannot attest credentials stored in a preserved broker volume.
The authenticated probe is deferred until it can be verified to keep credentials
out of command arguments and logs and to distinguish rejected credentials from
insufficient management permissions, unavailable endpoints, and ambiguous responses.

The `stack-infra-tests` CI job runs the offline drift suite. From the repository
root: `bash infrastructure/oelite-stack/scripts/tests/test-health-drift.sh`.

### `ORIGIN_AUTH_KEY_ENCRYPTION` local test decision

This key is an **origin-auth application setting**, not a shared-stack
credential, and must not be added to the stack `.env` or committed. For local
Debug/integration testing, `origin-auth/scripts/test-env.sh` generates a
cryptographically random, process-only 32-byte Base64 key when the variable is
unset; `scripts/start-api.sh` applies the same ephemeral fallback and validates
an explicitly exported key. For a repeatable local API process, export a
locally-held 32-byte Base64 key before starting; never print or commit it. A
Release build requires the variable and does not use the Debug fallback.

### Adding a new service to the secrets flow

If you add a service that needs a credential, edit `scripts/generate-secrets.sh`:
add the key name to the `SECRETS=(...)` array at the bottom. Then add the
key to `.env.example` (committed) with an empty value.

## Topology

```
┌──────────────────────────────────────────────────────────────┐
│  OElite Shared Stack (docker-compose.shared.yml)             │
│                                                              │
│  ┌─────────────────────────┐    ┌──────────────────────┐    │
│  │ MongoDB Sharded RS      │    │ Redis 8.8            │    │
│  │  configsvr×3 (27019)    │    │  localhost:6379      │    │
│  │  shard1 (27018)         │    │  db 0..15 per proj   │    │
│  │  mongos (27017)         │    └──────────────────────┘    │
│  │  ↓ apps connect here    │                                 │
│  └─────────────────────────┘    ┌──────────────────────┐    │
│                                 │ ClickHouse 26.5      │    │
│  ┌─────────────────────────┐    │  HTTP: 8123          │    │
│  │ Kafka 8.3 (KRaft)       │    │  Native: internal    │    │
│  │  localhost:9092         │    │  db per project      │    │
│  │  topic prefix per proj  │    └──────────────────────┘    │
│  └─────────────────────────┘                                 │
│  ┌─────────────────────────┐    ┌──────────────────────────────┐    ┌─────────────────────┐    │
│  │ MinIO (S3)              │    │ RabbitMQ 4.3               │    │ OpenSearch 3.7        │    │
│  │  API: 9000, Console:9001│    │  AMQP: 5672                │    │  API: 9200           │    │
│  │  bucket per project     │    │  Mgmt UI: 15672            │    └─────────────────────┘    │
│  └─────────────────────────┘    │  vhost per project        │                        │
│                                 └──────────────────────────────┘                        │
└──────────────────────────────────────────────────────────────┘

## Resource Budget

These totals sum the default `mem_limit` values in [Docker Compose](docker-compose.shared.yml)
for long-running services. They are container limits, not measured usage or host RAM requirements.
Compose does not set per-service CPU limits.

| Service | Memory limit |
|---|---|
| mongo-configsvr×3 | 512 MiB each |
| mongo-shard-1 (primary) | 2 GiB |
| mongo-shard-1 (secondary/arb) | 1,536 MiB |
| mongo-mongos | 512 MiB |
| redis | 512 MiB |
| clickhouse | 4 GiB by default (`CLICKHOUSE_MEM_LIMIT`) |
| kafka | 1,024 MiB (JVM heap bounded to 512 MiB) |
| rabbitmq | 2 GiB |
| minio | 512 MiB |
| opensearch | 1,024 MiB |
| mailpit | 128 MiB |
| **UI services** (`--profile ui`, skipped by `--no-ui`) | |
| redisinsight | 256 MiB |
| kafka-ui | 512 MiB |
| mongostudio | 512 MiB |
| opensearch-dashboards | 512 MiB |
| **Total (default, with UIs)** | **~16.4 GiB** |
| **Total (`--no-ui`)** | **~14.6 GiB** |

Totals are the sum of the `mem_limit` values in [docker-compose.shared.yml](docker-compose.shared.yml)
as checked in — reproducible by reading the file, no Docker render required. ClickHouse is summed
at its `${CLICKHOUSE_MEM_LIMIT:-4096m}` default, and the `init` one-shot jobs set no memory limit.
Arithmetic for the RabbitMQ 2 GiB limit merged by MR !227:

- Core (`--no-ui`): 3×512 + 2,048 + 1,536 + 512 + 512 + 4,096 + 1,024 + 2,048 + 512 + 1,024 + 128 = **14,976 MiB (14.625 GiB)**
- UI overlay (`--profile ui`): 256 + 512 + 512 + 512 = **1,792 MiB (1.75 GiB)**
- With UIs: 14,976 + 1,792 = **16,768 MiB (16.375 GiB)**

(With the pre-!227 RabbitMQ limit of 512 MiB the same sums were 13,440 MiB core / 15,232 MiB with UIs.)

The opt-in `mongo-auth` profile (`oelite-mongo-auth`, 512 MiB) is **not** part of these totals:
it is started only via `./oelite-stack.sh mongo-auth up`.

> **Kafka sizing** (coding-standards#208): the broker JVM heap is explicitly bounded to
> 512 MiB (`KAFKA_HEAP_OPTS`) under the 1,024 MiB container limit. Without the override
> the cp-kafka image defaults to `-Xms1G -Xmx1G`, which equals the container limit and
> makes the broker OOMKilled on startup or catch-up load (exit 137). Keep the heap
> strictly below `mem_limit`; do not remove the override without raising the limit.

> **ClickHouse sizing** (issues/28): ClickHouse runs with a 4 GiB container limit,
> a 3 GiB `max_server_memory_usage` cap, explicitly bounded caches, and jemalloc decay
> tuning in `config/clickhouse/config.d/99-oelite-memory.xml`. A per-query bound remains
> configured in `config/clickhouse/users.d/99-oelite-limits.xml`. This avoids the Code 241
> OOM wedge caused by auto-sized caches consuming the old 2 GiB container budget. The
> health check runs `SELECT 1`, so a memory-starved ClickHouse fails `./oelite-stack.sh
> health` instead of reporting green.

> **⚠️ ClickHouse HARD RULE — MINIMUM 4 GiB RAM (owner-declared 2026-11-14)**
>
> Applies to EVERY ClickHouse instance: the shared dev stack, **UAT**, and **Production**.
>
> 1. **Memory limit ≥ 4 GiB, always.** The compose `mem_limit` (overridable upward via
>    `CLICKHOUSE_MEM_LIMIT`, never downward) and the K8s StatefulSet
>    `resources.limits.memory` MUST be ≥ `4Gi`. A 2 GiB (or smaller) limit is a **defect**,
>    not a tuning choice: with the caches auto-sizing to the memory budget, even `SELECT 1`
>    returns Code 241 (`MEMORY_LIMIT_EXCEEDED`), the liveness probe degrades, and the pod
>    enters a restart loop that takes every ClickHouse-dependent service down with it.
> 2. **Memory-bounding config is MANDATORY, not opt-in.** Both
>    `config/clickhouse/config.d/99-oelite-memory.xml` (server ceiling + explicit cache
>    bounds) and `config/clickhouse/users.d/99-oelite-limits.xml` (per-query bound) must be
>    mounted unconditionally — never behind a compose profile or an optional flag. The
>    server cap must stay strictly below the container limit (≥ ~0.5 GiB kernel margin) so
>    an oversized query hits the recoverable soft 241 before the cgroup OOM-killer fires.
> 3. **Healthchecks run a real query (`SELECT 1`), never `/ping`.** A memory-starved
>    ClickHouse still answers `/ping` — the probe would hide the wedge instead of failing.
>    Local stack: `docker-compose.shared.yml` healthcheck + `scripts/health-check.sh`.
>    K8s: `config/clickhouse/k8s/clickhouse-hardening-patch.yaml` (canonical strategic-merge
>    patch for the UAT/Production `clickhouse` StatefulSet).
> 4. **No anonymous public ingress.** ClickHouse HTTP/TCP must not be reachable from the
>    public internet without an IP allowlist; cluster consumers use the in-cluster Service.
>    See `config/clickhouse/k8s/clickhouse-ingress-allowlist.template.yaml`.
>
> Citation: oelite/uranus/origin-auth#1859 (diagnosis note 102543, authorization
> note 102600), #1843. Canonical standard: `1_dotNet_coding_standards/16-SHARED-LOCAL-INFRASTRUCTURE.md`
> § "ClickHouse Memory Minimum — HARD RULE". Standard hardening tracked by
> oelite/coding-standards#145 / #146.

Tested on: 23 GB RAM, 8+ core machines. Use `--no-ui` on memory-constrained machines to omit the additional UI containers.

## Commands

```bash
./oelite-stack.sh up        # Start all services
./oelite-stack.sh init      # Initialize MongoDB sharding (CSRS → shard → add-shard)
./oelite-stack.sh down      # Stop all services
./oelite-stack.sh health    # Health check
./oelite-stack.sh status    # Show running containers
./oelite-stack.sh logs      # Tail logs (optional: oelite-mongos)
./oelite-stack.sh mongo-auth up|down|status|env
                            # Opt-in authorization-enabled MongoDB (27100)
./oelite-stack.sh clean     # DELETE all data (irreversible!)
```

## Migration from Per-Repo `docker-compose.dev.yml`

If your repo currently has a per-repo `docker-compose.dev.yml`:

1. **Delete** the file (or move to `archive/` for reference).
2. **Update** your app's `appsettings.init.json` connection string to use the shared stack.
3. **Run the project onboarding scripts** to create your database, vhost, bucket
   (with `set -a; source .env; set +a` first — every required credential name is
   fail-closed: no default is constructed):
   - MongoDB: `./scripts/init-per-project-dbs.sh your-project`
   - RabbitMQ: `./scripts/init-rabbitmq.sh your-project`
   - MinIO: `./scripts/init-minio.sh oelite-your-project`
4. **No code changes required** — connection string points to the same `localhost:27017` (now via mongos).

## Need a Service the Stack Does Not Provide?

Do not start it locally in a per-repo container. Open a GitLab issue on
`oelite/coding-standards` for **Ethan (DevOps)** to add it to
`docker-compose.shared.yml` with a canonical port and a per-project isolation
mechanism. That is the only supported path for a new local-dev dependency.

## CI/CD

- CI/CD pipelines **must not** spin up these services. Use `Category!=Integration` filter on `dotnet test`. A protected-branch CI integration job may use ephemeral, job-scoped runner `services:` per `5_git_workflow_standards/CI-PIPELINE-EFFICIENCY-STANDARD.md` §1/§2.4; retain services only for a consuming integration job. See `coding-standards/1_dotNet_coding_standards/14-TESTING-STANDARDS.md` for the full test categorization rules.

## Remote K8s Clusters (UAT / Production)

Per-environment remote cluster configs live under `clusters/` and are **gitignored** (they contain kubeconfigs and credentials). Only high-privilege operators place these files locally; they are **never committed**.

```
infrastructure/oelite-stack/
└── clusters/
    ├── UAT/
    │   ├── kubeconfig/           ← exactly ONE kubeconfig file (any filename)
    │   └── cluster-config/       ← cluster bootstrap scripts + app manifests
    │       ├── 1.k8s-metallb-public-ips.sh
    │       ├── 2.storage-class.sh
    │       ├── 3.cert-manager.sh
    │       ├── 4.nginx-ingress.sh
    │       ├── 5.private-registry-and-secrets.sh
    │       ├── 6.apps-installs.sh
    │       ├── metallb/ cert-manager/ ingress/ storage/
    │       └── apps/ (mongodb, redis, clickhouse, kafka, rabbitmq, opensearch)
    └── Production/
        ├── kubeconfig/
        └── cluster-config/
```

### ClickHouse hardening on UAT / Production (MANDATORY)

Both clusters run a single-node `clickhouse` StatefulSet in the `default` namespace. Its
memory limit and bounding config are governed by the **4 GiB hard rule** above. Canonical,
repo-managed artefacts:

| Artefact | Purpose |
|---|---|
| `config/clickhouse/config.d/99-oelite-memory.xml` | Server ceiling + explicit cache bounds (source of the `clickhouse-memory-config` ConfigMap) |
| `config/clickhouse/users.d/99-oelite-limits.xml` | Per-query bound (source of the `clickhouse-limits-config` ConfigMap) |
| `config/clickhouse/k8s/clickhouse-hardening-patch.yaml` | Strategic-merge patch: `limits.memory: 4Gi`, mounts, `MALLOC_CONF`, `SELECT 1` probes |
| `config/clickhouse/k8s/clickhouse-ingress-allowlist.template.yaml` | Ingress lockdown: allowlist-only public access |

Apply (one replica at a time — single-node StatefulSet, so a rolling update never takes the
cluster down; PVC is untouched, no data loss):

```bash
cd infrastructure/oelite-stack
ENV=UAT   # or Production

# 1. ConfigMaps from the canonical files (never hand-edit the XML on the cluster)
./oelite-stack.sh cluster "$ENV" kubectl -n default create configmap clickhouse-memory-config \
  --from-file=99-oelite-memory.xml=config/clickhouse/config.d/99-oelite-memory.xml \
  --dry-run=client -o yaml | ./oelite-stack.sh cluster "$ENV" kubectl apply -f -
./oelite-stack.sh cluster "$ENV" kubectl -n default create configmap clickhouse-limits-config \
  --from-file=99-oelite-limits.xml=config/clickhouse/users.d/99-oelite-limits.xml \
  --dry-run=client -o yaml | ./oelite-stack.sh cluster "$ENV" kubectl apply -f -

# 2. Patch the StatefulSet (limit 4Gi + bounding-config mounts + SELECT 1 probes)
./oelite-stack.sh cluster "$ENV" kubectl -n default patch statefulset clickhouse \
  --type=strategic --patch-file config/clickhouse/k8s/clickhouse-hardening-patch.yaml

# 3. Roll and wait for Ready
./oelite-stack.sh cluster "$ENV" kubectl -n default rollout status statefulset/clickhouse --timeout=5m
```

Verify (must show `4Gi` and 0 restarts):

```bash
./oelite-stack.sh cluster "$ENV" kubectl -n default get statefulset clickhouse \
  -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}{"\n"}'
./oelite-stack.sh cluster "$ENV" kubectl -n default get pod clickhouse-0 \
  -o jsonpath='{.status.containerStatuses[0].restartCount}{" ready="}{.status.containerStatuses[0].ready}{"\n"}'
./oelite-stack.sh cluster "$ENV" kubectl -n default exec clickhouse-0 -- clickhouse-client --query 'SELECT 1'
```

### ClickHouse 4 GiB — AC-2 runtime evidence and manifest-drift reconciliation (issue #145)

Historical operator reports, not fresh observations from this documentation change, are
recorded under the authorization in oelite/uranus/origin-auth#1859:

| Env | Memory limit | Server cap | Restarts | `SELECT 1` | Evidence |
|---|---|---|---|---|---|
| UAT | `4Gi` | 3221225472 (3.0 GiB) | 0 | OK | origin-auth#1859 notes 102653, 102729 |
| Production | cgroup `memory.max` 4294967296 (4 GiB) | 3.0 GiB | 0 | OK | origin-auth#1859 note 103322; coding-standards#145 note 103111 |

Production root cause was **not** memory alone: the tracked `users.xml` declared a second
auth method for `admin` (`password_sha256_hex` plus the entrypoint Secret), which ClickHouse
26.5 rejects with Code 36 → exit 91 → CrashLoopBackOff. The hash was removed from the
tracked Production `clickhouse-users.yaml` by MR !161 (commit `c2e8eba`); the admin
credential is now sourced only from the `clickhouse-admin-secret` Secret.

**Staged-vs-canonical manifest drift.** The historical report in coding-standards#145 note
103111 identified comment-only differences in the staged memory/limits copies and a stale
admin hash in the staged users manifest. MR !161 subsequently removed the hash from the
tracked Production users manifest; it did not establish the state of other operator copies.
Canonical memory/limits XML and the hardening patch are version-controlled under
`config/clickhouse/`. Staged copies under `clusters/<ENV>/cluster-config/apps/clickhouse/`
are generally ignored and operator-local, although the Production `clickhouse-users.yaml`
is tracked. Do not commit other cluster material, which can contain credentials. The apply
path above reads the canonical memory/limits and patch files directly; a stale staged copy
must not be used as an apply source. An operator can refresh these three staging copies
locally after reviewing the destination (not as a rollback backup):

```bash
cd infrastructure/oelite-stack
ENV=UAT   # or Production
STAGE="clusters/$ENV/cluster-config/apps/clickhouse"
cp config/clickhouse/config.d/99-oelite-memory.xml       "$STAGE/99-oelite-memory.xml"
cp config/clickhouse/users.d/99-oelite-limits.xml        "$STAGE/99-oelite-limits.xml"
cp config/clickhouse/k8s/clickhouse-hardening-patch.yaml "$STAGE/clickhouse-hardening-patch.yaml"
```

**Residual operator evidence:** the historical Production report records the cgroup limit,
not a direct StatefulSet `resources.limits.memory` readout. An operator must record a
sanitized current StatefulSet limit for both environments, and verify or refresh each local
staged copy and the users manifest without exposing credentials. The ignored copies' current
state cannot be established by this MR. Preserve separate rollback backups before refreshing
staging; copying canonical files does not itself prove live configuration or prevent drift.

### oelite-stack.sh cluster helpers

```bash
cd infrastructure/oelite-stack

./oelite-stack.sh cluster list                      # list environments
./oelite-stack.sh cluster UAT kubectl get pods      # run kubectl against UAT
./oelite-stack.sh cluster UAT health                # health summary of UAT
./oelite-stack.sh cluster UAT audit                 # resource audit (nodes + top pods)
./oelite-stack.sh cluster Production kubectl get nodes
./oelite-stack.sh cluster UAT kubeconfig-path       # print resolved KUBECONFIG path
```

The helper resolves the single kubeconfig inside `clusters/<ENV>/kubeconfig/` (exactly one per environment, any filename) and exports `KUBECONFIG` for the command.

### CI/CD kubeconfig injection

CI/CD pipelines deploy to K8s using GitLab CI/CD variables, **not** local kubeconfig files:

- `$OElite_K8S` — kubeconfig for the oelite.io cluster (Production)
- `$PHANES_K8S` — kubeconfig for the phanes.ltd cluster (UAT)

Store these as GitLab **file-type** CI/CD variables. In `.gitlab-ci.yml`:

```yaml
# ⚠️ HARD GATE §2.1.2: UAT deploys ONLY from the uat branch
deploy_uat:
  stage: deploy_k8s
  image: bitnami/kubectl:latest
  environment:
    name: uat
    url: https://uat.phanes.ltd
  rules:
    - if: '$CI_COMMIT_BRANCH == "uat"'          # HARD GATE: only deploys from uat branch
  script:
    - kubectl --kubeconfig "$PHANES_K8S" -n oelite-uat apply -f k8s/
    - kubectl --kubeconfig "$PHANES_K8S" -n oelite-uat rollout status deploy/<name>

# ⚠️ HARD GATE §2.1.2: Production deploys ONLY from the main branch + manual gate
deploy_prod:
  stage: deploy_k8s
  image: bitnami/kubectl:latest
  environment:
    name: production
    url: https://www.oelite.io
  rules:
    - if: '$CI_COMMIT_BRANCH == "main"'          # HARD GATE: only deploys from main branch
      when: manual                               # manual gate ON TOP of branch gate
  script:
    - ./scripts/verify-uat-deployed.sh "$CI_COMMIT_SHA"   # artifact continuity check — fails if SHA never deployed to UAT
    - kubectl --kubeconfig "$OElite_K8S" -n oelite-prod apply -f k8s/
    - kubectl --kubeconfig "$OElite_K8S" -n oelite-prod rollout status deploy/<name>
```

Namespaces follow the platform convention: `oelite-dev`, `oelite-uat`, `oelite-prod`.

#### Artifact continuity (SHA-tagged images)

Images are built ONCE when the MR merges into `develop`:

```yaml
build_and_push:
  stage: build
  script:
    - docker build -t registry.phanes.ltd/oelite/<service>:$CI_COMMIT_SHA .
    - docker push registry.phanes.ltd/oelite/<service>:$CI_COMMIT_SHA
  rules:
    - if: '$CI_COMMIT_BRANCH == "develop"'
```

Both `deploy_uat` and `deploy_prod` MUST reference the exact same SHA tag — never rebuild per environment. The `verify-uat-deployed.sh` script in the Production deploy checks that the image SHA was previously deployed to UAT; if not, the pipeline fails. This makes it structurally impossible for code to reach Production that never passed UAT.

#### verify-uat-deployed.sh (artifact continuity check)

The canonical implementation is committed and versioned at **`coding-standards/scripts/verify-uat-deployed.sh`** (owned by Ethan). Copy it into each deployable repo's `scripts/` folder — or invoke it directly from a shared CI template — so `deploy_prod` fails closed when the image SHA was never deployed to UAT.

```bash
# Usage: verify-uat-deployed.sh <sha>
./scripts/verify-uat-deployed.sh "$CI_COMMIT_SHA"
```

Behavior:
- **`UAT_CHECK_BACKEND=kubectl`** (default): inspects the `oelite.io/sha` annotation on running deployments in the `oelite-uat` namespace, using `$PHANES_K8S` as the kubeconfig when set.
- **`UAT_CHECK_BACKEND=gitlab`**: queries the GitLab Environments/Deployments API (`CI_API_V4_URL` + `CI_PROJECT_ID` + `GITLAB_TOKEN`/`CI_JOB_TOKEN`) for the project's `uat` environment deployment history. The query is **paginated** (`per_page=100` + `X-Next-Page` walk, bounded by `UAT_DEPLOYMENTS_MAX_PAGES`, default 20) so an older valid UAT deployment beyond page 1 is never missed (kortex !499 hardening, Maya review 128912).
- **Empty/missing SHA** → usage error, exit 1.
- **SHA absent from UAT** → clear error, exit 1 (fails closed). **SHA present** → success message, exit 0.
- **Invalid SHA shape** (not `^[0-9a-fA-F]{7,64}$`) → error, exit 1 — the SHA is shape-validated *before* it is used in any query pattern.
- **gitlab backend match** is exact on the JSON `"sha"` field — never a loose substring.
- **Fail-closed pagination**: exhausting the page bound, a non-numeric `X-Next-Page` header, a non-monotonic (cyclic) next page, or an empty/failed page response all exit 1. The token is used only inside the curl header array; it and the response body are never echoed.
- **`--test`** flag runs the built-in self-tests (10 cases: kubectl + gitlab backends, present/absent, page-2 pagination hit, SHA-absent-across-pages, invalid SHA shape, non-numeric next page, empty response).
- Idempotent and side-effect free — safe to run in CI.

**CI image pinning (consuming repos):** the `verify:uat-deployed` CI job must pin its image (never `:latest`) with bash+curl presence checks:

```yaml
verify:uat-deployed:
  stage: deploy_k8s
  image: alpine:3.22.2            # pinned — never :latest (kortex !499 pattern)
  before_script:
    - apk add --no-cache bash curl
    - bash --version | head -n 1  # presence check — fail fast
    - curl --version | head -n 1
  script:
    - bash ./scripts/verify-uat-deployed.sh "$CI_COMMIT_SHA"
```

Alternatively, query the GitLab Environments API directly for the project's UAT deployment history. The key requirement: the Production deploy MUST fail if the SHA was never deployed to UAT.

Namespaces follow the platform convention: `oelite-dev`, `oelite-uat`, `oelite-prod`; production deploys are `when: manual` on top of the `main`-branch gate (see `GIT-WORKFLOW-STANDARDS.md` §2.1.2).

### Public TCP port allowlist (firewall)

The nginx-ingress LoadBalancer exposes shared-infra TCP ports publicly (MongoDB 27017, RabbitMQ 5672/1883, Redis 6379, ClickHouse 8123/9000, Kafka 9092/9094, OpenSearch 9200). Services enforce their own credentials; add a node-level allowlist for defense-in-depth:

```bash
cd infrastructure/oelite-stack

# 1. Operator-local config (gitignored): clusters/<ENV>/firewall-allowlist.conf + allowlist.ips
#    Copy scripts/tcp-allowlist.conf.example → clusters/<ENV>/firewall-allowlist.conf

# 2. Add your current public IP to the allowlist
./scripts/tcp-allowlist.sh UAT add-my-ip

# 3. Preview, then apply (keep an SSH session open while applying!)
./scripts/tcp-allowlist.sh UAT dry-run
./scripts/tcp-allowlist.sh UAT apply

# 4. Verify
./scripts/tcp-allowlist.sh UAT status
```

SSH (22) and the Kubernetes API (6443) are always protected and never denied by the tool. Denied ports keep working from cluster-internal pods — only external sources are filtered.

## Related

- Standard: `coding-standards/1_dotNet_coding_standards/16-SHARED-LOCAL-INFRASTRUCTURE.md`
- Issue: `oelite/coding-standards#25` ([INFRA-002] Add OpenSearch)
- Owner: **Ethan** (DevOps)
