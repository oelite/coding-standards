# deploy-gating-matrix.py — one canonical file, many vendored copies

## The invariant, in one sentence

> `scripts/ci/deploy-gating-matrix.py` is byte-identical in every repository
> that enforces the deploy-gating matrix, and its canonical digest is the one
> printed by `scripts/ci/check-matrix-sync.sh` in `oelite/coding-standards`.

That is falsifiable in one command, from the workspace root:

```bash
coding-standards/scripts/ci/check-matrix-sync.sh
```

It prints the measured digest of every copy at every deployable ref
(`main`, `uat`, `develop`), marks each `MATCH` / `DRIFT` / `absent`, and never
writes.

### Exit codes — "cannot prove" is never reported as "true"

| code | meaning |
|---|---|
| `0` | every copy at every deployed ref was read, and all match the canonical |
| `1` | at least one read copy differs from the canonical digest |
| `2` | the workspace could not be resolved, a deployable ref did not resolve and is not on the known-absent allow-list, or some copies could not be read (not cloned / no checker at all / read failed) — the invariant is **unproven**, not satisfied |

Three refusals exist because the first version of this script was fail-open: run
from inside a worktree it derived the workspace as `"$HERE/../../.."` (which is
`<repo>/.worktrees`, not the workspace), found no repository, checked **zero**
copies, and still printed *"all 0 checked copies are byte-identical"*. It now
proves the workspace by fingerprint (at least three of the censused repositories
must be present), refuses a candidate that fails it, and treats `0 compared` as
exit 2. A copy that is `absent` from a deployed ref is reported per ref and also
yields exit 2, because a snapshot cannot distinguish "not yet promoted" — the
normal `develop -> uat -> main` shape of this rollout — from "deleted".

A ref that does not resolve is a fourth refusal, and the one that used to be
silent: `git rev-parse origin/<ref>` failing hit a bare `continue`, so a ref that
was never fetched simply left the denominator while the census still reported
"all compared copies match". The real workspace is ragged (`uranus/orion` has no
`main`, six repositories have no `uat`), so "legitimately absent" is now an
explicit, dated `KNOWN_ABSENT_REF` allow-list in the script. Only a listed
`repo:ref` may be skipped; it is counted as `known-absent` and the allow-list is
printed in the summary with the entries exempted on that run. Any other
non-resolving ref is named `UNRESOLVED`, reported as a `[FAIL]` naming the
`repo:ref`, and makes the census exit 2. The `measured:` line always states both
counters, so the denominator can never shrink without a trace.


## What is shared, and what is necessarily per-repository

**Shared — the whole file.** Every detection rule (publish forms, the
`CI_COMMIT_REF_NAME` gate check, the `only:` ref-name check, the `needs:`
closure check, the `allow_failure` checks) is the same control everywhere. A
repository that edits its copy has a *different control*, not a local
configuration, so this file is not the place for exceptions.

**Per-repository — the invocation.** The guard job names its own exceptions on
the command line; they are data about that repository's jobs, not logic:

| repository | guard job | flags |
|---|---|---|
| helios/kortex | `verify_deploy_gating` | `--allow-web-only rollback:kortex:prod` |
| helios/oesterling | `verify_deploy_gating` | `--allow-tag-publish sdk-publish --allow-external-include Jobs/` |
| mercury/runners | `verify_deploy_gating` | *(none)* |
| jupiter/occ | `verify_deploy_gating` | *(none)* |
| helios/core | `verify_deploy_gating` | *(see that repo's guard job)* |
| uranus/stella | `verify_deploy_gating` | *(none)* |
| venus/stela | `verify_deploy_gating` | *(none)* |
| uranus/restme | `verify_deploy_gating` | *(see that repo's guard job)* |
| uranus/origin-auth | `verify_deploy_gating` | `--allow-tag-publish sdk:publish:{js,python,java}` + the repo's `--allow-nonpublish` set (see the job) |
| uranus/orion | `ci:deploy-rules-guard` | `--allow-nonpublish determine_version` |

The **job inventory is not a shared file at all**: the checker derives it from
the repository's own `.gitlab-ci.yml` at run time. There is therefore no
"expected inventory" copy to keep in sync — and no legitimate reason for two
copies of the *file* to differ.

## Measured census — 2026-11-28

Digests measured from `origin/<ref>` blobs, not from working trees. `bc111cae`
is the revision that carries the `--allow-nonpublish` fix (nexus#218 comment
143369); `5921917f` is the older "canonical" that older copies still name.

| repository | ref(s) carrying it | head | digest (12) |
|---|---|---|---|
| uranus/origin-auth | `main`, `uat`, `develop` | `7095d30a` / `f1754025` / `6e0eab29` | `bc111cae6bd8` |
| uranus/orion | `uat` | `2f14db1` | `bc111cae6bd8` |
| uranus/orion | `develop` | `1815798` | `498e763bf630` |
| mercury/runners | `develop` | `19d8f61` | `bcb8ffb4845f` |
| jupiter/occ | `develop` | `6a2c3b9` | `3be0e3579c4c` |
| helios/oesterling | `develop` | `a919166e` | `3be0e3579c4c` |
| venus/stela | `develop` | `6b06add` | `bcb8ffb4845f` |
| helios/core | `develop` | `83d7dd1a` | `59585b8820e0` |
| uranus/restme | `fix/TASK-37-deploy-gate` (unmerged) | — | `ac85eb9b6045` |
| helios/kortex | `feature/188-deploy-gating`, `hotfix/520-deploy-gating-main` (unmerged) | — | `5921917f5116` |
| uranus/stella | `feature/188-deploy-gating` (unmerged) | — | `5921917f5116` |

Six distinct digests, and line counts from 401 to 1212: these are different
**generations** of the checker, not cosmetic differences. Treat the table as a
drift report, not as an accepted baseline.

## A differing copy is drift, and the direction matters

The dangerous direction is silent weakening: a copy that lacks a later detection
rule still reports green, so a job it cannot recognise is "safe" by omission.
That is why the invariant is byte-identity and why `DRIFT` is an error, not a
warning.

The safe direction is a copy that is *ahead* of the canonical (a repository
fixed a checker bug locally). That must be landed in the canonical first, then
propagated — never left local, or the next sync overwrites the fix.

## Sync procedure (never edit one copy alone)

```bash
# from the workspace root
git -C coding-standards pull --ff-only            # canonical lives here
for repo in uranus/origin-auth uranus/orion mercury/runners jupiter/occ \
            helios/core helios/kortex helios/oesterling venus/stela \
            uranus/stella uranus/restme; do
  cp coding-standards/scripts/ci/deploy-gating-matrix.py \
     "$repo/scripts/ci/deploy-gating-matrix.py"
  ( cd "$repo" && sha256sum scripts/ci/deploy-gating-matrix.py \
      > scripts/ci/deploy-gating-matrix.sha256 )
done
coding-standards/scripts/ci/check-matrix-sync.sh   # must print MATCH for every copy
```

Commit the copies and their pins together, in one reviewed change per repository
(the pin is verified by that repository's own guard job). Because a repository's
own `.sha256` is writable by the same author as the script, the pin is a drift
detector, not a tamper detector — see helios/nexus#266, and § "Tamper resistance:
what is closed and what is still open" below for the reviewer-requirement
direction and its residual.

## Current rollout state

The canonical copy now also asserts that the guard job and every deploy/publish
job carry a non-truthy **effective** `allow_failure` (helios/nexus#266). It is
therefore **ahead** of every vendored copy in the table above, by design. Until
the coordinated re-sync lands, `check-matrix-sync.sh` will report `DRIFT` for the
copies — that is the true state, and the correct reading is "not yet
re-synced", not "drift that must be ignored".

### "Effective" `allow_failure`, not just the key

Reading only the `allow_failure` key was a hole in the first version of this
assertion. GitLab's default is **true** for a job that is manual via the
*job-level* `when: manual`, so a lane like oesterling's `sdk-publish`
(`only: [tags]` + `when: manual`, no `allow_failure` key) is
`allow_failure: true` while an explicit-key-only check passes it. That is
exactly the sanctioned tag-only release lane, so the blessed lane carried the
one property the checker exists to reject.

The check now computes the effective value (`effective_allow_failure()`):

| shape | effective `allow_failure` | verdict |
|---|---|---|
| `allow_failure: true` (or `"yes"`, `1`, …) at job level | true | **rejected**, names the explicit key |
| job-level `when: manual`, no `allow_failure` key, no `rules:` | true | **rejected**, names the implicit default |
| job-level `when: manual` + explicit `allow_failure: false`, no `rules:` | false | accepted |
| `rules:` with `when: manual` (from the rule itself), no explicit `allow_failure` | false | accepted (rules-level manual defaults to false) |
| **job-level `when: manual` + a matching rule that omits `when`** | **true** | **rejected**, names the rule-level inheritance (`implicit-rule`) |
| job-level `allow_failure: true` + a matching rule with `allow_failure: false` | false | accepted (rule-level key overrides job level) |
| a matching rule with `allow_failure: true` | true | **rejected**, names the rule-level key |
| a `when: never` rule before the matching rule | — | skipped (cannot match); the next matching rule decides |

The model iterates the `rules:` list rather than skipping it. GitLab semantics
(confirmed against the CI YAML reference):

- **A rule that matches and omits `when` inherits the job-level `when`** (which
  defaults to `on_success`). So a job-level `when: manual` stays manual through
  `rules:` and keeps the `allow_failure: true` default — a `rules:` entry does
  **not** by itself make the job safe. This is the `implicit-rule` shape Grace
  found live on `uranus/origin-auth` (`deploy:origin-auth:production`,
  `rollback:origin-auth:*`): job-level `when: manual`, `rules:` present, no
  `allow_failure` — previously waved through by the "skip when `rules:`" shortcut,
  now flagged.
- **A rule's own `when: manual` defaults `allow_failure` to false** — the opposite
  of the job-level default — so it is accepted unless the rule says
  `allow_failure: true`.
- **A rule-level `allow_failure` overrides the job-level one** and applies only
  when that rule triggers the job.
- **Rules are evaluated in order; the first match wins.** A `when: never` rule
  cannot match and is skipped, so the model looks past it to the next rule.

Because any potentially-matching rule that yields a truthy effective
`allow_failure` makes the result truthy, the check **fails closed**: a malformed
`rules:` entry (not a mapping) is rejected as `indeterminate` rather than passed,
since an unproven gate is not a gate.

**Consequence for every vendored copy:** a correctly-gated tag-only lane must
carry an explicit `allow_failure: false`. `helios/oesterling`'s `sdk-publish`
does not (it is only `only: [tags]` + `when: manual`), so re-syncing that repo
will — correctly — go red on `sdk-publish` until the lane states
`allow_failure: false`. That is the same class of live finding as
origin-auth's `sdk:publish:*` jobs below: fixed in the owning repository, not by
exempting the job here.

Measured 2026-11-28 with the canonical at `41b2bfe9`:

```
measured: 10 compared (0 matching, 10 differing), 14 absent-on-a-ref,
          0 not cloned, 3 cloned-but-carrying-nothing      -> exit 1
```

Re-measured 2026-12-04 with this MR's canonical at `7d77e147` (the
effective-`allow_failure` revision). More copies have been rolled out since, so
the count grew and the drift did not shrink:

```
workspace: /…/oelite
digest:    7d77e14774c8bc1af37761354cf14a5528490a13f48cc6c05b7413664dbb670a
measured: 15 compared (0 matching, 15 differing), 9 absent-on-a-ref,
          0 not cloned, 1 cloned-but-carrying-nothing      -> exit 1
```

Both directions of the invariant were exercised, not assumed:

| canonical | result |
|---|---|
| `41b2bfe9` (earlier revision of this MR) | 0 matching / 10 differing → exit 1 |
| `bc111cae` (the generation four copies carry) | **4 MATCH** (origin-auth ×3, orion `uat`) / 6 differing → exit 1 |
| a full 10-repo workspace whose copies are all canonical | 30 compared / 30 matching → **exit 0** |
| `scripts/tests/test-check-matrix-sync.sh` (CI, 10 cases) | all-match → exit 0 with a real count; one differing copy → exit 1 `DRIFT`; bad workspace → exit 2; zero copies → exit 2; worktree resolution walks up past `.worktrees`; allow-listed missing ref → exit 0 with the exemption listed; missing ref off the allow-list → exit 2 `UNRESOLVED` + `[FAIL]`; unreadable blob → exit 2 `READ FAILED`, never `DRIFT` |

### One re-sync is blocked by a finding, not by this document

`uranus/origin-auth` cannot take the canonical copy yet: its two NuGet publish
jobs carry `allow_failure: true`, so the new assertion fails on all three refs
(`oelite/uranus/origin-auth#2024`). That is the checker finding a real
pre-existing defect on its first run; re-syncing around it by exempting those
jobs would delete the assertion that found it. `uranus/orion` is clear (its
`deploy_packages` carries no `allow_failure`).

## Tamper resistance: what is closed and what is still open

The guard is asserted, and the assertion is pinned, but both the assertion and
the pin live in files the same commit can rewrite. This section states exactly
how far the in-repo controls reach, so nothing below is read as more than it is.

### Closed by this change (verified, not asserted)

- **Fail-closed drift census.** `check-matrix-sync.sh` exits `2` ("cannot
  prove") whenever it measures nothing, cannot find the workspace, cannot read a
  copy, or sees a deployable ref that neither resolves nor appears on the dated
  `KNOWN_ABSENT_REF` allow-list. A verifier that reports success after verifying
  nothing is refused by construction
  (`scripts/tests/test-check-matrix-sync.sh`, 11 cases).
- **Effective `allow_failure`, not just the key.** The checker computes the
  value GitLab actually uses: an explicit truthy key, or a job-level
  `when: manual` with no key (GitLab's default there is `true`). Both the guard
  job and every deploy/publish job are checked
  (`scripts/tests/test-deploy-gating-allow-failure.sh`, 5 cases; `--selftest`
  case 12).
- **Custom YAML tags fail closed (#294).** The loader used to register
  `Loader.add_multi_constructor("!", lambda ...: None)`, so GitLab's
  `!reference` — and any other `!`-prefixed tag — reached the checks as `None`
  while GitLab resolved the real value. A deploy job that assembled its
  `needs:`, `rules:`, `script:` or `allow_failure:` from `!reference` could
  therefore be green while controlling nothing: the same class as #266. The
  constructor now **raises**, and the load site turns that into a named,
  non-zero diagnostic giving the tag, the file and the line/column. Nothing is
  substituted; there is deliberately no `!reference` resolver (out of scope).
  Proved by `--selftest` case 14 (a `!reference` in `needs:`/`rules:`, an
  unknown `!tag`, a tag-free pipeline that still loads, and a load-bearing
  control where dropping the tag to `None` would be green) and by
  `scripts/tests/test-deploy-gating-custom-tags.sh` (5 cases, CLI-level, with a
  synthesized pre-fix checker that is green on the evasive fixture — the proof
  the refusal is what stops the false pass).
- **The guard's own tests run in CI.** `.gitlab-ci.yml`'s `matrix-sync-regression`
  job runs `test-check-matrix-sync.sh`, `test-deploy-gating-allow-failure.sh`,
  `test-deploy-gating-custom-tags.sh`, `--selftest`, and `sha256sum -c` on the
  pin. Before this, every one of those ran only by hand, so the pin was a claim
  no pipeline verified.
- **A non-author reviewer is named for the guard's inputs.** `CODEOWNERS` (root,
  mirrored at `.gitlab/CODEOWNERS`) lists `@emma.phanes` and `@marcus.phanes`
  on `/.gitlab-ci.yml`, `/scripts/ci/`, `/scripts/oelite-gitlab.sh`, and
  `/scripts/tests/`. The guard-work author is `ethan.phanes`, so neither owner
  is the author.

### Still open (owner / platform action, not in-repo)

A `CODEOWNERS` file *requests* review; GitLab only *requires* it when the
project is Premium/Ultimate, the protected branch has "Code owner approval"
enabled, and the section requires an approval the project can record. On this
project **`Approvals required` is currently 0**, and the count is not settable
through `scripts/oelite-gitlab.sh` (the EE approval-setting surface does not
declare `approvals_before_merge`). Until an Owner raises the floor and enables
code-owner approval:

- the `.sha256` pin remains **self-rewritable** by a committed author — it is a
  drift detector, not a tamper detector;
- the `allow_failure` assertion remains deletable by the same commit that
  benefit from its absence;
- `CODEOWNERS` records intent, not a barrier.

So this change closes the **fail-closed / drift half** and the **CODEOWNERS
half** of #266. It does **not** make the guard tamper-resistant, and the
`Approvals required >= 1` half is an Owner-level action that remains open.
