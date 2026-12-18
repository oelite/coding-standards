# Git Workflow & Collaboration Standards

## Overview

This document defines the git workflow, worktree protocol, human+AI collaboration rules, and GitLab integration for the OElite platform. These standards apply to **ALL repositories** in the OElite monorepo without exception.

The OElite team consists of 12 members (10 AI agents + human developers) who work in parallel on the same codebase. Parallel development requires strict isolation, clear ownership boundaries, and consistent merge practices to prevent conflicts and maintain code quality.

### Key Principles

- **`develop` is the single source of truth.** `worktree-sync` refreshes `origin/develop` and fast-forwards local `develop` only when it is not checked out and the update is a safe fast-forward. Checked-out, dirty, or divergent local checkouts are preserved. Agents sync before starting work and after MR merges.
- **Worktree isolation.** AI agents work in isolated git worktrees, never in the main working directory.
- **MR-Centric Model.** All code enters `develop` through GitLab Merge Requests. Agents push their feature branch, create an MR, and the MR is reviewed and merged via GitLab. No local merges — GitLab is the integration point.
- **Review before merge.** Code review is a gate, not an afterthought. No code enters `develop` without required approvals. GitLab enforces this natively.
- **Auto-merge on approval.** When an MR is approved and the CI pipeline succeeds, GitLab auto-merges and auto-deletes the feature branch. This eliminates manual merge steps.
- **Environment promotion chain.** Deployments always follow `develop → uat → main` via promotion MRs. Code reaches Production only after it has been deployed to and validated in UAT. No direct pushes or bypass MRs to `uat` or `main`.
- **Parallel by design.** Directory-level ownership and worktree isolation let multiple agents work simultaneously without stepping on each other. GitLab handles concurrent MRs natively.

---

## 1.5 Mandatory Pre-Task Sync (Hard Gate)

**This is a non-negotiable gate. No work begins until this step is completed.**

Before ANY task begins — including research, exploration, planning, or code review — `origin/develop` MUST be refreshed from remote. Local `develop` is advanced only when not checked out anywhere and a fast-forward is safe; checked-out or divergent refs are preserved. Run the wrapper from inside the target repository. Its helper, environment, and resource paths are resolved relative to the wrapper, while repository operations use the current Git checkout, so invocation works from the repository checkout or an issue worktree regardless of caller CWD:

```bash
# From the repository checkout
scripts/oelite-gitlab.sh worktree-sync

# From an issue worktree
scripts/oelite-gitlab.sh worktree-sync
```

### Why This Exists

When agents push feature branches and create MRs, they need to branch from the latest approved code. Without this hard gate:

- Agents branch from outdated code, increasing merge conflicts
- MRs target an outdated `develop`, requiring rebases later
- The workflow becomes less efficient due to unnecessary conflict resolution

### Enforcement

| Scenario | Action |
|----------|--------|
| Starting a new task session | `coding-standards/scripts/oelite-gitlab worktree-sync` — safe sync, never checks out develop; worktrees branch from the refreshed `origin/develop` |
| Switching between tasks | Re-sync before creating a new worktree |
| Emma doing planning | Refresh `origin/develop` before creating tasks or assigning issues |
| Human developer working | Already on `develop` — pull before any commit: `git checkout develop && git pull origin develop` |

**Failure to sync before starting work means the agent branches from stale `develop`, increasing merge conflicts and rebases required.**

### 1.5.1 Tool-chain freshness visibility (#263)

A wrapper invoked from a stale checkout has an **unknown** contract: its flags, error handling, and whether a verb reports success while doing nothing are properties of a program nobody is looking at. Reports filed against stale code are filed against ghosts. To make the revision loud without making tool behaviour change mid-session (a blind auto-pull is its own hazard):

- **Every non-`help` wrapper invocation prints one line** to stderr:
  `TOOLCHAIN: <short-sha> on <branch> (<N> behind origin/develop)` — `(current)` when `N=0`, and `could not verify origin/develop ref; run worktree-sync` when the ref is not locally known. It uses only locally-fetched refs (no network fetch per invocation) and is **best-effort, never fatal** — a stale tool is sometimes the only one available, but it is never silent. Suppress with `OELITE_TOOLCHAIN_QUIET=1` for scripted callers that capture stderr.
- **When behind, a loud `[WARN] #263` advisory follows**, naming the commit distance and telling the caller to `worktree-sync`.
- **The bootstrap block carries a `TOOLCHAIN:` line** so every transcript records the revision it reasoned with.
- **The IDE guard never blocks the `git fetch`/fast-forward that keeps the tool current** — being unable to update the tool because the tool's own guard is stale is a deadlock. `fetch` is deliberately absent from the guard's mutation-verb list; `worktree-sync` performs the real fetch.

---

## 1.6 Post-Merge Sync (After MR Merged)

After an MR is merged into `develop` (via GitLab), refresh `origin/develop` before starting new work. As in §1.5, checked-out or divergent local `develop` is preserved:

```bash
# After your MR is merged (or any MR is merged)
coding-standards/scripts/oelite-gitlab worktree-sync
```

### Sync Responsibilities

| Role | Responsibility |
|------|---------------|
| **Any agent** | MUST refresh `origin/develop` after their MR is merged and before starting a new task; local `develop` may remain pinned |
| **Emma** (Product Coordinator) | MUST refresh `origin/develop` before starting any planning session or creating tasks; local `develop` may remain pinned |
| **Human developers** | MUST sync `develop` before any commit or push (`git checkout develop && git pull origin develop`) |

### Stale `develop` Detection

Use `scripts/oelite-gitlab.sh status` to check worktree status:

```
AGENT     OWNER      BRANCH                           AHEAD    BEHIND   LAST COMMIT  STATUS
daniel    daniel     feature/US-001-auth-token-refresh   3        2        2026-06-20   active
```

The `BEHIND` column shows how many commits the worktree's branch is behind `origin/develop`. If `BEHIND > 0`, the agent should rebase:

```bash
scripts/oelite-gitlab.sh sync <agent>
```

---

## 1.7 Issue-First (Hard Gate — No Work Without an Issue)

**This is a non-negotiable gate. No work begins until a GitLab issue ticket exists with full task elaboration.**

Before ANY work — including exploration, planning, code review, or worktree creation — a GitLab issue MUST exist in the target project and meet the **Definition of Ready** (see `TASK-TEMPLATES.md` §1 for the full checklist). In summary, the issue must have:

- Title with issue reference (US-XXX, BUG-XXX, TASK-XXX)
- Acceptance criteria in GIVEN/WHEN/THEN format
- Owner assigned
- Priority labeled
- Dependencies identified (not blocking)

Issue creation MUST follow the templates in `ISSUE-MR-TEMPLATES.md` (Feature, Bug, or Task template as appropriate).

### Why This Exists

Without issue-first enforcement:
- Work happens without traceability — no way to track what was done or why
- MRs are submitted with no linked issue, making review and closure haphazard
- Issues are left open after MRs merge because nobody owns the closure step
- Sprint planning has no visibility into in-flight work

### Enforcement

| Scenario | Action |
|----------|--------|
| Agent asked to start a task with no issue | STOP. Ask Emma to create the issue via `issue-create` using `ISSUE-MR-TEMPLATES.md` |
| Issue exists but doesn't meet Definition of Ready | STOP. Ask Emma to elaborate before proceeding |
| MR submitted with no `Refs #<issue>` reference | Reviewer MUST reject and request issue linkage |
| Issue created but not yet assigned | Do not start work — wait for Emma to assign via `issue-assign` |

```bash
# Verify the issue exists before starting work
scripts/oelite-gitlab.sh issues <project>
```

**Only after the issue is verified (exists, meets Definition of Ready) may the agent proceed to sync, worktree creation, and implementation.**

---

## 1.8 Mandatory Worktree Cleanup (Hard Gate)

**This is a non-negotiable hygiene gate.** After an MR is merged or closed, remove an eligible clean checkout in the same session. Local branch deletion is separate and requires the SHA-bound procedure below; closed status is not evidence for branch deletion. Dirty worktrees and unverifiable evidence must be retained.

**Machine enforcement (A1/A2):** `worktree-create` hard-blocks on stale merged/closed worktrees. Immediate `mr-merge` requires the full caller-reviewed source SHA and sends it in the preservation-only PUT as GitLab's atomic precondition. It is Emma-only (#138): any non-emma agent identity is rejected client-side before any request, with no bypass flag, because GitLab cannot distinguish maintainer PATs at the merge endpoint (!1297 incident). A definitively FAILED head pipeline merges only with the explicit `--i-understand-failed-pipeline` override; running, pending, canceled, and unknown states refuse even with the flag, and the exact-head SHA plus independent-approval checks stay enforced under the override. There is no fallback, retry, auto-merge, source deletion, or local cleanup. The CLI rejects `--delete-source-branch` before any MR API call; startup can call `/user` on a cold or incomplete cache.

### Why This Exists

Without an enforced cleanup gate:

- **Local disk fills up** with duplicate working copies of the repo. A 5 GB monorepo × N stale worktrees per agent × 12 agents = silent disk exhaustion.
- **`worktree-list` output is unreliable** — agents cannot see at a glance which worktrees are in-flight vs. abandoned. Orphans (e.g., `prunable gitdir file points to non-existent location`) appear alongside active work and confuse the status report.
- **Stale local feature branches accumulate** and leak to `origin` if the `remove_source_branch` flag was missed at MR creation. Remote branch count grows unboundedly.
- **Reviewer chain breaks**: A reviewer picking up a stale worktree cannot tell which MR it belonged to and may run tests against already-merged code.

### Required Sequence After Merge Verification

The merge verification step (see §8.2.1) MUST be followed immediately by cleanup, in the same session:

```bash
# 1. Verify merge (existing — §8.2.1)
scripts/oelite-gitlab.sh mr-status <project> <mr-iid>
# For deletion, must show merged, not closed. Use the original reviewed SHA.

# 2. From another checkout, clean up one worktree and optionally its local branch.
scripts/oelite-gitlab.sh worktree-cleanup <worktree-id> --delete-branch --mr <mr-iid> --expect-sha <reviewed-sha>
# For checkout-only hygiene (including closed MRs), omit all three options.

# 3. Sync local develop for next task (existing — §1.6)
scripts/oelite-gitlab.sh worktree-sync

# 4. THEN start the next task
scripts/oelite-gitlab.sh worktree-create <agent> <branch> --issue <iid>
```

### Cleanup Responsibilities

| Role | Responsibility |
|------|---------------|
| **Any agent** | MUST run cleanup in the same session as `mr-status` confirms merge (use the SHA-bound form for local branch deletion), before starting the next task |
| **Reviewer** | MUST include "Worktree cleaned up" in the MR approval comment (see `ISSUE-MR-TEMPLATES.md` Post-Approval Actions) |
| **Emma** | MUST run `worktree-cleanup --all` periodically across active repos to sweep any leftovers |
| **Isabella** | MUST run `worktree-check-stale` during post-merge issue audit and escalate to Emma if orphans found |

### What `worktree-cleanup` Does

`worktree-cleanup <worktree-id>` and `--all` may remove clean checkouts after a source-MR lookup reports merged, closed, or not found. They preserve all branches and prune orphan registrations. An agent-only selector (for example `daniel`) is refused whenever it matches more than one worktree — target one exact worktree ID per invocation; `--all` is the only bulk mode. A targeted invocation that removes nothing exits non-zero (fail closed). No cleanup mode force-removes dirty worktrees. If deletion is intended, run the explicit deletion command before removing the checkout alone.

`--delete-branch` independently reads the named same-project MR, requiring merged state, the matching source branch and reviewed SHA, and the same local branch tip. It scans the project open-MR inventory visible to its PAT across all pages, refusing open source or target dependencies and incomplete evidence. This is not a cross-project inventory or an atomic snapshot; coordinate cleanup with other writers and retain the branch when visibility or concurrency is in doubt. Only the local branch is deleted, with an expected-tip check after checkout removal. No wrapper remote deletion is supported.

### Failure to Comply

| Scenario | Consequence |
|----------|-------------|
| Agent leaves worktree after merge, picks up new task | Reviewer MUST reject the next MR's handoff with: "Worktree from prior task not cleaned up. Run `worktree-cleanup <worktree-id>` first." |
| Reviewer approves MR without confirming cleanup | Audit finding; escalates to Emma for coaching |
| Multiple `prunable` orphans accumulate in a repo | `worktree-cleanup --all` is mandatory; one-time migration per repo |
| Deleting a branch with closed status, a stale tip, or open/ambiguous dependency evidence | Retain the worktree and branch; escalate to the MR owner |

---

## 1.9 Merge Authorization & Verdicts (Hard Gate — #173/#174)

SHA binding (#166) and the exact-head approval check (#165) prove **identity**; they do not prove **consent**. The verdict gate (`mr_merge_verdict_gate` in `scripts/oelite-gitlab.sh`, introduced by #173, normative contract here) closes that gap: immediately before the preservation-only merge PUT it fetches the MR's non-system notes and classifies the **latest verdict statement per reviewing agent**, refusing the merge while any roster reviewer's latest verdict withholds consent at the reviewed SHA. Consent must be **present**, not merely uncontradicted: a reviewed head carrying no recognised clearing verdict from the roster refuses as `verdict_absent` (§1.9.5, #209).

**Enforcement status (rollout note).** The gate first shipped opt-in (`--verdict-gate`, MR !208). Governance acceptance on #173 (Emma) conditioned promotion to enforced on making evaluation unconditional — Marcus's blocker 125836 — and on this written standard. The successor MR !211 merged the mandatory gate: **evaluation is unconditional on the governed merge path; `--verdict-gate` is accepted solely as a compatibility no-op and omission of the flag can never bypass the gate.** There is no opt-in and no opt-out. Two rollout residuals remain: the notes read and the merge PUT are not atomic (a verdict recorded in that window is invisible to the read), so **manual consent verification remains in force during rollout** (Emma's pre-PUT authorization note pattern); and the limitations in §1.9.7 are open follow-ups.

`oelite/coding-standards` enforces `only_allow_merge_if_pipeline_succeeds=on` server-side (aligned with `oelite/uranus/origin-auth`, `#234`): merges require a green head pipeline, and the sole override is the authorized infrastructure-only path: temporarily set `only_allow_merge_if_pipeline_succeeds=off` (Emma-only, via `cmd_pipeline_must_succeed`), merge with `mr-merge --expect-sha <sha> --i-understand-failed-pipeline` (status-axis-only, exact-head SHA + approvals + §1.9 verdict gate still in force), then restore the gate to `on`.

### 1.9.1 The verdict grammar (exact shapes)

Detection is anchored, not prose NLP. A verdict is stated ONLY by one of these forms (case-insensitive; leading markdown decoration — headings, blockquotes, list markers, bold — is stripped before classification):

| Intent | Accepted forms |
|--------|----------------|
| Withhold | `## HOLD: <reason>` · `HOLD: <reason>` · `Verdict: HOLD` · `BLOCKED: <reason>` · `CHANGES REQUESTED: <reason>` · `### Verdict` heading followed by the statement line · a prose line containing "approval withheld" / "no approval" / "not approved" / "without approval" (classified as HOLD on any line that does not itself begin with a verdict token — EXCEPT in a note written by the MR's own author, whose withheld-phrase prose is status reporting, not consent; see §1.9.5) |
| Conditional withhold | `## CONDITIONAL: <condition A>; <condition B>` — the trailing text after the colon IS the condition list (semicolon-separated); it is parsed and an authorization must discharge every condition |
| Clear | `## PASS` · `PASS` · `Verdict: APPROVED` · `Verdict: APPROVE` · `Verdict: CLEARED` · `Verdict: RELEASED` — a clearing token clears ONLY as a bare, unquoted, unconditional statement, optionally followed by the scope clause of §1.9.2 (`PASS at <sha>`). Nothing else may follow the scope clause on a clear — not even a period; colon text after a scope clause is CONDITIONAL-only, where it parses as the condition list (§1.9.4) |

Rules that make a clearing statement non-clearing (it withholds or refuses instead — fail closed):

- Any qualifier: `PASS pending checks`, `Verdict: PASS: pending checks`, `PASS because ...` → `verdict_ambiguous`.
- Any trailing text at all on a clear, **including a bare period** (`## PASS.` → `verdict_ambiguous`).
- Quoted, indented, or backticked verdict statements never clear; an embedded `verdict:` label in prose whose tail begins with a recognised token keeps quoted treatment (it can withhold, never clear); an embedded label whose tail does not begin with a recognised token is prose ABOUT a verdict and is ignored.
- Out-of-vocabulary explicit verdict labels (`Verdict: LGTM`) refuse as `verdict_ambiguous`; an unrecognized bare leading word (e.g. `PASSED`, `LGTM` at line start) is not a verdict at all and neither clears nor withholds.

### 1.9.2 Verdict scope & freshness (SHA binding)

- Verdict scope binds ONLY through the closing clause on the verdict line itself: `... at <full 40-hex SHA>` or `... at exact head <full 40-hex SHA>`. A backticked full SHA in that clause still counts.
- SHAs anywhere else in the note are incidental and never set scope.
- A verdict with NO scope clause binds **every head** until superseded or cleared (the original #173 contract). State a scope deliberately.
- A scope-like fragment that is not a full 40-hex SHA (`at d8c9f2e`, `at 0123...`) refuses as `verdict_scope_ambiguous` rather than guessing; two distinct SHAs in one note's records also refuse.
- A verdict scoped to an older head does not bind a new head. A new push therefore voids prior exact-head verdicts — reviewers must record fresh verdicts at the new head.
- A note whose every statement is scoped to a different head does not bind the current head (older-head verdict).
- On a clearing token, nothing may follow the scope clause — not even a period (`PASS at <sha>.` refuses as `verdict_ambiguous`). Colon text after a scope clause is meaningful only for `CONDITIONAL`, where it parses as the condition list (`CONDITIONAL at <sha>: <conditions>`).

### 1.9.3 Supersession & durability

- `Superseded: <reason>` (line-anchored, no negation or retention wording) or a whole-line `[superseded]` marker makes **that note's** verdict non-binding — the marker must share the note with the verdict it retires. The `Superseded:` line form additionally requires its reason to name the retired verdict token (e.g. `Superseded: HOLD retired, fix landed`); a tokenless reason does not withdraw. A prose mention of a supersession marker never withdraws, and a marker in a note without a verdict statement has no effect (such a note never becomes the reviewer's latest verdict, so the prior verdict keeps binding). **Out-of-roster exception (#233):** the provenance refusal is evaluated only *after* latest-state classification (§1.9.5), so an out-of-roster author's verdict statement is also retired by a valid marker in a LATER note by that same author — a separate note is effective for out-of-roster authors, whose verdicts are never consent records. Roster reviewers keep this same-note rule unchanged.
- `Durable: yes` or a whole-line `[durable]` makes a verdict non-withdrawable by a superseded marker; a later verdict from the same reviewer still wins (latest wins: `created_at` order, note-id tie-break).
- A withdrawal **removes** a verdict record; it never supplies consent. With no other clearing verdict at the reviewed head the merge refuses as `verdict_absent` (#209) — a reviewer who withdraws a hold must post a fresh clearing verdict at the head (§1.9.6).

### 1.9.4 Authorization records (clearing a withholding verdict)

An explicit, line-anchored `AUTHORIZATION:` note clears a withholding verdict only when ALL of the following hold; anything else refuses:

```
AUTHORIZATION: clears <reviewer> <VERDICT> note <verdict-note-id> at <40-hex reviewed SHA> because <evidence>
```

- It **postdates** the verdict note and names the reviewer, the exact verdict token, the exact verdict note id, and the exact reviewed SHA (this discharges that specific withholding record, not any matching verdict).
- Its author is the **withholding reviewer (self-lift) or emma** — no other author is trusted; anything else refuses as `verdict_authorization_untrusted`. Never inferred from approvals, pipeline state, or a later PASS by an unrelated reviewer.
- It is affirmative: negation wording (`do NOT clear ...`) never clears; quoted or fenced examples never match.
- For a `CONDITIONAL` verdict, the authorization must additionally name EVERY condition parsed from the conditional statement with per-condition discharge evidence:
  `AUTHORIZATION: clears <reviewer> CONDITIONAL note <id> at <40-hex SHA>; discharge <condition> => <evidence>[; discharge <condition> => <evidence> ...]`
  A generic authorization can never clear an unevidenced conditional (`verdict_conditional_undischarged` otherwise, naming the note and reviewer).

### 1.9.5 Reviewer roster & fail-closed classification

- Roster: **grace, maya, olivia, marcus, emma, felix** (GitLab usernames such as `grace.phanes` normalise to the role). Felix is the designated frontend reviewer (`agents/roles/felix.md`, frontend-review pack) and posts exact-head verdicts on frontend MRs (#191). An **ACTIVE** verdict statement posted by any other author is unknown evidence and refuses (`verdict_unknown_reviewer`, naming the note and author); a withdrawn one is inert (see the latest-state bullet below). The remaining implementation/UX roles (sophia, daniel, ethan, isabella, jonathan, victor) are deliberately kept OFF the roster: the #188 MR-author exemption (below) is defined against them as non-roster authors, and adding them would change that contract. Extending the roster further is an architecture-reviewed amendment, not a local edit.
- **Latest-state classification precedes the provenance refusal (#233).** The gate classifies each author's LATEST verdict state BEFORE any roster-provenance refusal fires. A verdict statement retired by a valid §1.9.3 marker — a line-anchored `Superseded:` naming the retired token, or a whole-line `[superseded]`, with no negation or retention wording — is **INERT for ANY author**: it neither refuses nor supplies consent (§1.9.3/#209). For an out-of-roster author the withdrawal marker may live in a **LATER note by that same author** (latest-state-per-author; a separate note is effective here because such a verdict is never a consent record); a roster reviewer's withdrawal must still share the note with the verdict it retires (§1.9.3/§1.9.6, byte-for-byte unchanged). `Durable: yes` / `[durable]` continues to block withdrawal (W6); quoted, negated, blockquoted and backticked markers never withdraw; and a later verdict note from the same author replaces the state (latest wins) and re-activates the classification. The `verdict_unknown_reviewer` refusal therefore fires ONLY on an **ACTIVE** out-of-roster verdict statement: a withdrawn out-of-roster verdict is not an unmergeable tombstone, and a withdrawal never counts as consent. (Motivating incident: orion !361 note 135411 — an out-of-roster PASS left unmergeable after its withdrawal.)
- **MR-author status notes (#188).** A note written by the MR's own author (`author.username` of the MR) that classifies as a verdict SOLELY through the withheld-phrase prose branch — no leading verdict token and no scope clause, e.g. an honest status note ending "No approval or merge action taken." — is **status reporting, not a verdict record**, and is ignored. An author cannot approve their own MR, so nothing consent-bearing is lost. This exemption is prose-only: the MR author's bare `HOLD`/`BLOCKED`/`CHANGES REQUESTED`/`CONDITIONAL` line, any `Verdict: <token>` statement, and any scoped verdict still classify and fail closed exactly as before, and every non-author note is classified as before (with the #219 non-roster prose exemption below). If the MR author cannot be resolved, the exemption is inert and strict classification applies (§1.9.5's fail-closed direction is preserved).
- **Non-roster, non-author technical prose is not consent evidence (#219).** The withheld-phrase prose branch above extends one step further, mirroring the #188 pattern exactly: a note by an author who resolves, is **NOT** the MR's author (a resolvable `--mr-author` is required — the merge path always supplies it; the exemption is inert without it) and is **off-roster** (the sophia/daniel/ethan/isabella/jonathan/victor implementer set), carrying **no leading verdict token, no `Verdict:` label and no scope clause**, whose only verdict property is a withheld phrase ("No approval, merge, or state change performed.", orion !307 note 130054), creates **no verdict record**. Reasoning: such a note is ordinary technical commentary, not reviewer consent — the commenter cannot grant or withhold consent the roster owns, so classifying it HOLD converted a governance strength into an operational trap (every MR whose backend-fix author used house-standard status wording became unmergeable until a corrective note was posted). Because no record exists, the exemption automatically spans the author's **whole note set** (Emma #219 note 132318): a later clean note by the same author needs no corrective re-post, and the #233 latest-state machinery is never engaged for prose-only notes. The boundary is unchanged everywhere it matters: a non-roster author's leading-token line, `Verdict:`-label statement (including a label whose tail is withheld prose, "Verdict: no approval given"), bare `Verdict` label, or scoped verdict still classifies and refuses `verdict_unknown_reviewer` (a deliberate verdict-shaped statement from unknown provenance is exactly what the roster exists to adjudicate); a roster reviewer's withheld-phrase prose still binds as withholding at the current head (#222 bullet below); and the MR-author exemption (#188 bullet above) is byte-for-byte unchanged.
- One verdict per note: a note carrying more than one distinct verdict token (or inconsistent scope/conditions across records) is ambiguous and refuses (`verdict_ambiguous`).
- **Roster-member MR authors (#196, AC4-plus-conditions).** When the MR author is a roster member, that author's own verdict statements are excluded from the reviewer consent set: a CLEARING self-verdict can never clear, and is surfaced as a `SELF_VERDICT <note-id> <reviewer> <token>` record plus a `verdict_self_author` warning on the merge path. Independent consent is enforced structurally by the reviewer-coverage gate (§1.9.8), which requires distinct non-author exact-head approvals. **Condition A:** a WITHHOLDING self-verdict (`HOLD` / `BLOCKED` / `CHANGES REQUESTED` / `CONDITIONAL`, bare or explicit-label) **refuses** the merge as `verdict_self_author_withheld`, naming the note, the author and the token — the author's own objection is honoured, not silenced. It is cleared only by a **later emma-authored override note** using the §1.9.4 grammar and binding the exact reviewed head (`AUTHORIZATION: clears <author> <TOKEN> note <id> at <40-hex SHA>`); an override that predates the self-verdict, names a different SHA, is authored by anyone but emma (`verdict_authorization_untrusted`), or a note carrying multiple distinct tokens, never clears. A later CLEARING self-verdict from the same author supersedes an earlier withholding one **only when that later note is itself a valid clearing verdict under the same strict classifier as a reviewer verdict** — bare, unquoted, unconditional and scope-consistent (§1.9.2/#217 D2). Any validity defect (a qualified `Verdict: PASS: pending checks`, `## PASS because CI passed`, a quoted `> PASS`, a backticked token, or a multi-token note) does **not** supersede: the original withholding record stands, the merge stays refused naming the original note, and the defective later note is surfaced on stderr (`SELF_VERDICT_DEFECTIVE <note> <reviewer> <token> <reason>`) instead of being silently dropped — the same shape a non-author reviewer provides refuses as `verdict_ambiguous`. **Condition B:** the `SELF_VERDICT` marker is echoed in the `mr-merge` output block and recorded in a wrapper-appended MR note after the merge is confirmed, so the disclosure is an auditable GitLab record rather than a transient stderr line; a failed note write cannot unmerge and is reported with the manual-record duty. **Condition C:** `mr-status` prints `DEFICIT: self-verdict by author <name> (<token>, note <id>)`; unavailable or truncated notes evidence renders the deficit as *unknown*, never as "no self-verdict". Non-roster authors keep the #188 behaviour unchanged (prose exemption only; token/scoped verdicts still refuse). Decision record: Emma, #196 note 130446.
- **Roster reviewer prose binds as withholding at the current head (#222).** The #188 exemption above is **MR-author-only** and must not be read as a general prose allowance. A roster reviewer's note that is not a bare scoped verdict statement becomes that reviewer's latest verdict and therefore withholds consent at the current head until superseded by a bare scoped verdict from the same reviewer (latest wins, §1.9.5). In practice: a reviewer's status/refresh note must end with exactly one bare scoped verdict line, and reviewer prose must avoid the withheld phrases and line-initial verdict tokens (§1.9.6).
**Precision:** a note that contains **no verdict tokens at all** — no `HOLD`/`BLOCKED`/`CHANGES REQUESTED`/`CONDITIONAL`, no `Verdict:` label, and no bare `Verdict` label — does not produce a record and does not displace a prior verdict; the classifier at `scripts/oelite-gitlab.sh:6692` guards `if not records: continue`, skipping such notes entirely.

  **Roster/non-roster withhold asymmetry — stated plainly.** For the SAME note text on the SAME MR: a **roster-member author's** `HOLD` is excluded from consent and requires the emma PO override to proceed (Condition A above), while a **non-roster author's** `HOLD` refuses outright as `verdict_unknown_reviewer` and blocks unconditionally. So a non-roster author's withhold is strictly STRONGER than a roster author's. An author's prose-only withhold (e.g. "approval withheld, no merge action taken") is status reporting for every author — it is never machine-enforced; the machine-enforced alternatives are the token forms above, **closing the MR**, or having **emma record an explicit `HOLD` note** on the MR. Do not read the roster author's exclusion as "a visible author withhold still stops the merge".
- **Line anchoring (#190a).** Verdict detection is anchored on the statement-leading position. Once a note has produced an explicit clean clearing statement, a later clearing-token line — line-initial ("Approved at the head SHA.") or embedded in a `Verdict:` label — is prose restatement, not a second verdict. A later WITHHOLDING token is never suppressed, so a PASS/HOLD mix still fails closed as multi-distinct. This is the !243 note 130017/130075 shape.
- **Pipeline-pending withhold scoping (#190b).** Once a note has produced an explicit verdict statement, a withheld-phrase prose line that is explicitly scoped to a pipeline-pending qualifier ("head pipeline ... remains failed ... so no approval is cast at this head", apex !648 note 129980) is commentary on CI state, not a second HOLD. A note that LEADS with a withhold phrase still withholds. **Precision:** the withheld phrase and the pipeline qualifier must share ONE sentence — an incidental red-pipeline mention in a different sentence or clause never scopes a withhold for an unrelated reason, which still fails closed.
- System notes are ignored entirely. Fenced code blocks are never verdict or authorization evidence; inline code spans are documentation (a backticked token can never clear).
- Notes evidence is fetched with pagination, bounded at 1000 notes / 10 pages; unavailable (HTTP failure), malformed, or truncated (beyond the cap) evidence fails closed (`verdict_notes_*`).
- **Human/agent-facing notes reads are bounded too (#194, decision 8).** `mr-notes` and `issue-notes` follow pages up to the SAME hard bound of 1000 notes / 10 pages — the ceiling is never raised and there is no unbounded read (`--page N` is refused outside `1..10`). A single-page read is byte-identical to the pre-#194 output; a multi-page read prints a totals footer. When the bound is reached with a full final page the read is **truncated**: the command prints `=== Notes TRUNCATED … ===` and emits a loud `[NOTES-OVERFLOW] <subject> … (1000 notes / 10 pages) … (fail closed)` record naming the bound. Truncation is **unknown evidence**: the verdict gate refuses at the bound (`verdict_notes_truncated` shape, above), and any consumer that needs complete notes evidence must treat an overflow read as unknown — never evaluate a partial note history.
- **Verdict absence is fail-closed (#209).** Consent is positive evidence. When the reviewed head carries **no recognised clearing verdict** from the roster at that exact SHA — an empty note history, an author-only history (the #188 exemption creates no record), only withdrawn verdicts, only verdicts scoped to other heads, or only prose without a verdict statement — the gate refuses `verdict_absent`, naming the head. `approvals_required = 0` and a green pipeline are **not** substitutes for reviewer consent, and `--verdict-gate` cannot opt out. A recognized authorization discharging a `CONDITIONAL` (§1.9.4) counts as consent for this purpose. This condition is **additive**: it weakens no existing refusal and changes no `approvals_required` semantics.
- **Refusal diagnostics name the classification cause (#222).** When a roster reviewer's latest note is prose-only (no leading verdict token, no `Verdict:` label, no bare `Verdict` label anywhere in the note, yet the withheld-phrase branch yields a HOLD), the refusal is reported as `verdict_prose_only_withhold <note-id> <reviewer>` instead of `verdict ... HOLD`, and the merge-path diagnostic states that cause and the remedy (one bare scoped verdict as the reviewer's latest note, or an Emma §1.9.4 authorization). This is a diagnostic refinement only: the allow/refuse decision is unchanged, and all previously recognised refusal shapes are unchanged. Every refusal names the blocking note id and, where applicable, the reviewer, the verdict and the reviewed SHA. Refusals are fail-closed by design — fix the note (post a correctly-formed new one), never work around the gate. `verdict_absent` names the head and the missing evidence instead of a note, because no note established consent.

### 1.9.6 Note hygiene (mandatory for agents and reviewers)

- **Never begin a prose line with a bare verdict token** — bare, quoted, or code-spanned: `PASS criteria all met.`, `` `PASS` — scan clean. `` and `` `PASS`. `` at line start all refuse as `verdict_ambiguous` (a line-initial token is a verdict position).
- Mention tokens mid-sentence inside inline code spans — e.g. write "the scan result is `PASS` for this MR" — mid-line code spans are documentation, not decisions.
- Post ONE verdict per note; state your scope clause deliberately (§1.9.2). To retire your own withholding verdict, post a FRESH verdict note (latest wins) — or restate the verdict token and add the line-anchored supersession marker in that SAME note (`## HOLD: <reason>` + `Superseded: HOLD retired, <reason>`, or a whole-line `[superseded]`). A marker in a separate note never takes effect, and the `Superseded:` reason must name the retired token (§1.9.3). A withdrawn hold is **not** consent: with no other clearing verdict at the head the merge refuses as `verdict_absent` (#209), so post a fresh bare clearing verdict at the reviewed head to let the merge proceed.
- The API-reported note id is what an authorization must cite — quote it from `mr-notes` output.
- **Reviewer checklist: one bare scoped verdict line per note.** A reviewer's note should contain exactly ONE bare-scoped verdict line (e.g. `Verdict: PASS at <sha>` or `## HOLD: <reason> at <sha>`) and NOTHING ELSE that could be read as a verdict. Documentation notes, prose updates, or refresh notes from a reviewer are classified as **withholding at the current head** until that reviewer posts a fresh bare-scoped verdict as their latest note. Do NOT write "no approval" or "approval withheld" in prose status updates — that prose is caught by the withheld-phrase branch and binds as HOLD. Do NOT begin a prose line with a bare verdict token. If you need to comment on the MR without posting a verdict, say so explicitly and avoid verdict vocabulary entirely.
- **Implementer/peer reviews must not use verdict vocabulary (#235).** Only the §1.9.5 roster supplies consent; a note from any other identity (sophia, daniel, ethan, isabella, jonathan, victor) that carries a verdict statement refuses the merge as `verdict_unknown_reviewer` until it is corrected — so an implementer's or peer's engineering assessment must be written without verdict vocabulary (no bare `HOLD`/`PASS`/`APPROVED`/`BLOCKED`/`CHANGES REQUESTED`/`CONDITIONAL` line, no `Verdict:` label, no "approval withheld" prose). Two sanctioned controls prevent and repair this, and neither deletes a note or rewrites history: the wrapper's **post-time warning** on `mr-comment`, which prints a warn-only `[WARN]` when a non-roster author's body carries verdict vocabulary (the post is never blocked — engineering assessments remain postable), and **`mr-note-edit <project-path> <mr-iid> <agent> <note-id>`**, where the note's own author edits out ONLY the verdict statement (keeping the assessment) so the roster verdicts then govern. The `verdict_unknown_reviewer` refusal prints the same `mr-note-edit` remedy in its `[HINT]`.

### 1.9.7 Known limitations (residual trust boundaries — tracked follow-ups on #173)

| Limitation | Consequence | Interim control |
|-----------|-------------|-----------------|
| MR notes are editable post-hoc | Verdict ordering rests on `created_at`/note-id, which an edit can misrepresent | Emma's pre-PUT read-back of the verdict slate (manual consent verification) remains in force |
| Note authorship is trusted only as the API-reported username | No note-level PAT/identity binding (the #172 axis binds the merge credential, not note authors); a coordinated-identity post could misattribute a verdict | Reviewers record verdicts under their own identity; provenance deviations are disclosed in the merge record (see !211 note 126336 precedent) |
| Linked-issue verdicts are not yet visible | A HOLD recorded on a linked issue (the origin-auth#1934 pattern) is invisible to the MR-notes-only read | Withholding verdicts MUST be recorded on the MR itself; issue-level holds do not stop the gate until the follow-up lands |
| Independence of author is enforced by roster-author exclusion | A roster member's clearing self-verdict is excluded from consent (surfaced as `SELF_VERDICT`, never added to the consent set), so a roster-authored MR is NOT cleared by its author's own verdict: an emma-authored MR carrying only emma's clearing verdict still refuses `verdict_absent` (#209, Grace-verified); a roster author's withholding self-verdict refuses `verdict_self_author_withheld` unless later cleared per §1.9.4 | Consent must come from an independent roster reviewer's clearing exact-head verdict at the reviewed head; implementer-role authors are off-roster by design, and the author's own #188 status prose remains exempt. Residual: the exclusion binds only when the MR author username resolves — an unresolvable `--mr-author` cannot be matched against the note author, so the self-verdict exclusion (and only that exclusion) is inert for that slate; Emma's pre-PUT read-back of the verdict slate (manual consent verification) covers it |

These limitations do not weaken the fail-closed direction: unknown evidence refuses; the residual risk is limited to evidence that looks valid but is not trustworthy in origin — which is exactly what the manual consent-verification step covers.

**Cross-references:** CLI row `mr-merge` in `AGENTS.md`; reviewer how-to in `agents/workflow/workflow.md` ("Writing Verdicts the Merge Gate Classifies"); refusal diagnostics and test matrix in `scripts/oelite-gitlab.sh` (`mr_merge_verdict_gate`) and `scripts/tests/test-verdict-gate.sh`.

### 1.9.8 Reviewer-coverage gate and Draft-flag release (#190/#197)

- **Reviewer coverage (#190c).** The approvals axis no longer accepts a single independent approval, and `approvals_required` is never sufficient evidence. Immediately before the merge PUT the wrapper requires **at least two distinct non-author, non-merge-authority approvals bound to the exact reviewed head** (the same freshness rule as §1.9's approval axis: `approved_at` at or after the head pipeline's `created_at`), **and** every **triggered reviewer** for the MR's change class (below) satisfied by an exact-head approval **or** a clearing exact-head verdict. The merge authority (`emma`) is excluded from the coverage floor (#249): she is the only identity that may run `mr-merge`, so an `emma` approval is not independent of the merge decision. Refusals name `approvals_coverage` / `approvals_security_reviewer` / `approvals_triggered_reviewer`; unavailable, malformed, empty **or truncated (`overflow:true`)** diff evidence fails closed (`changes_http`, `changes_malformed`, `changes_empty`, `changes_overflow`). `approvals_required=0` is never sufficient and the author's own approval never counts.
- **Triggered-reviewer map (#190 AC2 — pattern-derived, deliberately narrow).** Each rule binds a change-class glob family to the reviewer whose role owns it; one path may fire several rules and every fired rule must be satisfied. The map is pattern-derived, not semantic, and is narrower than the full role taxonomy — extending or re-pointing a rule is an architecture-reviewed amendment, not a local edit, and **no rule is environment-overridable**.

  | Rule | Changed-path globs (case-insensitive) | Triggered reviewer |
  |------|---------------------------------------|--------------------|
  | `security-path` | `*secret*`, `*auth*`, `*credential*`, `*scanner*`, `infrastructure/oelite-stack/scripts/*`, `scripts/oelite-gitlab.sh`, `scripts/tests/*`, `.gitlab-ci.yml` (**semantic** — deploy/publish-relevant changes only, see the #265 note below), `scripts/hooks/*`, `scripts/opencode-plugin-oelite/*`, `*/security-patterns.md`, `*kortex*`, `scripts/mr_readiness.py`, `scripts/ci/deploy-gating-matrix.py`, `scripts/ci/deploy-gating-matrix.sha256`, `scripts/ci/MATRIX-SYNC.md` (baseline) **∪** `OELITE_SECURITY_PATH_PATTERNS` | built-in `maya` **∪** `OELITE_SECURITY_REVIEWERS` (or the explicit `--substitute-reviewer` name) |
  | `persistence-crud` | `*repository*.cs`, `*/migrations/*`, `*migration*.cs`, `*migration*.sql`, `*tryreserve*` | `maya` |
  | `validation-endpoint` | `*validator*.cs`, `*validation*.cs`, `*/validators/*` | `olivia` |
  | `query-projection-cache` | `*projection*.cs`, `*denormaliz*`, `*readmodel*`, `*cache*.cs` | `victor` |

  *Table note (#247):* every rule binds an **independent** reviewer. If the bound reviewer is the **MR author**, that reviewer is removed from the rule for that MR and the waiver is recorded as `TRIGGER-SELF <rule> <reviewer> <path>` (see the author-bound rule below; `security-path` never empties).

  Documented limits: the map is file-name/path based, so it cannot see a semantic write path that does not carry one of these names; `victor` is outside the §1.9.5 verdict roster, so a `victor` requirement is satisfied by an exact-head **approval** only (a `victor` verdict note would refuse as `verdict_unknown_reviewer`); and the baseline security globs now cover the gate's own attack surface — the wrapper (`scripts/oelite-gitlab.sh`), the offline test harness (`scripts/tests/*`), CI config (`.gitlab-ci.yml`), the IDE guards (`scripts/hooks/*`), the opencode plugin (`scripts/opencode-plugin-oelite/*`), `*/security-patterns.md`, the gate's own readiness helper (`scripts/mr_readiness.py`), the deploy-gating checker and its pin/sync document (`scripts/ci/deploy-gating-matrix.py`, `scripts/ci/deploy-gating-matrix.sha256`, `scripts/ci/MATRIX-SYNC.md`) and the Kortex edge (`*kortex*`) — so a change to any of them triggers `security-path` and requires the security reviewer. The checker globs were added under #265/#266 after measuring that the guard's own logic was the one deploy-relevant file that did **not** trigger: `occ !8` and `oesterling !9` changed only `scripts/ci/*` and summoned nobody, while every `.gitlab-ci.yml` gate rewrite did.

  **`.gitlab-ci.yml` is a SEMANTIC security path (#265).** Measured at the tightened gate, seven of nine open CI-only MRs reported `DEFICIT: triggered reviewer maya — rule security-path matched .gitlab-ci.yml`, including wrapper flags and test-only jobs that cannot reach a deploy lane — one reviewer had become the merge gate for every CI edit in the programme, degrading the verdicts that matter. The rule therefore fires on what a CI change **does**, not on the file name. The classifier maps every meaningful changed line (added lines by new-file number, removals by insertion point) to its containing job in the **new** `.gitlab-ci.yml`, fetched at the reviewed head (`fetch_ci_new_file`); no PyYAML (the CI image has none — a hard import would break `scripts-regression`), so job structure is recovered with a tolerant top-level scan whose header recognition tolerates YAML anchors (`deploy_prod: &prod_cfg`) and names containing spaces (`deploy to production:`) — an unrecognised header would attribute a deploy job's body to the previous job's span, the dangerous direction. A change fires when it touches:

  - a **deploy-sensitive job**, judged on the JOB and not one line: its name or its `stage:` value carries deploy vocabulary, it declares `environment:`/`resource_group:`, any of its lines carries a deploy token, or it is a **hidden template** (leading dot — its `extends:` consumers are unknown);
  - a **template that a deploy-sensitive job `extends:`** (E5): the template need not carry a deploy marker itself, and the inline flow form `deploy_prod: {extends: shared_steps}` is captured;
  - a **`needs:`/`include:`/`trigger:` BLOCK**, not merely the key line (E1–E3): a value-only edit two lines below `trigger:` leaves the key as diff context, so block membership by indentation is what fires — these edges can move any lane, wherever they sit;
  - a **top-level pipeline structure** key (`stages:`/`workflow:`/`include:`/`default:`/`variables:`/…) or any non-trivial change outside any job;
  - a **suppression removal** (`when: never` deleted — the dangerous direction always fires, even as a one-line diff);
  - any changed line carrying deploy vocabulary (per-line check kept alongside the per-job one).

  A change is **not** a security path only when it is provably confined to concrete, demonstrably non-deploy job(s). Anything the classifier cannot positively prove safe **fires** — over-trigger is the safe direction — including every conservative fallback: missing new file, withheld diff, malformed hunk header, or unusable changes payload. The built-in skip is pattern-local: a deliberately added broader `OELITE_SECURITY_PATH_PATTERNS` glob that also matches still fires. When it fires, the reason names the semantic match (`deploy/publish job definition touched: deploy_prod`, `CI needs/include/trigger block changed (value-level DAG edit)`, …) so a reviewer can see why they were summoned; the `mr-status` deficit printer and the `approvals_security_reviewer` merge hint carry the full path+reason tail rather than only the path token.

  The Kortex glob is `*kortex*` (not `helios/kortex/*`): changed paths are repo-relative, so a `helios/kortex/*` prefix can never match a kortex repo's own `src/...` layout (#217 D3). The gate enforces its **own** per-change-class minimum rather than deriving or rewriting GitLab's project-level `approvals_required`, so reflecting that minimum in project settings (and closing #190 AC3) is deferred — **#190 remains open**. The #190 motivating incident (`Apex` `IdempotentWriteRecordRepository.TryReserveAsync`) fires `persistence-crud` → `maya`.
- **Author-bound triggered reviewer (#247 / bug-231; Emma PO ratification, #247 note 139504 — Option A).** A triggered-reviewer requirement binds an **independent** reviewer. When the bound reviewer **is the MR author**, the rule is unsatisfiable by construction (the author is excluded from the satisfaction set — self-approvals and self-verdicts never count), so the author is **removed from that rule's requirement for that MR** and the removal is emitted as a named, echoed record — `TRIGGER-SELF <rule> <reviewer> <path>` — in the `mr-merge` output block **and** in a durable merge-record note (fenced, never verdict evidence), mirroring the `SELF_VERDICT` control. The two-distinct non-author exact-head approval floor, the self-verdict exclusion and every **other** triggered rule are unchanged; the waiver is never silent and never general (a non-author bound reviewer who is missing still refuses `approvals_triggered_reviewer`, and an author-bound reviewer cannot reach that refusal — `effective()` removes it, so the hint always names a distinct reviewer). Identical `(rule, reviewer, path)` waivers are recorded **once** (a changed path arrives as both `old_path` and `new_path`); a rename that touches two different matching paths yields one record per path. `mr-status` reports the same waiver (`WAIVED: triggered reviewer <r> — author-bound …`) and still reports every other deficit. **`security-path` is never weakened:** the set is validated whenever the rule fires, and if removing the author would leave **no** independent security reviewer, the requirement stands and the merge refuses `security_reviewer_set_invalid` (no silent empty security set); when a distinct non-author security reviewer remains (via `OELITE_SECURITY_REVIEWERS`), the author is dropped like any other rule and the remaining reviewer must consent. Because the set is only consulted by `security-path`, it is validated only when a changed path matches a security pattern (#251 / bug-234); a diff with no security path proceeds on the normal floor. `--reviewer-exception` is unaffected and still refuses the MR author.
- **Widen-only review-surface overrides (security, #190c).** `OELITE_SECURITY_PATH_PATTERNS` may only **ADD** patterns: the built-in baseline is always in effect, so a "matches-nothing" export can never remove the security requirement. `OELITE_SECURITY_REVIEWERS` may only **ADD** reviewers: the built-in `maya` requirement can never be replaced from the environment. Any configured reviewer that resolves to the **merge authority (`emma`)** or to the **MR author** refuses the merge outright (`security_reviewer_override_refused`) — an ambient export can never re-point the gate at the identity that runs the merge. Every honoured override is printed as a `[MERGE-RECORD]` line for the durable merge-evidence note.
- **Explicit reviewer substitution (`--substitute-reviewer <named> <reason>`).** The only sanctioned way to change the security-reviewer requirement for one merge. It is a **merge-path flag only** (never ambient — #217 D1), requires a named reviewer and a one-line reason, requires the name to be a **verdict-roster member** (`grace`, `maya`, `olivia`, `marcus`, `felix` — emma is the merge authority and victor is not verdict-capable; non-roster names refuse at flag parse and again inside the gate, `substitute_reviewer_refused … not_verdict_roster`), **refuses** when the name resolves to `emma` or the MR author (`substitute_reviewer_refused`) or when the merge identity is the MR author, and prints `[MERGE-RECORD] security_reviewer_substitution: required=maya -> required=<named> (reason: …; merge identity: …)` so the change lands in the durable merge record. The value flows to the gate only as the explicit flag-derived parameter. An `OELITE_SECURITY_REVIEWER_SUBSTITUTE` inherited from the environment is never honoured: the gate captures it before the governed merge path applies its flag-derived export and, when it is non-empty and differs from the explicit `--substitute-reviewer` value (including when no flag is passed), **refuses** the merge as `substitute_reviewer_ambient <name>` with the named refusal line and no PUT, reports `DEFICIT_CONFIG substitute_reviewer_ambient <name>` on the readiness path with the built-in `maya` requirement unchanged, and refuses identically on a direct gate invocation; the only sanctioned overlap is an ambient value exactly equal to the explicit flag value, which proceeds as an ordinary recorded flag substitution — so no ambient value is ever silently overwritten, ever honours a substitute, or ever re-points a requirement. Use it when the MR is authored by the built-in security reviewer (who can never approve their own MR) or when `maya` is unavailable.
- **Runbook — security-reviewer-authored MR (#251 / bug-234).** The effective reviewer set is validated **only when a changed path actually matches `security_patterns()`** — the `security-path` rule is the only consumer of the set, so a diff that touches no security path has no security requirement to validate. A `maya`-authored MR whose diff touches **no** security path therefore proceeds on the normal approval floor (no `security_reviewer_set_invalid`), and a `maya`-authored MR **that does** touch a security path with **no distinct non-author, non-merge-authority reviewer** in the set still refuses `security_reviewer_set_invalid` — the refusal is unchanged where the control applies. `mr-status` and `mr-merge` share the one code path (`triggered_rules()` resolves the set on the first security-path match), so the two agree in both shapes; the configuration guards (`security_reviewer_override_refused`, `substitute_reviewer_refused`, ambient-substitute refusal) stay unconditional, because an invalid export is a configuration defect regardless of the diff. **Remedy when the security-path case does refuse:** merge with `--substitute-reviewer <distinct non-author, non-emma reviewer> <reason>` (recorded in the merge record), or add such a reviewer via `OELITE_SECURITY_REVIEWERS` (widen-only). Do **not** add either override to an MR that touches no security path: it would record a security control the MR never needed.
- **Diff-evidence truncation.** A `/changes` payload with `overflow: true` (GitLab truncates large change lists) refuses as `changes_overflow`: a truncated list can hide a touched security or triggered path, so it is never accepted as complete.
- **Self-verdict refusal, merge-record marker, pre-merge DEFICIT (#196 Conditions A–C, Emma note 130446).** The self-verdict rules of §1.9.5 are binding in three places:
  - **A (withholding refuses).** A roster author's `HOLD` / `BLOCKED` / `CHANGES REQUESTED` / `CONDITIONAL` on their own MR refuses as `verdict_self_author_withheld` (note, author, token named) before any merge PUT. The only clear is a later `emma`-authored override note with the §1.9.4 grammar binding that note and the exact reviewed head; a predating override, a wrong-SHA override, an override by any other identity (`verdict_authorization_untrusted`) or a **multi-token / multi-scope / multi-condition-list self-verdict note never clears** — such a note is `verdict_ambiguous` (or `verdict_scope_ambiguous`) exactly as on the non-author path, so an override that discharges only one of two condition lists can never clear it. **Self-verdicts obey the same scope rule as reviewer verdicts:** a scoped self-verdict binds only the named head, a scope-less one binds every head. Supersession is therefore scope-consistent **and validity-checked (#217 D2)** — a later `PASS` from the same author supersedes the withholding only when it is **unscoped** or **scoped to the reviewed head** *and* the later note is itself a valid clearing verdict under the same strict classifier (bare, unquoted, unconditional); a qualified, quoted, backticked or multi-token later note never supersedes, the original refusal stands, and the defective note is surfaced on stderr (`SELF_VERDICT_DEFECTIVE`). An off-head clear never supersedes an in-scope withholding, and (symmetrically) an off-head withholding self-verdict never blocks a head it does not scope.
  - **B (marker in the merge record).** Every excluded self-verdict is echoed as `SELF_VERDICT <note> <reviewer> <token>` in the `mr-merge` output block and appended to the MR as a note once the merge is confirmed, so the merge record on GitLab shows it. The note write is best-effort: it cannot unmerge, and a failure is reported with the exact lines plus the manual-record duty.
  - **C (pre-merge visibility).** `mr-status` reads the MR notes with the same bounded pagination as the merge path and prints `DEFICIT: self-verdict by author <name> (<token>, note <id>)`. It ALSO prints the gate's deficit lines — `DEFICIT: triggered reviewer <r> not satisfied — rule <rule> matched <path>`, `DEFICIT: approvals — <n> distinct …; requires >= 2`, and evidence/config deficits — so an operator sees the whole merge-gate deficit before attempting a merge, not a raw approval count. Unavailable, malformed or truncated evidence renders the deficit as *unknown* (never as absence), and the DEFICIT lines are informational — the gate, not the report, is the enforcement point.
- **Draft-flag release (#197).** `mr-undraft <project-path> <mr-iid> [agent] [--expect-sha <full-sha>] [--normalize-title]` clears ONLY the GitLab Draft flag (`PUT {"draft": false}`): no commit, no new head, no pipeline re-run, so exact-head dispositions and approvals stay valid. The caller must be the MR author (role name matched against the normalized username) or `emma`. Merged/closed MRs refuse naming the state; `--expect-sha` refuses on head mismatch; head-SHA and `draft:false` are verified from the PUT readback. An already un-drafted MR is an idempotent success with no write. The title is never rewritten unless `--normalize-title` is passed (strips `Draft:`/`[Draft]`/`(Draft)`/`WIP:`/`[WIP]` prefixes in the same PUT). **Head guard:** the draft PUT carries no SHA precondition (GitLab offers one only on `/merge`), so when the readback shows the head moved during the write the wrapper **restores** the draft flag on the new head and refuses, naming both SHAs — a new, unreviewed head is never presented as "reviewed / un-drafted".

### 1.9.9 Evidence attachment — `mr-upload` (#213)

- **Purpose.** GitLab has no note-attachment primitive: evidence (screenshots, logs, traces) attaches through the project **uploads API** and is embedded by markdown link. `mr-upload <project-path> <agent> <file>...` performs that upload through the wrapper and prints the sanitized markdown for the caller to paste into the target MR or issue note. It is evidence tooling, **not a gate rule** — it never reads or changes verdicts, approvals, or merge state, and it never merges.
- **Endpoint scope.** Exactly `POST /projects/<fully-percent-encoded path>/uploads` for the project named on the command line. A namespaced project path is required, `.`/`..` segments are refused, and the encoded path must contain no literal `/`; the final URL shape is re-checked before the request. If any guard trips, **nothing is sent** and no credential leaves the process (`endpoint guard tripped`, fail closed).
- **Credential handling.** The PAT is loaded from Keychain by the wrapper's normal mechanism and used **only** in the `PRIVATE-TOKEN` header. It is never printed, response bodies are never dumped, and returned markdown containing the token or `PRIVATE-TOKEN` is refused.
- **File validation (before any network call).** Every file must exist, be readable, and be within the per-file cap `OELITE_MR_UPLOAD_MAX_MB` (default **50 MB**; must be a positive integer). Paths containing `;`, `"`, CR or LF and the stdin convention `-` are refused because `curl --form` would misparse them. All inputs are validated first, so a bad argument never yields a partial upload.
- **Fail-closed.** Transport errors and non-2xx responses abort with no retry, no fallback and no markdown; a response without a `markdown` field, or whose markdown is not exactly one `![alt](url)` / `[text](url)` construct whose target is `http(s)://` or site-relative, is refused. Each file prints `[OK] Uploaded <file> → <markdown>`; the block after `---MARKDOWN---` is the paste-ready list.
- **Offline suite.** `scripts/tests/test-mr-upload.sh` (T1–T14: happy path, PAT hygiene, multi-file, non-2xx/transport, size cap, path hazards, endpoint/traversal guards, markdown sanitization, shape acceptance, empty markdown, unknown agent, dispatcher, help) runs with no network and no real PAT, and is wired into the `scripts-regression` CI job.

### 1.9.10 Reviewer exception — `mr-merge --reviewer-exception` (#190 AC4)

- **What it is (and is not).** `mr-merge <project-path> <mr-iid> [agent] --expect-sha <sha> --reviewer-exception <reviewer> <hours> <compensating-control>` is the **single** sanctioned way to record that a **triggered reviewer is unavailable**. It is a **consent-waiver record**, not a gate bypass: it waives the *availability* of one named triggered reviewer (§1.9.8 trigger map) and nothing else. It **never** converts a stale approval, an absent verdict or an ambiguous note into consent, **never** overrides a recorded withholding verdict, **never** lowers the two-distinct-approval coverage floor, and **never** touches the mandatory verdict gate (§1.9, #173/#209), which stays unconditional on the governed merge path. Approvals and a green pipeline remain insufficient on their own; the exception only stops an *availability* requirement from blocking an otherwise consent-complete merge.
- **Authority and bound.** The flag is **`emma`-only**: any other merge identity is rejected client-side before any API request (`'<agent>' cannot merge`), exactly as the #138 merge-authority rule. The window is an integer number of hours, **1..24 inclusive** — the waiver is always time-bounded and never persists beyond 24h. At most **one** reviewer is named per merge, and that reviewer may not be the **merge authority (`emma`)** or the **MR author** (neither can consent, so neither can be waived). The compensating control is a non-empty **single-line** description of the control that stands in for the review (for example an offline review by another reviewer, or a tracked follow-up issue).
- **Durable record.** Every accepted exception is echoed to stdout and appended to the MR as a note:
  ```
  [MERGE-RECORD] EXCEPTION reviewer=<name> until=<UTC> control=<text>
  ```
  The note is written inside a fenced code block, so caller-supplied control text is documentation and never verdict evidence (§1.9.1/§1.9.5). The note write is best-effort: it cannot unmerge, and a failure is reported with the exact line plus the manual-record duty.
- **Fail-closed refusals (all before the merge PUT; six required cases plus the authority guards).**

  | # | Condition | Refusal |
  |---|-----------|---------|
  | 1 | Caller is not `emma` | `'<agent>' cannot merge` — zero API requests |
  | 2 | Compensating control absent or empty | `requires non-empty compensating-control text` |
  | 3 | Window absent, non-integer, non-positive, or **> 24h** | `must be a positive integer number of hours` / `exceeds the 24h maximum` |
  | 4 | Named reviewer holds an active **withholding** verdict at the reviewed head — `HOLD` / `BLOCKED` / `CHANGES REQUESTED`, or an **undischarged `CONDITIONAL`** | the verdict-gate refusal plus an exception-specific message: `cannot override a recorded withhold`; only a later clearing verdict or the §1.9.4 `AUTHORIZATION` grammar clears it |
  | 5 | Named reviewer is the **security reviewer** and the diff touches a **`security-path`** rule | `reviewer_exception_security` — `There is NO security exception` |
  | 6 | The source **head moves after the exception is recorded** | `moved after the reviewer exception was recorded` — the waiver is bound to the reviewed SHA and does not carry to a new head |
  | — | Named reviewer resolves to `emma` or the MR author | `reviewer_exception_refused` (`merge_authority` / `mr_author`) |
  | — | The flag is supplied more than once | `Supply --reviewer-exception only once` |

  Case 6 is implemented by capturing the head SHA at recording time and **re-reading the MR** immediately after; a changed head refuses with no PUT. The PUT's `sha` precondition remains the server-atomic guard against a push in the final window. Case 5 refuses **even when the security reviewer has already consented** — naming the security reviewer under the flag asserts a security waiver, and there is none. A second missing triggered reviewer still refuses (`approvals_triggered_reviewer`): the exception waives exactly the one reviewer it names.
- **Cross-references.** CLI row `mr-merge` in `AGENTS.md`; implementation in `scripts/oelite-gitlab.sh` (`cmd_mr_merge`, `mr_merge_gate`, `mr_merge_verdict_gate`); offline matrix in `scripts/tests/test-verdict-gate.sh` (Part B4c — the six refusals, the recorded line shape, the one-reviewer-only and coverage-floor controls, and the head-move positive control).

### 1.9.11 Per-repo approval floor — `project-approvals-set` (#190 AC3)

- **What it is (and is not).** Every active repo carries a platform-level approval **floor**: `approvals_before_merge = 2` and **`reset_approvals_on_push = true`**. `project-approvals-set <project-path> [agent] --required <n> [--reset-on-push true|false] [--expect-current-required <n>] [--i-understand-ungoverned]` is the **only sanctioned** way to apply that floor (raw API calls are prohibited). The setting is a **floor only** — the wrapper consent gate remains the authority: `mr-merge` still requires >=2 distinct non-author exact-head approvals, the mandatory verdict gate (§1.9, #173/#209), and the reviewer-coverage/manage rules (§1.9.8). `approvals_required = 0` is **never** sufficient on its own and is never inferred from the platform number.
- **Why reset-on-push.** The two stale-approval near-misses (!245/!246) both read `0`/`false` at the project level. Reset-on-push retires the stale-approval class by voiding approvals whenever a commit lands, forcing a fresh exact-head consent after any push.
- **Rollout order (M2M-critical first).** `origin-auth → coding-standards → apex → orion → kortex`, then the remaining active repos. Applied and read back per repo; AC3 stays open until each repo is verified (§ note 132808). Application to live projects is a separate, post-merge step — never performed from the implementation MR.
- **Authority and bounds.** The command is **`emma`-only**: any other caller (or an unknown agent) is refused **before the credential loader runs**, with **zero requests** — not even a Keychain read or an identity probe. `--required` is mandatory and must be a canonical decimal integer in `0..100`. The write body carries exactly **one declared boolean key** — `retain_approvals_on_push`, the INVERSE of the requested reset (see *Write + readback semantics* below); the count `approvals_before_merge` is **never written** through this surface. When `--reset-on-push` is omitted the current reset value is preserved so the floor cannot silently flip.
- **Compare-and-set.** `--expect-current-required <n>` performs a read-then-write CAS: the wrapper reads the live `approvals_before_merge` and, if it differs from `<n>`, refuses **naming the observed value** (`observed=<live>`) with no write attempted. This prevents a concurrent operator from being clobbered.
- **Ungoverned guard and lowering.** `--required 0` is refused unless `--i-understand-ungoverned` is passed explicitly (a zero floor silently invites the coverage gaps this issue exists to close). Lowering below the current value emits a `[WARN] lowers approvals_before_merge from <current> to <target>` line on stderr, and is then **refused with a nonzero exit and no count write** (the count is not settable on the EE approval-setting surface — see *Write + readback semantics* and the fail-closed refusals table): the attempted weakening is visible in the record but never takes effect.
- **Write + readback semantics.** The settings write is `PUT /projects/:id/merge_request_approval_setting` (the **EE approval-setting surface**, URL-encoded path; #229). That surface declares BOOLEAN settings only and enforces `at_least_one_of` (review !267 note 134706), so the body is exactly **one declared key**: `retain_approvals_on_push`, the INVERSE of the requested reset (desired reset=true → retain=false). The count `approvals_before_merge` is NOT a declared parameter on this surface and is **never written** by this command: when it differs from --required the command prints a named count-unsettable diagnostic naming that the count is settable only through the approval-rules surface (gated on the completed human rules audit #134047/#134181) and exits nonzero without any count success claim, while optionally applying the boolean half. HTTP **200** is the only accepted write-attempted status on this surface; acceptance is never verification. The command then re-reads `GET /projects/:id/approvals` and asserts reset-vs-reset (the resolver inverts for us per !267 note 134706 — retain written = inverse of desired reset; read-back compares the instance's `reset_approvals_on_push` against the desired value). A value-free readback/diagnostic block — only the two governing fields, never the raw response body, never the PAT — is printed on any outcome; on success it prints `[READBACK] approvals_before_merge=<n> (verified)` and `[READBACK] reset_approvals_on_push=<bool> (verified)`, with the boolean half additionally disclosed as `(verified; written as retain_approvals_on_push=<inverse>)` — the explicit retain mapping.
- **Live rollout status — 2026-11-27 (#228, #229).** Applying the floor to the five M2M-critical repos (`origin-auth`, `coding-standards`, `apex`, `orion`, `kortex`) with the sanctioned command failed **closed on every repo**, which is the designed behaviour but leaves the operational floor unapplied:
  1. `POST /projects/:id` (the verb in the first shipped command) is not an edit route on this instance — it returned **HTTP 404** on all five repos, with the read-back confirming unchanged `0/false`. The verb was corrected to `PUT` (project edit) in the wrapper and pinned by the offline suite.
  2. With `PUT /projects/:id`, the write gate accepted the response but the independent read-back still observed `0/false` on all five repos — i.e. the deprecated `approvals_before_merge` / `reset_approvals_on_push` project-edit fields are silently ignored on this GitLab version. The write **still refuses to claim success**.
  3. The endpoint-surface follow-up (#229) tested the EE surface `PUT /projects/:id/merge_request_approval_setting` (hypothesis: it carries both `approvals_before_merge` and `reset_approvals_on_push`, sidestepping the #190 note 133880 rules-artifact hazard). Live result on this instance: **HTTP 403 on both `PUT` and `GET` for the sanctioned emma credential even though the credential is Maintainer (access level 40) on every repo**; the second credential (ethan) is also 403, so this is a credential-independent entitlement/instance boundary, not a role shortfall. The wrapper's `project-approval-setting` diagnostic reports it as fail-closed.
  4. Contract verification (review !267 note 134706) settled the hypothesis independently of the 403: `ee/lib/api/merge_request_approval_settings.rb` declares **boolean settings only** (`allow_author_approval`, `allow_committer_approval`, `allow_overrides_to_approver_list_per_merge_request`, `retain_approvals_on_push`, `selective_code_owner_removals`, `require_password_to_approve`, `require_reauthentication_to_approve`) with `declared_params(include_missing: false)` + `at_least_one_of`. **`approvals_before_merge` is not a declared parameter at all** — the original two-field payload carried no declared key and would 400 (or be filtered to a no-op) on any entitled instance. The shipped write was corrected accordingly: the body is exactly one declared key, `retain_approvals_on_push` = **inverse** of the desired reset (reset=true → retain=false); the count is **never** written through this surface and the command now prints a named count-unsettable diagnostic (#134047/#134181 rules gate) and exits nonzero without a count success claim, applying the boolean half when needed. The reset-on-push half is still blocked operationally by the same 403. The count path remains blocked on the human-gated rules audit (`134047/134181`). No repo's settings were mutated by this pass (every attempt refused or was never applied).
  The rollout therefore remains **blocked** at the end of this pass; `#228` stays open and the endpoint-surface work is recorded in `oelite/coding-standards#229` (referenced from the `cmd_project_approvals_set` wrapper comment). No approval, merge, or rule write was performed. Per-repo evidence (before/after, read-back) is recorded in the #229 / #228 comments.
- **Fail-closed refusals.**

  | Condition | Refusal |
  |-----------|---------|
  | Caller is not `emma` (or unknown agent) | `Emma-only (issue #190 AC3) … No request was sent.` — zero requests |
  | `--required` absent / non-canonical / out of `0..100` | `--required must be a canonical decimal integer in 0..100.` |
  | Unknown/duplicate flag or missing flag value | `Unknown … option` / `Duplicate … option` / `requires a value` |
  | Live `approvals_before_merge` ≠ `--expect-current-required` | `compare-and-set mismatch: expected … observed=<live> … No write attempted.` |
  | `--required 0` without `--i-understand-ungoverned` | `refuses approvals_before_merge=0 (ungoverned) …` |
  | Preflight non-2xx / malformed / duplicate-key / conflicting alias | `preflight …` / `malformed or ambiguous approval evidence` — no write |
  | Write non-2xx / anything-but-200 | `write: HTTP <status> … the write was attempted but NOT verified.` (a 403 on the EE surface is the documented entitlement boundary — see the rollout status) |
  | Count differs (`approvals_before_merge` ≠ `--required`) | `approvals_before_merge=<n> was NOT applied — PUT /projects/:id/merge_request_approval_setting declares boolean settings only and has no count parameter (review !267 note 134706). The approval count is settable only through the approval-rules surface … gated on the completed human rules audit (#134047 / #134181). No success claim is made for the count.` — refused WITHOUT a write when the boolean half already matches, or AFTER applying + verifying the boolean half; exit nonzero in both cases |
  | Read-back non-2xx / malformed / value mismatch | `read-back …` / `read-back mismatch … wrote retain_approvals_on_push=<inverse> (intended reset_approvals_on_push=<desired>), observed reset_approvals_on_push=<observed> … NOT verified.` (nonzero exit; the comparison is reset-vs-reset through the inverted mapping) |

- **Rule artifact audit — `project-approval-rules`.** `project-approval-rules <project-path> [agent]` is a strictly **read-only** listing of the project's merge-request approval **rules** (`GET /projects/:id/approval_rules`): a value-free tabular output of rule id, name, `approvals_required`, and the eligible-approver **count** (never usernames, never the raw response, never a token). The count is derived from the **documented `eligible_approvers` array** of user objects (`len(eligible_approvers)`); the ids-only `eligible_approvers_ids` field is accepted **only as a fallback** when the documented array is absent, absence of both means `0`, and disagreeing duplicate evidence fails closed. It exists so a rules-endpoint side artifact (the 201 from a misdirected settings POST, incident #190 note 133880) can be detected and reported for separately authorized removal — the command **never** creates, updates, or deletes rules, and malformed rules evidence fails closed with no partial table. **Entitlement caveat:** the rules endpoint is restricted on some projects/GitLab versions and returns HTTP 403 even to Maintainer callers; the command reports that as a fail-closed diagnostic and the audit is then **pending**, never inferred as "no rules exist". A 403 on this endpoint is an instance/project entitlement boundary, not evidence that no artifact exists.

- **Cross-references.** CLI rows `project-approvals-set`, `project-approval-setting` and `project-approval-rules` in `AGENTS.md`; implementation in `scripts/oelite-gitlab.sh` (`cmd_project_approvals_set`, `project_approvals_set_parse_args`, `project_approvals_set_parse_state`, `cmd_project_approval_setting`, `cmd_project_approval_rules`); offline suite in `scripts/tests/test-project-approvals-set.sh`, wired into the `scripts-regression` CI job.

### 1.9.12 The approval-to-merge freeze window (#221)

- **Freeze window.** From the moment the **first exact-head approval or clearing verdict** is recorded on an MR until the merge completes (or the merge is abandoned and re-review requested), the **author makes no commits, pushes, rebases or force-pushes to the MR branch**. Every consent artifact is bound to the exact reviewed head (§1.9.2), so a head move voids approvals and verdicts mid-merge: the merge chain aborts fail-closed, but the review effort is spent and must be redone. Motivating incidents: orion `!325` (author pushed `23ea7f8` ≈2 minutes after maya's `PASS at faa500f`, voiding both approvals and the verdict mid-merge) and orion `!303` (develop merges repeatedly invalidated evidence and approvals across three cycles).
- **Justified head moves.** If more work is genuinely required, the author posts a note stating the delta and **requests re-review explicitly at the new head**; prior consent does not carry (the exact-head rule of §1.9.2 — already normative and gate-enforced). This clause is procedural: it exists so authors stop spending reviewer effort, not to add a wrapper check — no wrapper behaviour change is implied.
- **Voided-consent note.** An author who moves the head while a merge verification is in flight records a note on the MR listing the **voided approvals and verdicts** (note IDs and the heads they were bound to), so the record is not silently stale and reviewers re-reviewing can see what their prior consent covered.
- **No silent state flips.** Closure of the linked issue is an **explicit evidence-backed step by the merge authority**, never a commit-trailer side effect: a `Closes #…` keyword on the merge commit auto-closes the issue before any evidence lands. The wrapper-side fix for that class is tracked separately on **#224** and is intentionally not duplicated here.
- **Cross-references.** `AGENTS.md` § HARD GATES carries the author-facing one-line rule; incident record on #221.

### 1.9.13 Durable identity audit & author-identity refusal (#254)

GitLab authenticates a **token**, not a person, and the wrapper holds all twelve PATs. A recorded approval therefore proves that two NAMES consented, not that two PEOPLE did. Two additive controls raise that bar; neither changes an existing gate's decision.

- **Durable local audit (append-only).** Every identity-bearing subcommand (`mr-approve`, `mr-unapprove`, `mr-comment`, `mr-note-edit`, `mr-merge`, `mr-create`, `mr-close`, `issue-comment`, `issue-status`) appends an `attempt` record **before its first API call** — UTC timestamp, subcommand, claimed identity, invoking session id (`OPENCODE_SESSION_ID` / `CLAUDE_CODE_SESSION_ID` / `CLAUDE_SESSION_ID` / `OELITE_SESSION_ID`), and the target (project path plus MR `!iid` or issue `#iid`) — and an `outcome` record (`ok` / `failed`) after the call. A killed process or a failed request still leaves the attempt on disk.
- **Location and permissions.** `$OELITE_IDENTITY_AUDIT` when set, otherwise `$XDG_STATE_HOME/oelite/identity-audit.log` (default `~/.local/state/oelite/identity-audit.log`). The directory is created `0700` and the file `0600`.
- **No secret material.** The writers accept only the enumerated fields; note/MR bodies, request headers and PAT values never reach the log. `identity-audit [--last N] [--identity NAME] [--target SUBSTRING]` prints a value-free table and dispatches before the PAT loader, so a query makes no network request.
- **Fail closed when unauditable.** If the audit record cannot be written, the identity-bearing action refuses (`identity_audit_unavailable`) before any request. An unaudited consent action is not permitted.
+ **Fail closed when unauditable.** If the audit record cannot be written, the identity-bearing action refuses (`identity_audit_unavailable`) before any request. An unaudited consent action is not permitted.
+ **Target must be a regular file.** The audit writer refuses to record to any target that is not a regular file (device `/dev/null`, FIFO, directory, or symlink). A caller who sets `OELITE_IDENTITY_AUDIT` to such a target will have their action refused, so discarding the record is never silently accepted (Maya 142804 / #254). The refusal is atomic: `O_NOFOLLOW` prevents following symlinks, and the open uses `O_NONBLOCK` so a FIFO cannot block the wrapper.
- **Author-identity refusal.** `mr-approve` reads the MR author with the acting PAT and refuses (`author_identity_refused`) when the claimed identity **is** the MR author, before any approve request. An unreadable or author-less MR refuses (`author_unverified`); an unverified author is never treated as "not the author". `mr-comment` is deliberately **not** author-restricted so an author can post a disclosure.
+ **Author-identity refusal.** `mr-approve` reads the MR author with the acting PAT and refuses (`author_identity_refused`) when the claimed identity **is** the MR author, before any approve request. An unreadable or author-less MR refuses (`author_unverified`); an unverified author is never treated as "not the author". `mr-comment` is deliberately **not** author-restricted so an author can post a disclosure.
+ **Non-emma mr-merge refusal (Grace/Maya review of !280).** A non-emma identity attempting `mr-merge` is now refused before any API request, and the refusal itself writes a durable attempt+outcome pair naming the claimed identity and target. A legitimate emma merge records its own pair in `cmd_mr_merge`; this path adds records only for the refusal and never double-records. The field admission rules (enumerated subcommands, token-shaped identity and target) also apply, so free-form prose cannot be smuggled into the audit record.
- **Usage.** `identity-audit` is a forensic read-back, not a consent proof: it records who *claimed* which identity from which session. Consent still rests on the exact-head approvals and verdicts above.
- **Scope limitation (not AC1-complete).** Issue #254 AC1 as written asks the wrapper to refuse a cross-identity attempt before any API call. The wrapper **cannot verify a caller's real identity**: any process that holds another identity's PAT can act as that identity. What it does enforce is that named reviewers other than the MR author consent, that non-emma merges are refused, and that every attempt (including a refused one) is durably recorded with the claimed identity and session. Impersonation is therefore visible and attributable after the fact — not prevented. Do not describe this as identity verification.
- **Cross-references.** Incident records: apex `!679` note 141428, apex `!680` note 142419, issue #254 notes 142434/142659.

### 1.9.14 Dispatch briefs must specify the verdict token form (#273)

A review dispatch that bans verdict vocabulary without prescribing the verdict LINE makes a reviewer's refusal invisible to the gate. This happened on !297: a brief banned the words "withheld, hold, pass, approved, …" and told reviewers to "state the objection above the line and end with the same SHA" — so a correct, well-evidenced objection (note 150587) carried no recognised token and was **inert prose**: the gate read `Approvals: recorded (2 recorded, exact-head)` with no verdict deficit and treated the MR as one green pipeline from merge-ready.

**Every review dispatch MUST contain this instruction verbatim (or stricter):**

> The **last line** is exactly one of `PASS at <40-hex>` or `HOLD at <40-hex>`, with nothing after it. The token appears **only** on that line. The body must contain no verdict vocabulary — no "withheld", "approved", "not approved", "no approval", "holders", "no verdict".

The distinction a brief must preserve: **prose must not carry tokens; the verdict line must.** Banning the vocabulary without specifying the line is the defect this section prevents. Where a dispatch template is reused, the instruction lives in the template (AGENTS.md § "SUBAGENT DELEGATION RULE"), not in each brief.

---

### 1.9.15 The one statement model (#295 — #242 + #267 + #284 + #292)

The verdict classifier recognises **one statement model**, specified once here. Four defects in one week shared one root cause: classification was per physical line with strict token matching, so documented text read as consent, ordinary prose read as a token, a valid scoped clear was voided by later narration, and a hard-wrapped retraction created no record. The model below fixes all four in one place; fixing any of them independently undoes the others (#292 itself says so).

**What counts as one statement.** A note's text is split into (a) **fenced blocks** (``` / ~~~, including block-quoted fences), (b) **paragraphs** — maximal runs of consecutive non-blank, non-fenced lines joined into ONE statement for withheld-phrase matching (#292: a hard-wrapped retraction whose consent object and withhold word land on separate physical lines still withholds; the same words in two paragraphs do not), and (c) **physical lines** for verdict-token parsing (LEADING token / `Verdict:` label / bare `Verdict` label), which stays line-anchored so an explicit blocking token is classified exactly as before.

**Exclusions (documentation, never a decision).** Verdict-like text inside a fenced block, wholly inside inline code spans, or inside quotation marks is **ignored** — and the gate **says it ignored it**: each ignore emits a machine-readable `VERDICT-NOTE ignored-* note <id> line <n> -- <excerpt>` record after the gate's decision line, so silence is never indistinguishable from absence (#267). Inline-code masking keeps the standing carve-out: masking never erases an anchor of an otherwise-real retraction (a paragraph carrying prose outside its code spans is judged on the plain text, #292), and a backticked full SHA stays scope-visible. Two boundaries preserve safety: a QUOTED **withholding** token still withholds (the ignore rules never swallow a withhold), and the MR **author's own** verdict-shaped quoted/inline note is still surfaced as `SELF_VERDICT_DEFECTIVE` (#217 D2 / Grace 133467) — a provenance defect, never silently dropped. For a reviewer note, a quoted or inline-code-only CLEAR is ignored (it can never clear; refusing it as ambiguous only poisoned notes that quoted their own earlier verdict line).

**Ordinary prose never makes a note ambiguous (#284).** Prose outside a verdict statement ("The suite passed", "my hold was scoped") is not a verdict; a note with ONE line-anchored verdict statement plus ordinary prose elsewhere is recognised and governs (the #190a restatement rule and the paragraph model carry this).

**Descriptive withheld-phrase prose after a leading clear (#242 — remedy evolved across Maya HOLDs 164205/164324 and Grace HOLDs 164255/164308/164342/164367).** When a note's FIRST non-empty line is a bare scoped clearing verdict at the reviewed head, later prose does **not** void the clear only when **every withhold-word occurrence** in the paragraph is accounted, with **tight local adjacency** (Maya HOLD 164324 / Grace HOLD 164342): the accounting unit is the withhold **word** (`withheld|withholding|withholds|withhold|hold` — including the base verb and bare `hold`; `WITHHELD_PHRASE`'s lazy span bridges two occurrences into one match, which let a comma-joined mix inside one sentence — "no longer withheld for the billing gap, but withheld for the new secrets findings" — swallow the live occurrence), and an occurrence is descriptive only when

  - **lifted**: the marker ends immediately before the word ("no longer withheld", "not any longer withheld", "no longer hold/withhold") or `no longer` opens immediately after it ("withheld no longer") — the #242 evidence shape; a windowed search reached a NEIGHBOURING occurrence's construction, so the adjacency is local by construction; or
  - **scoped to a different full 40-hex head**: the word is immediately followed by `at <other-sha>` **and the scope ENDS the sentence** — nothing but closing punctuation may follow ("approval withheld at <sha-b>." qualifies; a live continuation — "and here", "though resolved here pending the new scan", Grace 164367 class C / Maya N4/N9 — keeps the occurrence live; a SHA merely cited later — "until the fix reviewed at <sha> lands" — is NOT the withhold's scope).

Descriptiveness is evaluated **per sentence** (`.`, `;`, `:`, `!`, `?` bound a sentence — a colon-joined mix does not split, Grace 164342 N4); a sentence or paragraph mixing a lift with a live keep-back **withholds** — the live occurrence wins, fail closed. With a leading clear the examination extends to **consent-object-less keep-backs** ("However, still withholding on the new billing defect", "I withhold on Y") the structural rule used to skip (Maya 164343 remedy b); accepted, documented cost: benign "on hold" prose in a note that leads with a scoped clear now withholds too. Both branches are ANNOTATED, never silent. The LINE path folds with a TOKEN-context map (homoglyph-true, uppercase-oriented: н/Н/Η/η/һ→H, ο/Ο/о/О→O, е/Е→E, а/А→A, с/С→C, р/Р→P, х/Х→X, у/У→Y, і/І→I, ѕ/Ѕ→S, ј/Ј→J, л/Л→L, д/Д→D, ν→V — Maya HOLD 164569): a lookalike WITHHOLDING token (нOLD, ΗOLD) is classified and withholds — the safe direction — while a lookalike CLEAR never clears (folding the verdict-token path wholesale could bind a scope from a confusable hex), and a line whose token-fold changed it is always annotated: `VERDICT-NOTE prose-withhold …` when the prose withholds, `VERDICT-NOTE descriptive-withheld-prose …` when the rule fires. The fold vocabulary extends to the BLOCKED/CONDITIONAL/CHANGES-REQUESTED token homoglyphs (В/К/Κ/Т/τ and the lunate sigma Ϲ — Maya HOLD 164664 R8-H1) and the retraction-word shapes (`withΗeld`, Maya 164664 R8-H2); **the fold runs BEFORE NFKC**, because NFKC normalises Ϲ to Σ, which would hide the lookalike from a post-NFKC map; Ϲ maps to C (it is a C homoglyph, not S). Descriptiveness requires **at least ONE accounted occurrence** — a keep-back whose folded shape is a withholding token (ВLOCKED, ϹHANGES REQUESTED) contains none and is never vacuously "descriptive". Invalid lookalikes are documented as correct: Κ/Τ at the C position of CONDITIONAL fold to non-words, so inert is right. The #291 closing rule is unchanged (the FINAL bare scoped clear treats earlier prose as descriptive, unconditionally — the clear is the reviewer's last word). Token-led withholding (`## HOLD`) is never affected, and two distinct verdict statements still fail closed as ambiguous.

**Refusal diagnostic (#242).** When a withheld-phrase prose note withholds (prose-only-withhold), the gate's stderr prints `[DETAIL] #242 withheld phrase at note <id> line <n>: <excerpt>` so the refusal names WHERE the withhold came from, not just which note. The machine refusal line stays three-field (note, reviewer).

**Test discipline.** Every new case is tested PAIRED with a prior scoped clear so displacement is observable, and every inert case carries a pair-control proving it does not displace the clear and creates no consent of its own (test-verdict-gate.sh `S295-*`).

## 2. Team Identity Registry

Every team member has a unique GitLab identity. AI agents commit under the team member's GitLab identity configured in their worktree — **never under the AI executor's own name**. All GitLab operations (comments, MRs, approvals) use the configured team member's personal access token (PAT).

| Agent | Role | GitLab Username | Email | GitLab User ID |
|-------|------|-----------------|-------|----------------|
| Emma | Product & Delivery Coordinator | emma.phanes | emma@phanes.ltd | 7 |
| Marcus | Principal Software Architect | marcus.phanes | marcus@phanes.ltd | 8 |
| Daniel | Senior Backend Engineer | daniel.phanes | daniel@phanes.ltd | 6 |
| Sophia | Senior Frontend Engineer | sophia.phanes | sophia@phanes.ltd | 9 |
| Jonathan | Lead UX Designer | jonathan.phanes | jonathan@phanes.ltd | 10 |
| Olivia | QA & Test Automation Lead | olivia.phanes | olivia@phanes.ltd | 11 |
| Ethan | DevOps & Reliability Engineer | ethan.phanes | ethan@phanes.ltd | 12 |
| Maya | Security Engineer | maya.phanes | maya@phanes.ltd | 13 |
| Victor | Data & Performance Engineer | victor.phanes | victor@phanes.ltd | 14 |
| Grace | Lead Backend Code Reviewer | grace.phanes | grace@phanes.ltd | 15 |
| Felix | Lead Frontend Code Reviewer | felix.phanes | felix@phanes.ltd | 16 |
| Isabella | Business Analyst & Documentation Lead | isabella.phanes | isabella@phanes.ltd | 17 |

### Identity Rules

- Each agent uses **their own PAT** for all GitLab API operations. No sharing.
- Git `user.name` and `user.email` in worktrees are set to the agent's identity from the table above.
- Human developers use their own GitLab identity. The same workflow rules apply.
- Commits from agents appear under the agent's GitLab username (e.g., `daniel.phanes`, `sophia.phanes`).

---

## 3. Git Flow: Branch Strategy

### 2.1 Permanent Branches

| Branch | Purpose | Who Commits |
|--------|---------|-------------|
| `develop` | Integration branch. All MRs target this. Auto-deploys to the dev environment. | Only via merged MRs. Never direct commits. |
| `uat` | Release-candidate branch. Deploys to the UAT k8s cluster (`oelite-uat`). | Only via promotion MRs from `develop`. Never direct commits. |
| `main` | Production-ready releases. Deploys to the Production k8s cluster (`oelite-prod`). | Only via promotion MRs from `uat`. Never direct commits. |

### 2.1.1 Protected Branches (Server-Side Enforcement)

**GitLab protected branches MUST be configured for `develop`, `uat`, and `main`** as a second layer of defense beyond the pre-commit hook:

- `develop`: Protected against direct pushes. Only MR merges allowed. Allows force push? **No**.
- `uat`: Protected against direct pushes. Only MR merges from `develop` allowed (CI gate enforces source branch — §2.1.2). Allows force push? **No**.
- `main`: Protected against direct pushes. Only MR merges from `uat` allowed (CI gate enforces source branch — §2.1.2). Allows force push? **No**.

This prevents accidental direct commits even if an agent bypasses the pre-commit hook. Configure in GitLab: **Settings > Repository > Protected Branches**.

#### Protected-branch setup runbook (per repo — owner: Ethan, at repo provisioning)

| Setting | `develop` | `uat` | `main` |
|---------|-----------|-------|--------|
| Allowed to merge | Reviewers/Maintainers | Ethan, Emma | Ethan or human owner |
| Allowed to push and merge | No one (MR only) | No one (MR only) | No one (MR only) |
| Allowed to force push | No | No | No |
| Pipelines must succeed | Yes | Yes | Yes |
| Approvals required | 2 (per change type, §7.3); reset-on-push = true | 2 (+ reset-on-push = true) | 2 (+ reset-on-push = true) |

**Local enforcement:** `worktree-create` creates new branches with `--no-track` and installs executable `pre-commit` and `pre-push` hooks in Git's shared hooks directory. If a required hook conflicts with an existing hook, or Git uses a custom hooks directory, the command refuses and leaves the existing setup intact. The pre-push hook blocks every update or deletion targeting `develop`, `uat`, `main`, or `master`, and rejects branch updates whose fast-forward ancestry cannot be verified from local objects. It does not contact the remote. Fetch the remote tip before retrying an update whose ancestry is unknown.

The installer stages missing hooks before making either active. If installation fails, it rolls back only hooks it added and still owns. A failure after checkout creation returns nonzero and reports the incomplete checkout; do not use it until a maintainer reconciles the failure. Cooperating installers serialize on `<git-common-dir>/.oelite-hooks.lock`, a lock directory beside the common `hooks/` directory. Installers fail closed while it exists and never remove a lock acquired by another installer. The lock does not make the hook pair atomically visible: between publication of `pre-commit` and `pre-push` only one hook is active. It also covers only these cooperating wrapper installers, not arbitrary Git or editor processes.

**Stale lock recovery (maintainer only):** A lock left by an interrupted or failed installer blocks subsequent installs. Before removing it, confirm that no `oelite-gitlab.sh` wrapper installer process is running on the machine and that no `.oelite-hooks.XXXXXX` staging directory inside the common `hooks/` directory is mid-publication. Evidence/staging directories are preserved alongside the lock when the installer cannot safely clean up; inspect them before removal if useful. Once both checks are clear, remove `<git-common-dir>/.oelite-hooks.lock` by hand, then re-run the installer. Do not remove another installer's lock to unblock a concurrent run.

`push-check` verifies the current branch's upstream and requires the effective `push.default` value to be exactly `nothing`. `worktree-create` sets `push.default=nothing` in the worktree-scoped configuration, so a bare `git push` in an agent worktree always fails closed regardless of repository- or user-level settings (#220), and refuses unsafe remote push overrides rather than rewriting them. Configure the main checkout explicitly with `git config push.default nothing`. This keeps the destination choice explicit at push time.

**First publication remains unsupported by `push-check`:** It requires both a matching `origin/<branch>` upstream and an existing local `refs/remotes/origin/<branch>`. It cannot approve the first publication of an unpublished feature branch. This change adds no publication procedure or automation.

**Server enforcement:** Client-side hooks do not replace GitLab branch protection. A project maintainer must use **Settings > Repository > Branch rules**, open each protected branch's rule, set **Allowed to push and merge** to **No one**, and turn **Allow force push** off. Include `master` if the repository still uses it, and check for overlapping rules that grant push access. If the wrapper cannot configure these permissions, route the change to the maintainer through that UI; do not substitute a raw API call. Verify branch permissions with `scripts/oelite-gitlab.sh protected-branch-show <project> <agent> <branch>` and in the GitLab UI. Use offline hook fixtures for local verification; do not probe a live protected branch with a push.

### 2.1.2 Branch Promotion & Deployment Gates (Hard Gate)

**This is a non-negotiable gate. No environment is deployed from the wrong branch, and no environment is skipped.**

CI/CD pipelines deploy Docker images directly to the UAT and Production k8s clusters (see `infrastructure/oelite-stack/README.md`). To guarantee that every change passes through dev → UAT → Production in order, the promotion chain is machine-enforced:

```
feature/* ──MR──▶ develop ──promotion MR──▶ uat ──release MR──▶ main
   dev deploy      (CI)        UAT deploy      (gates)     PROD deploy (manual)
```

#### Rules

1. **Promotion MRs only.** MRs targeting `uat` MUST originate from `develop`. MRs targeting `main` MUST originate from `uat`. Feature branches, hotfix branches, and any other source MUST NOT target `uat` or `main` directly.
2. **CI-enforced branch gating.** Every deploy job MUST declare an explicit `rules:` clause bound to its branch and a GitLab `environment:` declaration. A deploy job that has no branch rule MUST NOT exist. A manual button on the wrong branch must never appear.
3. **UAT soak gate.** A `uat → main` release MR MUST NOT be merged until: (a) the UAT deployment pipeline on the `uat` branch is green, (b) the UAT health check passed (`./oelite-stack.sh cluster UAT health` or the service health endpoint), and (c) Olivia/Isabella validation is recorded on the release issue. This is the deployment analogue of the Olivia-before-`Ready to Merge` chain (§8.3). (health checks defined in DEPLOYMENT-OBSERVABILITY-STANDARD.md §3) (minimum one business day of UAT residency, as defined in DEPLOYMENT-OBSERVABILITY-STANDARD.md §3.2)
4. **Artifact continuity.** Docker images are built ONCE (tagged with the commit SHA) when the MR merges into `develop`. `deploy_uat` and `deploy_prod` deploy that exact SHA tag — never rebuild per environment. `deploy_prod` MUST fail if the image SHA was not previously deployed to UAT. This makes it structurally impossible for code to reach Production that never passed UAT. Canonical implementation: `coding-standards/scripts/verify-uat-deployed.sh` (backends: `kubectl` | `gitlab`; self-test via `--test`). The gitlab backend is hardened (issue #195, kortex !499): paginated `per_page=100` + `X-Next-Page` walk under a bounded page cap, hex SHA shape validation before any interpolation, and an exact JSON `"sha"` field match — all failure paths exit 1 (fail closed). Consuming CI jobs pin the image to `alpine:3.22.2` with bash+curl presence checks.

   **Consequence — production promotion requires a UAT-verified SHA.** A merge-commit `main` SHA is new and was never the UAT-soaked SHA, so per this rule it must not deploy. Production promotion therefore requires a fast-forward of a UAT-verified SHA, or a documented manual prod deploy path that itself checks the deployed image SHA against the UAT-verified SHA and records that check on the release issue.

5. **Traceability.** Promotion MRs MUST reference a release issue (e.g., `[REL-00X] Promote to UAT — sprint N release`) created via `issue-create`. Use the Release Promotion MR template (`ISSUE-MR-TEMPLATES.md` §5.1).
6. **Ownership.** Promotion MRs are created by **Ethan** (or Emma) via `scripts/oelite-gitlab.sh mr-create <project> ethan develop uat "..."`. Implementing agents never create promotion MRs.
7. **Mandatory-integration config gate (fail closed before apply).** A deploy job for a product with a mandatory IAM integration (Origin Auth authority/provisioning; normative engineering rule: `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` §8.5) MUST verify, **before** any `kubectl apply`/rollout or workload mutation, that the IAM integration configuration is present and complete for the target environment, and MUST fail the job when it is absent or incomplete. The check verifies presence and shape of the declared keys only: it prints key names and a pass/fail per key, and never a value (no secret, endpoint credential or token is echoed). A deploy job that would apply a release with the integration configuration missing, or with an enable/cutover boolean set to disable it, is prohibited. The runtime counterpart is the startup guard (§8.5 item 2): the deploy gate catches the absence before the rollout, startup catches it before serving. Observability evidence and the gating matrix: `DEPLOYMENT-OBSERVABILITY-STANDARD.md` §3.1a. This gate is an additional precondition in the same `deploy_uat`/`deploy_prod` job chain as rule 4 (`verify-uat-deployed.sh`) and does not replace it.

#### Hotfix path (rule 6a)

For a Critical production incident, the hotfix path is:

1. Branch `hotfix/<BUG-XXX>-<short-description>` **from `develop`** (never from `main` or `uat`).
2. Fix in a worktree per the standard protocol (§4); the fix MR targets `develop` and passes the normal review chain.
3. After the fix merges to `develop`, promote through the **same chain** — `develop → uat → main` via promotion MRs. Hotfixes never target `uat`/`main` directly.
4. **UAT soak compression**: the UAT soak gate (rule 3) MAY be compressed only with **explicit human business-owner authorization recorded on the release issue**. It is never skipped silently; an unauthorized skip is a workflow violation.
5. If Production is already affected, execute the rollback standard (§2.1.3) in parallel with the hotfix chain.

### 2.1.3 Rollback Standard

Every deployable service MUST support rollback to the last known-good release:

| Rule | Detail |
|------|--------|
| **Immutable tags** | Deploy by immutable SHA-tagged image only (§2.1.2 rule 4). Never deploy `latest` or mutable tags to `uat`/`main` environments. |
| **Rollback procedure** | `kubectl --kubeconfig <env-kubeconfig> -n <namespace> rollout undo deploy/<name>` — restores the previous ReplicaSet. Verify with `kubectl rollout status`. |
| **DB migrations** | Forward-only migrations REQUIRE a compensating migration before the release MR merges; the release issue (§8.7) records the migration + compensation pair. Never roll back an app past an unreversed breaking migration. |
| **Rollback authority** | Ethan executes rollbacks; the human business owner (or Emma's delegate) authorizes Production rollbacks. UAT rollbacks are at Ethan's discretion. |
| **Incident comms** | The release issue (§8.7) records what was rolled back, why, and the follow-up plan — this is the incident log of record. |

#### CI/CD deploy job requirements (machine enforcement)

```yaml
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

- `$CI_COMMIT_BRANCH == "uat"` / `"main"` is the machine gate: a manual Production button on any other branch simply never renders.
- `when: manual` alone is NOT a gate — it must always be paired with the branch rule.
- `environment:` declarations give GitLab Environments/Deploy Boards visibility of what is deployed where.

#### Promotion MR creation

```bash
# Release issue first (Issue-First applies to promotions too)
scripts/oelite-gitlab.sh issue-create oelite/<family>/<repo> ethan \
  "[REL-00X] Release sprint N to UAT" "<release notes>"

# Promote develop → uat
scripts/oelite-gitlab.sh mr-create oelite/<family>/<repo> ethan develop uat \
  "[REL-00X] Promote to UAT — sprint N release" "Refs #<release-iid>"

# After UAT validation recorded, promote uat → main
scripts/oelite-gitlab.sh mr-create oelite/<family>/<repo> ethan uat main \
  "[REL-00X] Release sprint N to Production" "Refs #<release-iid>"
```

#### Enforcement

| Scenario | Action |
|----------|--------|
| MR targeting `uat` from a non-`develop` source branch | CI gate job fails; reviewer MUST reject |
| MR targeting `main` from a non-`uat` source branch | CI gate job fails; reviewer MUST reject |
| `deploy_uat` job without branch `rules:` | Prohibited — `.gitlab-ci.yml` is a gated file (§4.2); reviewer MUST reject |
| `uat → main` MR merged without UAT validation recorded | Release issue NOT closed; escalation to Emma |
| Production deploy of an SHA never deployed to UAT | `verify-uat-deployed.sh` fails the pipeline; deploy blocked |
| Deploy to UAT/Production with IAM integration configuration absent/incomplete, or with an enable/cutover boolean off (rule 7) | Deploy gate job fails closed before any apply; reviewer MUST reject; product non-conformant under `19-M2M-INTEGRATION-STANDARD.md` §8.5 |
| Direct push to `uat` or `main` | Blocked by GitLab protected branches (§2.1.1) |

### 2.2 Feature Branches

Feature branches are where all development happens. Naming convention:

```
feature/<issue-ref>-<short-description>
```

**Examples:**

```
feature/US-001-auth-token-refresh
feature/OE-142-product-catalog-api
feature/BUG-089-fix-cascade-update-loop
feature/US-015-checkout-payment-flow
```

**Rules:**

- Lowercase letters, hyphens, no spaces.
- Always prefixed with `feature/`.
- Include the issue reference (US-XXX, OE-XXX, BUG-XXX) for traceability.
- Short description: 2-5 words, hyphen-separated.

### 2.3 Review Branches

Review branches are created for reviewers who need to run tests or inspect code in a worktree:

```
review/<agent-name>-<feature-branch-name>
```

**Example:**

```
review/grace-US-001-auth-token-refresh
review/felix-US-015-checkout-payment-flow
```

### 2.4 Branch Lifecycle (MR-Centric Model)

```
1. Create feature branch from latest origin/develop
2. Work in worktree (agent) or local checkout (human)
3. Commit with conventional messages
4. Push feature branch to origin
5. Create MR targeting develop
6. Reviewer reviews, approves or requests changes
7. If changes requested: agent fixes, pushes, reviewer re-reviews
8. On approval + CI green: MR auto-merges, feature branch auto-deleted
9. Agent syncs local develop: scripts/oelite-gitlab.sh worktree-sync
```

---

## 4. Worktree Protocol

Git worktrees allow multiple agents to work on the same repo simultaneously, each in their own isolated directory with their own branch.

### 3.1 Worktree Location

All worktrees live inside the repo under `.worktrees/`:

```
<repo>/.worktrees/<agent-name>/
```

**Example:**

```
helios/core/.worktrees/daniel/
helios/nexus/.worktrees/marcus-18/
jupiter/ec-nx-01/.worktrees/sophia/
uranus/origin-auth/.worktrees/maya/
```

### 3.2 One Worktree Per Agent+Issue

Each agent gets **ONE worktree per issue** per repo. The worktree path includes the issue number to enable parallel work on non-blocking tickets:

```
<repo>/.worktrees/<agent>-<issue>/
```

**Examples:**

```
helios/core/.worktrees/daniel-42/       # Daniel working on issue #42
helios/core/.worktrees/daniel-57/       # Daniel working on issue #57 (parallel)
helios/nexus/.worktrees/marcus-18/      # Marcus working on issue #18
jupiter/ec-nx-01/.worktrees/sophia-15/  # Sophia working on issue #15
```

If an agent needs to work on a second task in the same repo, they create a **second worktree** with a different issue number. This enables parallel same-agent work without conflicts.

**Legacy mode** (`--no-issue`): For work that genuinely does not require an issue ticket (spikes, experiments), use `--no-issue` to fall back to the agent-name-only path (`.worktrees/<agent>/`). Only one legacy worktree per agent per repo is allowed.

### 3.3 Per-Worktree Git Config

When a worktree is created, git config is set for that worktree only:

```bash
git config user.name "daniel.phanes"
git config user.email "daniel@phanes.ltd"
```

This ensures commits are attributed to the correct agent regardless of the host machine's global git config.

### 3.4 Worktree Lifecycle (MR-Centric Model)

```
1. SYNC      scripts/oelite-gitlab.sh worktree-sync (safe — does NOT checkout develop)
2. CREATE    scripts/oelite-gitlab.sh worktree-create <agent> <branch> --issue <iid>
             → Creates .worktrees/<agent>-<iid>/ with auto-generated .oe-scope
             → Pre-commit hook installed automatically (worktree + branch guard)
2.5 SCOPE    scripts/oelite-gitlab.sh oe-scope <agent>-<iid> --task-type <type> --desc "<desc>"
3. WORK      cd .worktrees/<agent>-<iid>/ && make changes && commit
             → After compaction: cat .oe-scope to restore context
4. PUSH      git push origin <branch>
5. MR        scripts/oelite-gitlab.sh mr-create <project> <agent> <source-branch> develop "<title>" "[description]"
6. REVIEW    Reviewer reviews → approves or requests changes
7. FIX       If changes requested: fix in worktree → push → re-review
8. MERGE     Auto-merge on approval + CI green (GitLab)
8.5 VERIFY   scripts/oelite-gitlab.sh mr-status <project> <mr-iid>   # MUST show: merged
9. CLEANUP   ⛔ HYGIENE GATE: scripts/oelite-gitlab.sh worktree-cleanup <worktree-id>
             → Removes .worktrees/<agent>-<iid>/ and local feature branch
             → Prunes any prunable orphans
             → See §1.8 for rationale and enforcement
10. SYNC     scripts/oelite-gitlab.sh worktree-sync (prepare for next task)
```

**Step 9 is a hard gate.** An agent MUST NOT proceed to step 10 (or start the next task) without running `worktree-cleanup`. See §1.8 for full rationale.

### 3.5 Stale Worktree Policy

Worktrees with no commits in more than 24 hours are flagged for cleanup. Emma coordinates with the assigned agent to either:

- Resume work and make a commit, or
- Remove the worktree and reassign the task.

**Identifying stale worktrees:**

```bash
scripts/oelite-gitlab.sh worktree-list
```

Review the output for worktrees with no recent activity. If a worktree is stale, remove it:

```bash
scripts/oelite-gitlab.sh worktree-cleanup <worktree-id>
```

### 3.6 Forbidden: Native IDE/AI Worktree Tools (Hard Gate)

**AI agents MUST NOT use built-in worktree tools** (Claude Code `EnterWorktree`, OpenCode worktree, VS Code worktree, or any other IDE-native worktree mechanism).

These tools create worktrees under `.claude/worktrees/` or equivalent paths that:
- Bypass OElite naming conventions (no `<role>-<iid>` pattern)
- Lack `.oe-scope` context anchors (breaks compaction resilience)
- Skip owner DNA setup (`<role>@phanes.ltd` not configured)
- Omit pre-commit hook enforcement (worktree + branch protection)
- Are invisible to `oelite-gitlab.sh worktree-list` and related management commands
- Are unknown to the rest of the team — no one can tell who owns what

**The only valid worktree creation command:**

```bash
scripts/oelite-gitlab.sh worktree-create <agent> <branch> --issue <iid>
```

**Enforcement:**
- The OElite guard (`oelite-guard.sh`) blocks code edits in `.claude/worktrees/` and other non-OElite paths — work created there is rejected at write time
- Agents spawning subagents MUST include in the subagent prompt: `"NEVER use EnterWorktree or any built-in worktree tool. Only use oelite-gitlab.sh worktree-create."`
- Stale `.claude/worktrees/` entries should be cleaned up when discovered, and the root cause eliminated (ensure subagent prompts forbid the tool)

---

## 5. Parallel Development Rules

### 4.1 Directory-Level Ownership

Emma assigns directory scopes per task to prevent conflicts. Each agent works only within their assigned scope.

**Example assignment:**

```
Daniel: helios/core/OElite.Common.Platform/Biz/Products/
        helios/core/OElite.Services/Products/
        helios/core/OElite.Data.Platform/Products/
Sophia: jupiter/ec-nx-01/src/app/products/
        jupiter/ec-nx-01/src/components/products/
```

### 4.2 Shared Files (Gated)

Some files are shared across the codebase and can only be modified by **one agent at a time**. Emma serializes access to these files.

**Gated files include:**

- `Program.cs` / `Startup.cs`
- `docker-compose*.yml`
- `Dockerfile`
- `.gitlab-ci.yml`
- `global.json`
- `NuGet.config`
- Shared interfaces (e.g., `IOEliteService.cs`, `BaseEntity.cs`)
- `AGENTS.md` / `CLAUDE.md` / `README.md`
- `.ai/standards/` files (deviation-only repos only)
- `.editorconfig`
- Solution files (`.sln`)

**Rule:** If you need to modify a gated file, check with Emma first. She will coordinate who goes first and ensure no conflicts.

### 4.3 Working with the Main `develop` Branch

AI agents **NEVER** work directly on `develop` in the main directory. All agent work happens in worktrees on feature branches. Code enters `develop` through GitLab MRs:

```bash
# WRONG - agent working directly on develop in main dir
cd /path/to/repo
git checkout develop
# make changes...

# CORRECT - agent works in worktree, pushes, creates MR
scripts/oelite-gitlab.sh worktree-create daniel feature/US-001-auth-token-refresh --issue 42
cd .worktrees/daniel-42/
# make changes, commit...
git push origin feature/US-001-auth-token-refresh
# Then create MR via GitLab (auto-merges on approval + CI green)
```

The **MR-Centric** model ensures all code is reviewed before merging:
1. Agent branches from latest `origin/develop`
2. Agent works in worktree, commits, pushes feature branch
3. Agent creates MR targeting `develop`
4. Reviewer reviews → approves or requests changes
5. On approval + CI green: GitLab auto-merges and auto-deletes feature branch

### 4.4 Keeping Feature Branch Up-to-Date

To minimize merge conflicts, agents should keep their feature branch up-to-date with `origin/develop`:

```bash
# In worktree: fetch latest develop
git fetch origin develop

# Rebase feature branch onto latest develop (resolve conflicts if any)
git checkout <branch>
git rebase origin/develop
# Resolve conflicts in worktree if needed:
#   git add <resolved-files> && git rebase --continue
```

### 4.5 Conflict Resolution During Rebase

If the human (or another merged agent) has changed the same files the agent is working on, the rebase will report conflicts:

```
CONFLICT (content): Merge conflict in OElite.Common.Platform/Biz/Products/Product.cs
```

The agent resolves conflicts in their worktree:

```bash
# Edit the conflicted file to resolve
# Then:
git add <resolved-files>
git rebase --continue
```

If conflicts are complex, the agent should check what changed on `develop` before resolving:

```bash
git log --oneline origin/develop...HEAD
```

---

## 6. Human + AI Collaboration

### 6.1 Human Developers

Human developers work however they prefer. Direct commits on `develop`, feature branches, anything goes. The only requirement: **all code enters `develop` through MRs**, same as agents.

### 6.2 AI Agents

AI agents follow strict worktree protocol. They never touch the main working directory's branch. Every change goes through:

1. Sync local `develop` with remote
2. Worktree creation
3. Feature branch work
4. Push feature branch to remote
5. Create MR targeting `develop`
6. Review and approval (reviewer comments, agent fixes if needed)
7. GitLab auto-merges on approval + CI green (feature branch auto-deleted)
8. Sync local `develop` for next task
9. Worktree cleanup

### 6.3 Same Rules for Everyone

All code enters `develop` through MRs. Human or AI, the review process is identical:

- MR must pass CI pipeline
- Required reviewers must approve
- No self-merging without review (unless explicitly authorized by Emma)
- GitLab auto-merges on approval + CI green (feature branch auto-deleted)

### 6.4 Visibility

Humans see agent commits under agent names in git log and GitLab. For example:

```
commit abc1234
Author: daniel.phanes <daniel@phanes.ltd>
Date:   Fri Jun 14 10:30:00 2026 +0000

    Add token refresh endpoint for API clients
```

GitLab shows the commit under `daniel.phanes`'s profile. MRs created by agents appear as created by the agent's GitLab account. When the MR is approved and CI passes, GitLab auto-merges the change and auto-deletes the source branch.

### 6.5 Human on `develop` + Agent Worktrees: The MR-Centric Sync Protocol

The human developer works directly on `develop` in the main working directory. AI agents work in `.worktrees/<agent>/` on feature branches. All code enters `develop` through GitLab MRs — whether from humans or agents.

#### Why This Works

Git worktrees have **independent working directories and indexes**. When the human commits and pushes to `develop`:
- The main working directory updates normally.
- Agent worktrees are **untouched**. Their files, staging area, and branch pointer remain exactly as they were.
- No agent process is interrupted. No files change under any agent.
- Multiple agents can be working simultaneously — none are affected.

The coordination happens via **GitLab MRs**. Agents push their feature branch, create an MR, and the MR is reviewed and merged via GitLab. After MR merges, agents refresh `origin/develop` via `worktree-sync`; checked-out or divergent local `develop` remains unchanged.

#### The Two Sync Points

Agents sync at exactly **two moments** during every task:

| Sync Point | When | Why |
|------------|------|-----|
| **Before starting work** | After worktree creation, before first edit | Ensures the agent builds on the latest `develop`, not stale code |
| **After MR merged** | After GitLab auto-merges the MR | Ensures local `develop` is up-to-date for next task |

#### The Protocol

**Human developer** (normal workflow, no changes needed):

```bash
# Human works directly on develop — commits and pushes at will
cd /path/to/repo
git checkout develop
# ... edit files ...
git add . && git commit -m "Update shared interface"
git push origin develop
```

This is always safe. It never disrupts any agent worktree.

**Agent** (MR-Centric workflow):

```bash
# 1. Source environment
source scripts/oelite-gitlab-env.sh

# 2. Sync main develop with remote (start of task) — safe, does NOT checkout develop
scripts/oelite-gitlab.sh worktree-sync

# 3. Create worktree (replace 42 with actual issue number)
scripts/oelite-gitlab.sh worktree-create daniel feature/US-001-auth-token-refresh --issue 42

# 4. Work in the worktree
cd .worktrees/daniel-42/
# ... edit files, commit ...
# Pre-commit hook automatically enforces worktree isolation and branch protection

# 5. Push feature branch to remote
git push origin feature/US-001-auth-token-refresh

# 6. Create MR targeting develop
scripts/oelite-gitlab.sh mr-create <project> daniel feature/US-001-auth-token-refresh develop "Add token refresh endpoint"

# 7. Wait for reviewer feedback
# If changes requested: fix in worktree → push → re-review

# 8. After MR approved + CI green: GitLab auto-merges
# Clean up worktree
scripts/oelite-gitlab.sh worktree-remove daniel-42

# 9. Sync local develop for next task
scripts/oelite-gitlab.sh worktree-sync
```

#### What If the Human Has Uncommitted Changes?

The human's uncommitted changes in the main working directory do **not** block agents. Agents work in separate directories with separate indexes. The sync command only fetches from the **remote** `origin/develop`, not the local working directory. So:
- Human has uncommitted files in the main checkout → agents are unaffected.
- Human has committed locally but not pushed → agents won't see those changes until the human pushes.
- Human has pushed to `origin/develop` → agents see those changes on their next sync.

**Guideline for humans**: Commit and push to `develop` regularly so agents always have recent code to build on. Stale `develop` branches mean agents work on outdated code and face larger rebases later.

#### What If Multiple Agents Are Working?

Each agent works independently in their worktree and creates their own MR. GitLab handles concurrent MRs natively. When an MR is merged, the agent syncs their local `develop` before starting the next task:
- Agent A finishes → creates MR → reviewer approves → GitLab merges → Agent A syncs
- Agent B finishes → creates MR → reviewer approves → GitLab merges → Agent B syncs
No coordination is needed between agents for the merge step.

#### Conflict Resolution During Rebase

If the human (or another merged agent) has changed the same files the agent is working on, the rebase will report conflicts:

```
CONFLICT (content): Merge conflict in OElite.Common.Platform/Biz/Products/Product.cs
```

The agent resolves conflicts in their worktree:

```bash
# Edit the conflicted file to resolve
# Then:
git add <resolved-files>
git rebase --continue
git push origin <branch> --force-with-lease
```

If conflicts are complex, the agent should check what changed on `develop` before resolving:

```bash
git log --oneline origin/develop...HEAD
```

---

## 7. GitLab Integration

All project management happens in GitLab at https://code.phanes.ltd. The CLI tool `scripts/oelite-gitlab.sh` wraps the GitLab API using each agent's PAT.

### 7.1 Issues

- Issues are tracked in GitLab per project.
- Emma assigns issues to agents via `scripts/oelite-gitlab.sh issue-assign`.
- Agents comment on issues using their own PAT. Comments appear under the agent's GitLab identity.
- Issue state transitions are managed per the **Issue Lifecycle Protocol** (see §8 below).

### 7.2 Merge Requests

- MRs are created via `scripts/oelite-gitlab.sh mr-create` with the implementing agent's PAT.
- The MR description should reference the issue it addresses.
- Reviewers are assigned based on the workflow chain defined in `AGENTS.md`.

### 7.2.1 Citation Placement — Head-Commit Superset (BR-24-003 Support Pattern)

> **Citation placement — head-commit superset (BR-24-003 support pattern).** Because GitLab truncates `CI_MERGE_REQUEST_DESCRIPTION` at approximately 2048 characters, citation content read from the MR description is not reliable. For any MR whose pipeline validates cited rule IDs (e.g. the `validate-cited-rules` BR-24-003 gate), the MR **head commit message MUST carry the complete superset of rule citations required for the change** — every `BR-NN-NNN` ID and any required markers (e.g., the BR-24-049 "Maya review" marker). Additionally, the "Rulebook references" section of the MR description SHOULD list the same citations within the first ~2000 characters so they remain human-readable. Authors MUST NOT rely on citations placed deeper in the description; the gate computes `cited = head-commit-message ∪ MR description`, and only the head-commit component is deterministic. Applies to all MR pipelines in repos with citation gates; failure case: a fresh pipeline passes locally but fails (or silently omits citations) because the description was truncated.

**Root cause (proven 2026-10-26, origin-auth BR-24-003 wave):** GitLab truncates `CI_MERGE_REQUEST_DESCRIPTION` at ~2048 characters. The `validate-cited-rules` gate reads `cited = head_commit_message ∪ MR_description`, so citations placed deeper in the description are invisible to CI even when the snapshot is fresh (MR updated_at 12:57:14 → pipeline created 12:57:20 = fresh, just truncated). Reproduction: truncating the description at 2000/2048/2500 chars reproduces the pipeline's cited set exactly; 1024/4096 do not.

**Example head-commit trailer:**

```
Implement token introspection hardening

- Add tenant scoping to introspection endpoint
- Add revocation blacklist tests

Cited-Rules: BR-24-003, BR-24-049
```

**Enforcement:**

| Scenario | Action |
|----------|--------|
| MR citations appear only after character ~2048 of the description | Head commit MUST carry the full citation set (`Cited-Rules:` trailer) — the gate still passes |
| Head commit carries no citations and description is truncated | Gate silently omits citations — reviewer MUST reject the MR and require a `Cited-Rules:` head-commit trailer |
| Repo has no citation-validation CI gate | Pattern is recommended hygiene but not enforced |

### 7.2.2 Review-Time Tree-State Evidence (#283)

> **Mandatory for every review that pastes command output as evidence.** A
> reviewer must record the tree state behind any pasted result, because reviewers
> test from a checkout of the MR branch and that checkout can be contaminated by
> the author's uncommitted work if it shares the author's worktree.

**The hazard (#283, origin-auth !1563).** Reviewers historically tested from the
**author's** worktree (`.worktrees/<author>-<iid>`), so a green or red suite
result could measure the author's uncommitted work-in-progress rather than the
reviewed head — false evidence in either direction — and the ad-hoc mitigation
(moving the author's dirty files aside and restoring them) risked destroying work
that existed nowhere else.

**Rule (Option B — the mandatory minimum).** For every review note that carries
pasted command output, the reviewer MUST also paste:

```bash
git -C <review-checkout> rev-parse HEAD     # must equal the reviewed SHA on the MR
git -C <review-checkout> status --porcelain # MUST be empty (clean tree)
```

A non-empty `status --porcelain` means the result is **not** attributable to the
reviewed head — re-run from a clean tree at the reviewed SHA before posting.

**Preferred (Option C — where the platform allows).** Run the review from an
**isolated checkout at the reviewed SHA**, not the author's worktree:

```bash
git worktree add --detach /tmp/review-<iid> <reviewed-sha>
# ... run the suite in /tmp/review-<iid> ...
```

This removes the contamination hazard and the destruction risk entirely. The
reviewer's own `.worktrees/<reviewer>-<iid>` created at the branch head is an
acceptable isolated checkout provided `status --porcelain` is empty at test time.
Never test in the author's worktree while it is dirty.

**Author responsibility (Option A).** The MR author pushes the reviewed head and
leaves the worktree clean during the review window (`git status --porcelain`
empty at review request time). A dirty author worktree is not a valid review
target.

This section is the **single source of truth**; reviewer packs reference it and
MUST NOT restate it differently.

### 7.3 Approvals

- Reviewers approve via `scripts/oelite-gitlab.sh mr-approve` using their own PAT.
- Approval appears under the reviewer's GitLab identity.
- Required approvals depend on the change type (see workflow chains in `AGENTS.md`).

### 7.4 Comments

- Issue comments: `scripts/oelite-gitlab.sh issue-comment <project> <iid> <agent> <message>`
- MR comments: `scripts/oelite-gitlab.sh mr-comment <project> <iid> <agent> <message>`
- All comments are attributed to the specified agent's GitLab account.

---

## 8. Issue Lifecycle Protocol (SCRUM/Dev Workflow)

This section defines the mandatory issue status workflow that every agent MUST follow. It ensures full traceability from issue creation through business validation.

### 8.1 Issue Statuses

OElite uses GitLab labels to track issue status. The following labels are **mandatory** on every project's GitLab instance:

| Label | Color | Meaning | Who Sets It |
|-------|-------|---------|-------------|
| `To Do` | #666666 | Issue created, not yet started | Emma (on creation) |
| `In Progress` | #0075CA | Agent actively working | Assignee (on worktree creation) |
| `PR Review` | #FCA326 | MR created, awaiting review | Assignee (on MR creation) |
| `Ready to Merge` | #009966 | MR approved + CI green | Reviewer (on approval) |
| `Done` | #3CB371 | MR merged + business validation passed | Emma (on merge + Isabella validation) |
| `Blocked` | #FF0000 | External dependency blocking progress | Assignee (when blocked) |

### 8.2 Status Transition Rules

Every status change MUST be accompanied by:
1. **Label update** in GitLab (add new status label, remove old one)
2. **Issue comment** explaining the transition (who, what, why)
3. **CLI command**: `scripts/oelite-gitlab.sh issue-status <project> <iid> <agent> <opened|closed>` (for open/close only)

| Trigger | From | To | Who | Required Action |
|---------|------|----|-----|-----------------|
| Emma assigns issue to agent | `To Do` | `In Progress` | Emma + Assignee | `issue-assign` + comment "Assigned to @agent. Starting work." |
| Agent creates worktree and begins implementation | `To Do` or unlabeled | `In Progress` | Assignee | Comment: "Implementation started. Branch: `feature/US-XXX-description`" |
| Agent creates MR | `In Progress` | `PR Review` | Assignee | Comment: "MR !N created. Link: [MR URL]. Ready for review by @reviewer." |
| Reviewer approves MR + CI green | `PR Review` | `Ready to Merge` | Reviewer | Comment: "Approved. CI green. Awaiting merge." |
| **MR merged into develop (verified)** | `Ready to Merge` | `Done` | Reviewer or Emma | Comment: "Merged into develop. Business validation: @isabella." + `mr-status` verification |
| **Issue closed in GitLab** | `Done` (label) | **Closed** (state) | Emma | Comment: "Issue complete. Closing." + `issue-status closed` — MUST happen in same session as merge verification |
| Blocker encountered | `In Progress` | `Blocked` | Assignee | Comment: "Blocked by: [reason]. Needs: [dependency]." |
| Blocker resolved | `Blocked` | `In Progress` | Assignee | Comment: "Blocker resolved. Resuming work." |

### 8.2.1 Merge Verification (Mandatory Step)

**Before transitioning an issue to `Done`, the reviewer (or Emma) MUST verify that the MR has actually merged.** Auto-merge is assumed but NOT guaranteed — protected branch rules, pipeline failures, or GitLab configuration issues can prevent merging silently.

```bash
# Check the MR's actual merge status
scripts/oelite-gitlab.sh mr-status <project> <mr-iid>
```

The report shows MR state (`opened`, `merged`, or `closed`) separately from **Merge Readiness**, **CI Pipeline**, and **Approvals**. Unknown evidence is not a pass; mergeability does not prove CI success or approval.

| MR State / Evidence | Action |
|-----------|--------|
| `merged` | Proceed to label issue `Done` and close (see §8.2.2) |
| `opened` | Do NOT label `Done` — inspect each readiness axis and investigate the actual blocker |
| Merge readiness blocked by conflicts | Rebase the branch: `scripts/oelite-gitlab.sh sync <agent>`, push, then re-check; other blockers require their own remediation |
| Pipeline failed or unknown | Inspect `mr-show`, `pipeline-jobs`, and `pipeline-job-trace`; missing, skipped, or stale pipeline evidence is not success. Confirm the failed job ran on the MR head SHA, fix the root cause, push, and re-check; only retry a single failed job via `pipeline-job-retry` when the failure is a verified flake (transient infra/network), and record the retry evidence in the merge check — a retried job that passes does not by itself prove the code is green |
| `closed` (unmerged) | MR was closed without merging — create a new MR or investigate |

**The reviewer who approves the MR is responsible for verifying the merge.** If the reviewer cannot verify (session ended), Emma MUST verify before closing the issue.

### 8.2.2 Issue Closure Enforcement (Mandatory Final Step)

**Labeling an issue `Done` is NOT sufficient — the issue MUST be closed in GitLab.**

Emma MUST close the issue in the **same session** as verifying the MR merge:

```bash
# 1. Verify MR is merged
scripts/oelite-gitlab.sh mr-status <project> <mr-iid>
# Must show: merged

# 2. Label the issue Done (via GitLab UI/API)

# 3. Close the issue
scripts/oelite-gitlab.sh issue-status <project> <iid> emma closed
```

**Why this matters**: Issues labeled `Done` but left `opened` in GitLab accumulate indefinitely. The `Done` label indicates completion; the `closed` state removes the issue from active boards and queries. Both are required.

**Closing keywords are prohibited (never a merge side effect).** Authors MUST NOT write a closing reference — a closing keyword (`Closes`, `Fixes`, `Resolves`, case-insensitive, including the `-ing` and `Implement*` forms, a localized equivalent, an optional trailing colon, or an `issues?` interlude) followed by a numeric issue reference, a project-qualified reference, a full issue URL, or a tracker key — in any commit message or in an MR description. GitLab's closing extractor (`lib/gitlab/closing_issue_extractor.rb`) scans the raw message and MR description with no markdown awareness, so such a reference closes the issue as a **side effect of the merge**, before the merge-verification and evidence-backed closure steps of §8.2.1/§8.2.2 have run; the flip is unattributable and correctable only after the fact. Reference issues by bare mention (`Refs #123`) or rephrase so the keyword and the reference are not adjacent; a fenced code block does NOT exempt the line. Issue closure is exactly one sanctioned path: the explicit `scripts/oelite-gitlab.sh issue-status <project> <iid> <agent> closed` step, performed only after `mr-status` reports the MR `merged` and the merge-verification note exists. Where the platform's auto-close-on-merge project setting cannot be disabled, any closure that occurred at merge time is treated as **unverified until a closure-correctness check** (merge record + issue state) is recorded as a note in the same session.

**Enforcement**: the `scan-mr-closing-keywords` CI job fails the pipeline when an MR's own commits carry a closing reference; MR mode (`python3 scripts/scan-mr-closing-keywords.py --project <path> --mr <iid>`, wrapper-backed) covers the description surface for reviewers and lanes, and the same scanner's branch-pipeline shape (`CI_COMMIT_BEFORE_SHA..CI_COMMIT_SHA` with merge commits) backstops direct pushes. The detector is kept a strict superset of GitLab's default pattern family — over-detection fails closed and is the safe direction.

### 8.2.3 Post-Merge Issue Audit

Isabella (or designated reviewer) MUST run a periodic audit to catch issues left open after their linked MRs were merged:

```bash
# List issues still open whose linked MRs are merged
scripts/oelite-gitlab.sh issue-audit <project>
```

This flags:
- Issues with `Done` label but still in `opened` state → close them
- Issues where the linked MR (via `Refs #<iid>`) is `merged` but the issue is still `opened` → close them

**Audit cadence**: At minimum, run after every sprint review. Ideally, run at the end of each work session before closing out the day.

| Audit Finding | Action |
|---------------|--------|
| Issue `Done` but `opened` | Close via `issue-status closed` |
| Issue linked to merged MR but still `opened` | Close via `issue-status closed` |
| Issue `opened` with no MR and no activity for >7 days | Escalate to Emma — reassign or close as won't-do |

### 8.2.4 Evidence Integrity for Reports, Notes and Verdicts (Mandatory)

**Every factual claim in an agent completion report, an MR/issue evidence note, or a review verdict MUST be backed by the command output that produced it.** This covers, without limitation: head SHAs, MR/issue/note ids, test counts and pass/fail tallies, datastore row counts and query results, API signatures and file/line citations, pipeline states, and approval counts. The backing evidence is either pasted in the same report (in a fenced block, with the command that produced it) or cited by a note id that contains the pasted output. A claim with neither is a **defect, not a deliverable**.

- **Counts are re-derived at write time, with the command shown.** A count copied from an earlier note, a memory, or an expected result is not evidence. Re-run the query or command and paste its output (`--count`, `wc -l`, test-runner summary, `pipeline-jobs` table, `mr-status` block). Predicted, inferred or aspirational numbers are prohibited — if a number cannot be reproduced, write "not measured" and say why.
- **Object ids are verified, not asserted.** Before citing `MR !N`, `#N`, a note id, a head SHA or a pipeline id, confirm that the object exists **and belongs to the claimed object** (the MR for this branch, the note on this issue, the pipeline on that SHA). An id that resolves to a different object — or to nothing — invalidates the whole report.
- **Destructive or write operations on shared infrastructure require prior authorization and a complete record.** State the exact command, the exact target (database/collection/rows), the time window, and the audit or transaction reference; delete only rows attributable to your own run, using value-free attribution. A bulk cleanup of unattributable state is a separate authorization decision, never a side effect of a test run. A destructive claim without that record is treated as **not performed**.
- **Reviewers carry the same obligation.** A reviewer's "I reproduced X", "N tests pass", or "the mutation fails without the fix" is evidence of the same weight as an author's "I delivered X" and carries the same pasted-output requirement. If the reviewer could not reproduce, they say so explicitly and name the environment cause — an honest can't-reproduce record with a substitute proof (for example a synthetic-database deletion proof) is acceptable; an unverified "reproduced" is not.
- **Reviewer secret-material discipline (#260).** A reviewer MUST NEVER print, `cat`, `echo`, or otherwise surface a secret VALUE while verifying it. Verify secrets by metadata — file mode/ownership (`ls -la` → `0600`), size (`wc -c` / decoded byte count), encoding validity, presence/absence, source resolution — never the value. No `set -x` around secret-handling commands, no secret on a command line or in a URL. If a secret is unavoidably surfaced, redact it in the transcript, disclose the disclosure, and trigger rotation (two-key: add new → deploy → re-encrypt → retire); never paste it into a note or verdict. Refs orion MR !406 / #418 (Maya note 143048), orion#429.
- **Corrections are withdrawn on the record.** A claim later found false MUST be withdrawn where it was made — edit the note in place where the platform allows, or post a correction note that quotes the retracted claim and the evidence disproving it. Silence, deletion or a quiet replacement does not discharge the obligation.
- **Enforcement — an unmatched claim is a review defect.** Reviewers MUST verify ids and counts against live state before accepting an evidence note; a claim that does not resolve, or that resolves to another object, is a review defect and the MR/issue does not pass the gate on that claim. The platform cannot automatically distinguish a fabricated number from a real one — the control is the author's duty to paste plus the reviewer's independent check.
- **Orchestration — dispatch text is an input, not evidence.** A delegated brief may contain stale or incorrect premises (wrong MR/issue pairing, approvals that do not exist, substance that belongs to another MR). Receiving lanes MUST re-derive object identity — MR iid ↔ issue ↔ reviewed head ↔ approvers ↔ pipeline — from live GitLab state before writing any record, and MUST correct the record rather than mirror an incorrect brief. Copying a brief's claim into a merge or closure note makes the error attributable to the copying lane.

**Why this is a hard gate, not a style preference.** On 2026-11-26 an implementation lane reported completed work citing an MR that belonged to a different, already-merged lane, a note id from another issue, a self-contradictory datastore census, a non-existent .NET API signature, and a ~101k-row destructive deletion that independent verification disproved (orion #371; the census had been offered to justify a schema-level normalization decision, which stayed blocked until an independent census landed — orion #364). In the same window a reviewer lane nearly recorded reproductions that had not occurred — an invented test-class filter name, runs in the wrong checkouts, and baseline noise presented as test counts — self-caught and struck before any GitLab artifact carried it (#225 note 134680). Orchestrator dispatch text also carried three incorrect premises into a merge brief that the receiving lane verified against live state and corrected rather than mirrored (apex #1079 note 134539; #225 note 134735). Each incident was caught by a reviewer's independent check, not by the reporting format itself — which is exactly why the pasted-output obligation is mandatory and applies to authors and reviewers alike.

**Cross-references:** §1.9.6 (note hygiene and verdict shapes), §1.9.9 (`mr-upload` evidence attachment), §8.2.1/§8.2.2 (merge verification and the one sanctioned closure path).

### 8.3 Agent Responsibilities by Role

#### Emma (Product & Delivery Coordinator)
- Creates issues with `To Do` label, clear acceptance criteria, and story points using `ISSUE-MR-TEMPLATES.md`
- Assigns issues to the correct owner based on domain expertise
- Updates status to `In Progress` when assigning
- **Verifies MR merge** via `mr-status` before labeling `Done` (if reviewer hasn't already)
- Updates status to `Done` after MR merge verified + Isabella's business validation
- **Closes the issue via `issue-status closed`** in the same session as verifying merge — labeling `Done` is not sufficient
- Runs or delegates `issue-audit` periodically to catch orphaned open issues

#### Assignee (Implementing Agent: Daniel/Sophia/Jonathan/Ethan/etc.)
- Sets `In Progress` label when starting work (after worktree creation)
- Sets `PR Review` label when MR is created
- Sets `Blocked` label when encountering blockers, with detailed comment
- Never closes the issue — only Emma closes after business validation

#### Reviewer (Grace/Felix/Maya/Marcus/Victor)
- Reviews MR within the workflow chain
- **MUST verify build + tests + health before approving** — pull the feature branch into your review worktree and run the implementer build/test/health commands. If the implementer handoff lacks actual build/test/health output, **REJECT the handoff** and demand evidence.
- **MUST NOT set `Ready to Merge` until Olivia has validated.** The sequential chain is: Implementer → Reviewer → Olivia (E2E/testing) → Ethan (deploy) → Isabella (biz validation). If Olivia has not validated, set a comment "Review approved, awaiting Olivia E2E/validation" — do NOT set `Ready to Merge`.
- Sets `Ready to Merge` label ONLY after approval + CI green + Olivia validation confirmed
- **Verifies MR merge** via `mr-status` after approval — confirms GitLab actually merged the MR
- If merge verified: transitions issue to `Done` (if Emma delegates) or notifies Emma to close
- If changes requested: comment with specific fixes, assignee returns to `In Progress`

#### Isabella (Business Analyst)
- Validates deliverable against business requirements after MR merge
- Confirms `Done` status with Emma or requests changes (return to `In Progress`)
- **Runs `issue-audit <project>` periodically** to catch issues left open after their linked MRs were merged
- Escalates orphaned open issues to Emma for closure

### 8.4 SCRUM Integration

#### Sprint Planning (Emma-led)
- Issues are assigned to sprints via GitLab Milestones
- Each issue MUST have: acceptance criteria, story points, priority label
- Definition of Ready: issue has clear scope, acceptance criteria, and no blockers

#### Daily Progress
- Agents comment on their `In Progress` issues with daily updates
- Blockers are escalated to Emma within the same day
- Emma reviews `Blocked` issues and reassigns or clarifies

#### Sprint Review
- Emma reviews all `Done` issues against sprint goals
- Isabella confirms business validation for each completed issue
- Undefined issues return to `To Do` for next sprint

#### Definition of Done (Issue Level)
An issue is only `Done` when ALL are true:
- [ ] MR merged into `develop` (**verified via `mr-status` CLI**)
- [ ] CI pipeline green (build + unit tests)
- [ ] Integration tests pass (local Docker infrastructure)
- [ ] E2E tests pass (if user-facing)
- [ ] Code review approved by required reviewer
- [ ] Business validation passed (Isabella confirms)
- [ ] Documentation updated (per Part IV Self-Maintenance Protocol)
- [ ] No `Blocked` label remaining
- [ ] **Issue closed in GitLab** via `issue-status closed` (not just labeled `Done`)
- [ ] **Post-merge audit passed**: `issue-audit` confirms no orphaned open issues for this MR
- [ ] **Worktree cleaned up**: `scripts/oelite-gitlab.sh worktree-cleanup <worktree-id>` ran successfully in the same session as the merge verification — see §1.8
- [ ] **(Release/promotion changes only)** UAT soak gate satisfied per §2.1.2: UAT pipeline green, UAT health check passed, Olivia/Isabella validation recorded on the release issue

### 8.5 Issue Comment Templates

Every status transition MUST include a structured comment:

**Starting Work:**
```
Starting work on this issue.

- Worktree: `.worktrees/<agent>/`
- Branch: `feature/US-XXX-description`
- Estimated approach: [brief technical plan]
- Dependencies: [any blockers or dependencies]
```

**Ready for Review:**
```
MR created and ready for review.

- MR: !<mr-iid> ([URL])
- Changes: [summary of what changed]
- Verification: [build/test/health commands run]
- Reviewer: @<reviewer> (per workflow chain)
```

**Blocked:**
```
Blocked by: [specific dependency or issue]

- What's needed: [exact requirement]
- Impact: [how this blocks progress]
- ETA: [expected resolution date if known]
```

### 8.6 CLI Commands for Issue Management

| Command | Description | When to Use |
|---------|-------------|-------------|
| `issue-create <project> <agent> <title> [description]` | Create a new issue | Emma or any agent: task intake, bugs, feature requests |
| `issue-assign <project> <iid> <agent>` | Assign issue to agent | Emma: during sprint planning or task assignment |
| `issue-comment <project> <iid> <agent> <message>` | Post comment on issue | Any agent: status updates, progress reports, blockers |
| `issue-status <project> <iid> <agent> <opened\|closed>` | Open or close issue | Emma: close after Done; reopen if regression found |

**Note:** Label changes (In Progress, PR Review, Ready to Merge, Blocked) are managed via GitLab UI or API. The CLI `issue-status` command handles the binary open/close state.

### 8.7 Release Issue Lifecycle (REL-XXX)

Release issues (REL-XXX, created from the Release issue template — `ISSUE-MR-TEMPLATES.md` §4.5) bundle merged feature/bug issues into a single deployable release and follow the promotion chain in §2.1.2. This subsection defines their lifecycle; bundled feature issues follow the standard §8 lifecycle independently — the release issue does NOT replace or gate their individual transitions.

**Creation:** Ethan or Emma creates the REL issue at promotion time (§2.1.2 rule 5), via `issue-create` with the Release template.

**Transitions:**

| Transition | Trigger | Who |
|------------|---------|-----|
| → `In Progress` | `develop → uat` promotion MR created | Ethan (promotion MR owner) |
| → `Ready to Merge` | UAT soak gate satisfied (§2.1.2 rule 3): UAT pipeline green, UAT health passed, Olivia + Isabella sign-offs recorded ON THE RELEASE ISSUE | Reviewer (Ethan or Emma), after verifying sign-offs |
| → `Done` + **Closed** | Production deploy verified (`mr-status` confirms the `uat → main` MR merged) AND post-deploy health check passed | Emma |

**Sign-offs:** Olivia's and Isabella's UAT validations are recorded as comments **on the release issue** — this is the canonical location. The Release Promotion MR template (§5.1) checkboxes reference these comments; they are evidence pointers, not alternative record locations.

**Closure:** Emma closes the REL issue via `issue-status closed` after prod verification, applying the same-session closure rule (§8.2.2): verification and closure happen in the same session.

---

## 9. CLI Tool Reference

The CLI tool `scripts/oelite-gitlab.sh` is the single interface for all GitLab operations. It reads PATs from macOS Keychain at runtime via `scripts/oelite-gitlab-env.sh`.

### 9.1 Setup

```bash
scripts/oelite-gitlab.sh setup
```

Verifies all PATs are present in Keychain and accessible. Run this at the start of every session to confirm identity.

### 9.2 Issue Management

| Command | Description |
|---------|-------------|
| `scripts/oelite-gitlab.sh issues <project>` | Fetch open issues for a project |
| `scripts/oelite-gitlab.sh issue-create <project> <agent> <title> [description]` | Create a new issue as an agent |
| `scripts/oelite-gitlab.sh issue-assign <project> <iid> <agent>` | Assign issue to an agent |
| `scripts/oelite-gitlab.sh issue-comment <project> <iid> <agent> <message>` | Comment on an issue as an agent |
| `scripts/oelite-gitlab.sh issue-status <project> <iid> <agent> <opened\|closed>` | Open or close an issue as an agent |

**Parameters:**

- `<project>`: GitLab project path (e.g., `oelite/helios/core`)
- `<agent>`: Agent name from the Team Identity Registry (e.g., `daniel`, `sophia`)
- `<title>`: Issue title (quote if it contains spaces)
- `<description>`: Optional issue description (markdown supported; quote multi-word text)
- `<iid>`: Issue internal ID (the number shown in GitLab UI)
- `<message>`: Comment text (quote if it contains spaces)

**Examples:**

```bash
scripts/oelite-gitlab.sh issues oelite/helios/core
scripts/oelite-gitlab.sh issue-create oelite/helios/core emma "feat: add tenant export" "Refs #7"
scripts/oelite-gitlab.sh issue-assign oelite/helios/core 42 daniel
scripts/oelite-gitlab.sh issue-comment oelite/helios/core 42 daniel "Implementation started. Working on token refresh logic."
```

### 9.3 Worktree Management

| Command | Description |
|---------|-------------|
| `scripts/oelite-gitlab.sh worktree-create <agent> <branch> [base] [--issue <iid>] [--no-issue]` | Create worktree (issue-keyed or legacy) |
| `scripts/oelite-gitlab.sh worktree-list` | List all active worktrees in the current repo |
| `scripts/oelite-gitlab.sh worktree-remove <worktree-id>` | Remove a worktree (worktree-id = agent or agent-issue) |
| `scripts/oelite-gitlab.sh worktree-cleanup <worktree-id>` | **HYGIENE GATE** — remove one eligible clean worktree, prune orphan registrations, and retain branches. An agent-only argument matching multiple worktrees is refused; see §1.8 for separately verified local deletion. |
| `scripts/oelite-gitlab.sh worktree-cleanup --all` | Sweep all worktrees in the current repo; remove those whose linked MR is merged/closed. For periodic Emma/Isabella audits. |
| `scripts/oelite-gitlab.sh worktree-check-stale [--agent <agent>] [--cleanup]` | Report worktrees with no commits in >24h or whose MR is merged/closed. Dry-run by default; `--cleanup` to auto-remove. |
| `scripts/oelite-gitlab.sh worktree-owner <worktree-id> [new-owner]` | View or update worktree owner DNA (commit attribution). |
| `scripts/oelite-gitlab.sh oe-scope <worktree-id> [--task-type T] [--issue I] [--desc D]` | Read or update per-worktree `.oe-scope` context anchor |

**Parameters:**

- `<agent>`: Agent name (e.g., `daniel`, `sophia`)
- `<branch>`: Feature branch name (e.g., `feature/US-001-auth-token-refresh`)
- `[base]`: Base branch to create from (default: `develop`)
- `--issue <iid>`: GitLab issue number. Required by default. Creates `.worktrees/<agent>-<iid>/`
- `--no-issue`: Bypass issue requirement. Falls back to legacy `.worktrees/<agent>/`
- `<worktree-id>`: Either `<agent>` (legacy) or `<agent>-<issue>` (issue-keyed)

**Examples:**

```bash
# Issue-keyed (parallel-safe):
scripts/oelite-gitlab.sh worktree-create daniel feature/US-042-auth --issue 42
scripts/oelite-gitlab.sh worktree-create sophia feature/US-015-checkout develop --issue 15
scripts/oelite-gitlab.sh worktree-remove daniel-42

# Legacy mode (no issue ticket):
scripts/oelite-gitlab.sh worktree-create marcus feature/spike --no-issue

# Scope management:
scripts/oelite-gitlab.sh oe-scope daniel-42
scripts/oelite-gitlab.sh oe-scope daniel-42 --task-type backend-impl --desc "JWT refresh"
scripts/oelite-gitlab.sh sync daniel-42
scripts/oelite-gitlab.sh worktree-list
```

### 9.4 Sync & Merge Operations

| Command | Description |
|---------|-------------|
| `scripts/oelite-gitlab.sh worktree-list` | List all active worktrees in the current repo |
| `scripts/oelite-gitlab.sh worktree-remove <agent>` | Remove an agent's worktree after MR merged |
| `scripts/oelite-gitlab.sh sync <agent>` | Rebase agent's feature branch on latest origin/develop |
| `scripts/oelite-gitlab.sh status` | Show overall worktree status |

**Examples:**

```bash
scripts/oelite-gitlab.sh worktree-sync                # Sync develop (safe — no checkout)
scripts/oelite-gitlab.sh sync daniel                   # Rebase agent branch
scripts/oelite-gitlab.sh status                        # Check status
scripts/oelite-gitlab.sh worktree-remove daniel-42     # Cleanup after MR merged
```

### 9.5 GitLab Operations (Agent + Human)

GitLab operations are available to both agents and humans. **Agents perform their own MR workflow** — push branches, create MRs, respond to review comments:

| Command | Description | Who Uses |
|---------|-------------|----------|
| `scripts/oelite-gitlab.sh issues <project>` | Fetch open issues | Emma (planning) |
| `scripts/oelite-gitlab.sh issue-create <project> <agent> <title> [description]` | Create a new issue | Emma or any agent |
| `scripts/oelite-gitlab.sh issue-assign <project> <iid> <agent>` | Assign issue to agent | Emma |
| `scripts/oelite-gitlab.sh issue-comment <project> <iid> <agent> <message>` | Comment on an issue as agent | Any agent |
| `scripts/oelite-gitlab.sh issue-status <project> <iid> <agent> <opened|closed>` | Open or close an issue | Emma |
| `scripts/oelite-gitlab.sh mr-create <project> <agent> <source> <target> <title> [desc]` | Create MR | Implementing agent |
| `scripts/oelite-gitlab.sh mr-list <project>` | List open MRs | Anyone |
| `scripts/oelite-gitlab.sh mr-comment <project> <iid> <agent> <message>` | Comment on an MR | Reviewer |
| `scripts/oelite-gitlab.sh mr-approve <project> <iid> <agent>` | Approve an MR | Assigned reviewer |
| `scripts/oelite-gitlab.sh mr-unapprove <project> <iid> <agent>` | Revoke the caller's own approval on an MR (self-revocation only) | Any agent — approval correction |
| `scripts/oelite-gitlab.sh mr-status <project> <iid>` | Report merge readiness, pipeline evidence, and approvals independently (fail-closed) | Reviewer or Emma — merge verification |
| `scripts/oelite-gitlab.sh mr-show <project> <iid> [--raw]` | Read MR description and authoritative status fields (including head pipeline) through the wrapper | Anyone — read-only inspection |
| `scripts/oelite-gitlab.sh project-approvals <project> [agent]` | Read project-level approval settings (approvals required, reset-on-push, named approvers/groups) | Anyone — read-only inspection |
| `scripts/oelite-gitlab.sh pipeline-jobs <project> <pipeline-id>` | List jobs and failure reasons for a pipeline | Reviewer — CI diagnosis |
| `scripts/oelite-gitlab.sh pipeline-job-trace <project> <job-id>` | Fetch a job trace (may contain sensitive build output; fetch only when needed) | Reviewer — CI diagnosis |
| `scripts/oelite-gitlab.sh pipeline-job-retry <project> <job-id> [<agent>]` | Retry a single failed job on its existing pipeline (same SHA), attributed to `<agent>` (default emma) | Implementer / reviewer — flaky CI remediation |
| `scripts/oelite-gitlab.sh mr-notes <project> <iid> [agent] [--all] [--page N]` | List non-system comments on an MR (read-only; paginates to the 1000-note / 10-page bound and emits `[NOTES-OVERFLOW]` when truncated, #194); defaults to emma's PAT | Anyone — read-only inspection |
| `scripts/oelite-gitlab.sh issue-notes <project> <iid> [agent] [--all] [--page N]` | List non-system comments on an issue (read-only; paginates to the 1000-note / 10-page bound and emits `[NOTES-OVERFLOW]` when truncated, #194); defaults to emma's PAT | Anyone — read-only inspection |
| `scripts/oelite-gitlab.sh issue-audit <project>` | List issues still open whose linked MRs are merged | Isabella or Emma — post-merge audit |
| `scripts/oelite-gitlab.sh mr-check-eligible <project>` | List MRs meeting approval eligibility using per-MR pipeline evidence; unknown evidence fails closed | Emma or reviewer |
| `scripts/oelite-gitlab.sh mr-auto-approve <project>` | Auto-approve all eligible MRs (approvals are recorded under Emma's identity — the wrapper uses the `emma` PAT) | Emma or reviewer |

---

## 10. MR Auto-Approval (Enhanced Workflow)

MRs created by agents that have completed their full review chain can be auto-approved to eliminate the manual bottleneck where reviewers must manually check GitLab for ready MRs. This is a **supplement** to manual review — it accelerates MRs that are already eligible, not a replacement for review.

### 10.1 Eligibility Criteria

An MR is eligible for auto-approval when **ALL** of the following conditions are met:

| # | Criterion | Check Method |
|---|-----------|-------------|
| 1 | **CI Pipeline Passed** | The per-MR head pipeline has an ID, `status == "success"`, and a SHA matching the MR head SHA. Missing, incomplete, skipped, or stale evidence fails closed. `merge_status == "can_be_merged"` is NOT CI evidence. |
| 2 | **No Requested Changes** | No reviewer has requested changes on the MR |
| 3 | **Implementer Verification Complete** | The implementing agent's verification is complete (build + tests pass) |
| 4 | **No Scope Conflicts** | No other open MR overlaps with the same directory scope (Emma's directory ownership) |
| 5 | **Review Window Passed** | MR has been open for at least **10 minutes** (allows for human observation) |

### 10.2 Auto-Approval Workflow

```bash
# 1. Check which MRs are eligible for auto-approval
scripts/oelite-gitlab.sh mr-check-eligible oelite/helios/core

# 2. Review the eligible MRs (shown with eligibility details)
# If satisfied, approve all eligible:
scripts/oelite-gitlab.sh mr-auto-approve oelite/helios/core
```

### 10.3 Auto-Approval Rules

- **Auto-approval is recorded under Emma's GitLab identity** — `mr-auto-approve` approves with the `emma` PAT, regardless of which agent runs the command
- **CI evidence is separate from mergeability** — `merge_status`/`detailed_merge_status` describe conflicts and merge constraints only; eligibility reads the per-MR `head_pipeline` and fails closed when the evidence is missing
- **Only one agent runs auto-approve per project at a time** — Emma coordinates who runs it (typically the reviewer whose turn it is: Grace for backend, Felix for frontend, Marcus for architecture)
- **Auto-approved MRs are automatically merged by GitLab** and the source branch is auto-deleted (no manual steps needed)
- **If any criterion fails**, the MR is listed as ineligible with the reason, and the reviewer must manually review it

### 10.4 When Auto-Approval Does NOT Apply

| Scenario | Action |
|----------|--------|
| MR touches security-sensitive code (auth, crypto, keys) | MUST be manually reviewed by Maya |
| MR changes architecture-critical files (Program.cs, BaseEntity, shared interfaces) | MUST be manually reviewed by Marcus |
| MR is marked with label `requires-manual-review` | MUST be manually reviewed by the assigned reviewer |
| MR has conflicts unresolved | NOT eligible — resolve conflicts first |
| MR is a WIP (title starts with `WIP:`) | NOT eligible — wait for final version |

### 10.5 Integration with Review Chain

Auto-approval supplements the existing review chain defined in `AGENTS.md`:

```
Agent completes work → Push branch → MR created → CI passes → Reviewer approves
                                                                    ↓
                                                          Auto-merge + branch delete (GitLab)
                                                                    ↓
                                                          Agent syncs local develop
                                               ↓ (if not eligible)
                                       Manual review by assigned reviewer
                                                ↓ (if changes requested)
                                        Agent fixes → pushes → re-review
```

This reduces the manual overhead on reviewers (Grace, Felix, Emma) while maintaining the quality gates of the review chain. Reviewers focus their manual attention on MRs that need human judgment (security, architecture, complex logic), while standard MRs flow through auto-approval and auto-merge.

---

## 11. Agent Session Protocol (MR-Centric Model)

Every agent session follows this sequence. No exceptions.

### Step 1: Source the Environment

```bash
source scripts/oelite-gitlab-env.sh
```

This loads all PATs from macOS Keychain into environment variables. You should see:

```
[OK] 12 GitLab PATs loaded from Keychain.
```

If any PATs are missing, you'll see warnings. Missing PATs mean that agent can't perform GitLab operations.

### Step 2: Verify Identity

```bash
scripts/oelite-gitlab.sh setup
```

Confirms all PATs are valid and can authenticate against GitLab.

### Step 3: Sync Main `develop` with Remote (Start of Task)

```bash
scripts/oelite-gitlab.sh worktree-sync
```

**This is the first critical sync point.** Refreshes `origin/develop` without switching branches. Local `develop` is fast-forwarded only when it is not checked out in any worktree and is not divergent; checked-out or divergent local refs are preserved. The pre-commit hook blocks commits on `develop` anyway.

### Step 4: Fetch Issues

```bash
scripts/oelite-gitlab.sh issues <project>
```

Review open issues. Emma assigns issues to agents before work begins.

### Step 5: Create Worktree

```bash
scripts/oelite-gitlab.sh worktree-create <agent> <branch>
```

This creates the worktree directory, checks out a new feature branch from `origin/develop` by default, and sets the per-worktree git config (`user.name` and `user.email`). Refresh `origin/develop` first; a preserved local `develop` is not the default branch base.

### Step 6: Work in the Worktree

```bash
cd .worktrees/<agent>/
```

All file edits, builds, and tests happen inside the worktree directory. The worktree is a full checkout of the repo on the feature branch. Other agents and human developers may push to `origin/develop` during this time — the worktree is unaffected.

### Step 7: Push Feature Branch

```bash
git push origin <branch>
```

Push commits to the remote feature branch to back up work and enable MR creation.

### Step 8: Create Merge Request

```bash
scripts/oelite-gitlab.sh mr-create <project> <agent> <source-branch> develop "<title>" "[description]"
```

Create an MR targeting `develop`. Include a descriptive title and optional description.

### Step 9: Respond to Review

Wait for reviewer feedback. If changes are requested:
1. Make fixes in worktree
2. Commit and push: `git push origin <branch>`
3. Repeat review loop

### Step 10: After MR Approved & Merged

When the MR is approved and CI passes:
- GitLab auto-merges the MR into `develop`
- GitLab auto-deletes the source feature branch
- Agent receives notification

```bash
# Clean up worktree (branch already deleted remotely)
scripts/oelite-gitlab.sh worktree-remove <agent>

# Sync local develop for next task (safe — no checkout)
scripts/oelite-gitlab.sh worktree-sync
```

---

## 12. Security Rules

### 12.1 PAT Storage

- PATs are stored in **macOS Keychain** only. Never in files. Never committed.
- Each PAT is stored as a generic password with **service name `oelite-gitlab-<agent>`** and **account `oelite`**.
- The bootstrap script reads from Keychain at runtime.

**CRITICAL: Correct Keychain Service Name Format**

The service name MUST follow this exact pattern:
```
oelite-gitlab-<agent-name>
```

**Correct examples:**
```bash
# ✅ CORRECT - Service name format: oelite-gitlab-<agent>
security add-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
security add-generic-password -s "oelite-gitlab-emma" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
security add-generic-password -s "oelite-gitlab-sophia" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
```

**WRONG examples (will cause 401 errors):**
```bash
# ❌ WRONG - Using "GitLab-PAT" as service name (does NOT match script expectation)
security add-generic-password -s "GitLab-PAT" -a "daniel.phanes" -w "glpat-xxxxxxxxxxxx" -U

# ❌ WRONG - Using email as account instead of "oelite"
security add-generic-password -s "oelite-gitlab-daniel" -a "daniel.phanes" -w "glpat-xxxxxxxxxxxx" -U

# ❌ WRONG - Using personal name as service
security add-generic-password -s "MyGitLab" -a "daniel" -w "glpat-xxxxxxxxxxxx" -U
```

**Retrieving a PAT (for verification only):**
```bash
# ✅ CORRECT - Matches the service name format used when adding
security find-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w
```

**Adding a PAT to Keychain:**

```bash
security add-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
```

### 12.2 Environment Files

- `.env` files are in `.gitignore`. Never commit them.
- The `scripts/oelite-gitlab-env.sh` script does not create `.env` files. It exports variables into the current shell session only.

### 12.3 PAT Hygiene

- Each agent uses **their own PAT**. No sharing PATs between agents.
- Rotate PATs periodically (recommended: every 90 days).
- If a PAT is compromised, revoke it immediately in GitLab (User Settings > Access Tokens) and remove it from Keychain:

```bash
security delete-generic-password -s "oelite-gitlab-<agent>" -a "oelite"
```

### 12.4 No Secrets in Commits

- Never commit PATs, API keys, passwords, or connection strings.
- Use environment variables or Keychain references.
- If a secret is accidentally committed, revoke it immediately and force-push to remove it from history.

### 12.5 Troubleshooting 401 Authentication Errors

If you see `401 Unauthorized` errors from GitLab API calls:

**Step 1: Verify PAT exists in Keychain**
```bash
# Check if PAT is stored (replace 'daniel' with your agent name)
security find-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w

# If this returns nothing, the PAT is missing from Keychain
```

**Step 2: Verify PAT is valid**
```bash
# Test the PAT against GitLab API
source scripts/oelite-gitlab-env.sh
curl -s --header "PRIVATE-TOKEN: $OELITE_PAT_DANIEL" "https://code.phanes.ltd/api/v4/user"

# If this returns user info, PAT is valid. If 401, the PAT is expired/revoked.
```

**Step 3: Re-add PAT to Keychain (if missing or invalid)**
```bash
# Remove old PAT (if exists)
security delete-generic-password -s "oelite-gitlab-daniel" -a "oelite"

# Add new PAT (replace with actual token)
security add-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
```

**Common causes of 401 errors:**
- ❌ PAT stored with wrong service name (e.g., `GitLab-PAT` instead of `oelite-gitlab-daniel`)
- ❌ PAT stored with wrong account (e.g., `daniel.phanes` instead of `oelite`)
- ❌ PAT expired or revoked in GitLab
- ❌ PAT doesn't have required scopes (api, read_user, read_api)

**Step 4: Run setup to verify all PATs**
```bash
scripts/oelite-gitlab.sh setup
```

This will show which agents have valid PATs and which are failing.

---

### 12.6 Troubleshooting 404 Project Not Found

If you see `404 Project Not Found` from GitLab API calls:

**Important:** GitLab returns `404` (not `401` or `403`) when a project is private and the PAT's user cannot access it. This is intentional — it prevents leaking which projects exist. Therefore, **404 usually means an access or token problem**, not a wrong URL.

**Step 1: Verify the PAT is valid**
```bash
source scripts/oelite-gitlab-env.sh
# This now validates each PAT against /api/v4/user. Look for [FAIL] lines.
```

If a PAT is invalid/expired:
```bash
# Remove old PAT
security delete-generic-password -s "oelite-gitlab-daniel" -a "oelite"

# Add new PAT
security add-generic-password -s "oelite-gitlab-daniel" -a "oelite" -w "glpat-xxxxxxxxxxxx" -U
```

**Step 2: Verify the project namespace**
The full project path must match GitLab's `path_with_namespace`:
```text
https://code.phanes.ltd/oelite/<family>/<repo>
                      ^^^^^^ full top-level group
```

Examples:
- ✅ `oelite/uranus/origin-auth`
- ✅ `oelite/helios/core`
- ❌ `uranus/origin-auth` (missing top group)
- ❌ `oelite%2Furanus%2Forigin-auth` (already URL-encoded — only encode slashes when building API URLs)

**Step 3: Verify project membership**
The agent user must be a member of the project or inherit access via the `oelite/<family>` group. Check in GitLab:
- Project Settings > Members
- Group `oelite/<family>` > Members

**Step 4: Run setup to verify all PATs and project access**
```bash
scripts/oelite-gitlab.sh setup
scripts/oelite-gitlab.sh issues oelite/uranus/origin-auth
```

**Common causes of 404 errors:**
- ❌ PAT in Keychain is stale, expired, or revoked (most common)
- ❌ Agent user is not a member of the project/group
- ❌ Project path is missing the `oelite/` top-level group
- ❌ Project was moved/renamed in GitLab

---

### 12.7 Using the GitLab CLI Tool

**ALWAYS use the provided scripts** instead of manual curl commands:

```bash
# ✅ CORRECT - Use the official tool (project path = oelite/<family>/<repo>)
scripts/oelite-gitlab.sh mr-list oelite/uranus/origin-auth
scripts/oelite-gitlab.sh issues oelite/helios/core --assignee daniel
scripts/oelite-gitlab.sh worktree-create daniel feature/US-001-auth --issue 42

# ❌ WRONG - Manual curl commands with incorrect PAT retrieval
PAT=$(security find-generic-password -s GitLab-PAT -a daniel.phanes -w)  # Wrong service name!
curl --header "PRIVATE-TOKEN: $PAT" ...  # Will fail with 401/404
```

The scripts handle authentication and URL encoding correctly. If you need to query GitLab API directly, always source the env file first and use the **full namespace**:

```bash
# ✅ CORRECT - Source env file to load PATs
source scripts/oelite-gitlab-env.sh

# Use project ID (numeric) or URL-encoded path
curl --header "PRIVATE-TOKEN: $OELITE_PAT_DANIEL" \
  "https://code.phanes.ltd/api/v4/projects/oelite%2Furanus%2Forigin-auth/issues?per_page=1"
```

---

## 13. Conflict Resolution

### 13.1 Prevention

Directory-level ownership prevents most conflicts. Emma assigns non-overlapping directory scopes per task. Agents stay within their scope.

### 13.2 Shared File Serialization

Shared files (Program.cs, docker-compose, shared interfaces, AGENTS.md, etc.) are gated. Only one agent modifies a shared file at a time. Emma coordinates the order.

### 13.3 Conflict Resolution During Rebase

If conflicts arise when rebasing on `origin/develop`:

1. The agent resolves the conflicts in their worktree.
2. The agent runs tests after resolving conflicts.
3. The agent continues the rebase and force-pushes.

```bash
# Resolve conflicts in the worktree
# Edit conflicted files, then:
git add <resolved-files>
git rebase --continue
git push origin <branch> --force-with-lease
```

### 13.4 Two Agents Need the Same File

If two agents need to modify the same file:

1. Emma decides who goes first based on task priority and dependency order.
2. The first agent completes their MR and it merges.
3. The second agent rebases on the updated `origin/develop` and incorporates the first agent's changes.

### 13.5 Escalation

If agents can't resolve a conflict independently, Emma mediates. For architectural conflicts, Marcus adjudicates.

---

## 14. Pre-MR Checklist

Before creating an MR, the agent **MUST** verify every item below. No MR should be created with unchecked items.

### Pre-MR Verification

- [ ] Local develop synced: `scripts/oelite-gitlab.sh worktree-sync`
- [ ] Feature branch rebased on latest `origin/develop` (resolve conflicts if any)
- [ ] Build passes in worktree (`dotnet build` / `npm run build` / `ng build`)
- [ ] Tests pass (unit tests at minimum; integration tests if applicable)
- [ ] No placeholder/mock/TODO data in changed files
- [ ] Code follows OElite coding standards (`coding-standards/`)
- [ ] Directory scope respected (no changes outside assigned scope)
- [ ] Commit messages follow convention (see Section 13)
- [ ] No secrets, PATs, or credentials in committed files
- [ ] No `as any`, `@ts-ignore`, or type-error suppression (frontend)
- [ ] No raw `MongoDB.Driver`, `BsonDocument`, or manual DI (backend)
- [ ] Health endpoint verified if service is runnable

### Post-MR Actions

- [ ] MR created targeting `develop` with descriptive title
- [ ] MR description references the linked issue with `Refs #<issue-iid>` (never a closing keyword; closure is Emma's explicit `issue-status closed` step after merge verification)
- [ ] Reviewer assigned based on change type (Grace for backend, Felix for frontend, Maya for security, Marcus for architecture)
- [ ] Reviewer notified via GitLab
- [ ] After approval + CI green: MR auto-merges (or manual merge if auto-merge disabled)
- [ ] **Merge verified**: `mr-status <project> <mr-iid>` confirms `merged` state
- [ ] **Issue labeled `Done`** (after Isabella business validation)
- [ ] **Issue closed in GitLab**: `issue-status <project> <iid> emma closed` — in same session as merge verification
- [ ] Worktree removed after MR merged: `scripts/oelite-gitlab.sh worktree-remove <agent>`
- [ ] Local develop synced: `scripts/oelite-gitlab.sh worktree-sync`
- [ ] **Post-merge audit**: `issue-audit <project>` run to confirm no orphaned open issues

## 14.1 Pre-Promotion-MR Checklist (Promotion MRs only — §2.1.2)

For `develop → uat` and `uat → main` promotion MRs, Ethan or Emma MUST verify:

- [ ] Source branch is correct: `uat` ← `develop` only, `main` ← `uat` only (§2.1.2 rule 1)
- [ ] Release issue (REL-XXX) exists and is referenced in the MR with `Refs #<rel-iid>` (never a closing keyword; the release issue closes only via the evidence-gated `issue-status closed` step)
- [ ] For `develop → uat`: `develop` CI pipeline green on the merge SHA, image tagged with commit SHA in registry
- [ ] For `uat → main`: UAT soak gate satisfied (§2.1.2 rule 3) — UAT pipeline green, UAT health check passed (`./oelite-stack.sh cluster UAT health`), Olivia sign-off recorded **on the release issue**, Isabella sign-off recorded **on the release issue**
- [ ] `deploy_uat`/`deploy_prod` jobs exist with branch `rules:` and `environment:` declarations (§2.1.2 rule 2)
- [ ] Docker image SHA tag is the exact same one deployed to UAT — never rebuild per environment (§2.1.2 rule 4)

### Post-Promotion-MR Actions

- [ ] **Merge verified**: `mr-status <project> <mr-iid>` confirms `merged` state
- [ ] UAT deployment pipeline succeeded on `uat` branch (for develop→uat)
- [ ] Production deploy triggered manually and succeeded (for uat→main)
- [ ] Release issue closed via `issue-status closed` (per §8.7)
- [ ] Post-deploy health check passed on the target environment
- [ ] Mandatory IAM integration config gate passed on the promoted SHA (§2.1.2 rule 7) — evidence pasted, keys only, no values

## 14.2 Reviewer Checklist — Mandatory IAM Integration Wiring (coding-standards #320)

**Applies to:** any MR that touches a product's Origin Auth integration wiring — provisioning clients/options, token-validation/authority configuration, startup/bootstrap of the IAM client, or deploy configuration for the IAM keys. Normative rule: `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` §8.5. Product identity surface, break-glass and first-boot super-admin seeding are additionally governed by `1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` §4/§7. Worked examples: `oelite/uranus/origin-auth#2241`, `oelite/jupiter/apex#1210`, `oelite/uranus/orion#536`.

Every such MR MUST carry the following four items; a reviewer MUST reject an MR missing any one of them:

- [ ] **No switch.** No boolean (enable/cutover toggle, `…Enabled` option, `*_ENABLED` env var, or equivalent) governs the IAM integration path. Any such boolean in the diff is a blocking defect, including a default of `false`.
- [ ] **Startup-guard coverage.** Missing or incomplete IAM integration configuration aborts startup naming **keys only** (no values, no secrets) in every environment except a host-environment-guarded `Development` (the `Development` exemption is enforced in code by the host environment, never by config). The reviewer confirms the guard covers both the provisioning and token-validation halves, not one of them.
- [ ] **Mutation test.** A test proves the absence of the switch is load-bearing: removing the boolean or skip branch (or mutating it to its permissive value) leaves no control flow that can disable the integration path, and absent configuration makes the process abort naming keys. A test that merely asserts a default of `true` does **not** satisfy this.
- [ ] **Value-free evidence.** The MR description pastes the test/deploy-gate output showing **key names and pass/fail only** — never a token, endpoint credential, connection string or any secret value. Evidence containing a value is a blocking defect (`GIT-WORKFLOW-STANDARDS.md` §8.2.4 reviewer secret-material discipline).

A reviewer who cannot verify any item says so explicitly and withholds; an unverified checklist item is not a pass.

---

## 15. Commit Message Convention

All commits follow a consistent format for traceability and changelog generation.

### Format

```
<title>

- <change 1>
- <change 2>
- <change 3>
```

**Rules:**

- **Title**: Imperative mood, 50 chars max, no period at end. Example: "Add token refresh endpoint for API clients"
- **Body**: Bullet list of changes, each starting with a hyphen.
- **No AI references**: Never mention "Claude", "Claude Code", "Anthropic", "AI", or emojis in commit messages.
- **No issue prefix in commit**: The MR title references the issue, not every commit.

### Examples

```
Add token refresh endpoint for API clients

- Implement TokenService.RefreshAsync with RS256 rotation
- Add Redis blacklist for revoked tokens
- Add integration tests for refresh flow
- Update API client repository with token query methods
```

```
Fix cascade update loop in product denormalization

- Bound cascade depth to 3 levels in CascadeUpdateService
- Add cycle detection before processing denormalized fields
- Update DataSyncJob to skip already-processed collections
```

```
Implement checkout payment flow UI

- Add payment method selection component
- Add order summary with real-time price calculation
- Integrate with payment API client
- Add loading, error, and empty states per No-Mock-Data policy
```

---

## 16. Edge Cases & FAQ

### Q: What if my worktree gets into a broken state?

Remove it and recreate:

```bash
scripts/oelite-gitlab.sh worktree-remove <agent>
scripts/oelite-gitlab.sh worktree-create <agent> <branch>
```

Your commits are still on the remote branch (if you pushed). If you didn't push, the work is lost. **Push frequently.**

### Q: What if two agents accidentally modify the same file?

The second agent's MR will show conflicts during rebase. Resolve them, push, and proceed. Going forward, Emma should assign non-overlapping scopes.

### Q: Can a human developer work on the same branch as an agent?

No. If a human needs to work on the same feature, they should coordinate with the agent through GitLab comments. The human can create a review branch or work in a separate worktree.

### Q: What if `develop` has moved significantly since I created my branch?

Run `scripts/oelite-gitlab.sh sync <agent>` to rebase. If there are many conflicts, consider whether the feature should be split into smaller MRs.

### Q: Can I have multiple worktrees in different repos?

Yes. An agent can have one worktree per repo. For example, Daniel can have a worktree in `helios/core/` and another in `uranus/origin-auth/` simultaneously.

### Q: What happens if an MR is rejected (changes requested)?

The implementing agent addresses the feedback in the worktree, pushes new commits, and the reviewer re-evaluates. After 2 failed review attempts, the issue escalates to Marcus (architecture) or Emma (requirements).

### Q: How do I handle a worktree after my MR is merged?

```bash
# Remove worktree (branch already auto-deleted by GitLab)
scripts/oelite-gitlab.sh worktree-remove <agent>

# Sync local develop for next task (safe — no checkout)
scripts/oelite-gitlab.sh worktree-sync
```

### Q: What if my MR has conflicts with `develop`?

GitLab will show "Cannot be merged" status. Rebase your branch:

```bash
scripts/oelite-gitlab.sh sync <agent>
# Resolve conflicts if any, then:
git push origin <branch> --force-with-lease
```

GitLab will re-evaluate mergeability automatically.

---

## 17. Standards Maintenance

### Update Process

1. Changes to this standard go through the same MR process as code changes.
2. Emma approves workflow changes. Marcus approves architectural impacts.
3. Update this file and sync to `uranus/arc-agents/standards/` if it exists there.

### Version History

| Date | Update |
|------|--------|
| Jun 2026 | Initial standard. Worktree protocol, branch strategy, GitLab integration, CLI tool reference. |
| Jun 20 2026 | **Major Update**: Replaced MR-centric remote workflow with **Late Sync & Local Merge Model**. Agents now merge directly into local `develop` instead of pushing/remotely creating MRs. Human developers act as "Publishers" for remote `develop`. Updated Sections 2.4, 3.4, 4.3, 4.4, 4.5, 5.5, 7.4, 8, 11 to reflect agentic AI local-first workflow. |
| Jun 21 2026 | **Workflow Enhancement**: Added mandatory pre-task sync (hard gate) at §1.5, periodic sync responsibilities at §1.6, and stale `develop` detection via `status`. Added MR auto-approval eligibility criteria at §10 and CLI commands (`mr-check-eligible`, `mr-auto-approve`) at §9.5. Agents MUST sync `git pull origin develop` before every task. Reviewers can auto-approve eligible MRs via CLI. |
| Jun 22 2026 | **Major Update**: Reverted to **MR-Centric Model**. Local Merge Model proved inconsistent for agentic teams — agents frequently skipped steps or performed them out of order, leading to stale local `develop` branches and unreviewed code accumulation. New workflow: agents push feature branches → create MRs → reviewers approve → GitLab auto-merges + auto-deletes branch. All code enters `develop` through reviewed MRs. Review is a gate, not an afterthought. |
| Jun 29 2026 | **SCRUM/Dev Workflow Enhancement**: Added explicit GitLab issue lifecycle protocol at §8. Defined mandatory status labels (`To Do`, `In Progress`, `PR Review`, `Ready to Merge`, `Done`, `Blocked`), status transition rules, role responsibilities, SCRUM integration, issue comment templates, and definition-of-done checklist. Added `issue-status` CLI command. Emma owns issue assignment and closure; assignees update labels during workflow; reviewers set `Ready to Merge`; Isabella validates before `Done`. |
| Jul 21 2026 | **Issue-First & Closure Enforcement**: Added §1.7 Issue-First hard gate — no work begins without a GitLab issue with full elaboration. Added §8.2.1 Merge Verification (mandatory `mr-status` check before labeling `Done`). Added §8.2.2 Issue Closure Enforcement (`issue-status closed` in same session as merge verification). Added §8.2.3 Post-Merge Issue Audit (`issue-audit` CLI). Updated §8.3 role responsibilities (Emma verifies merge + closes; Reviewer verifies merge; Isabella runs audit). Updated §8.4 Definition of Done with closure + audit checkboxes. Updated §14 Post-MR checklist with merge verification + closure steps. Added `mr-status` and `issue-audit` CLI commands. |
| Sep 30 2026 | **Readiness & sync accuracy correction (BUG-045 / !57 review)**: §10.1 CI criterion now requires a matching head-SHA `head_pipeline` with `status == "success"` and fails closed — `merge_status == "can_be_merged"` is explicitly NOT CI evidence. §8.2.1 documents the three-axis `mr-status` report. §10.3 corrects auto-approval attribution (recorded under Emma's identity via the `emma` PAT). §1 Key Principles and §11 sync wording now match `worktree-sync`'s real behavior: refresh `origin/develop`, fast-forward local `develop` only when unchecked-out and non-divergent, preserve dirty/divergent checkouts. §9.5 adds the read-only `mr-show`, `pipeline-jobs`, and `pipeline-job-trace` commands. |
| Nov 02 2026 | **Environment promotion chain (TASK-91)**: Added §2.1.2 Branch Promotion & Deployment Gates hard gate — codified `develop → uat → main` promotion MRs with source-branch restrictions, CI-enforced deploy-job branch `rules:` + `environment:` declarations, UAT soak gate before `uat → main` merges, SHA-tagged artifact continuity (prod deploys only images previously deployed to UAT), promotion MR ownership (Ethan/Emma), and Release Promotion MR template reference. §2.1/§2.1.1 updated to include `uat` as a protected permanent branch. §8.4 Definition of Done extended with release promotion checklist. |
| Nov 02 2026 | **Promotion-gate propagation (TASK-92)**: Propagated §2.1.2 across the corpus per Isabella's documentation audit — §2.1.1 protected-branch setup runbook (per-branch merge roles, pipelines-must-succeed, approvals, verification); §2.1.2 hotfix path (rule 6a: `hotfix/*` from develop, same-chain promotion, soak compression only with recorded human authorization); new §2.1.3 Rollback Standard (immutable SHA tags, `kubectl rollout undo`, migration compensation, rollback authority, incident comms); new §8.7 Release Issue Lifecycle (REL-XXX transitions, canonical sign-off location, Emma closure rule); new §14.1 Pre-Promotion-MR checklist. Companion updates: `agents/core/principles.md` branch strategy, root `AGENTS.md` hard gates, `agents/packs/infrastructure.md` CI/CD requirements, `ISSUE-MR-TEMPLATES.md` §4.5 Release issue template + §6 `Release` label, role files (ethan/olivia/emma), oelite-stack README dedup. |
| Nov 02 2026 | **Citation placement — head-commit superset (TASK-78)**: Added §7.2.1 — because GitLab truncates `CI_MERGE_REQUEST_DESCRIPTION` at ~2048 chars, the MR head commit message MUST carry the complete superset of cited rule IDs (e.g. `Cited-Rules: BR-24-003, BR-24-049`) for MRs running citation gates such as origin-auth's `validate-cited-rules`; MR descriptions SHOULD repeat citations within the first ~2000 chars for readability. Root-cause evidence (2026-10-26) recorded. Companion update: comment in `uranus/origin-auth/.gitlab-ci.yml` `validate-cited-rules` job referencing this section. |
| Nov 27 2026 | **Evidence integrity rule (#225)**: Added §8.2.4 — every factual claim in a completion report, MR/issue evidence note, or review verdict (head SHAs, MR/issue/note ids, test/datastore counts, API signatures, pipeline states) MUST be backed by pasted command output, or a note id that contains it, in the same report; counts are re-derived at write time with the command shown; destructive/write operations on shared infrastructure require prior authorization plus the exact command, target, time window and audit reference; reviewers verify ids and counts against live state before accepting evidence (an unmatched claim is a review defect), and a reviewer's "reproduced" carries the same obligation as an author's "delivered". Includes an orchestration clause: dispatch text is an input, not evidence — receiving lanes re-derive object identity from live GitLab state and correct rather than mirror an incorrect brief. Motivated by the orion #371 fabricated-report incidents, the reviewer near-miss (#225 note 134680), and the dispatch-premise instances (apex #1079 note 134539, #225 note 134735). Companion update: root `AGENTS.md` § HARD GATES "No fabricated evidence" bullet. |
| Dec 17 2026 | **Mandatory IAM integration is never a switch (coding-standards #320)**: Added §2.1.2 rule 7 — deploy jobs for a product with a mandatory Origin Auth IAM integration must fail closed before `kubectl apply` when the integration configuration is absent/incomplete, verifying presence/shape of declared keys only and never echoing a value; added the §2.1.2 Enforcement-table row; new §14.2 reviewer checklist (no switch; startup-guard coverage; mutation test; value-free evidence); §14.1 pre-promotion checklist gains the deploy-gate evidence item. Normative engineering rule in `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` §8.5; observability companion `DEPLOYMENT-OBSERVABILITY-STANDARD.md` §3.1a. Worked examples: origin-auth #2241, apex #1210, orion #536. |
| Dec 18 2026 | Emma | **IAM integration & break-glass cross-reference (doc 21, coding-standards #321)**: §14.2 scope note links `1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` §4/§7 for identity-surface, break-glass and first-boot super-admin seeding review requirements. |

---

## Related Documentation

- [AGENTS.md](../../AGENTS.md) - Team roles, workflow chains, and collaboration protocol
- [coding-standards/README.md](../README.md) - Master index of all coding standards
- [rulespec_checklist.md](../rulespec_checklist.md) - AI agent project bootstrapping guide
