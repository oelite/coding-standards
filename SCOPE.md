# Repository Scope — Standards Library, Not a Control Plane

This repository is the **OElite coding standards library plus opt-in compliance tooling**.
It is deliberately not the platform's control plane, and it must not become one.

> The wrapper, the local stack and the IDE hooks are *used* centrally, but using a tool
> centrally does not make this repository the system of record for a project's operations.
> Each project owns its own CI, deploys, environments and incidents. This repository owns
> the standard those projects follow and the reusable tools they run.

## In scope

| Area | Examples |
|---|---|
| Standards and reference documentation | `0_`–`6_` standards, checklists, golden-standard templates |
| Compliance tooling **in this repository** | `scripts/oelite-gitlab.sh`, `scripts/scan-*`, `scripts/check-*`, `scripts/tests/*` |
| Local shared development stack | `infrastructure/oelite-stack/` (developer convenience, not production) |
| IDE / agent guards | `scripts/hooks/*`, `scripts/opencode-plugin-oelite/` |
| Defects in any of the above | ambiguous standard text, a wrong diagnostic, a tool that does not fail closed |

## Out of scope — file elsewhere

| Symptom | Belongs to |
|---|---|
| A product's runtime, API, data or UI defect | that product's repository |
| A product's `.gitlab-ci.yml`, deploy/publish job, release process | that product's repository |
| GitLab project/group settings, approvals, runner capacity, runner daemon faults | platform operations / that project |
| A specific MR's review outcome, reviewer availability, merge dispute | that MR and that project |
| Production clusters, shared hosting, external services | platform operations |
| Host state (runner out of disk, a container OOM) | platform operations — unless the **tooling defect** is the reportable part |

## The routing test

> **Would fixing this change a standard, a template, or a tool/probe *in this repository*?
> If yes → file here. If it changes a product's code, configuration or pipeline → file there.**

Two worked examples:

- "RabbitMQ is OOM-killed under load" → operations incident, **unless** the durable fix is a
  stack script/compose defect plus a health probe → then it is in scope (`#290`).
- "The verdict gate misclassified a reviewer note" → this repository (`scripts/oelite-gitlab.sh`),
  because the defect is in the shared tool (`#295`).

## Tooling is opt-in support, not central enforcement

The merge gate, the worktree guards and the hooks are offered as reusable tooling. They do not
transfer ownership of a project's delivery process to this repository. A defect in the tooling is
in scope; a defect in how a project chose to use it is not.

## Issue hygiene

- **One issue per defect.** A family of defects that share one subsystem becomes an **EPIC** with
  constituent acceptance criteria (see `#295`, `#296`, `#297`).
- **Title prefix:** `[DOC]`, `[TOOLING]`, `[STACK]`, `[EPIC]`.
- **Reference the target:** name the standard file or the script path.
- **Close on evidence:** paste the command output or a note id; no assertion-only closures.
- **No closing keywords** (`Closes`, `Fixes`, `Resolves`). Use `Refs #<iid>`; closure is an explicit
  evidence-backed `issue-status closed` step.

## Why this file exists

Because the tracker was drifting: runner disk exhaustion, GitLab approval settings, broker and
database drift, and per-repo CI jobs were all filing alongside documentation amendments. A clear
boundary keeps the library short, prioritised and maintainable — and keeps each project's
operations with its owner.