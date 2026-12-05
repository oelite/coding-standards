# 16. Shared Local Infrastructure

**Status**: Active (since 2026-09-07)
**Owner**: Ethan (DevOps), Marcus (architecture review)
**Related**: AGENTS.md §7 (Local Infrastructure), testing-standards §14

## Core Principle

A **single, shared** OElite infrastructure stack runs once per developer machine. All repos, all worktrees, and all agents connect to the same services. Per-project isolation is achieved via **namespaces** (databases, buckets, vhosts, topic prefixes) — **never** via separate container instances.

## The Problem This Solves

The pre-2026 model was per-repo `docker-compose.dev.yml`. With 9+ repos and 30+ active worktrees, this produced:

- **30+ duplicate MongoDB containers** on a developer's machine
- **Port conflicts** (multiple repos want `27017`)
- **Standalone MongoDB** in dev while production is sharded — sharding bugs only surfaced in production
- **Resource waste** — every worktree restart re-pulled images and reset volumes

## Mandatory Architecture

### Machine Topology (one per dev machine)

```
infrastructure/oelite-stack/  (in coding-standards repo)
  ├── docker-compose.shared.yml   ← the canonical stack
  ├── oelite-stack.sh             ← start/stop/init/health wrapper
  ├── scripts/                    ← init + health-check
  └── README.md
```

**All** OElite services that a local dev needs are here. **No per-repo compose file may redefine these services.**

### Remote K8s Clusters (UAT / Production)

The same `infrastructure/oelite-stack/` directory also hosts **gitignored** per-environment remote cluster material:

```
clusters/<ENV>/kubeconfig/      ← exactly ONE kubeconfig file per environment (any filename)
clusters/<ENV>/cluster-config/  ← cluster bootstrap scripts + per-app manifests
```

- **Never commit** `infrastructure/oelite-stack/clusters/` — kubeconfigs are credentials. The path is enforced via `.gitignore`.
- Only high-privilege operators distribute these files; not every developer checkout has a `clusters/` folder.
- Manage connections via `./oelite-stack.sh cluster <ENV> {kubectl|health|audit|kubeconfig-path}` (see `infrastructure/oelite-stack/README.md`).
- CI/CD deploys use GitLab CI/CD **file variables** `$OElite_K8S` (Production) and `$PHANES_K8S` (UAT) — never committed kubeconfigs.

### Per-Service Isolation

| Service | Isolation | Example |
|---|---|---|
| MongoDB | Database-per-project | `mongodb://localhost:27017/origin_auth` |
| Redis | Database number (0–15) or key prefix | `SELECT 5` for hermes |
| ClickHouse | Database-per-project | `CREATE DATABASE origin_auth` |
| Kafka | Topic prefix | `oelite.origin-auth.*` |
| RabbitMQ | Virtual host | `/oelite/origin-auth` |
| MinIO | Bucket-per-project | `oelite-origin-auth` |
| OpenSearch | Index-per-project | `oelite-origin-auth-*` |
| Mailpit | Shared mailbox; use unique recipient addresses | `to:apex-test-<guid>@example.test` |

### ClickHouse Memory Minimum — HARD RULE

The shared ClickHouse instance MUST have a container memory limit of at least **4 GiB** in local development, UAT, and Production. A 2 GiB limit is a defect. ClickHouse 26.5 auto-sized caches can exhaust the smaller budget, causing Code 241 (`MEMORY_LIMIT_EXCEEDED`) and restart loops. The canonical memory and per-query bounds must also be mounted; the server cap must remain below the container limit. See `infrastructure/oelite-stack/README.md` for sizing, provisioning and verification. Authority: [issue #145](https://code.phanes.ltd/oelite/coding-standards/-/issues/145) and [origin-auth #1859](https://code.phanes.ltd/oelite/uranus/origin-auth/-/issues/1859).

### MongoDB Is a Sharded Replica Set — Always

The shared MongoDB is a **production-mimicking sharded replica set**:

- 3-node config server replica set (CSRS) on port 27019
- 1-node shard replica set (primary + non-electable secondary) on port 27018
- mongos router on port 27017 (app entry point)

**Why mandatory:**
- OElite.Restme uses change streams (denormalized cascade updates, event sync)
- Change streams **require** replica set mode
- Sharded collection operations (`sh.shardCollection()`) only work in sharded clusters
- All sharding-related bugs must be caught locally, not in UAT/prod

Apps connect via the **mongos** connection string:

```
mongodb://localhost:27017/?directConnection=true
```

(`directConnection=true` tells the driver to skip replica set discovery and go straight to mongos.)

## Rules

### Dedicated authorization-enabled MongoDB (test-only exception)

The sharded cluster above runs **without** access control by design: apps connect
through `mongos` unauthenticated. A narrow class of security tests must prove that
a least-privilege principal is refused *by the database itself* (e.g. Apex
`#1121` AC-A / `#954` AC-T4: insert-only audit principal). That cannot be proven
against a non-enforcing server.

The sanctioned answer is a **dedicated, opt-in, single-node authorization-enabled
`mongod` defined inside `infrastructure/oelite-stack`** (`oelite-mongo-auth`, compose
profile `mongo-auth`, port `27100`, own volume + keyFile). It is part of the
singleton stack — not a per-repo compose file and not `docker run` — and it never
starts under the default `./oelite-stack.sh up`. Enabling auth on the sharded
cluster itself remains prohibited without a separate Ethan/Marcus-approved change.
See `infrastructure/oelite-stack/README.md` § "Dedicated authorization-enabled
MongoDB (least-privilege tests)".

### ✅ REQUIRED

1. **All dev work uses the shared stack.** No new `docker-compose.dev.yml` in any repo may redefine MongoDB, Redis, ClickHouse, Kafka, RabbitMQ, MinIO, OpenSearch, or Mailpit.
2. **One-time machine setup.** Each developer runs `./oelite-stack.sh up && ./oelite-stack.sh init` once per fresh machine clone. Per-project databases/vhosts/buckets are created by running the project onboarding scripts (see `scripts/init-per-project-dbs.sh`, `init-rabbitmq.sh`, `init-minio.sh`).
3. **Connection strings use canonical ports** (27017, 6379, 8123, 9000, 9092, 5672, 1025 SMTP, 8025 Mailpit UI/API).
4. **Per-project databases/buckets/vhosts** are created by running the project onboarding scripts during project setup. Credentials are stored in the project's own gitignored secrets. Never committed to coding-standards.
5. **Worktrees never spin up containers.** New worktrees connect to the existing singleton.
6. **The shared stack is developer-machine infrastructure; CI never touches it.** Integration tests normally run locally against this singleton. CI uses `Category!=Integration` unless a protected-branch CI integration job actually runs those tests using runner-provided, job-scoped GitLab `services:` (see `5_git_workflow_standards/CI-PIPELINE-EFFICIENCY-STANDARD.md` §1 and §2.4).
7. **A stopped or unhealthy shared service is recovered by restarting the shared stack** — `./oelite-stack.sh up` (idempotent). This is the ONLY sanctioned recovery path. **Never** create a replacement container, a per-repo compose file, or a Testcontainers fixture to stand in for a down service.

### CI Runner Service Scope

The singleton and Gate E rules above govern developer machines and their worktrees. They do not prohibit ephemeral, job-scoped GitLab runner `services:` declared in `.gitlab-ci.yml`: those runner-side services are not instances of, and must never connect to, a developer's shared stack. CI service provisioning is governed by `5_git_workflow_standards/CI-PIPELINE-EFFICIENCY-STANDARD.md`; it is permitted only when a CI integration job actually consumes the services. If integration tests are filtered out and no such job consumes them, the service declarations are dead configuration and MUST be removed. Apex #794 / MR !405 is the audit precedent: unused service containers were removed after confirming no integration job consumed them.

### ❌ PROHIBITED

1. **Per-repo MongoDB containers** in any `docker-compose*.yml`. The shared stack owns MongoDB.
2. **Per-repo Redis, ClickHouse, Kafka, RabbitMQ, MinIO, OpenSearch, or Mailpit** instances. Use the shared stack.
3. **Port remapping** of the canonical ports (27017, 6379, 9092, etc.) per-repo. Conflict resolution is at the compose level, not the app level.
4. **Connecting directly to mongod** processes (configsvr, shard). All app code MUST go through mongos on 27017.
5. **Embedding infra credentials in repos.** Use the `.env.example` template; copy to `.env` (gitignored) for local overrides.
6. **`docker run` for a shared service.** `docker run mongo:8.2`, `docker run -p 27020:27017 redis`, etc. are all prohibited — the stack is managed exclusively through `oelite-stack.sh`.
7. **Testcontainers-style ephemeral containers** for MongoDB/Redis/etc. in integration test fixtures. The shared stack is the machine-wide singleton; a per-test container is a second instance.
8. **Per-repo test/dev compose files that define shared services** — `docker-compose.test.yml`, `docker-compose.dev.yml`, `docker-compose.int.yml`, `docker-compose.e2e.yml`. Machine-enforced by `oelite-guard.sh` Gate E.

> **Escape hatch (AC-011):** if a project genuinely needs a service the shared stack does not provide, **do not start a local container**. Open a GitLab issue for **Ethan (DevOps)** to add the service to the shared stack. The singleton is the correct long-term answer; a one-off container is not.

## Service Recovery Procedure (Shared Stack Is Down)

When a shared service is stopped, unhealthy, or missing, follow this procedure — **do not** create a replacement container.

| Step | Command | Purpose |
|---|---|---|
| 1 | `cd coding-standards/infrastructure/oelite-stack && ./oelite-stack.sh health` | Identify which service is down or unhealthy |
| 2 | `./oelite-stack.sh up` | Start/restart the shared stack (idempotent — safe to re-run) |
| 3 | `./oelite-stack.sh init` | One-time sharding + per-project namespaces (idempotent) |
| 4 | `./oelite-stack.sh health` | Re-verify all services healthy |
| 5 | `dotnet test --filter "Category=Integration"` | Run integration tests against the shared stack |

**If the shared stack still will not come up** (image pull failure, port conflict, volume corruption): escalate to **Ethan (DevOps)** with a GitLab issue on `oelite/coding-standards`. Do **not** work around the failure by starting a per-repo container — that reintroduces the exact problem this standard exists to prevent.

## Migration From Per-Repo Compose

Existing repos with `docker-compose.dev.yml` migrate in 4 steps:

1. **Delete** (or move to `archive/`) the existing `docker-compose.dev.yml`.
2. **Update** `appsettings.init.json` (or equivalent) with the shared connection string.
3. **Run the project onboarding scripts** to create your database, vhost, bucket:
   - MongoDB: `./scripts/init-per-project-dbs.sh <project>`
   - RabbitMQ: `./scripts/init-rabbitmq.sh <project>`
   - MinIO: `./scripts/init-minio.sh oelite-<project>`
4. **Verify** by running the integration test suite against the shared stack.

No application code changes are required — connection string is the only edit.

## What This Standard Does NOT Cover

- **Production infrastructure** (Kubernetes, CI/CD, cloud deployments). In particular, runner-side ephemeral GitLab `services:` are outside this developer-machine singleton standard and are governed by `5_git_workflow_standards/CI-PIPELINE-EFFICIENCY-STANDARD.md` §1 and §2.4; they are retained only for a CI integration job that consumes them. See `agents/packs/infrastructure.md` for CI/CD pipeline requirements, and `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §2.1.2 ("Branch Promotion & Deployment Gates") for the promotion-gate standard governing develop → uat → main deployments.
- **Application-level sharding decisions** (which collections to shard, which shard keys) — owned by each app
- **Cross-region replication** — not needed in local dev
- **Replacing a shared-stack service credential live** — credential replacement follows the data-preserving overlap/rollback runbook in `infrastructure/oelite-stack/docs/CREDENTIAL-OVERLAP-RUNBOOK.md` (issue #123): a distinct replacement identity per credential class, owner-confirmed consumer inventory, maintenance-window gate, approved secret-manager backup/restore rollback, and redacted fingerprint evidence, gated offline by `infrastructure/oelite-stack/scripts/credential-overlap.sh`. No rotation, restart, or environment mutation happens without a separate owner-approved window; a same-user password rewrite is never recorded as rotation.

## Verification

For every PR touching infra config, verify:

- [ ] `docker compose -f infrastructure/oelite-stack/docker-compose.shared.yml config` validates
- [ ] `./oelite-stack.sh up` starts all services
- [ ] `./oelite-stack.sh health` returns OK for all services
- [ ] `mongosh --host localhost:27017 --eval "sh.status()"` shows 1 shard registered
- [ ] `redis-cli ping` returns PONG
- [ ] `curl http://localhost:9200/_cluster/health` shows OpenSearch healthy
- [ ] No new `docker-compose.dev.yml` was added to any repo (grep across monorepo)
- [ ] **No per-repo infrastructure containers running** — `docker ps --filter "name=oelite-"` shows exactly the services in `docker-compose.shared.yml`, and no stray `*-test-mongodb`, `apex-*`, `kortex-*`, `core-*`, `hermes-*` containers
- [ ] `oelite-guard.sh` Gate E is active: attempting to create a per-repo compose file with a shared service is blocked (exit 2)

## Handoff

After implementation, the **shared infrastructure** is owned by **Ethan** (DevOps) for ongoing maintenance. Code review of infra changes goes to **Marcus** (architecture) for the isolation model and to **Grace** (backend review) for the script quality.

## Change History

| Date | Author | Change |
|---|---|---|
| 2026-09-07 | Ethan (Sisyphus) | Initial creation — replaces per-repo compose model. Issue #23. |
| 2026-09-10 | Ethan (Sisyphus) | Add OpenSearch 3.7.0 + Dashboards UI to shared stack. Issue #25. |
| 2026-09-10 | Ethan (Sisyphus) | Refactor init scripts to project-level; remove per-project hardcodings from shared infrastructure. |
| 2026-09-28 | Ethan (Sisyphus) | Add Service Recovery Procedure; extend PROHIBITED with `docker run`, Testcontainers, and per-repo test/dev compose files; add Gate E verification. Issue #29. |
| 2026-10-15 | Ethan | Add shared Mailpit v1.30.2, canonical SMTP/API endpoints, and singleton enforcement. Issue #45. |
| 2026-11-20 | Ethan | Add the ClickHouse minimum-4 GiB-RAM HARD RULE (Code 241 rationale) to the canonical infra standard; cite the UAT/Production runtime evidence and the staged-manifest drift reconciliation. Issue #145. |
| 2026-11-24 | Ethan | Clarify that runner-side ephemeral CI `services:` are outside the developer-machine singleton, and retain them only for consuming CI integration jobs. Apex #794 / MR !405; issue #41. |
| 2026-11-24 | Ethan | Add data-preserving per-service credential overlap/rollback runbook + offline gate/fingerprint helper (`credential-overlap.sh`, `CREDENTIAL-OVERLAP-RUNBOOK.md`) for Mongo, Redis, ClickHouse, RabbitMQ, MinIO, or MongoStudioUI. Issue #123. |
