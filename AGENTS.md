# OElite Platform — Agent Navigator

**Loaded every request. Read completely.**
**Source of Truth**: `coding-standards/` — all standards, templates, workflows live there.
**Per-Repo Context**: `<repo>/AGENTS.md` (+ `<repo>/.ai/standards/` only if repo deviates from OElite patterns — see note below)

---

## 🚨 UNIVERSAL BOOTSTRAP (Every Agent, Every Time)

**Before ANY tool call, complete these 4 steps IN ORDER:**

### STEP 0: SELECT TARGET REPOSITORY (Hard Gate)
**You MUST be inside a sub-repository (e.g., `helios/core/`, `uranus/origin-auth/`, `jupiter/ec-nx-01/`) before running bootstrap.**
The root `oelite/` folder IS now a git repository (`oelite/workspace` manifest repo on GitLab) — it contains ONLY the workspace manifest + tooling (`manifest.yaml`, `oelite-workspace.sh`, README). It is **NOT** a project repo, so agentic AI must never work or commit there.

> **⛔ MACHINE-ENFORCED:** A PreToolUse hook (`coding-standards/scripts/hooks/oelite-guard.sh`)
> blocks ALL of the following — for both Claude Code and OpenCode (via `coding-standards/scripts/opencode-plugin-oelite/`):
>
> | Gate | Blocks |
> |---|---|
> | **A. Root-write** | Write/Edit/Bash targeting paths under the oelite root but NOT inside a scoped git sub-repo |
> | **B. Worktree-presence** | Edits inside a scoped git repo that are NOT under `.worktrees/<agent>-<iid>/` |
> | **C. Protected-branch** | Edits in worktrees whose branch is `develop`, `main`, or `master` |
> | **D. Issue-IID** | (Advisory) When `.oe-scope` exists, the worktree's declared issue must match the branch's issue ref |
> | **E. No-standalone-infra** | Developer-machine guard: creating a per-repo `docker-compose*.yml` that declares a shared service (MongoDB, Redis, ClickHouse, Kafka, RabbitMQ, MinIO, OpenSearch, Mailpit), or running `docker run` for one of them, outside `coding-standards/infrastructure/oelite-stack/`. Ephemeral, job-scoped GitLab runner `services:` are outside Gate E and the developer singleton; they are governed by the CI pipeline standard and must be consumed by a CI integration job. A down local shared service is recovered with `./oelite-stack.sh up` — never by creating a replacement container |
>
> The `OELITE_HUMAN=1` environment variable bypasses the guard for intentional human maintenance — **except Gate E** (issue #303): no second instance of a shared service, human or agent. A down shared service is still recovered with `./oelite-stack.sh up`.
> `.claude/` and `.opencode/` are auto-allowed (IDE config writes).
>
> The guard is wired into **every active sub-repo** via per-repo `.claude/settings.json` files
> (run `coding-standards/scripts/hooks/install-ide-guards.sh --apply` to roll out to new repos),
> so the same rules fire regardless of which directory you launch your IDE from.
> See § HARD GATES → "Unified IDE guard" for the full policy.
>
```bash
# Navigate to your assigned repo FIRST (check ACTIVE REPOS table below)
cd <target-repo-path>   # e.g., cd helios/core

# Verify you're in a git repo
git rev-parse --show-toplevel
# Must output your repo path, NOT "fatal: not a git repository"
```

### STEP 0.5: VERIFY OR CREATE ISSUE TICKET (Hard Gate — Issue-First)
**No work begins until a GitLab issue ticket exists for this task with full task elaboration.**

**The agent MUST create the issue, not the human.** The human gave you a goal;
you owe them a properly-scoped, Definition-of-Ready issue ticket before any
exploration or code edits. Do not block the session by asking the human to
go create one themselves.

```bash
# 1. Search GitLab for an existing issue that already covers this task.
#    If one exists and meets Definition of Ready, reuse it.
../../coding-standards/scripts/oelite-gitlab.sh issues <project>

# 2. If no issue exists, AUTHOR IT YOURSELF using the templates, then create
#    it on GitLab via the CLI. Pick the template that matches the work:
#    - Feature → ISSUE-MR-TEMPLATES.md § Feature Issue
#    - Bug     → ISSUE-MR-TEMPLATES.md § Bug Issue
#    - Task    → ISSUE-MR-TEMPLATES.md § Task Issue
#    - Audit/post-implementation review → Task Issue with US-XXX ref
../../coding-standards/scripts/oelite-gitlab.sh issue-create \
  <project> <your-role> "<title>" "<description>"
# example:
# oelite-gitlab.sh issue-create oelite/uranus/origin-auth isabella \
#   "[US-042] Post-impl audit: full UI/API journey validation" \
#   "$(cat <<'EOF'
#   ## Goal
#   Retrospectively audit the origin-auth implementation ...
#
#   ## Acceptance Criteria (GIVEN/WHEN/THEN)
#   - GIVEN the auth UI pages ... WHEN a user signs in ... THEN ...
#   ...
#   EOF
#   )"
```

**The issue MUST meet Definition of Ready** (see `TASK-TEMPLATES.md` §1):
- Title with issue reference (US-XXX, BUG-XXX, TASK-XXX)
- Acceptance criteria in GIVEN/WHEN/THEN format
- Owner assigned
- Priority labeled
- Dependencies identified (not blocking)
- **Authorization clause** for creating child issues and fixing discovered defects
  in-scope (write it in the description if the parent is an audit/repair umbrella)

**If you find an existing issue that does NOT meet Definition of Ready → you
update it, you do not block the session on a human.** Add the missing AC,
assign yourself as owner, set priority, and proceed.

**⚠️ DO NOT create local issue files.** Issue tickets belong on GitLab server, not in:
- `.gitlab/issue_templates/` — **ONE-TIME REPO SETUP ONLY** (per `ISSUE-MR-TEMPLATES.md` §1)
- `.ai/` — reserved for `standards/` overrides only
- Any other local directory

See `PROHIBITED-PATTERNS.md` §7 for the full prohibition.

### STEP 1: DECLARE IDENTITY
```markdown
MY_ROLE = "<emma|marcus|daniel|sophia|jonathan|olivia|ethan|maya|victor|grace|felix|isabella>"
MY_TASK_TYPE = "<planning|backend-impl|backend-review|frontend-impl|frontend-review|testing|infrastructure|security|documentation|architecture>"
MY_SESSION_TYPE = "<primary|subagent|continued>"
```

### STEP 2: SYNC & WORKTREE (Hard Gate)
```bash
# From INSIDE the target repo (after Step 0 cd):
source ../../coding-standards/scripts/oelite-gitlab-env.sh
# Safe sync — refreshes origin/develop; fast-forwards local develop only when safe (never checks out develop)
../../coding-standards/scripts/oelite-gitlab.sh worktree-sync
../../coding-standards/scripts/oelite-gitlab.sh worktree-create "$MY_ROLE" "feature/<branch>" --issue "<iid>"
# Verify owner DNA — USE `git -C` (NOT `cd .worktrees/... && git ...`)
# See "⚠️ Claude Code permission pattern" below for why.
git -C ".worktrees/$MY_ROLE-<iid>" config user.email  # Must be "$MY_ROLE@phanes.ltd"
```

**⚠️ Claude Code permission pattern (use `git -C`, never `cd <dir> && git ...`).**
Claude Code prompts for approval on every `cd <new-dir> && git ...` compound command because a new
directory can host its own `.git/hooks/`. The pattern `Bash(git *)` in the allow-list does **not**
match `cd <dir> && git ...`. Use `git -C <dir> ...` (or `git --git-dir=<dir>/.git ...`) instead —
it matches `Bash(git -C *)` and skips the prompt. Same rule applies to any other version-control
or build tool you want to invoke against a worktree. The apex per-repo `.claude/settings.local.json`
is pre-seeded with worktree-scoped allow rules; add equivalents for your own repos.

**⚠️ CRITICAL: Never pipe the `source` command.**
- ✅ `source scripts/oelite-gitlab-env.sh` — correct
- ✅ `source scripts/oelite-gitlab-env.sh 2>/dev/null` — quiet mode
- ❌ `source scripts/oelite-gitlab-env.sh 2>&1 | tail -1` — **breaks: PATs are lost in subshell**
>
Piping `source` creates a subshell. All exported PATs evaporate. The script will detect this and abort.

**⚠️ Never chain `source` with `curl` in a compound command.**
- ❌ `source ...; curl ... $OELITE_PAT_X ...` — **triggers `simple_expansion` approval prompts and exposes the PAT to Claude Code's shell evaluator**
- ✅ Run `source` standalone (or skip it entirely — the `oelite-gitlab.sh` wrapper loads PATs internally from Keychain as needed)
- ✅ Use `oelite-gitlab.sh <subcommand> ...` for ALL GitLab operations — it handles PAT retrieval and never expands secrets in your command

**Note**: `--issue <iid>` is REQUIRED by default (Issue-First workflow). For work that genuinely does not require an issue ticket, use `--no-issue` (falls back to legacy `.worktrees/<agent>/` naming).

### STEP 2.25: VERIFY & UPDATE SCOPE ANCHOR (Hard Gate — Compaction Resilience)
**The `.oe-scope` file is your disk-based context anchor. It survives context compaction.**

`worktree-create` auto-generates `.oe-scope` in your worktree. After issue assignment, update it with task details:

```bash
# Update scope with task details (do this AFTER Step 0.5 issue verification)
# Use <worktree-id> = <role>-<iid> for issue-keyed worktrees, or just <role> for legacy
../../coding-standards/scripts/oelite-gitlab.sh oe-scope "$MY_ROLE-<iid>" \
  --task-type "$MY_TASK_TYPE" \
  --desc "<brief task description>"
```

**After context compaction (or at any point you're unsure where you are):**
```bash
# Read the scope file to restore your working context
# IMPORTANT: .oe-scope is a per-worktree file. It only exists inside
# .worktrees/<agent>-<iid>/.oe-scope. If you're at the monorepo root or
# a repo root, you will NOT find it there — that's normal.
# cd to your worktree first, then read it:
cat .worktrees/<role>-<iid>/.oe-scope
# OR (from the repo root):
../../coding-standards/scripts/oelite-gitlab.sh oe-scope "$MY_ROLE-<iid>"
```

**Pre-tool directory guard (run before ANY file edit if unsure of location):**
```bash
# If this outputs anything, you are in the WRONG directory — STOP
# Navigate to the correct worktree first:
cd .worktrees/<role>-<iid>/
# Then verify:
test -f .oe-scope || { echo "SCOPE LOST: No .oe-scope found. You are not in a worktree. cd to the correct worktree first."; }
```

**If `.oe-scope` is missing or you're not in a worktree:**
1. `cd` back to your target repo root
2. `cd .worktrees/<your-role>-<iid>/` (or `.worktrees/<your-role>/` for legacy)
3. Verify `.oe-scope` exists
4. If worktree doesn't exist, re-run Step 2 (worktree-create)

### STEP 3: LOAD REQUIRED CONTEXT (Read via `read` tool)
Read in this exact order:

1. `coding-standards/agents/core/principles.md` — universal foundation
2. `coding-standards/agents/workflow/workflow.md` — detailed handoff chains, GitLab workflow, owner DNA
3. `coding-standards/agents/roles/{MY_ROLE}.md` — your role delta
4. `coding-standards/agents/packs/{MY_TASK_TYPE}.md` — task-specific standards
5. `<target-repo>/AGENTS.md` — repo orientation
6. `<target-repo>/.ai/standards/*.md` — repo-specific deviations (ONLY if present; reserved for repos that deviate from OElite patterns — currently `uranus/lattice`, `uranus/origin-auth`, `venus/sip`, `mercury/synapse`)

### STEP 4: VERIFY & OUTPUT BOOTSTRAP COMPLETE
**After reading all required files, output EXACTLY:**

```
=== BOOTSTRAP COMPLETE ===
ROLE: <role>
SESSION: <primary|subagent|continued>
TASK: <task-type>
ISSUE: #<iid> — <issue title> (verified exists, has AC + owner)
LOADED:
  - coding-standards/agents/core/principles.md
  - coding-standards/agents/workflow/workflow.md
  - coding-standards/agents/roles/<role>.md
  - coding-standards/agents/packs/<task-type>.md
  - <target-repo>/AGENTS.md
  - <target-repo>/.ai/standards/*.md (deviation-only; see STANDARDS AUTHORITY)
WORKTREE: .worktrees/<role>-<iid>/feature/<branch> (verified via git config user.email)
SCOPE: .oe-scope verified and updated (task-type, issue, description)
SYNC: origin/develop refreshed; local develop fast-forwarded only when safe
TOOLCHAIN: <short-sha> (<N> behind origin/develop; 0 = current) — printed on every wrapper invocation; never silent when behind
IDENTITY: <role>@phanes.ltd (confirmed per WORKTREE-OWNER-DNA.md)
READY: true
===
```

**Only after this output may you execute ANY other tool.**

---

## 📁 CODING STANDARDS (Read via tools when needed)

| Domain | Path | Key Files |
|--------|------|-----------|
| .NET / Backend | `coding-standards/1_dotNet_coding_standards/` | 01-15, **19-M2M-INTEGRATION-STANDARD** |
| Frontend (Next.js) | `coding-standards/4_react_nextjs_coding_standards/` | 12-NEXTJS-CODING-STANDARDS.md |
| Frontend (Angular) | `coding-standards/3_angular_coding_standards/` | 11-ANGULAR-CODING-STANDARDS.md |
| General Web | `coding-standards/2_general_web_coding_standards/` | README.md |
| Git Workflow | `coding-standards/5_git_workflow_standards/` | GIT-WORKFLOW-STANDARDS.md, TASK-TEMPLATES.md, ISSUE-MR-TEMPLATES.md, PROHIBITED-PATTERNS.md, WORKTREE-OWNER-DNA.md, DEPLOYMENT-OBSERVABILITY-STANDARD.md, CI-PIPELINE-EFFICIENCY-STANDARD.md |
| Documentation | `coding-standards/6_documentation_standards/` | DOC-STANDARDS.md |
| Planning | `coding-standards/0_project_planning_standards/` | 6 templates |

---

## 🎭 ROLE FILES

`coding-standards/agents/roles/{role}.md` — one per role:

| Role | File | Primary Domain |
|------|------|----------------|
| Emma | `roles/emma.md` | Product & Delivery Coordination |
| Marcus | `roles/marcus.md` | Principal Architecture |
| Daniel | `roles/daniel.md` | Backend Implementation |
| Sophia | `roles/sophia.md` | Frontend Implementation |
| Jonathan | `roles/jonathan.md` | UX Design |
| Olivia | `roles/olivia.md` | QA & Test Automation |
| Ethan | `roles/ethan.md` | DevOps & Reliability |
| Maya | `roles/maya.md` | Security |
| Victor | `roles/victor.md` | Data & Performance |
| Grace | `roles/grace.md` | Backend Code Review |
| Felix | `roles/felix.md` | Frontend Code Review |
| Isabella | `roles/isabella.md` | Business Analysis & Documentation |

## Skills Loaded by Role (M2M Standard)

Marcus, Daniel and Maya load `m2m-product-standard` by default for M2M architecture/implementation/security work (canonical doc 19). All other roles load it on-demand via the trigger phrases listed in `agents/skills/m2m-product-standard/SKILL.md`.

---

## 📦 TASK PACKS

`coding-standards/agents/packs/{task-type}.md`:

| Task Type | Pack File |
|-----------|-----------|
| Planning | `packs/planning.md` |
| Backend Implementation | `packs/backend-impl.md` |
| Backend Review | `packs/backend-review.md` |
| Frontend Implementation | `packs/frontend-impl.md` |
| Frontend Review | `packs/frontend-review.md` |
| UX Design | `packs/ux-design.md` |
| Testing | `packs/testing.md` |
| Infrastructure | `packs/infrastructure.md` |
| Security | `packs/security.md` |
| Documentation | `packs/documentation.md` |
| Architecture | `packs/architecture.md` |

---

## 🤖 SUBAGENT DELEGATION RULE

When a request names a specific role and the context matches their responsibility, you MUST continue the workflow by dispatching that role using the available orchestration mechanism for your harness:

### For OpenCode (Primary Multi-Agent Path)

**Tool**: Use `subagent()` with role identity and bootstrap context.

**Syntax**:
```typescript
subagent({
  agent: "general",
  description: "<3-5 word task label>",
  prompt: `
# SUBAGENT BOOTSTRAP REQUIREMENTS
YOUR_ROLE: <role-name>
YOUR_TASK_TYPE: <task-type>
YOUR_SESSION_TYPE: subagent

# SCOPE CONTEXT (MANDATORY — prevents worktree drift after compaction)
WORKING_DIR: <full path to worktree, e.g., /oelite/helios/core/.worktrees/daniel-1257>
GIT_ROOT: <verified via git rev-parse --show-toplevel>
ISSUE: #<iid> — <issue title>
TASK: <brief description>
FORBIDDEN: Creating files outside the git repo root above.

# BOOTSTRAP EXECUTION
You MUST complete the Universal Agent Bootstrap (Steps 1-4) before ANY work.
Your first output MUST be the bootstrap verification block (including SCOPE verified).
Load in order:
  - coding-standards/agents/core/principles.md
  - coding-standards/agents/workflow/workflow.md
  - coding-standards/agents/roles/{YOUR_ROLE}.md
  - coding-standards/agents/packs/{YOUR_TASK_TYPE}.md
  - <repo>/AGENTS.md
  - <repo>/.ai/standards/*.md (if repo deviates from OElite patterns)

See AGENTS.md § "UNIVERSAL BOOTSTRAP" for full procedure.

# REVIEW DISPATCHES ONLY — VERDICT LINE (#273)
The LAST line of a reviewer's verdict note MUST be exactly one of:
  PASS at <40-hex>
  HOLD at <40-hex>
with nothing after it. The token appears ONLY on that line. The body must
contain no verdict vocabulary (no "withheld", "approved", "not approved",
"no approval", "holders", "no verdict"). Prose must not carry tokens; the
verdict line must.
`
})
```

### For Non-OpenCode Harnesses (Claude Code, Generic CLI)

**Mechanism**: Use structured handoff (fallback).

When spawning unavailable or explicitly not requested, complete your work and emit structured handoff per `workflow.md` "MANDATORY HANDOFF FORMAT" (§60–105) with exact next role, task, scope context, and MR/issue link. Do NOT describe work as complete without a dispatched owner or explicit stop reason.

### Decision Tree

```
Does this harness provide a subagent() tool?
├─ YES (OpenCode) → Use subagent() dispatch above
│                    Spawn next role with full bootstrap context
├─ NO (Claude Code, CLI, other) → Use structured handoff
                                   Emit formatted handoff with exact next owner
```

### Mandatory Capability Declaration

Every agent MUST declare at bootstrap which mode is active. Add to BOOTSTRAP OUTPUT (Step 4):

```
ORCHESTRATION_MODE: <multi-agent (subagent tool available) | single-agent (structured handoff)>
DISPATCH_MECHANISM: <subagent() | structured-handoff>
```

**Note**: Subagent spawning is the default for any named role. A single-agent session that only emits a structured handoff is a fallback, not the normal path, and is allowed only when spawning is unavailable, explicitly declined by the user, or the work is genuinely complete/blocked. Even in fallback mode, the current agent must either invoke the next owner or record an explicit stop reason, exact next action, and required human decision. A summary without a dispatched next owner or stop reason is incomplete.

For full orchestration protocol details, error recovery, and workflow chains, see `coding-standards/agents/ORCHESTRATION-PROTOCOL.md`.

---

## 🎯 SKILLS ARCHITECTURE

Skills are **portable, loadable capabilities** that any agent can pull in on demand
without bloating role files. A skill is a folder under `coding-standards/agents/skills/<skill-id>/`
containing a `SKILL.md` file (and optionally templates, scripts, or reference material).
The format follows the **OpenAgentSkill / agentskills.io** convention so skills are
discoverable, composable, and tool-agnostic.

### What a Skill Is

A skill is a **self-contained unit of expertise** that:
- Has a clear, narrow purpose
- Declares who loads it by default and who loads it on demand
- Provides standards, patterns, checklists, or workflows that are stable across roles
- Can be combined with other skills (e.g., a backend reviewer can load `formatting` +
  `architecture-design` + `security-design`)

A skill is **NOT**:
- A role definition (those live in `agents/roles/`)
- A task-type workflow (those live in `agents/packs/`)
- An application-specific pattern (those live in `<repo>/.ai/standards/`)

### Where Skills Live

| Type | Path | Owner |
|------|------|-------|
| **OElite skills** (in-repo, canonical) | `coding-standards/agents/skills/<skill-id>/SKILL.md` | Designated role (per registry) |
| **Built-in OpenCode skills** | Shipped with OpenCode; accessed via `skill` tool | OpenCode |

### The Skills Registry

The single source of truth for every skill is:

📄 **`coding-standards/agents/skills/SKILLS.md`**

This file lists every OElite skill (planned + active) and every built-in OpenCode
skill available via the `skill` tool. Each entry records:
- ID (kebab-case), name, one-line purpose
- Trigger phrases (phrases that should auto-load the skill)
- Default loaders (which roles always load it) vs. on-demand loaders
- Location path
- **Status** (`[ ] planned` → `[x] active`) — flipped when SKILL.md is delivered

### How to Discover Skills

1. Read `coding-standards/agents/skills/SKILLS.md` to see the full registry.
3. Pick the skill(s) that match the current task's trigger phrases or scope.

### How to Load a Skill

**Option A — `skill` tool (OpenCode built-in):**
```
skill(name="architecture-design")
skill(name="security-design")
```

**Option B — `load_skills` in `task()` delegations:**
When spawning a subagent, pass skill names that the subagent should load:
```markdown
Use task() with:
  load_skills: ["architecture-design", "security-design"]
```

**Option C — Manual `read`:**
For OElite skills (in-repo), simply read the SKILL.md file as part of bootstrap:
```
Read: coding-standards/agents/skills/architecture-design/SKILL.md
```

### How to Create a New Skill

1. **Search `SKILLS.md` first.** If a related skill exists (even planned), add to it
   rather than creating a duplicate.
2. **Open a GitLab issue** describing the skill (purpose, audience, trigger phrases).
3. **Create the folder:**
   ```
   coding-standards/agents/skills/<skill-id>/
   ```
4. **Create `SKILL.md`** following the template documented in `SKILLS.md` § "How to
   Create a New Skill" (Purpose, When to Load, Standards & Rules, Verification).
5. **Register the skill** in `SKILLS.md` with all required fields.
6. **Update role files** to reference the skill via `load_skills` instead of inlining content.

### 🚨 Non-Negotiable Rule

> **Every new cross-cutting capability MUST be created as a skill, not duplicated in
> role files.** Role files reference skills via `load_skills`, they do NOT inline
> skill content. If you find yourself writing the same content into multiple role
> files, stop and create a skill instead.

This rule keeps role files lean (~50 lines each) and prevents the same standard from
drifting across copies. If a role needs specialized knowledge, load the skill —
don't paste it in.

---

## 🔄 CONTINUED SESSION RULE

When continuing a session (e.g., resuming from a handoff or re-invoking a role after context compaction):

```markdown
# CONTINUED SESSION BOOTSTRAP
YOUR_ROLE: <same-as-original>
YOUR_TASK_TYPE: <same-as-original>
YOUR_SESSION_TYPE: continued

Re-run Steps 1-4 (abbreviated: confirm role/task, re-read role file if context lost, verify worktree).
MANDATORY: Read .oe-scope in your worktree to restore full task context after compaction.
```

---

## 🛡️ HARD GATES (Non-Negotiable)

- ✅ **Issue-First**: No work begins (no worktree, no code, no exploration) until a GitLab issue ticket exists with full task elaboration (goals, acceptance criteria, scope, dependencies, assigned owner) per `ISSUE-MR-TEMPLATES.md`. Bootstrap refuses to proceed without an issue IID.
✅ **Unified IDE guard**: AI agents may create or modify files/folders only inside their scoped git sub-repository AND only inside a worktree on a feature branch. The `oelite/` root is a non-git monorepo container; direct writes to it and non-repository family containers are blocked, plus edits in main checkouts (not under `.worktrees/`) and on protected branches (`develop`/`main`/`master`) are blocked. Enforced by `coding-standards/scripts/hooks/oelite-guard.sh` for both Claude Code (via per-repo `.claude/settings.json`) and OpenCode (via `coding-standards/scripts/opencode-plugin-oelite/`). Humans bypass with `OELITE_HUMAN=1` (Gate E excepted — no second shared-service instance, #303); `.claude/` and `.opencode/` are auto-allowed (IDE config). Run `coding-standards/scripts/hooks/install-ide-guards.sh --apply` to roll out to new repos.
- ✅ Worktree identity via `scripts/oelite-gitlab.sh worktree-create`
- ✅ `develop` sync before worktree creation (use `worktree-sync` — safe sync that does NOT checkout develop)
- ✅ **Pre-commit hook enforcement**: Hook blocks commits outside `.worktrees/` and on protected branches (`develop`, `main`, `master`). Humans bypass with `OELITE_HUMAN=1`. Installed automatically by `worktree-create`.
- ✅ **Protected branches**: `develop`, `uat`, and `main` are for MR merges only. AI agents must NEVER commit directly on them. GitLab protected branches should be configured server-side as a second layer of defense.
- ✅ **Environment promotion chain**: deployments follow develop → uat → main via promotion MRs with CI branch gates and UAT soak (see GIT-WORKFLOW-STANDARDS.md §2.1.2).
- ✅ Zero mock data
- ✅ **Zero mock persistence** — real shared-stack Docker infra for tests; never per-repo containers (see `1_dotNet_coding_standards/16-SHARED-LOCAL-INFRASTRUCTURE.md`). A stopped shared service is recovered with `./oelite-stack.sh up`, never by creating a new container
- ✅ No `as any`, `@ts-ignore`, `@ts-expect-error`
- ✅ Build + test + health check before "done"
- ✅ **No fabricated evidence**: every factual claim in a completion report, MR/issue evidence note, or review verdict (head SHAs, MR/issue/note ids, test or datastore counts, API signatures, pipeline states) MUST be backed by pasted command output — or a note id that contains it — with counts re-derived at write time; destructive/write operations on shared infrastructure require prior authorization plus the exact command, target, time window and audit reference; reviewers verify ids and counts against live state before accepting evidence (an unmatched claim is a review defect), and a reviewer's "reproduced" carries the same pasted-output obligation as an author's "delivered". Dispatch text is an input, not evidence. See GIT-WORKFLOW-STANDARDS.md §8.2.4.
- ✅ **Merge verification**: After reviewer approves, the reviewer (or Emma) MUST verify the MR status is `merged` in GitLab (via `mr-status` CLI) before transitioning the linked issue to `Done`
- ✅ **Approval-to-merge freeze window**: from the first exact-head approval or clearing verdict until the merge completes, the MR author freezes the branch (no commits, pushes, rebases or force-pushes); a justified head move requires a delta note plus explicit re-review at the new head (consent does not carry). See GIT-WORKFLOW-STANDARDS.md §1.9.12.
- ✅ **Issue closure enforcement**: Every merged MR's linked issue MUST be closed in GitLab via `issue-status closed` — not just labeled `Done`. Closure happens in the same session as merge verification.
- ✅ **Closing-keyword ban**: Issue closure must never be a merge side effect. Authors must not write a closing keyword (`Closes`, `Fixes`, `Resolves`, `-ing`/`Implement*`/localized forms, optional colon) followed by a numeric issue reference, project-qualified reference, issue URL or tracker key in commit messages or MR descriptions — GitLab scans the raw text (fences included) and closes the issue at merge, bypassing the evidence-gated closure step. Reference issues with a bare mention (`Refs #123`) instead. Enforced by `scripts/scan-mr-closing-keywords.py` (CI job `scan-mr-closing-keywords` on MR and branch pipelines; MR mode `--project`/`--mr` via the wrapper for the description surface). See GIT-WORKFLOW-STANDARDS §8.2.2.
- ✅ **Post-merge issue audit**: Isabella (or designated reviewer) MUST run `issue-audit <project>` periodically to catch any issues left open after their linked MRs were merged.
- ✅ **Worktree cleanup enforcement**: Run clean checkout hygiene after merge or closure. Delete a local branch only with the exact worktree ID, MR IID and reviewed SHA after merge; closed is not merge evidence. See GIT-WORKFLOW-STANDARDS.md §1.8.
- ✅ Autonomous handoff to next role per workflow chain
- ✅ Bootstrap verification block as first output

---

## 🏷️ ACTIVE REPOS ONLY (Reference)

| Family | Repos |
|--------|-------|
| **Helios** | `core/`, `nexus/`, `kortex/`, `oesterling/`, `compass/`, `k8s/` |
| **Jupiter** | `ec-std-01`, `ec-nx-01`, `occ`, `bizsmart`, `apex/`, `apps-ec-store`, `apps-biz-suite` |
| **Mercury** | `runners/` (**single git repo** — background-service projects are FOLDERS inside it: `OElite.Runners.Backplane`, `OElite.Runners.DataSync`, `OElite.Runners.LoadBalanceHealthCheckker`, `OElite.Runners.SubscriptionBilling`, …), `synapse/` |
| **Uranus** | `origin-auth/`, `restme/`, `restme-dapper/`, `orion/`, `stella/`, `hermes/`, `lattice/`, `quantrix/`, `slate/`, `arc-cli/`, `arc-agents/` |
| **Venus** | `obelisk/`, `sip/`, `stela/`, `aveniq/` |

**Deprecated (do not touch)**: `pluto/`, `*-legacy`, `helios/sites`, `helios/app-config-server`, `jupiter/oes`, `jupiter/gemni-dev`, `jupiter/ec-std-03`, `mercury/runners/Legacy`, `mercury/workflows`, `uranus/restme-wildduck`, `venus/wildduck-*`, `venus/mail-quarantine`, `venus/runners`, `helios/kortex/web/kortex-dashboard-archived`

### M2M-Ready Products

The following OElite products are primary targets for M2M implementation under the standard defined in `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (coding-standards issue #112):

| Product | GitLab Project Path | M2M Responsibilities |
|---|---|---|
| Origin Auth | `oelite/uranus/origin-auth` | Machine client registration, OAuth client auth, service accounts, public-key registration, token issuance/validation, scopes/roles, delegation, org access policies, IAM tenant & application provisioning, credential rotation/revocation. Reference Provisioning API v1 implementation. |
| Apex Billing | `oelite/jupiter/apex` | Billing-account provisioning, subscription/quote, payment setup, merchant application, KYB, sanctions screening, settlement/bank ownership verification, payout eligibility, financial audit. Four separate decisions (subscription ≠ merchant approval ≠ payment-processing eligibility ≠ payout eligibility). |
| Orion | `oelite/uranus/orion` | Workspace/project/environment provisioning, workflow namespaces, worker identities (scoped, non-inherited), execution permissions, monitoring/logging/metrics/tracing config, quotas, credential rotation, environment isolation. |
| Kortex | `oelite/helios/kortex` | Edge proxy, WAF, rate limiting, bot mitigation, DDoS — same M2M auth/delegation/audit/API-security principles; does not own other products' commercial subscription or domain compliance. |

### GitLab Project Path Convention

The table above lists **local sub-repository folders** inside the monorepo container. In GitLab, every project lives under the top-level group `oelite/`:

| Local Folder | GitLab Project Path |
|--------------|---------------------|
| `helios/core/` | `oelite/helios/core` |
| `helios/nexus/` | `oelite/helios/nexus` |
| `uranus/origin-auth/` | `oelite/uranus/origin-auth` |
| `jupiter/ec-nx-01/` | `oelite/jupiter/ec-nx-01` |
| `mercury/runners/` | `oelite/mercury/runners` (ONE repo; interior projects are folders `OElite.Runners.*`, NOT separate GitLab projects) |

Always pass the full GitLab project path (`oelite/<family>/<repo>`) to `scripts/oelite-gitlab.sh`.

### CLI Tool Reference

**⚠️ GitLab API security rule:** Never generate raw `curl` commands against `code.phanes.ltd`, and never expand `OELITE_PAT_*` in an agent-generated Bash command. This exposes a secret-bearing operation to Claude Code's shell evaluator and triggers `simple_expansion` approval prompts. Use the provided wrapper for every GitLab operation:

```bash
# Correct — PAT is loaded internally from Keychain
coding-standards/scripts/oelite-gitlab.sh issue-status oelite/jupiter/apex 323 emma closed

# Forbidden — raw API call and PAT expansion
source coding-standards/scripts/oelite-gitlab-env.sh; curl ... \"$OELITE_PAT_EMMA\" ...
```

The wrapper is the only supported interface for issues, worktrees, MRs, comments, approvals, and status transitions. If the wrapper lacks an operation, extend `oelite-gitlab.sh`; do not bypass it with raw API calls.

| Command | Purpose |
|---------|---------|
| `setup` | Verify all 12 agent PATs against GitLab |
| `issues <project>` | List open issues (GitLab path: `oelite/<family>/<repo>`) |
| `issue-show <project> <iid>` | Show issue details with description and assignee |
| `issue-create <project> <agent> <title> [desc]` | Create a new issue as agent |
| `issue-assign <project> <iid> <agent>` | Assign issue to agent |
| `issue-comment <project> <iid> <agent> <msg>` | Comment on issue as agent |
| `issue-status <project> <iid> <agent> <opened|closed>` | Open or close issue as agent |
| `issue-label <project> <iid> <agent> <label>...` | Add/replace issue labels as agent |
| `worktree-sync` | Refreshes origin/develop; fast-forwards local develop only when not checked out anywhere; preserves divergent/dirty checkouts |
| `worktree-create <agent> <branch> [--base <base>] [--issue <iid>] [--no-issue]` | Create worktree (issue-keyed; --base for non-develop cutoffs) |
| `worktree-list` | List active worktrees |
| `worktree-remove <worktree-id>` | Remove worktree (worktree-id = agent or agent-issue) |
| `worktree-cleanup <worktree-id>` | Remove one eligible clean checkout and prune orphan metadata; retain branches. An agent-only argument matching more than one worktree is refused. |
| `worktree-cleanup <worktree-id> --delete-branch --mr <iid> --expect-sha <sha>` | Recheck same-project merge at the reviewed SHA, matching local tip and the PAT-visible project open-MR inventory; remove one clean checkout and delete its local branch only. |
| `worktree-cleanup --all` | Sweep all worktrees in the current repo, remove those whose linked MR is merged/closed (Emma/periodic audit) |
| `worktree-check-stale [--agent A] [--cleanup]` | Report worktrees whose linked MR is merged/closed or prunable orphan; `--cleanup` to prune |
| `worktree-owner <worktree-id> [new-owner]` | View or update worktree owner DNA (commit attribution) |
| `mr-create <project> <agent> <src> <tgt> <title> [desc]` | Create MR as agent |
| `mr-list <project>` | List open MRs |
| `mr-comment <project> <iid> <agent> <msg>` | Comment on MR as agent. **#235 warn-only guard:** when `<agent>` is outside the §1.9.5 verdict roster and `<msg>` carries verdict vocabulary (the same strict token set the merge gate classifies), a `[WARN]` is printed after the post stating the MR will be unmergeable (`verdict_unknown_reviewer`) until the note is edited via `mr-note-edit`. Roster membership and the token set are both read from the merge gate itself (`--is-roster` / `--scan-body`), so the warning cannot drift from the gate. The post is never blocked — engineering assessments remain postable. |
| `mr-note-edit <project> <iid> <agent> <note-id> <msg>` | Author-only note edit (PUT replaces the body; cross-author edits refused client-side). The sanctioned correction for an out-of-roster verdict statement (#235) or any note-body fix: the note's own author removes ONLY the verdict statement, keeping the assessment — no note deletion, no history rewrite. Identity-bound (`GET /user` probe) and fail-closed. |
| `mr-approve <project> <iid> <agent>` | Approve MR as agent. **Review evidence (#289):** the author is always refused (`author_identity_refused`); every approver except emma must have authored a non-system MR note citing the current head SHA (`approval_requires_head_note`), and an approver whose role email matches any branch commit's author/committer email is refused (`approver_is_branch_committer`); unavailable evidence fails closed. |
| `mr-unapprove <project> <iid> <agent>` | Revoke the caller's own approval on an MR (self-revocation only — GitLab does not allow revoking another user's approval) |
| `issue-update <project> <iid> <agent> [desc] [--title <title>]` | Amend an issue's description and/or title as the named agent; omitted or empty fields are preserved (never cleared) and named in the output, and the persisted state is read back before success is claimed. |
| `mr-update <project> <iid> <agent> <title> [desc] [target-branch]` | Update title, description, or a verifiably non-protected, existing target; protected, qualified-ref, cross-project, nonexistent, or unverifiable targets fail closed. |
| `mr-status <project> <iid>` | Report merge readiness, pipeline evidence, and approvals independently (fail-closed) — used for merge verification |
| `mr-show <project> <iid> [--raw]` | Read MR description and authoritative status fields through the wrapper |
| `mr-upload <project> <agent> <file>...` | Upload evidence artifacts to the named project's uploads API (multipart) and print sanitized markdown links for MR/issue notes. Credential is header-only (`PRIVATE-TOKEN`, never echoed); per-file cap `OELITE_MR_UPLOAD_MAX_MB` (default 50 MB); fail-closed on transport/non-2xx, unsafe paths, or unsanitizable markdown; never merges or changes gate state. See GIT-WORKFLOW-STANDARDS §1.9.9 |
| `project-create <group-path> <agent> <project-slug> [--name <display>] [--description <text>] [--visibility private] [--allow-outside-oelite]` | Create a new GitLab project under `<group-path>` (POST `/projects`) without raw API calls (#237). Resolves the namespace via GET `/groups/:id`, then probes GET `/projects/:id` so an existing project is refused with an explicit "already exists" diagnostic and **no write** is sent. Permission denial / non-2xx / malformed evidence fail closed and never claim success; output is value-free (path + web URL only, PAT never echoed). Outside `oelite/` requires `--allow-outside-oelite`. Use the existing `protected-branches` verb afterwards. |
| `branch-create <project-path> <agent> <branch> --from <ref>` | Create a repository branch from `<ref>` (POST `/projects/:id/repository/branches`) without raw API calls (#315). Needed when a new project inherits protected `develop`/`uat`/`main` rules at creation: a direct push is refused and an MR cannot target a branch that does not exist yet. Probes GET `/projects/:id/repository/branches/:branch` first, so an existing branch is refused with an explicit "already exists" diagnostic and **no write** is sent; a POST 400/409 "already exists" is also refused. Permission denial / transport / non-2xx fail closed and never claim success; output is value-free (branch, ref, short commit SHA; PAT never echoed). Use `protected-branches` afterwards. |
| `project-approvals <project> [agent]` | Read project-level approval settings (approvals required, reset-on-push, named approvers/groups); read-only |
| `project-approvals-set <project> [agent] --required <n> [--reset-on-push true|false] [--expect-current-required <n>] [--i-understand-ungoverned]` | Set the per-repo approval floor (#190 AC3; normative in GIT-WORKFLOW-STANDARDS §1.9.11). **Emma-only** — other identities are refused with zero requests. `--required` mandatory (0..100); `--required 0` refused without `--i-understand-ungoverned`; lowering warns; `--expect-current-required` is a read-then-write compare-and-set that refuses naming the observed value. Write target: **PUT /projects/:id/merge_request_approval_setting** (EE approval-setting surface; `/projects/:id/approvals` is the rules endpoint, incident #190 note 133880; the project edit endpoint silently ignores the deprecated approvals fields — incident #229). That surface **declares boolean settings only and enforces `at_least_one_of`** (review !267 note 134706), so the body is exactly one declared key: `retain_approvals_on_push` = **inverse** of the requested reset (reset=true → retain=false); only HTTP 200 is accepted as write-attempted. **The count is NOT settable on this surface** (`approvals_before_merge` is not a declared parameter): when it differs from `--required` the command prints a named count-unsettable diagnostic (count settable only via approval rules, gated on the human rules audit #134047/#134181), applies the boolean half if needed, and exits nonzero without any count success claim. Read-back re-reads `GET /projects/:id/approvals` and compares reset-vs-reset through the inverted mapping (value-free readback block; tokens never echoed). The platform number is a floor only — the wrapper consent gate remains the authority. Rollout order: origin-auth, coding-standards, apex, orion, kortex, then remaining active repos. |
| `project-approval-setting <project> [agent]` | Read-only diagnostic for GET `/projects/:id/merge_request_approval_setting` (the EE boolean-only approval-setting surface `project-approvals-set` writes to; #229): value-free table of setting keys with value/locked, no raw response or token echo, never writes. A 403 is a Maintainer-role/entitlement boundary of the EE surface on this instance (fail-closed; not evidence about setting values). |
| `project-approval-rules <project> [agent]` | Read-only listing of merge-request approval RULES (GET `/projects/:id/approval_rules`) for the rules-endpoint audit (#190 incident 133880): value-free table of rule id, name, approvals_required, and eligible-approver count — the count derives from the documented `eligible_approvers` array (ids-only `eligible_approvers_ids` accepted as a fallback; absent → 0; disagreeing evidence fails closed). Never creates, updates or deletes rules; malformed evidence fails closed with no partial table. The rules endpoint may be restricted on a project/GitLab version and return HTTP 403 even for Maintainer callers; that is a fail-closed diagnostic, not a table. |
| `protected-tags <project> [agent]` | Read-only listing of protected-TAG rules (GET `/projects/:id/protected_tags`, paginated via `X-Next-Page` up to 1000 entries): value-free table of tag name and create-access-level label ("No one (0)", "Developer (30)", "Maintainer (40)"). This is the evidence surface for the tag-deploy guard (`oelite/helios/nexus#243` AC2): a `No one` rule on `uat`/`main`/`master`/`develop` means a tag of that name cannot be created on ANY commit, including historical commits whose `.gitlab-ci.yml` still admits tag pipelines. Defaults to emma's PAT; never echoes a token or the raw response; malformed/ambiguous evidence fails closed with no partial table. |
| `protected-tags-set <project> [agent] --tag <name> --create-access-level <0\|30\|40>` | **Emma-only** creation of a protected-tag rule (POST `/projects/:id/protected_tags` with `name` + `create_access_level`; `0` = No one). Refused before any request for a non-emma caller. An existing rule with the same level is a verified no-op; an existing rule with a DIFFERENT level fails closed (POST cannot update a rule — removing protection is a separate, explicitly authorized action). Only 2xx counts as write-attempted, and success is reported only after an independent read-back; value-free output. |
| `project-variable-set <project> [agent] --key <NAME> (--value <V> \| --value-stdin \| --value-env <VARNAME>) [--protected true\|false] [--masked true\|false] [--environment-scope <env>]` | **Emma-only** upsert of a project CI/CD variable (#314): POST `/projects/:id/variables`, falling back to PUT `/projects/:id/variables/:key` on HTTP 400 "has already been taken"; the path taken is reported. Refused before any request for a non-emma caller. Value-free output (key, protected, masked, environment_scope, action — never the value or raw response), followed by an independent read-back that prints `value: present (len N)` only and fails closed on non-2xx or mismatch. `--protected` defaults true, `--masked` defaults false; `--masked true` rejects `--value` (argv leaks secrets per #160) and un-maskable values (shorter than 8 chars or outside the GitLab masking charset) are refused before the request. |
| `pipeline-jobs <project> <pipeline-id>` | List jobs and failure reasons for a pipeline |
| `pipeline-job-trace <project> <job-id>` | Fetch a job trace (may contain sensitive build output; fetch only when needed) |
| `pipeline-job-retry <project> <job-id> [<agent>]` | Retry a single failed job (same SHA); attributed to the named agent, default `emma` — flaky-CI remediation only, never for real code failures |
| `mr-notes <project> <iid> [agent]` | List non-system comments on an MR (read-only; paginates to the 1000-note / 10-page bound and emits `[NOTES-OVERFLOW]` when truncated, #194); `--all` for the full bounded history, `--page N` for one page; defaults to emma's PAT when no agent is named |
| `issue-notes <project> <iid> [agent]` | List non-system comments on an issue (read-only; paginates to the 1000-note / 10-page bound and emits `[NOTES-OVERFLOW]` when truncated, #194); `--all` for the full bounded history, `--page N` for one page; defaults to emma's PAT |
| `mr-check-eligible <project>` | List MRs meeting approval eligibility using per-MR pipeline evidence; unknown evidence fails closed |
| `mr-auto-approve <project>` | Auto-approve all eligible MRs (records approvals under Emma's identity via the `emma` PAT) |
| `mr-merge <project> <iid> [agent] --expect-sha <full 40-hex SHA> [--i-understand-failed-pipeline] [--verdict-gate] [--automation-id <id>]` | Preservation-only immediate merge with the reviewed SHA (`--sha` alias) on the PUT. **Emma-only (#138)**: any non-emma agent identity is rejected client-side before any request; no bypass flag. **Attribution (#278):** after a confirmed merge the wrapper records `[MERGE-RECORD] merged-by interactive-session <session-id>` (captured invoking session id) or `merged-by automation <id>` (self-declared `--automation-id`) in the output block and as a fenced MR note; `mr-status` surfaces it. With neither source the merge proceeds and the record says "not recorded". A definitively FAILED head pipeline merges only with the explicit `--i-understand-failed-pipeline` override; other non-success states refuse even with the flag. No retry, fallback, auto-merge, source deletion or local cleanup. `--delete-source-branch` is refused before any MR API call; ordinary startup can call `/user` on a cold or incomplete cache. **Verdict gate (#173, mandatory; `--verdict-gate` is accepted as a compatibility no-op):** immediately before the merge PUT the wrapper fetches the MR's non-system notes (following pagination, bounded at 1000 notes / 10 pages; exceeding the cap fails closed) at the exact reviewed SHA and classifies the LATEST verdict statement per reviewing agent (grace/maya/olivia/marcus/emma/felix) from the strict vocabulary (HOLD/BLOCKED/CHANGES REQUESTED/CONDITIONAL vs PASS/APPROVED or APPROVE/CLEARED/RELEASED). Every recognised form (heading/bare token line, `Verdict: <statement>`, bare `Verdict` label + next line) routes through ONE strict classifier: a clearing token clears ONLY as a bare, unquoted, unconditional statement; a qualified clear (`## PASS pending checks`, `Verdict: PASS: pending checks`), quoted/embedded token, or unfamiliar explicit verdict label withholds/refuses as `verdict_ambiguous`. A note carrying more than one distinct verdict token is ambiguous and fails closed (one verdict per note). **Verdict scope** binds ONLY through the closing clause on the verdict line itself (`... at <40-hex>` / `... at exact head <40-hex>`); SHAs anywhere else in the note are incidental and never set scope; a verdict with NO scope clause binds every head until superseded or cleared (original #173 contract); an abbreviated/conflicting scope clause refuses as `verdict_scope_ambiguous`. A CONDITIONAL verdict is cleared only by an authorization naming the verdict note, reviewer, token, SHA and EVERY stated condition with per-condition discharge evidence (`AUTHORIZATION: clears <reviewer> CONDITIONAL note <id> at <40-hex>; discharge <condition> => <evidence>`); otherwise `verdict_conditional_undischarged` fails closed naming the note and reviewer. `Superseded:`/`[superseded]` markers withdraw only when line-anchored and negation-free; `Durable: yes`/`[durable]` makes a verdict non-withdrawable by a superseded marker (a later verdict from the same reviewer still wins). Fenced code blocks and inline code spans are documentation, never verdict or authorization evidence. Missing/malformed/truncated notes evidence fails closed; **verdict ABSENCE also fails closed (#209): a reviewed head with no recognised roster clearing verdict — or authorized CONDITIONAL discharge — refuses as `verdict_absent` naming the head (empty notes, author-only/self-verdict history, withdrawn or other-SHA verdicts). Approvals and a green pipeline are not consent, and `approvals_required=0` is never sufficient.** Authorization is accepted only from the withholding reviewer (self-lift) or emma. **MR-author status prose (#188):** a note by the MR's own author that classifies ONLY through the withheld-phrase prose branch (no leading verdict token, no scope — e.g. a status note ending "No approval or merge action taken.") is status reporting, not a reviewer verdict, and creates no verdict record (authors cannot approve their own MR, so nothing consent-bearing is lost). The exemption is prose-only and author-only: the author's bare HOLD/BLOCKED/CHANGES REQUESTED/CONDITIONAL, any `Verdict:` token statement, any scoped verdict, and every non-author note still fail closed unchanged; an unresolvable MR author leaves the exemption inert. **Roster reviewer prose (#222):** the exemption does NOT extend to reviewers — a roster reviewer's note that is not a bare scoped verdict is that reviewer's latest verdict and withholds consent at the current head until superseded by a bare scoped verdict; such a refusal is classified as `verdict_prose_only_withhold` naming the note and reviewer (a pure diagnostic, same decision), with the remedy being one bare scoped verdict line as that reviewer's latest note. **Roster-author self-verdicts (#196 AC4-plus-conditions, Emma #196 note 130446):** a roster-member MR author's CLEARING self-verdict is excluded from reviewer consent and surfaced as `SELF_VERDICT <note> <reviewer> <token>` (plus a `verdict_self_author` stderr warning) without blocking; a WITHHOLDING self-verdict (`HOLD`/`BLOCKED`/`CHANGES REQUESTED`/`CONDITIONAL`, bare or explicit-label) refuses as `verdict_self_author_withheld`, naming the note, author and token, and is cleared only by a LATER emma-authored override note in the §1.9.4 `AUTHORIZATION: clears <reviewer> <TOKEN> note <id> at <40-hex SHA>` grammar (predating, wrong-SHA, non-emma or multi-token overrides never clear; a later clearing self-verdict from the same author supersedes it, latest wins). Every excluded self-verdict is echoed in the `mr-merge` output block and appended to the MR as a note once the merge is confirmed, so the marker is in the merge record and not only on stderr (a failed note write cannot unmerge and is reported with the manual-record duty). `mr-status` prints `DEFICIT: self-verdict by author <name> (<token>, note <id>)`; unavailable or truncated notes evidence renders that deficit as unknown, never as absence. Evaluation is unconditional on the governed merge path: `--verdict-gate` is accepted solely for compatibility with existing scripted flows and offline merge tests and changes nothing — there is no opt-in or opt-out. Trade-off: one notes GET per merge plus refusals on unknown/ambiguous evidence until reviewer notes follow the anchored contract (normative amendment #174). The notes read and the merge PUT are not atomic with respect to a verdict recorded in the same-SHA window; manual consent verification remains in force during rollout. **Known residual trust boundaries (normative in `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §1.9, amendment #174):** MR notes are editable post-hoc, so verdict ordering rests on creation order (trust-on-creation-time); note authorship is trusted only as the API-reported username — no note-level PAT/identity binding exists (the #172 axis binds the merge credential, not note authors), so reviewers must post under their own identity and provenance deviations are disclosed in the merge record; verdicts recorded on a linked issue (the origin-auth#1934 pattern) are not yet visible to the MR-notes-only read — withholding verdicts MUST be recorded on the MR itself. The verdict grammar, scope binding, authorization format and hygiene rules are normative in GIT-WORKFLOW-STANDARDS §1.9. **Reviewer exception (#190 AC4, Emma #190 note 132808; normative in §1.9.10):** `--reviewer-exception <reviewer> <hours> <compensating-control>` is the ONE sanctioned, emma-only, time-bounded (1..24h) waiver of a single TRIGGERED reviewer's unavailability — a consent-waiver record, not a gate bypass. It waives reviewer unavailability only: it never converts a stale approval, a missing verdict or an ambiguous note into consent, never overrides a recorded withholding verdict (HOLD/BLOCKED/CHANGES REQUESTED or an undischarged CONDITIONAL), never waives the security reviewer on a security-triggered path, never lowers the two-distinct-approval coverage floor, and never persists past 24h. Fail-closed refusals: non-emma caller (before any request); empty/absent control; absent/non-integer/non-positive/>24h window; named reviewer holding an active withholding verdict at the reviewed SHA; `maya` on a security-triggered path (refuses even if maya already consented — naming maya asserts a security waiver, and there is none); and a head that moves after the exception is recorded (the waiver is bound to the reviewed SHA; the re-read after recording refuses with no PUT and the PUT's `sha` precondition stays the server-atomic guard). At most one reviewer per merge; the named reviewer may not be the merge authority or the MR author. Every accepted waiver is echoed and durably appended to the MR as `[MERGE-RECORD] EXCEPTION reviewer=<name> until=<UTC> control=<text>` inside a fenced block (documentation, never verdict evidence). **Precision:** "not a bare scoped verdict statement" means a note that **contains verdict tokens** but is not in bare-scoped form. A note with **no verdict tokens at all** — no `HOLD`/`BLOCKED`/`CHANGES REQUESTED`/`CONDITIONAL`, no `Verdict:` label, no bare `Verdict` label, and no withheld-phrase prose — creates no record and does **not** displace a prior verdict (`if not records: continue`, `scripts/oelite-gitlab.sh:6692`). Such a note is inert: it neither binds nor clears, and the reviewer's earlier verdict keeps governing. |
| `mr-close <project> <iid> <agent>` | Close MR without merging (e.g. superseded/obsolete) |
| `mr-reopen <project> <iid> <agent>` | Reopen a CLOSED MR at the same head (#276) — sanctioned inverse of `mr-close`; refuses a merged MR, no-op on an already-open MR, records no approval/verdict |
| `identity-audit [--last N] [--identity NAME] [--target SUBSTRING]` | Read-only, value-free view of the durable local identity audit (#254; normative in GIT-WORKFLOW-STANDARDS §1.9.13). Identity-bearing commands append an `attempt` record before their API call (UTC timestamp, subcommand, claimed identity, invoking session id, target) and an `outcome` record after it; log at `$OELITE_IDENTITY_AUDIT` or `$XDG_STATE_HOME/oelite/identity-audit.log`, directory 0700 / file 0600, no token material. Dispatches before the PAT loader (no network). `mr-approve` also refuses when the claimed identity is the MR author (`author_identity_refused`); `mr-comment` stays author-postable. **Target must be a regular file:** a device (`/dev/null`), FIFO, directory or symlink is refused; discarding the record is never silently accepted. |
| `issue-audit <project>` | List issues still open whose linked MRs are merged — used for post-merge audit |
| `oe-scope <agent> [--task-type] [--issue] [--desc]` | Read/update per-worktree .oe-scope file (compaction-resilient context anchor) |
| `sync <worktree-id>` | Rebase worktree on latest `origin/develop` |
| `status` | Show worktree status (ahead/behind `origin/develop`) |

---

## ⚠️ AGENT INVOCATION CONVENTION

When a request **names a role** (Emma, Marcus, Daniel, ...) **and** context matches their responsibility:
- **Auto-spawn that role as subagent** with `YOUR_ROLE` + `YOUR_TASK_TYPE` in prompt
- Human = business owner/approver, not workflow dispatcher
- Escalate to human only for: business decisions, material risk, budget/priority, 2×+ ambiguity

---

## 📚 STANDARDS AUTHORITY

1. `coding-standards/` — global source of truth
2. `<repo>/.ai/standards/*` — repo overrides (extend, never contradict). **Deviation-only convention**: only repos that deviate from OElite patterns maintain a `.ai/` directory. Non-deviating repos must NOT carry one — it duplicates the canon and causes drift.
3. `uranus/arc-agents/standards/` — mirror only (may drift)

**`.ai/` Directory Constraints**:
- **Allowed**: `<repo>/.ai/standards/*.md` — repo-specific coding standard overrides
- **FORBIDDEN**: `<repo>/.ai/issues/`, `<repo>/.ai/tasks/`, `<repo>/.ai/plans/`, or any local issue/task tracking files
- **FORBIDDEN**: Issue tickets, task descriptions, or work-item files in `.ai/` (see `PROHIBITED-PATTERNS.md` §7)
- All issue management MUST go through GitLab server via `issue-create` CLI

---

*End of navigator. Full details in modular files loaded per bootstrap.*
