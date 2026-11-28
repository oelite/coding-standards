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
(`main`, `uat`, `develop`), marks each `MATCH` / `DRIFT` / `absent`, and exits
non-zero if any present copy differs from the canonical. It never writes.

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
detector, not a tamper detector — see helios/nexus#266 for the out-of-band
canonical digest and reviewer-requirement direction.

## Current rollout state

The canonical copy now also asserts that the guard job and every deploy/publish
job carry a non-truthy `allow_failure` (helios/nexus#266). It is therefore
**ahead** of every vendored copy in the table above, by design. Until the
coordinated re-sync lands, `check-matrix-sync.sh` will report `DRIFT` for the
copies — that is the true state, and the correct reading is "not yet
re-synced", not "drift that must be ignored".
