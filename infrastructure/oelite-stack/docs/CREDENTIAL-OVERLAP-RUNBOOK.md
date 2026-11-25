# Credential Overlap & Rollback Runbook — Shared Stack (Data-Preserving)

**Issue**: `oelite/coding-standards#123` ([TASK-ROTATE-001])
**Owner**: Ethan · **Mandatory reviews**: Maya (security), Marcus (architecture)
**Derived from**: Nexus #140 notes 80000 / 80056 / 80061, matrix 80023; coordinated under Nexus #119
**Helper**: `scripts/credential-overlap.sh` (gates / plan / fingerprint)
**Tests**: `scripts/tests/test-credential-overlap.sh`, `scripts/tests/test-credential-fingerprint.sh`, `scripts/tests/test-redis-acl-dual-identity.sh`

---

## 1. Authority and non-goals

This runbook defines the **canonical, data-preserving** procedure for replacing one
service credential at a time on the shared stack (MongoDB, Redis, ClickHouse,
RabbitMQ, MinIO, MongoStudioUI). It is assessment-to-implementation tooling: no
rotation, no restart, no account change, no volume deletion, and no environment
mutation is authorized *by this document* — execution requires a separate
owner-approved maintenance window per credential class.

Non-goals (issue #123):

- No production/UAT rotation and no environment credential reuse determination.
- No secret generation or distribution in tickets, logs, MRs, or issue comments.
- No MongoStudioUI session claim without owner evidence.
- A **deterministic same-user password rewrite is NOT overlap** and is never
  recorded as rotation (Mongo, RabbitMQ, Redis requirepass). Overlap means a
  **distinct replacement identity** is provisioned, verified, cut over, and the
  retired identity is rejected and removed only after evidence.

Data invariant: **no `clean` command, no volume deletion, no reseed.** Every step
below preserves named data volumes; rollback restores identity/configuration only.

## 2. Global prerequisites (fail-closed gates)

`credential-overlap.sh gates` refuses (exit 1, before touching anything) and names
each missing prerequisite when any of the following is absent:

| # | Prerequisite | Where recorded |
|---|--------------|----------------|
| 1 | Owner-approved maintenance window for this credential class | `--maintenance-window-approved` flag |
| 2 | Consumer inventory (format v1, §3) with every consumer + owner | `--inventory <file>` |
| 3 | Approved secret-manager backup reference for the identity being replaced | inventory `backup_ref=` + evidence `backup-confirmed.txt` |
| 4 | Baseline (pre-change) timestamped health evidence | evidence `prechange-health.txt` |
| 5 | Service-specific evidence (§4–§9) | evidence dir, per-service files |
| 6 | Every consumer owner-confirmed | inventory `confirmed=yes` |
| 7 | Init rehearsal performed with `./oelite-stack.sh init --dry-run` (prints the plan, mutates nothing) before the real window — #182 | this runbook; evidence `init-dryrun.txt` |

The helper never contacts a service, never reads `.env`, and never handles secret
values; evidence files must never contain secrets either (§10).

## 3. Consumer inventory (format v1)

One file per credential-class replacement:

```
# oelite-stack credential consumer inventory (v1)
service=<mongo|redis|clickhouse|rabbitmq|minio|mongostudioui>
identity=<retired identity name>
replacement=<distinct replacement identity name>
backup_ref=<approved secret-manager backup reference>
consumer|<name>|<owner>|<cutover-order>|<config location>|<confirmed: yes|no>
```

Rules:

- `replacement` must differ from `identity` (same-user rewrite refused).
- `cutover-order` values are unique positive integers; the gate requires them
  contiguous from 1 so sequencing is deterministic (publishers before consumers,
  least-risk first, or the order the service owner approved).
- `confirmed=yes` for **every** consumer; any unconfirmed consumer fails the gate
  naming that consumer.
- The inventory records **every consumer and owner** of the credential — if a
  consumer cannot be listed, the gate fails and execution must not proceed.

## 4. MongoDB — project identities and root bootstrap dependencies

Applies to per-project users created by `scripts/init-per-project-dbs.sh`
(`oelite_<project-db>`) and to root/bootstrap dependencies (`MONGO_ROOT_*`).

**Prerequisites**: common gates + `permission-parity.txt` (roles of the
replacement reviewed against the retired identity, role-for-role).

**Fresh-connection rejection vs existing-connection invalidation**: MongoDB SCRAM
authenticates per connection. Changing/deleting a credential does **not**
invalidate already-authenticated connections — they continue until closed.
Fresh connections with the retired credential are rejected immediately.

Procedure (data-preserving; distinct replacement identity):

1. Provision the replacement identity:
   `mongosh -u <root> -p <root-pass> --authenticationDatabase admin --eval
   'db.getSiblingDB("<db>").createUser({user: "<replacement>", pwd: "<new>",
   roles: [<same roles as retired user>]})'`
   — roles copied from the retired identity, then reviewed for parity
   (excess privilege removed *before* evidence is signed).
2. Do **not** modify the retired identity yet. Record a timestamped fingerprint
   of the replacement password only (§10).
3. Cut consumers over in inventory order; after each, verify the consumer works
   over a **new** connection before touching the next.
4. Where **immediate invalidation** is required, terminate explicitly:
   `db.getSiblingDB("admin").runCommand({killAllSessionsByPattern: [{users: [{user: "<identity>", db: "<db>"}]}]})`
   or targeted `killOp` on the old identity's operations. Record which
   consumers were terminated and when.
5. Reject-verify: fresh connection with the retired identity must fail
   (`auth failed`). Record the attempt's timestamp (no credential values).
6. Retire: `db.dropUser("<identity>")` on its auth DB — only after steps 4–5.
7. Root/bootstrap dependencies: the root identity is a bootstrap dependency of
   `init-per-project-dbs.sh` (it reconciles root to `.env` over the trusted
   local connection). Replacing root follows the same overlap steps, and the
   `.env` root values are updated **only via the runbook step after the live
   root has been changed in the directory** (never the reverse order, which
   desynchronizes as in the OpenSearch #136/#137 drift).

**Rollback** (non-destructive): restore the retired identity from the approved
secret-manager backup (`backup_ref`) by re-creating it verbatim
(`createUser` with the backed-up values) or re-enable it if only disabled; cut
affected consumers back; record health evidence. No clean, no volume deletion.

## 5. Redis — ACL identities

Applies to the shared Redis (`REDIS_PASSWORD` → requirepass legacy) and per-project
ACL users (policy per `docs/UAT-REDIS-ACL-MIGRATION.md`).

**Dual-identity requirement**: overlap is documented only through an **ACL-based
dual-identity path** (a second ACL user coexisting with the legacy identity).
If that path does not exist, execution is **blocked until it exists** — the gate
refuses without `acl-dual-identity.txt`. A requirepass rewrite is not overlap.

**Implementation state (UAT shared Redis, verified 2026-11-25; coding-standards
#108 Phase 0/1 via !133)**: the dual-identity path is the **ACL-file
multi-identity mechanism** — `redis-prod` runs `--aclfile /etc/redis/users.acl`
mounted read-only from Secret `redis-prod-acl`, and the server carries N
simultaneous authenticated identities. During a rotation window the two
identities are the **pre-rotation identity** (the "legacy" identity of that
rotation) plus the **replacement** provisioned via `ACL SETUSER` / an added
aclfile line; both authenticate concurrently until cutover completes.

- The legacy `default`/requirepass identity is **disabled and revoked** (Phase 3
  of `docs/UAT-REDIS-ACL-MIGRATION.md`, authorized by Maya security sign-off in
  oelite/uranus/orion#145 notes 90935/90941, rotation evidence orion#150 note
  90824). It must **not** be re-enabled; in any future rotation the "legacy
  identity" slot is the pre-rotation project ACL identity.
- `ACL SETUSER` applies immediately in-memory and never disrupts existing
  connections; in-memory ACL state is **lost on pod recreation**, so a
  SETUSER-only change must be written back to Secret `redis-prod-acl` and re-read
  via a coordinated rollout restart (data-preserving: AOF load, wait for PING,
  auto-rollback on auth failure — see `scripts/uat-redis-acl-phase0-1-orion.sh`).
- ACL-file entries accept the same password-token syntax as `ACL SETUSER` —
  including hashed `#<sha256-digest>` tokens. **Provenance**: hashed tokens are
  *upstream-documented* (the ACL file parses like `ACL SETUSER` arguments), not
  *empirically verified* in this deployment; an early Phase 0 observation of
  `#hash` re-auth rejection in UAT Redis 8.8 was never isolated or reproduced and
  must not be relied on as a constraint. **Verify against your deployment's Redis
  version before depending on hashed tokens.** Once confirmed working on your
  build, prefer hashed `#<digest>` tokens over plaintext `>password` — plaintext
  credentials in Secret `redis-prod-acl` are a security-posture regression.
- Evidence artifact `acl-dual-identity.txt` is operator-local (gitignored
  `clusters/<ENV>/evidence/`); regenerate from the live stack with
  `scripts/uat-redis-acl-dual-identity-evidence.sh` (read-only probes,
  fingerprints only).

**Fresh-connection rejection vs existing-connection invalidation**:

- `ACL SETUSER <user> >newpass` (add) / password change on the *same* user: existing
  connections stay authenticated; fresh connections use whichever credential
  matches.
- `ACL DELUSER <user>` **kills all of that user's existing connections
  immediately** and rejects fresh ones.
- Consumers must therefore **reconnect and close** old-identity connections; the
  reconnect/close requirement is recorded as evidence.

Procedure:

1. Provision the replacement ACL user with the documented policy (key/channel
   match, allowed command classes, `@dangerous` denied) — dual-mode alongside the
   legacy identity.
2. Record parity review vs the legacy user's ACL rules.
3. Cut consumers over in inventory order; each reconnects on the new user and
   closes old connections; verify PING + a permitted read/write before the next.
4. Reject-verify: fresh connection with the retired identity must fail (`WRONGPASS`
   or `NOAUTH`); record timestamp.
5. Retire: `ACL DELUSER <identity>` (immediately terminates any straggler
   connections — this is the explicit invalidation step). Legacy `requirepass`
   removal happens only after *all* consumers, including stragglers, are off it
   (Phase 3 semantics of the ACL migration doc, Maya sign-off).

**Rollback**: re-create the retired ACL user from the approved backup (`ACL SETUSER`
with backed-up rules/password), re-point affected consumers, record evidence.

## 6. ClickHouse — application users

Applies to per-project ClickHouse application users (the shared admin
`CLICKHOUSE_ADMIN_*` is bootstrap-only and not an application credential).

**Prerequisites**: `grants.txt` (explicit grants of the scoped user) and
`session-expiry.txt` (documented session termination or expiry behavior).

**Fresh-connection rejection vs existing-connection invalidation**: password
change/user creation does not terminate existing sessions; they continue until
expired or killed. Fresh connections with the retired credential are rejected.

Procedure:

1. `CREATE USER <replacement> IDENTIFIED BY '<new>'` with **explicit grants only**
   (`GRANT SELECT, ... ON <db>.* TO <replacement>`); no wildcard grants.
2. Verify the replacement: `SELECT 1` plus each permitted operation, and record.
3. Cut consumers over in inventory order; verify each before the next.
4. Immediate invalidation where required: `KILL QUERY` / `KILL CONNECTION` for the
   old user's sessions, or rely on documented expiry (`session-expiry.txt`).
5. Reject-verify fresh connection with the retired credential; record timestamp.
6. `DROP USER <identity>` only after evidence.

**Rollback**: re-create the retired user from backup with its original grants;
re-point affected consumers; record evidence. No clean/reset.

## 7. RabbitMQ — project identities

Applies to per-project users + vhosts created by `scripts/init-rabbitmq.sh`
(`oelite_<project>` on vhost `/oelite/<project>`). The shared superuser
(`RABBITMQ_DEFAULT_*`) is bootstrap-only. `<project>` is a template: pass the
project's canonical slug through as-is and never normalize, re-hyphenate or
underscore it (the canonical origin-auth identity is `oelite_origin-auth` on
vhost `/oelite/origin-auth`; the legacy `/oelite/origin_auth` vhost is retained
untouched and is not for new consumers).

**Superuser case routed:** replacing the shared superuser credential is **not** a
§7 project rotation — follow §7.1 (recorded deviation class).

**Prerequisites**: `queue-preservation.txt` (evidence plan that queued messages
survive cutover and rollback — durable queues, consumer acks accounted for).

**Fresh-connection rejection vs existing-connection invalidation**: creating a new
user or changing a user's password does not close existing AMQP connections;
fresh connections with the retired credential are refused. Force-close explicitly:
`rabbitmqctl close_user_connections <identity>` (or management API
`/api/connections/<name>` DELETE).

Procedure:

1. Create a **distinct** project user + vhost permission set (management API PUT,
   same permission regex scope as the retired user). Repairing the canonical same
   user is explicitly **not** rotation and must not be recorded as such.
2. Transition **publishers first**, then consumers, in inventory order.
3. Force-close old-user connections (step above) and record which were closed.
4. Verify queue flow under the new identity (publish → consume → ack) and confirm
   queued messages are preserved.
5. Reject-verify fresh AMQP connection with the retired credential (ACCESS_REFUSED);
   record timestamp.
6. Delete the old user (management API) only after evidence.

**Rollback**: re-create the retired user/vhost permissions from backup, re-point
affected consumers, close new-user connections if the new identity is being
abandoned, verify queue flow again (messages preserved), record evidence.

### 7.1 Superuser credential replacement (recorded deviation class)

**Deviation class (owner-authorized)**: *same-user credential replacement for the
bootstrap-only superuser — NOT §1 overlap, NOT §7 project rotation; owner-authorized.*

**Why §1 / §7 do not apply**: §1 defines overlap as a **distinct replacement
identity** provisioned, verified, cut over, and the retired identity rejected and
removed only after evidence; a deterministic same-user rewrite is explicitly *not*
overlap and is never recorded as rotation. The §7 procedure is therefore
inapplicable: §3 requires `replacement` to differ from `identity`, and the shared
superuser has no second identity to provision or cut over to — it is the broker's
own bootstrap identity, consumed by exactly one runtime process. §7's
"bootstrap-only" label is a scope exclusion, not a procedure.

**Approvals**: Maya (security) ruling 128443 §2 approved this minimal procedure and
directed this addendum; 128447 corrected the force-close evidence oracle (the
oracle is the invalidation set, not the close command's exit status). Convergence
package: Ethan 128365 §1 (runbook-gap finding) and 128448 (executed instance,
recorded as precedent).

**Value-free invariant**: no credential value, fragment, length, fingerprint or
hash appears in this section or in any record it produces (§10). Only names,
commands, counts and booleans are recorded.

Procedure (exactly eight steps, in order):

1. **Pre-state record.** Record the authorized stack `.env` `mtime`, `size` and
   `mode` (no content read; the size is the whole-file byte count, never a
   credential length, fragment or hash), the container identity and the named
   volume identity backing the broker, and connection counts by class: total,
   per-identity, and per-vhost (AMQP and management separately). Identity names are
   recorded as names only.
2. **Stop the single runtime consumer** before any broker mutation: the one process
   that holds the superuser credential is stopped (scaled to zero / terminated) and
   the stop is recorded with a timestamp and zero-running-instance evidence. No
   other consumer may be started inside the window; discovering a second consumer
   class is a pre-commit failure (see Rollback path).
3. **Broker change via the approved stdin form.** The value is supplied on **stdin**
   only — never in argv, never in the environment, never in a repo or evidence file.
   A pre-hashed form is the fallback only when stdin is unavailable, and the
   plaintext value is never materialized to produce it. Residual disclosed: any form
   that names the identity on the command line leaves the identity *name* in argv
   (process listing / shell history); that residual is accepted, and the name is
   never reproduced in a value position in any record.
4. **Narrow per-identity force-close (§13 row), oracle-bound.** Force-close only
   the rotated identity: `rabbitmqctl close_user_connections
   <identity>`. `close_all_connections` is **rejected** — it would invalidate
   unrelated identities and is outside the approved procedure. Oracle (all four
   required, timestamped): (a) post-close connection count for the rotated identity
   `= 0`; (b) fresh probe with the retired value → `REJECTED` (`ACCESS_REFUSED`);
   (c) fresh probe with the new value → `ACCEPTED`; (d) probes run on **both**
   service ports (AMQP and management) with the same outcomes. Probe credentials use
   the same stdin discipline as step 3. Connections on other identities are recorded
   as **context only** — never force-closed, never used as pass/fail.
5. **Atomic single-file `.env` reconciliation**, live-then-env ordering only (step 4
   accepted first; `.env` is never written before the live change). Write the value
   to a temp file created in the **same directory** as the authorized stack `.env`;
   `fsync` the temp file, `rename()` it over `.env`, `fsync` the directory; mode and
   ownership are preserved and recorded before/after. After the rename, `stat` of the
   temp path returns `ENOENT` (recorded). `.env` is the only file reconciled — no
   second env file, no copy.
6. **Fresh-process consumer re-source + restart.** Restart the stopped consumer from
   a **new process** that re-reads `.env`; a signal reload of the old process is not
   a re-source. Record the new instance identity and the consumer health check;
   authentication success is recorded as a boolean only.
7. **Temp-artifact teardown** with a per-path `ENOENT` record (temp `.env`, any
   fallback temp file, probe temp dirs, shell-history entries). No backup or copy of
   the credential exists anywhere except the authorized stack `.env` and the broker's
   internal store — no secret-manager copy, no evidence copy, no issue/MR copy. A
   copy found anywhere else is destroyed and recorded as a finding, not rolled back.
8. **Timestamped value-free execution record + explicit release.** Record start/end
   UTC timestamps, per-step evidence references, the deviation-class statement, the
   approver references and the oracle outcomes (counts/booleans only). Post the
   explicit release **before** the window's hard clear-by (the owner-declared deadline
   after which the window closes regardless). **Abort-on-overrun**: if release is not
   recorded before the hard clear-by, stop — do not continue past the window; record
   the overrun and move to the abort path.

**Rollback path**:

- **Pre-commit failure** (before step 3 completes): nothing changed on the broker and
  nothing changed in `.env`. Restart the consumer in its pre-change state, destroy
  temp artifacts, record the abort. No credential rollback is required.
- **Post-commit `.env` write failure** (broker changed, `.env` not reconciled): abort
  path. Do **not** retry `.env` writes outside the window and do **not** reverse the
  live change; keep the consumer stopped, record the divergence explicitly (live ≠
  `.env`, no values) and escalate to the owner; a follow-up window reconciles.
- **No volume reset** in either path: no `clean`, no volume deletion, no reseed —
  unless the owner explicitly directs a reset, and that direction is recorded.

## 8. MinIO — service accounts

Applies to per-project service accounts/access keys on the shared MinIO.
The root account (`MINIO_ROOT_*`) is **never** used as an application credential.

**Prerequisites**: `bucket-policy.txt` (bucket policy + permitted object
operations verified for the replacement key).

**Fresh-connection rejection vs existing-connection invalidation**: MinIO has no
long-lived authenticated sessions beyond the access key itself; revoking the key
causes the **next request** with it to be rejected. This makes revocation the
explicit invalidation step — revoke **only after** evidence.

Procedure:

1. Create a distinct scoped service account (`mc admin user svcacct add` / IAM
   policy bounded to the project bucket and needed operations).
2. Verify bucket policy and permitted object operations (put/get/list, and any
   explicitly denied op failing); record.
3. Cut consumers over in inventory order.
4. Reject-verify fresh request with the old key (must be AccessDenied) — or defer
   to the revocation itself; record timestamp.
5. Revoke the old key (`mc admin user svcacct rm`) only after new-auth evidence;
   record.

**Rollback**: re-create the old service account from backup (or re-enable if the
secret manager retains the key), re-point affected consumers, record evidence.
Root is never substituted.

## 9. MongoStudioUI — operator credentials (blocked until evidence)

MongoStudioUI is gated by `MONGODB_ADMIN_ACCESS_KEY`. Its session/token
behavior depends on the deployment's auth backend and is **not assumed**.

**Fail-closed rule**: execution is blocked unless the owner records, in the
evidence dir:

- `auth-backend.txt` — which auth backend issues/validates the operator key
- `alt-operator-access.txt` — a second, independent operator access path (so a
  botched replacement cannot lock out all operators)
- `persistent-backup-recovery.txt` — persistent-data backup/recovery evidence
- `session-invalidation.txt` — **documented** session/token invalidation
  behavior. A first non-comment line of `unknown` (or empty) fails the gate:
  unknown session behavior fails closed. No session claim without owner evidence.

Once evidenced, follow the Mongo procedure (§4) scoped to the operator identity,
with new-auth success **and** old-auth rejection both recorded before retirement.

## 10. Redacted evidence format

Evidence is **redacted and timestamped**; secret values are absent from logs,
issue comments, documentation, and evidence files:

- Credential references use fingerprints only:
  `./scripts/credential-overlap.sh fingerprint <<< "<value>"` →
  `fingerprint=sha256:<12hex> recorded_at=<UTC ISO-8601>`.
  The value is never echoed; empty or multi-line input is refused.
- Health evidence: copy the timestamped `./oelite-stack.sh health` output (it
  reports status only, never credentials) before and after the change.
- Records in GitLab are sanitized status only (pod Ready, HTTP 200, auth
  succeeded/failed, rollout success) — never credentials, hashes of full
  connection strings, or fingerprints tied to names in a way that leaks them
  (fingerprint files stay in the approved secret-manager location referenced by
  `backup_ref`).

## 11. Stop conditions (abort to rollback)

Abort the procedure and invoke §12 rollback when any of:

- Baseline or post-change health evidence shows a failure for the affected service.
- Any consumer fails validation at its cutover step.
- RabbitMQ queue flow shows message loss indicators; MinIO object operations fail.
- An evidence gap is discovered mid-procedure (missing file, unrecorded behavior).
- Any step would require a clean command, restart, or volume deletion — that is a
  scope violation, not a remedy; stop and reassess.

## 12. Rollback semantics (approved backup / non-destructive)

- Only the **affected service identity/configuration** is restored — from the
  approved secret-manager backup (`backup_ref`) or re-created through the
  documented non-destructive path (§4–§9 rollback lines).
- No clean command, no volume deletion, no reseed is required or permitted.
- After rollback: re-verify affected consumers, record timestamped health
  evidence, and record the rollback event in the GitLab issue (redacted).

## 13. Invalidation matrix (summary)

| Service | Fresh-connection old-auth rejection | Existing-connection invalidation |
|---|---|---|
| MongoDB | immediate on credential change | explicit (`killAllSessionsByPattern`/`killOp`) |
| Redis (ACL) | immediate on `ACL DELUSER` / rule change | `ACL DELUSER` kills user connections; password change does not — reconnect/close required |
| ClickHouse | immediate on credential change | `KILL QUERY`/`KILL CONNECTION` or documented expiry |
| RabbitMQ | immediate on user change | explicit force-close (`close_user_connections`) |
| MinIO | next request after revocation | revocation itself (no separate sessions) |
| MongoStudioUI | per recorded auth-backend evidence | per recorded session-invalidation evidence (unknown fails closed) |

## 14. Verification

- `./scripts/credential-overlap.sh gates --service <svc> --inventory <f> --evidence-dir <d> --maintenance-window-approved` → `GATES PASSED` only when every §2 prerequisite is present; otherwise it refuses naming each gap.
- `./scripts/credential-overlap.sh plan ...` → prints consumer cutover order, procedure summary, stop conditions, rollback semantics; mutates nothing.
- `bash scripts/tests/test-credential-overlap.sh && bash scripts/tests/test-credential-fingerprint.sh && bash scripts/tests/test-redis-acl-dual-identity.sh` → offline regression suites (synthetic values; no service contact, no `.env`).
