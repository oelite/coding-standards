# Agent Orchestration — Audit & Design (coding-standards issue #46 / TASK-043)

- **Status:** proposed (Marcus architecture audit + design; implementation requires child issues)
- **Date:** 2026-11-24
- **Author:** marcus.phanes (architecture)
- **Issue:** [#46](https://code.phanes.ltd/oelite/coding-standards/-/issues/46) — Replace arc-agents's prompt-copy model with native IDE primitives
- **Scope:** audit + design only. No implementation in this MR. Read-only on `uranus/arc-agents`; read-only on the existing plugin.

---

## 1. Executive summary

Three systems attempt multi-agent orchestration today, and none of them actually orchestrates:

1. **`uranus/arc-agents` projectOrchestrator** — a Node library whose "autonomous execution" is a 30-second polling loop that calls a mock `triggerAgent` (simulated 90% random success) and whose only real output is **continuation prompt strings** the user must copy/paste between agent sessions. State lives in local `.arc-agents/*.json` files. Not salvageable as an execution path; salvageable as a requirements list.
2. **`coding-standards/agents/`** — a well-structured human model (12 roles + Emma coordinator + packs + skills + handoff format) but its execution mechanism is **prose**: a single agent "voluntarily" spawns the next role and voluntarily formats its handoff. There is no decomposition artifact, no monitoring loop, no durable mission state, and no machine-checkable enforcement. The referenced `agents/ORCHESTRATION-PROTOCOL.md` does not exist in the repo — the normative protocol document is a broken pointer.
3. **`opencode-plugin-oelite`** — enforces the file-write/commit gates (A–E) via `tool.execute.before`, and contains a **completely unwired** dispatch state machine (`supervisor.ts`: 2-attempt cap, escalation, checkpoint reconciliation) that is exactly the kernel issue #46 needs.

OpenCode V2 closes the gap: markdown subagents (`mode: subagent`, per-agent permissions including `subagent` spawn rights), a full plugin API (`ctx.session.create/prompt/wait/switchAgent`, `ctx.agent.transform`, `ctx.session.hook("context")`, `ctx.event.subscribe`, `ctx.storage`, `ctx.command.transform`, `ctx.tool.transform`, `ctx.worktree.transform`), custom commands, and durable keyed session instruction entries. The design below maps every issue AC to a concrete V2 mechanism, scopes honestly what remains advisory, and defines the artifact list for implementation.

**Audit correction (recorded for the record):** issue #46's background names `src/orchestration/projectOrchestrator.ts`. The actual shipped code is `uranus/arc-agents/agents/projectOrchestrator/lib/*.js` (CommonJS, no `src/orchestration/` path in the tree). Same system, different path; findings below cite the real files.

---

## 2. Audit — current state

### 2.1 arc-agents `projectOrchestrator` (read-only inspection)

Files: `uranus/arc-agents/agents/projectOrchestrator/lib/{project-orchestrator,autonomous-executor,state-manager,phase-executor,dependency-manager,quality-gate-manager,batch-execution-manager,error-recovery-manager}.js`, `bin/projector` CLI, `agents/projectOrchestrator/{claude_config.md,gemini_config.md,cursor_config.mdc}` per-IDE prompt configs, and one real-world state artifact at `project-status/orion-project-state.json`.

**What exists (and is real):**

| Component | Reality |
|---|---|
| Agent roster | 10 hardcoded generic agents (`specPlanner`, `dotnetDeveloper`, `angularDeveloper`, `nextJsDeveloper`, `testGenerator`, `codeReviewer`, `docWriter`, `performanceAnalyzer`, `securityAuditor`, `deploymentManager`) — not the OElite 12-role model |
| `analyzeRequirements` | Keyword string-matching on the requirements description (`description.includes('.NET')`) |
| `assignAgentForTask` | Keyword matching on task names (`taskLower.includes('authentication')`) |
| Plan generation | One hardcoded 5-phase plan (specification → architecture → development → testing → deployment) with a fixed task list ("Implement user authentication service", …) regardless of project |
| `triggerAgent` | **Explicitly mock** (`autonomous-executor.js` L233–244): `await delay(1000)` then `Math.random() > 0.1 ? 'completed' : 'failed'` — a simulated 90% success rate. Comment in code: *"This would integrate with the actual AI platform. For now, return mock result."* |
| "Autonomous" loop | `while (isRunning)` every 30 s that re-reads/writes local JSON and marks tasks complete based on the mock coin-flip |
| State | `.arc-agents/project-status.json` + `.arc-agents/agent-tasks/<agent>-tasks.json` — local JSON, no concurrency safety, not durable across machines, invisible to GitLab |
| Continuation prompts | `generateContinuationPrompts()` produces `@specPlanner, create missing specification documents` style strings **returned to the caller for the user to copy/paste**. This is the "prompt-copy model" issue #46 targets. |
| Quality gates | Self-declared booleans written by the same loop that also "completed" the tasks (circular) |
| Error recovery | Retry bookkeeping around the mock; escalates blockers after 24 h in a JSON file nobody reads |

**What is mock:** task execution (everything), quality gates, autonomy. What is real: the phase/gate/attempt/escalation *concept* — and those concepts have already been re-derived better in the plugin's `supervisor.ts` (§2.3).

**No `NFR-006` document exists** in `uranus/arc-agents` (grep across the repo: zero hits). The NFR-006 objectives referenced by issue #46 are preserved only in the issue text; §6 of this document treats them as the issue defines them and flags the missing source as a retirement-time cleanup item.

**Verdict:** retire the repo. Do not extend. The orchestrator cannot be retrofitted to spawn real agents — it has no session concept, no identity model, no worktree model, and its state layer violates the spirit of `PROHIBITED-PATTERNS.md` §7 (task tracking in local files instead of GitLab). Salvage: its NFR objectives (§6) and nothing else.

### 2.2 coding-standards `agents/` model

Present: 12 role files (`agents/roles/*.md`), 10 task packs (`agents/packs/*.md`), skills registry + 20 skills, `core/principles.md` (hard gates incl. Issue-First, merge verification, closure), `workflow/workflow.md` (mandatory handoff format §60–120, handoff chains, failure-escalation protocol with the 2-attempt rule, parallel-review rules), and two orchestration skills: `multi-agent-orchestration/SKILL.md` (383 lines, normative: chains, spawn mechanisms, capability detection) and `emma-continuous-orchestration/SKILL.md` (179 lines).

**Execution mechanism is prose end-to-end:**

- Dispatch: `AGENTS.md` § "Subagent Delegation Rule" — a named role "MUST" be spawned, but nothing verifies a spawn happened, or that the spawn prompt contained the mandatory bootstrap block.
- Handoff: `workflow.md` § "MANDATORY HANDOFF FORMAT" — a reviewer "MUST reject" incomplete handoffs; no machine check.
- Mission state: none. `.oe-scope` is explicitly *"a worktree locator, not the mission record"* (`workflow.md` §110). Multi-issue missions have no ledger; there is no queryable "where is this mission, who is dispatched, how many attempts" state.
- Monitoring: none. If a dispatched subagent dies (crash, compaction, closed terminal), the mission is lost unless a human notices.
- Verification gates: verification commands exist per stack in `principles.md`, but running them and recording evidence is voluntary.

**Concrete defects found:**

1. `AGENTS.md` L347 and `multi-agent-orchestration/SKILL.md` L274 both point to `coding-standards/agents/ORCHESTRATION-PROTOCOL.md` — **the file does not exist** anywhere in the repo. Every agent bootstrap includes the broken reference.
2. Emma's coordinator role (`agents/roles/emma.md`) instructs planning and dispatch but defines no machine-readable plan artifact, so a "decomposition" exists only inside the session transcript (evaporates on compaction/crash).
3. `agents/IMPLEMENTATION_PLAN.md` is a leftover monolith→modular migration plan, now stale, still shipped in the tree.
4. The `multi-agent-orchestration` skill's "Machine-Checkable Gates" section (L274) references an audit checklist that depends on the missing protocol doc.

**Verdict:** the role/pack/skill content is sound and stays. What's missing is exactly what the issue says: durable mission state, a real dispatch executor, monitoring, and gates. This is additive, not a rewrite.

### 2.3 `opencode-plugin-oelite` (read-only inspection)

Present: `index.ts` (99 lines) wires `oelite-guard.sh` into `tool.execute.before` for `edit/write/patch/multiedit/bash`, translating OpenCode payloads into the guard's Claude-Code-shaped stdin. Gates A–E enforced. `supervisor.ts` (119 lines) — a **pure, well-tested state machine** with `TaskStatus` (`planned → worktree_ready → dispatched → running → succeeded/failed/blocked/awaiting_continuation/escalated`), a hard 2-attempt cap, mandatory child-session identity on dispatch, checkpoint reconciliation against a GitLab-recorded task, and fail-closed transitions. `supervisor.test.ts` covers it.

**Gaps:** `supervisor.ts` is imported by nothing. There is no persistence (storage), no session creation, no event subscription, no commands, no agent/permission registration. The plugin enforces "where files may be written" but not "how work is dispatched and verified."

**Verdict:** the plugin is the right vehicle for issue #46's runtime layer; `supervisor.ts` is the dispatch kernel that was built for this issue and left unwired.

---

## 3. Target-state design — AC → mechanism mapping

Primitives referenced (verified against current OpenCode V2 docs, `/docs/build/plugins`, `/docs/build/plugins/server`, `/docs/agents`): markdown subagents in `.opencode/agents/<name>.md` with `mode: subagent`, `permissions` (incl. `action: subagent` rules), `description`, `steps`, `model`; plugin context `ctx.session.{create,prompt,wait,get,update,switchAgent,interrupt,instructions.entry}`; `ctx.agent.transform`; `ctx.session.hook("context"|"prompt")`; `ctx.event.subscribe`; `ctx.storage.{get,set,scan}`; `ctx.command.transform`; `ctx.tool.transform`; `ctx.worktree.transform`; `ctx.permission.assert`.

### 3.1 AC1 — Emma decomposes into a plan and spawns role subagents (no user-written prompts)

**Mechanism: `oe:mission` command + native subagents.**

- A plugin-registered command (`ctx.command.transform`, name `oe:mission`) starts a mission in the current session: it prompts Emma (the primary) to produce a **Mission Plan** — a structured artifact with one row per delegated task: `taskKey, role, taskType, issueIID, worktreePath, objective, verification` — matching the `SupervisorTask` shape already defined in `supervisor.ts`.
- The plugin validates the plan (role must exist in the generated roster, issue must exist via `oelite-gitlab.sh issue-show`, worktree must exist via `worktree-list`), then persists the plan to the GitLab mission ledger (AC3) and `ctx.storage` (`mission/<id>/plan`, `mission/<id>/tasks/*`).
- Dispatch: the plugin creates one background child session per task — `ctx.session.create` + `ctx.session.switchAgent(<role>)` + `ctx.session.prompt(<bootstrap prompt>)` — or equivalently lets Emma's primary session launch the role via the native `subagent` tool when the role markdown agents exist. The spawn prompt is **generated**: the mandatory bootstrap block (role, task-type, worktree, issue, scope, forbidden paths) is assembled by the plugin from the plan row + `.oe-scope` + issue text, so neither Emma nor the user writes prompts by hand. Parallel tasks = concurrent child sessions; the plugin caps concurrency (default 5, echoing the arc-agents lesson) via storage counters.
- Emma's role markdown (`agents/roles/emma.md` → generated `emma` subagent/primary) keeps her as coordinator: her plan output is consumed by the command, her retries are attempt-counted, and her merge-verification duty is intercepted by the gate (AC4).

**What this replaces:** the arc-agents `generateContinuationPrompts()` copy/paste flow, and the `AGENTS.md` "single-agent session voluntarily spawns" prose path.

### 3.2 AC2 — 12 role agents discoverable as native subagents, generated from one source of truth

**Mechanism: generator script + committed generated directories.**

- `coding-standards/scripts/generate-role-agents.*` reads `agents/roles/*.md` + `agents/packs/*.md` + `agents/skills/SKILLS.md` and emits:
  - `.opencode/agents/<role>.md` — frontmatter `description` (from role Mission), `mode: subagent`, `permissions` (implementer roles: `edit/bash` allowed inside `.worktrees/**` only; reviewers: deny `edit`; coordinators: allow `subagent`), `model`, `steps` guardrail; body = distilled role system prompt (role delta + pack essentials + bootstrap contract).
  - `.claude/agents/<role>.md` — same content in Claude Code's agent format.
- Single source of truth stays `agents/roles/*.md`; generated directories are committed with a `<!-- generated from agents/roles/<role>.md — do not edit -->` banner, and CI (or a pre-commit check) verifies regeneration is a no-op (drift gate).
- Rollout per repo rides the existing pattern: `install-ide-guards.sh --apply` gains a step that copies/links the generated agent files into each scoped repo (`.claude/` and `.opencode/` writes are auto-allowed by the guard, so this needs no bypass).

### 3.3 AC3 — mission state retrievable from GitLab, not local files

**Mechanism: `mission-*` subcommands in `oelite-gitlab.sh` + mission-issue ledger.**

- A mission is a GitLab issue labeled `mission::MM-NNN` whose description embeds the mission plan; the **ledger is the issue's comment thread**, with each transition recorded as a machine-readable fenced JSON block:
  ```json
  {"event":"task_dispatched","mission":"MM-004","taskKey":"backend-impl","role":"daniel","issue":57,"worktree":"daniel-57","attempt":1,"child":"ses_x","at":"2026-11-24T13:02:11Z"}
  ```
- New wrapper subcommands (all PAT-via-Keychain, no raw curl): `mission-create <project> <agent> "<title>" "<plan>"`, `mission-transition <project> <mission> <agent> <json-event>`, `mission-show <project> <mission>` (prints state machine view assembled from the ledger), `mission-list <project>`, `mission-escalate <project> <mission> <agent> "<reason>"`.
- `supervisor.ts`'s `reconcileCheckpoint` gains its backing store: before resuming after an interruption, the plugin reads the ledger via `mission-show` and reconciles (`markInterrupted` → observed state).
- Local runtime caches (`ctx.storage`) are disposable; GitLab is authoritative. This keeps `PROHIBITED-PATTERNS.md` §7 intact — no `.ai/` task files, and it retires the `.arc-agents/` JSON-state anti-pattern.

### 3.4 AC4 — verification gates run automatically on handoff; ledger records the transition

**Mechanism: verification runner + plugin interception.**

- `coding-standards/scripts/hooks/verification-runner.sh <taskType> <worktree>` executes the stack-appropriate gates from `principles.md` § "Verification Commands" (build, tests, health) plus the workflow gates: `mr-status` for merge readiness, `issue-audit` for closure eligibility. Output is an evidence block (exit codes + counts), never "should pass".
- On a child session going idle, the plugin consumes the child's report (`ctx.event.subscribe` session events; child report surfaces to the parent), parses the handoff, runs the verification runner against the child's worktree, and only then records `task_succeeded` to the ledger via `mission-transition`. A failed gate → `markClassifiedFailure` (attempt accounting), retry or escalate per AC5.
- Machine-checkable handoff enforcement (new, honest scope): the plugin's `tool.execute.before` gains two interceptions — (a) `issue-status … closed` is blocked unless the same task's ledger shows a verified `mr-status: merged` for the linked MR; (b) `mr-merge` is blocked without `--expect-sha` matching the reviewed SHA already recorded in the ledger. These convert two of the biggest prose gates (merge verification, closure enforcement) into hard failures.
- Ledger transition recording is performed by the plugin (not by the trusting agent), so "I recorded my own handoff" disappears.

### 3.5 AC5 — two consecutive failures on the same task pause the mission and escalate to a human

**Mechanism: wire `supervisor.ts` as the plugin's dispatch brain.**

- `recordDispatch` already caps attempts at 2 and returns `ESCALATED`. Wiring: on escalation the plugin (a) stops issuing further dispatches for that mission (concurrency counter stays pinned), (b) writes `mission_escalated` to the GitLab ledger via `mission-escalate`, (c) posts a synthetic message into the parent session (`ctx.session.synthetic`) stating the exact stop reason, failed task key, and the human decision required. No silent retry loops — this is enforced in code, not prose.

### 3.6 Supporting design points

- **Compaction resilience:** plugin holds durable keyed session context via `ctx.session.instructions.entry.put({sessionID, key: "oe-mission", value: <ledger digest>})` — the mission state survives compaction inside the session, and `ctx.session.hook("context")` injects the role's bootstrap contract as system text on every model call of role sessions (belt-and-braces with the spawn prompt).
- **Worktrees:** dispatch uses the existing `worktree-create` flow (issue-keyed, owner DNA). A `ctx.worktree.transform` strategy registration is optional later (Phase 4+) to expose `oelite` worktrees natively to OpenCode's worktree UI; it is **not** required for the mission flow, which shells out to the wrapper for identity, sync, and cleanup guarantees the plugin cannot replicate.
- **Permissions model:** implementer subagents get `edit`/`shell` allowed only for their own worktree path (`resource: ".worktrees/<role>-<iid>/**"`), reviewers get `edit: deny`, Emma gets `subagent: allow` for the 12 roles only. This is enforced by the platform, replacing the current "hope the agent reads AGENTS.md" model.

---

## 4. Enforcement honesty — what is machine-enforced vs advisory

| Gate | After this design | Mechanism |
|---|---|---|
| File-write scope (root/worktree/protected-branch) | **Enforced** (already today) | guard hooks A–E |
| Commit location + branch + identity | **Enforced** (already today) | pre-commit hook + owner DNA |
| Subagent spawned with correct role/issue/worktree | **Enforced** | plugin constructs the spawn prompt; child identity required by `recordDispatch`; role markdown agents restrict tool scope |
| Dispatch attempt cap (2) + escalation pause | **Enforced** | wired `supervisor.ts` |
| Mission state authority | **Enforced** | GitLab ledger via wrapper; local stores disposable |
| Issue closure requires verified merge | **Enforced** | `tool.execute.before` interception of `issue-status closed` |
| MR merge requires reviewed SHA | **Enforced** | interception of `mr-merge` without `--expect-sha` |
| Verification (build/test/health/mr-status) ran with evidence | **Enforced** | verification-runner gate before `task_succeeded` |
| Handoff-format completeness (workflow.md fields) | **Advisory** — reviewer + Grace/Felix gate | No structural parse of free-text handoffs; mitigations: plugin asks for evidence blocks, reviewer contract, ledger shows evidence presence flag |
| Emma plan quality (decomposition correctness) | **Advisory** — Marcus/arch review | Plans are artifacts and reviewable, but "is this the right split" is judgment |
| Bootstrap-block compliance inside the child (agent actually loads listed files) | **Advisory** | Prompt injection is enforced at spawn; whether the child reads the files is model behavior. Partial mitigation: `instructions.entry` re-injects the digest each step |
| Documentation gates (Isabella two-phase) | **Advisory** | Remains workflow/policy, exercised by Emma's retrospective review |

Honest statement for the issue: after implementation, **everything that is a state transition or a CLI-observable fact becomes enforced**; everything that is judgment (plan quality, handoff prose quality, docs accuracy) remains advisory with stronger scaffolding. Nothing in OpenCode V2 today can structurally validate free-text handoff sections — that is a residual limitation, documented as such.

---

## 5. Implementation path — phased rollout

Each phase is one child issue (issue #46's authorization clause covers child creation). No phase requires runtime services or changes to per-repo guard hooks.

| Phase | Deliverable | Enforceability gained | Depends on |
|---|---|---|---|
| **P0 — Protocol doc** | Write the missing `agents/ORCHESTRATION-PROTOCOL.md` (machine-checkable dispatch + handoff contract, superseding the prose sections it replaces by reference); delete stale `agents/IMPLEMENTATION_PLAN.md` | Fixes broken normative pointer; prerequisite for review gates | — |
| **P1 — Role agent generation** | `scripts/generate-role-agents.*` + generated `.opencode/agents/*.md` and `.claude/agents/*.md` committed in coding-standards; `install-ide-guards.sh --apply` rollout step; drift no-op check | Native subagent roster exists in every scoped repo | P0 |
| **P2 — Mission ledger CLI** | `oelite-gitlab.sh mission-{create,transition,show,list,escalate}`; ledger JSON schema documented in the protocol doc; `PROHIBITED-PATTERNS.md` §7 note extended to explicitly prohibit local mission files (e.g. `.arc-agents/`, `.oe-mission*`) | Durable, GitLab-authoritative mission state | P0 |
| **P3 — Plugin wiring** | Extend `opencode-plugin-oelite`: import and persist `supervisor.ts` via `ctx.storage`; register `oe:mission` command; dispatch via `ctx.session.create/switchAgent/prompt/wait`; monitor via `ctx.event.subscribe`; escalation via `ctx.session.synthetic` + `mission-escalate`; inject bootstrap via `ctx.session.hook("context")` and `instructions.entry` | Dispatch, monitoring, 2-attempt escalation become code | P1, P2 |
| **P4 — Verification gates** | `verification-runner.sh`; interception hooks for `issue-status closed` / `mr-merge`; ledger auto-transitions on gate pass/fail | Handoff verification gates machine-enforced | P3 |
| **P5 — arc-agents retire-and-salvage** | Archive `uranus/arc-agents`: mark Deprecated in `REPOS.md` + root `AGENTS.md`; remove from ACTIVE REPOS; note the standards mirror (`arc-agents/standards/`) retirement path; record that NFR-006 exists only in issue #46 (no source doc to migrate); salvage receipt = this document + `supervisor.ts` | Ends dual-maintenance of a dead orchestrator and its standards mirror | P1–P4 (so nothing depends on it) |
| **P6 — Pilot + hardening** | Run one real mission end-to-end (e.g. a backend feature) across Emma→Daniel→Grace→Olivia; capture measured gaps; file follow-ups | Validated flow, honest delta list | P4 |

Sequencing rationale: P0–P2 are pure coding-standards artifacts (no plugin dependency), so value lands even if plugin work slips; P3 is the largest risk item and is deliberately isolated; P5 waits until nothing references the old path.

---

## 6. NFR-006 conversion notes

NFR-006 is not present as a document in `uranus/arc-agents`; the objectives below are taken from issue #46's background/AC and the orchestrator's stated goals (README "Key Features"). Conversion = the modern primitive that satisfies the objective, replacing the failed arc-agents mechanism.

| NFR objective (arc-agents intent) | arc-agents approach (failed) | V2 conversion | Status after design |
|---|---|---|---|
| Eliminate user-written "custom prompts" / continuation-prompt copy-paste | `generateContinuationPrompts()` emits `@agent, do X` strings for manual relay | Plugin-generated spawn prompts from the mission plan; `oe:mission` command; role bootstrap assembled from `.oe-scope` + issue | Achievable; prompt authorship moves to code |
| True subagent spawning inside the IDE | `triggerAgent` mock (90% random success, 1 s delay) | Native `subagent` tool over generated `mode: subagent` role agents; or plugin `ctx.session.create` + `switchAgent` + `prompt` | Achievable; platform-enforced child sessions |
| Autonomous multi-agent parallel execution | 30 s `while` loop mutating JSON | Event-driven `ctx.event.subscribe` + concurrent background child sessions; plugin-enforced concurrency cap | Achievable; "autonomy" scoped to the plan, not an infinite loop |
| Durable mission state across agents/sessions | `.arc-agents/*.json` local files | GitLab mission ledger (issue + JSON comment blocks) authoritative; `ctx.storage` runtime; `instructions.entry` for compaction resilience | Achievable; aligns with §7 prohibition |
| Error recovery with bounded retries | `error-recovery-manager` around a mock; 24 h JSON-file escalation | Wired `supervisor.ts`: 2-attempt cap → `ESCALATED` → pause + human prompt (AC5) | Achievable; escalation is code, not bookkeeping |
| Automated quality gates | Self-reported booleans written by the completing loop | `verification-runner.sh` executes real build/test/mr-status; evidence recorded in ledger and MR (AC4) | Achievable; evidence replaces self-report |
| Real-time progress monitoring | `createProgressReport()` on JSON | Ledger-derived `mission-show` state machine view; parent session receives child reports via events | Achievable; state queryable from GitLab by any agent or human |

Retirement note: nothing in NFR-006 requires a new framework; every objective converts to an existing V2 primitive + the wrapper. This confirms issue #46's out-of-scope line ("no new general-purpose agent framework").

---

## 7. Artifact list (to create — NOT implemented in this MR)

### coding-standards repo

| Artifact | Type | Purpose |
|---|---|---|
| `agents/ORCHESTRATION-PROTOCOL.md` | doc | The missing normative protocol; defines mission plan schema, ledger event schema, dispatch contract, gate list |
| `scripts/generate-role-agents.ts` (or `.sh`) | script | Role markdown → `.opencode/agents/*.md` + `.claude/agents/*.md` generator with drift check |
| `.opencode/agents/{emma,daniel,sophia,jonathan,olivia,ethan,maya,victor,grace,felix,isabella,marcus}.md` | generated | Native subagent roster (committed, banner-marked) |
| `.claude/agents/*.md` | generated | Claude Code equivalents |
| `scripts/oelite-gitlab.sh` extensions | script | `mission-create`, `mission-transition`, `mission-show`, `mission-list`, `mission-escalate` subcommands (Keychain PAT path only) |
| `scripts/hooks/verification-runner.sh` | script | Per-stack build/test/health + `mr-status`/`issue-audit` evidence gate |
| `agents/roles/emma.md` update | doc | Emma's plan artifact format (Mission Plan schema) + dispatch-with-bootstrap flow reference |
| `5_git_workflow_standards/PROHIBITED-PATTERNS.md` §7 extension | doc | Explicitly prohibit local mission-state files (`.arc-agents/`, ad-hoc `.oe-mission*`) |
| `AGENTS.md` update | doc | Replace prose-only delegation rule pointer with protocol doc reference after P3 |
| `REPOS.md` + root `AGENTS.md` | doc | arc-agents → Deprecated (P5) |

### `opencode-plugin-oelite` package

| Surface | API | Change |
|---|---|---|
| Mission command | `ctx.command.transform` | `oe:mission` — plan intake, validation, ledger write |
| Dispatch executor | `ctx.session.create`, `ctx.session.switchAgent`, `ctx.session.prompt`, `ctx.session.wait` | Child session per task with generated bootstrap prompt; child identity captured into `SupervisorTask` |
| Dispatch state | `supervisor.ts` (existing, wire-in) + `ctx.storage` keys `mission/<id>/tasks/<taskKey>` | Attempt accounting, escalation, checkpoint reconciliation |
| Monitoring | `ctx.event.subscribe` (session lifecycle events) | Detect child idle/failure; trigger verification + ledger transitions |
| Context injection | `ctx.session.hook("context")`, `ctx.session.instructions.entry.put` | Role bootstrap contract + mission digest on every model call |
| Gate interceptions | `tool.execute.before` (existing hook point) | Block `issue-status … closed` without verified merged MR; block `mr-merge` without `--expect-sha` |
| Mission tooling (optional) | `ctx.tool.transform` (`oe` namespace) | `oe_mission_status` etc. so any agent can query mission state without shelling out |
| Worktree strategy (optional, P6+) | `ctx.worktree.transform` | Expose oelite issue-keyed worktrees natively; not required for mission flow |

Explicitly out of scope for implementation here: no changes to `uranus/arc-agents` (retire only), no changes to per-repo guard hooks, no new agent framework, no runtime services.

---

## 8. Risks and open questions

1. **Handoff prose validation** remains advisory (§4). If OElite later wants it machine-checked, the ledger can carry an evidence-presence flag parsed from the child report, but full field-level validation needs a structured handoff format (schema'd, not free markdown) — recommended as a P6 follow-up, not a blocker.
2. **Mission ledger growth:** long missions could accumulate many comment blocks; `mission-show` must read only the most recent state per task key. Acceptable for expected mission sizes; revisit if missions exceed ~100 transitions.
3. **Parallel writes to the ledger** from concurrent child sessions: transitions are append-only comments; the plugin serializes transitions through a single supervisor, so no GitLab-side conflicts are expected — verify during the P6 pilot.
4. **Claude Code parity:** `.claude/agents/*.md` gives role discovery, but Claude Code has no plugin API — gates enforced by the OpenCode plugin (AC4/AC5 interceptions) degrade to Claude Code hooks (`PreToolUse` via `oelite-guard.sh`) for the file/commit gates only; mission dispatch in Claude Code remains the structured-handoff fallback documented in the protocol.
5. **PAT scope:** `mission-*` subcommands run under the acting agent's PAT; escalation writes under Emma's PAT by convention. Confirmed feasible with existing Keychain infrastructure; no new secrets.
6. **Concurrent-mission contention on the same repo** (two missions, same worktree prefix): worktree-create already issues keyed worktrees; ledger keys include mission ID — no conflict, but the protocol doc should state one worktree per task per mission.

---

## 9. Decision record

**Decision:** Implement issue #46 as an OpenCode V2-native orchestration layer (generated role subagents + plugin-dispatched missions + GitLab mission ledger + wired supervisor state machine) and retire `uranus/arc-agents`; do not build a new orchestration framework or extend the arc-agents codebase.

**Because:** every NFR-006 objective maps to an existing V2 primitive or the existing wrapper (§6); the plugin already contains the correct dispatch kernel unwired (§2.3); the arc-agents executor is unfixable mock code whose only deliverable was the prompt-copy model the issue exists to remove (§2.1).

**Reversibility:** cheap-to-moderate. P0–P2 are additive docs/scripts/CLI; P3 plugin changes are contained in one package; P5 retirement is a repo deprecation. If V2 primitives shift, the ledger and protocol doc remain valid and the plugin is the single adaptation point.

**Follow-ups (owners to be assigned in child issues):**
- P0 protocol doc — Marcus
- P1 generator — Daniel (script) with Marcus review
- P2 mission CLI — Daniel (script) with Emma ledger-schema sign-off
- P3 plugin wiring — Daniel/Emma pair, Marcus review, Maya review of the gate interceptions (permission surface changes)
- P4 verification gates — Daniel + Olivia (evidence format)
- P5 retirement — Ethan (repo archival) + Isabella (REPOS.md / mirror notes)
- P6 pilot — Emma (mission run), Marcus (verdict)
