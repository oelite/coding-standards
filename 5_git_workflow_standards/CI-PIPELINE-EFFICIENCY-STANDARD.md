# CI Pipeline Efficiency Standard

> **Repository**: coding-standards
> **Scope**: ALL OElite sub-repositories (normative for every `.gitlab-ci.yml`)
> **Maintained by**: Ethan (DevOps & Reliability)
> **Status**: Active
> **Version**: 1.4.0
> **Issues**: TASK-102 (#102), TASK-104 (#104), #116 — v1.2.0 amends per stakeholder directive: E2E is developer-local only; all CI/CD E2E execution is prohibited · v1.3.0 adds §3.6 shared build-dir/get_sources serialization (#168) · v1.4.0 amends §3.6 with the repo-local, NON-normative clone/gc.auto writer-reduction note (!214, #179)

---

## Overview

This standard defines **when pipelines run**, **which test tiers run at each trigger**, and **how failing suites terminate** across every OElite repository. It exists because full pipelines on every branch push — including multi-hour E2E suites that continue collecting failures after the first failure — were draining GitLab runner capacity and delaying MRs.

**Decisions recorded by the business owner (2026-11-03):**

1. Pipelines trigger on **MR events and protected branches only** — no push pipelines on `feature/*` or `fix/*` branches.
2. **No E2E suites in any CI/CD pipeline.** Developers run the full E2E suite **locally** (against the shared `oelite-stack` infrastructure) and record evidence in the MR before requesting review. This prohibition includes MR pipelines, protected-branch pipelines, and the `develop → uat` / `uat → main` promotion chain. **No nightly/scheduled E2E pipelines** (owner decision, TASK-104; stakeholder directive, #116).

---

## 1. Pipeline Trigger Tiers (Mandatory)

Every `.gitlab-ci.yml` MUST declare this `workflow:` block (adjust protected-branch list to the repo's actual branches):

```yaml
workflow:
  rules:
    # MR pipelines — the merge gate (build + unit + lint; NO E2E)
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    # Protected branches — full pipeline including integration tier (NO E2E)
    - if: '$CI_COMMIT_BRANCH == "develop"'
    - if: '$CI_COMMIT_BRANCH == "uat"'
    - if: '$CI_COMMIT_BRANCH == "main" || $CI_COMMIT_BRANCH == "master"'
    # Release tags
    - if: '$CI_COMMIT_TAG'
    # Manual / API triggers only — NO scheduled E2E pipelines (TASK-104)
    - if: '$CI_PIPELINE_SOURCE == "web" || $CI_PIPELINE_SOURCE == "api"'
```

| Tier | Trigger | Jobs allowed | Rationale |
|------|---------|--------------|-----------|
| **MR pipeline** | `merge_request_event` | Build, lint, unit tests, static analysis | The merge-eligibility gate. Fast feedback; no E2E. |
| **Protected-branch pipeline** | push to `develop` / `uat` / `main`/`master` | Full pipeline: build, unit, integration (ephemeral `services:` where available); no E2E. | Validates the integration point; feeds deployment gates. |
| **Promotion MR** | MR `uat` ← `develop`, `main` ← `uat` | Per §2.1.2 promotion gates | UAT soak + production gates unchanged. |
| **Feature/fix branch push** | plain push, no MR | **No pipeline** | Intermediate commits prove nothing; the MR pipeline validates the final state. |

**Enforcement rules:**

- A repo MUST NOT have per-job `rules:` that re-enable push pipelines on unprotected branches.
- Per-job rules may further restrict (e.g., path-based `changes:`), never broaden the workflow block.
- Existing per-job `rules:` in repos remain valid only where they are subsets of the workflow block above.

---

## 2. E2E Execution Policy (Mandatory)

### 2.1 MR pipelines — E2E is PROHIBITED

E2E browser suites (Playwright or equivalent) MUST NOT run in MR pipelines. Long-running E2E in MR pipelines was the primary cause of runner exhaustion and MR queueing.

### 2.2 Developer contract — local E2E before MR is Ready

For every user-facing change, the implementing developer (human or agent) MUST, **before transitioning the MR to `Ready to Merge`**:

1. Start the shared local stack: `./oelite-stack.sh up` (+ `init` if needed).
2. Run the full E2E suite locally against the running dev server (e.g., `npx playwright test`).
3. Record evidence in the MR description: command executed, pass/fail counts, and screenshot/trace paths per the E2E Quality Gates (`principles.md` §Testing Policy; verification via `scripts/e2e-quality-check.sh`).

Reviewers MUST reject an MR for a user-facing change whose description lacks local E2E evidence. "Unit tests pass" is NOT sufficient (see `ISSUE-MR-TEMPLATES.md` MR template checklist).

### 2.3 CI/CD E2E prohibition — all branches and promotion gates

E2E browser suites MUST NOT execute in any CI/CD pipeline, including ordinary protected-branch pipelines and the `develop → uat` / `uat → main` promotion chain. Promotion deploy, soak, health, and release gates remain unchanged; their E2E evidence comes from the developer's completed local run recorded in the MR.

If a repository contains an E2E CI job, it MUST be removed or disabled with a comment citing this policy. No nightly or scheduled E2E pipelines may be configured.

### 2.4 Data-layer integration tests

Unchanged from existing policy (`agents/roles/ethan.md`, standard 16): unit tests always run in CI; data-layer integration tests run only via ephemeral CI `services:` where the runner provides them, otherwise filtered out (`Category!=Integration`) and run locally against the shared stack. Runner-side `services:` are outside standard 16's developer-machine singleton/Gate E and never connect to a developer stack. A service declaration is retained ONLY while a protected-branch CI integration job actually consumes it; if integration tests are filtered out and no such job exists, remove the declaration as dead config and report the integration coverage as a CI gap (Apex #794 / MR !405 precedent).

---

## 3. Fail-Fast & Resource Hygiene (Mandatory)

### 3.1 Fail-fast for test suites

A failing test suite MUST stop early instead of collecting hours of secondary failures:

- **Playwright**: set `maxFailures: 5` in `playwright.config.ts` (or `--max-failures=5` on the CLI).
- **.NET**: verify whether the target test runner supports stopping after an assertion failure; do not pass an unverified `--stop-on-failure` option to `dotnet test`. When no runner-specific fail-fast facility exists, split long suites into bounded subsets and enforce the job `timeout:` in §3.2. `--blame-hang` diagnoses hung tests; it does **not** stop a suite after an ordinary assertion failure.
- **Jest/Vitest**: `--bail=5`.

Secondary-failure logs are still available from the partial run; the goal is to stop hours-long zombie runs, not to hide diagnostics.

### 3.2 Job timeouts

Every job MUST declare an explicit `timeout:` bounded to its tier (GitLab default is 1h+ and lets hung jobs eat runners):

| Job class | Max timeout |
|-----------|-------------|
| Build / lint / unit | 15m |
| Integration (ephemeral services) | 30m |
| E2E smoke / post-deploy checks | N/A — E2E is developer-local only |
| Full E2E (promotion) | N/A — E2E is developer-local only |

### 3.3 Interruptible jobs

All MR-pipeline jobs MUST set `interruptible: true` so newer commits on the same MR auto-cancel stale runs.

### 3.4 Auto-cancel redundant pipelines

Ethan MUST enable **Settings → CI/CD → General pipelines → "Auto-cancel redundant pipelines"** on every project (and in group settings as the default for new projects). Combined with §3.3 this ensures only the newest pipeline for an MR/branch survives.

### 3.5 Merge gate

Projects MUST keep **Settings → Merge requests → "Pipelines must succeed"** enabled so the MR pipeline (build + unit) remains the merge gate even though E2E is absent from it.

### 3.6 Shared build-dir / get_sources serialization (Mandatory)

Concurrent jobs of the same project on one runner share the runner's per-project build dir (`/builds/<project>`) and its `<project>.tmp/git-template` scratch dir. When two jobs' `get_sources` stages overlap — most commonly an MR pipeline concurrent with the `develop` pipeline of the same project — the concurrent `git clone --template` writes contend on `.tmp/git-template/config` and the job fails with:

```
error: could not lock config file /builds/<project>.tmp/git-template/config: File exists (exit 255)
```

Single-job retries mitigate but do not scale (evidence: coding-standards #144 diagnosis, #163 recurrence inventory, #168 — three consecutive same-signature failures on !192's `validate-peer-registry` while a develop pipeline ran).

Every job that triggers a runner-side checkout — in practice, every job in a `.gitlab-ci.yml` — MUST declare the same project-wide `resource_group` so only one job's checkout runs at a time (reference implementation: `coding-standards/.gitlab-ci.yml`, resource group `git-template-build-lock`):

```yaml
some-job:
  resource_group: git-template-build-lock   # per-project name; SAME value in every job
```

**Guarantees** (verified against current GitLab docs, `docs.gitlab.com/ci/yaml` → `resource_group`): jobs sharing a resource group are mutually exclusive **across different pipelines of the same project**, not only within one pipeline. With one shared group, at most one checkout runs at any moment for the whole project — MR vs `develop`, `web`/`api` triggers included. Serialization is project-scoped, which matches the contention domain: build dirs (and the git-template dir inside them) are per project, so no cross-project serialization is needed or provided.

**What it does NOT guarantee (residual risk, be honest in MR reviews):**

- **Opt-in per job.** Serialization applies only to jobs declaring the `resource_group`. A job added without it reintroduces the race; the compliance checklist below enforces the pattern.
- **Whole-job serialization, not checkout-window serialization.** Same-stage jobs of one pipeline queue behind each other, trading wall-time parallelism for safety. Accepted for short jobs; a repo with genuinely long parallel test jobs may use one resource group PER JOB instead — but per-job groups no longer cover cross-job cross-pipeline collisions (e.g. `job-A` of pipeline 1 vs `job-B` of pipeline 2), so that tradeoff must be justified in a job comment.
- **Queuing under load.** Concurrent same-group jobs wait (unordered process mode) rather than fail; heavy simultaneous pipeline load can delay later jobs. Acceptable given short job durations.
- **Runner-host activity is out of scope.** Manual or non-CI git operations on runner hosts are a runner-admin concern (#163 note 122505); this pattern only serializes CI jobs.

**Complementary CI-side writer-reduction (repo-local, NON-normative — coding-standards only; normative disposition tracked under #179):**

The reference implementation's `.gitlab-ci.yml` additionally sets global `GIT_STRATEGY: clone` and `gc.auto 0` (via `GIT_CONFIG_COUNT`/`GIT_CONFIG_KEY_0`/`GIT_CONFIG_VALUE_0`) on top of the §3.6 `resource_group` (coding-standards MR !214, mitigation commit d3544257208cf749d0071f36335765a101149ca7). The two measures are complementary, not redundant: the `resource_group` (#168) **serializes** checkouts (removes overlap); the clone/gc variables **reduce writers** (each job's `.git` is freshly initialized instead of fetch-updated, and auto-gc/prune pack writers inside the job repo are removed). Scope and limits, stated honestly:

- **Covers the job-repo surface only.** Stale `.git` lock files under `/builds/<project>` are wiped by each per-job clone, and `gc.auto 0` removes auto-gc writers inside the job repo.
- **Does NOT cover the runner-side template scratch dir.** The observed exit-255 class (`could not lock config file /builds/<project>.tmp/git-template/config`; pipeline 19581, job 165602) hits the `<project>.tmp/git-template` scratch dir during the runner's prepare step, BEFORE any fetch/clone begins. Template stamping runs for every job regardless of `GIT_STRATEGY`, and `clone` neither cleans nor gates that dir, so the stale-lock class from #179's diagnosis is not addressed by this change.
- **Destructive-overlap caveat.** Under a `resource_group` bypass (job retry — the collision observed in #179), a clone job `rm -rf`s the shared per-project build dir before re-initializing, whereas a fetch job only writes into it. If a bypassing job overlaps another job's script phase using `/builds/<project>`, clone turns a racy overlap into a destructive removal. Repos adopting this pattern must weigh that against the fetch-strategy status quo.
- **Cost.** Per-job full clone ≈ seconds on this small repo (get_sources ≈ 3 s in pipeline 19602); the `gc.auto 0` disk-growth implication is effectively moot because each clone job's repo is ephemeral.
- **Status.** Accepted as repo-local hygiene with residual risk stated — NOT normative for the §5 rollout to the other 22+ repos, which remain on the plain §3.6 `resource_group` pattern until #179 resolves the template-lock class normatively.

---

## 4. Caching & Runner Efficiency (Recommended)

- Cache NuGet (`~/.nuget/packages`) and npm/pnpm stores via `cache:` keyed on lockfile hashes.
- Prefer the shared `uranus/ci-builder` build image to avoid per-job image pulls.
- Use `needs:`/DAG to parallelize independent stages instead of sequential waits.

---

## 5. Rollout Plan (Ethan-owned)

1. Update `coding-standards/.gitlab-ci.yml` as the reference implementation (this repo).
2. Roll the `workflow:` block + timeouts + `interruptible` + validated fail-fast config + the shared build-dir `resource_group` (§3.6) into all active repos' `.gitlab-ci.yml` (22+ repos; `mercury/runners` CI remains disabled with `SKIP_BUILD=true` until separately reinstated). Use per-repo issues/worktrees as required by the Git workflow; no pilot/wave sequencing is mandated.
3. Enable "Auto-cancel redundant pipelines" group-wide; verify per project via settings audit.
4. Announce the developer local-E2E contract via Emma (team communication) and update onboarding docs (Isabella).

---

## 6. Compliance Checklist (per repo, verified by Ethan)

- [ ] `workflow:` block present; no push pipelines on unprotected branches
- [ ] MR pipeline jobs: `interruptible: true`, explicit `timeout:`, no E2E jobs
- [ ] No E2E jobs in any CI/CD pipeline, including promotion chains; local E2E evidence required in the MR; no nightly E2E schedule configured
- [ ] Fail-fast configured in test runner config (`maxFailures` for Playwright / `--bail` for Jest-Vitest / bounded .NET strategy per §3.1)
- [ ] "Auto-cancel redundant pipelines" + "Pipelines must succeed" enabled
- [ ] All jobs declare the shared build-dir `resource_group` (§3.6) — no job's get_sources can overlap another pipeline's checkout
- [ ] Caching configured for package managers
- [ ] `deploy_uat` / `deploy_prod` branch-gated rules unchanged (§2.1.2 still holds)
