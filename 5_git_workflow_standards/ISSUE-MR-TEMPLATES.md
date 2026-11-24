# OElite GitLab Issue & Merge Request Templates

> **Repository**: coding-standards  
> **Last Updated**: 2026-06-29  
> **Maintained by**: Emma (Product & Delivery Coordinator) & Isabella (Business Analyst)  
> **Status**: Active  > **Version**: 1.0.0

---

## Overview

This document defines the standard GitLab issue and merge request templates for all OElite repositories. 

> **⚠️ One-time setup distinction**: Installing these template files as `.gitlab/issue_templates/*.md` in each repo is a **one-time repository initialization task**. Creating a new issue ticket during daily workflow uses the CLI: `scripts/oelite-gitlab.sh issue-create`. See [Installation](#1-installation) for details.

The templates enforce consistent, detailed, and verifiable task information so that agents can execute work without re-clarification.

---

## Table of Contents

1. [Installation](#1-installation)
2. [Issue Template: Feature](#2-issue-template-feature)
3. [Issue Template: Bug](#3-issue-template-bug)
4. [Issue Template: Task](#4-issue-template-task)
   - [4.5 Issue Template: Release (REL-XXX)](#45-issue-template-release-rel-xxx)
5. [Merge Request Template](#5-merge-request-template)
6. [Required Labels Reference](#6-required-labels-reference)

---

## 1. Installation

> **⚠️ ONE-TIME REPO SETUP ONLY**: Installing `.gitlab/` template files is a repository 
> initialization task (done once per repo), NOT part of daily issue creation.
> 
> To create a **new issue ticket** on the remote GitLab server during daily workflow, use:
> ```bash
> coding-standards/scripts/oelite-gitlab issue-create <project> <agent> "<title>" "<description>"
> ```
> 
> The templates below define the **content format** for issue descriptions. Do NOT create 
> `.gitlab/issue_templates/` files as part of feature implementation — that is a one-time 
> infrastructure setup.

Every active OElite repository MUST contain the following files:

```
<repo>/
└── .gitlab/
    ├── issue_templates/
    │   ├── Feature.md
    │   ├── Bug.md
    │   ├── Task.md
    │   └── Release.md
    └── merge_request_templates/
        ├── Default.md
        └── Release-Promotion.md
```

To install:
1. Copy the templates below into the corresponding files.
2. Customize only the repo-specific sections (e.g., component list, health endpoint port).
3. **Enable GitLab auto-close**: In each project, go to Settings → General → Merge requests → check "Close issues automatically when merged from MR". This ensures issues referenced via `Closes #<iid>` are auto-closed when the MR merges, providing a safety net alongside the manual closure enforcement in the workflow.
4. Commit and push to `develop` via MR.

---

## 2. Issue Template: Feature

**File**: `.gitlab/issue_templates/Feature.md`

```markdown
## Title
[US-XXX] <Short, actionable feature title>

## User Story
**As a** <role/persona>, **I want** <goal>, **So that** <benefit>.

## Context
<Why this feature exists. Link to BRD/SRS/user story.>

## Acceptance Criteria
- [ ] **AC-001**: GIVEN <context> WHEN <action> THEN <observable outcome>
- [ ] **AC-002**: GIVEN <context> WHEN <action> THEN <observable outcome>
- [ ] **AC-003**: GIVEN <context> WHEN <action> THEN <observable outcome>

## Testing Strategy
- [ ] **Unit tests**: Cover service/business logic layer
- [ ] **Integration tests**: Cover API endpoints + data layer against real Docker infra
- [ ] **E2E tests** (mandatory if frontend-facing): Cover user journeys via Playwright
- [ ] **No mock/fake data**: All tests use real infrastructure (per OElite standards)
- [ ] **Edge cases covered**: Error states, loading states, empty states, permission boundaries

## E2E Test Requirements (Mandatory for UI / User-Journey Tasks)

If this feature involves **UI components, user interactions, or multi-step workflows**, the following E2E coverage is **mandatory**:

### API Integration
- [ ] Request payload verification against expected schema
- [ ] Response data mapping correctly renders in UI
- [ ] API error handling displays user-friendly messages
- [ ] Loading states during API calls
- [ ] Network verification via read-only Playwright response observation (`page.waitForResponse` or `page.on('response')`)
- [ ] **Live-data E2E observation**: Every data-driven test observes real API responses and asserts on response data and persisted outcomes; no interception or mock fulfillment of application data
- [ ] **Fault injection exception**: `page.route()` only for explicitly-approved, documented fault-injection tests with `@fault-injection` tag and no application-data fulfillment

### UI Layout & Design
- [ ] Responsive breakpoints: mobile (375px), tablet (768px), desktop (1024px+)
- [ ] Design token compliance (colors, spacing, typography via CSS vars / tailwind tokens)
- [ ] Component library compliance (Shadcn/ui or equivalent — no reinvented primitives)
- [ ] Accessibility: ARIA labels, roles, focus states, keyboard navigation

### Interactive Elements
- [ ] All button/link actions trigger expected outcomes
- [ ] Client-side form validation displays correctly
- [ ] Server-side validation errors display in UI
- [ ] Loading → success/error → empty state transitions

### Full-Stack Journeys
- [ ] Data persists across page refreshes
- [ ] Role-based access control enforced (if applicable)
- [ ] Multi-step workflows: create → edit → delete round-trip
- [ ] UI changes reflect in database after API calls
- [ ] Login/logout/session timeout behaviors (if auth-gated)

### E2E Evidence
- [ ] Playwright execution output (all tests pass)
- [ ] Screenshots/videos for critical user journeys
- [ ] No JS errors/warnings in browser console
- [ ] Each E2E test maps to a specific AC (US-XXX/AC-YYY)

**Failure Condition**: If ANY E2E requirement above is not met, the implementation is **INCOMPLETE** and the MR MUST be rejected.

## Implementation Quality Requirements
- [ ] **NO stub implementations**: Every method has complete logic (no `NotImplementedException`, empty bodies, or `// TODO` placeholders)
- [ ] **NO simplified implementations**: All edge cases, error flows, validation, and business rules implemented per AC
- [ ] **NO temporary quick-fixes**: All solutions are production-ready (no "quick fix", "workaround", "hack" comments)
- [ ] **NO mock/fake/placeholder data**: All data from real APIs/databases (no hardcoded test data in production code)
- [ ] **Full test coverage**: Unit + integration + E2E tests verify all acceptance criteria

## Source References
- User Story: `docs/business/user-stories/US-<NNN>-<feature>.md`
- BRD: FR-<NNN>
- SRS: Section <X.X>
- Design Spec: <link>
- Related Issues: #<NNN>, #<NNN>

## Area / Component
- [ ] Backend (.NET)
- [ ] Frontend (Next.js / Angular / MAUI)
- [ ] Infrastructure / DevOps
- [ ] Security
- [ ] Data / Performance
- [ ] Documentation
- [ ] UX / Design

## Dependencies
- [ ] <US-XXX or issue that must complete first>
- [ ] <API endpoint availability>
- [ ] <Design spec approval>
- [ ] <Infrastructure readiness>

## Story Points
<Fibonacci estimate>

## Priority
- [ ] Critical
- [ ] High
- [ ] Medium
- [ ] Low

## Estimated Effort
<X hours / days>

## Verification Approach
<How will the assignee prove completion? Build, tests, health check, screenshots.>

## AC Verification
All acceptance criteria MUST be verified against source code per [AC-VERIFICATION-PROCESS.md](./AC-VERIFICATION-PROCESS.md):
- [ ] Each AC has corresponding implementation artifact (controller, service, component)
- [ ] Each AC has passing test coverage
- [ ] Edge cases implemented (not just happy path)
- [ ] Story status updated in catalog and inventory after completion

## Documentation Impact
- [ ] No documentation changes needed
- [ ] BRD/SRS update needed
- [ ] API docs update needed
- [ ] User guide update needed
- [ ] README update needed

/label ~"To Do"
/milestone %"Sprint-<X>"
```

---

## 3. Issue Template: Bug

**File**: `.gitlab/issue_templates/Bug.md`

```markdown
## Title
[BUG-XXX] <Short description of the bug>

## Severity
- [ ] Critical — production outage, data loss, security breach
- [ ] High — major feature broken, no workaround
- [ ] Medium — feature impaired, workaround exists
- [ ] Low — cosmetic, edge case, or minor inconvenience

## Environment
- [ ] Development
- [ ] UAT / Staging
- [ ] Production

## Affected Component
<Backend service, frontend page, API endpoint, infrastructure, etc.>

## Steps to Reproduce
1. <Step 1>
2. <Step 2>
3. <Step 3>

## Expected Behavior
<What should happen>

## Actual Behavior
<What actually happens. Include error messages, stack traces, screenshots.>

## Root Cause Analysis
<To be filled by assignee after investigation>

## Proposed Fix
<To be filled by assignee>

## Regression Risk
- [ ] Low — isolated change
- [ ] Medium — touches shared component
- [ ] High — affects critical path

## Verification
- [ ] Bug no longer reproducible with steps above
- [ ] Unit test added (covers the specific defect)
- [ ] Integration test added (if data-layer related)
- [ ] E2E test added (if user-facing — mandatory for UI bug fixes)
- [ ] No regressions in related functionality

## Testing Strategy
- [ ] **Regression test**: A test that reproduces the original bug and verifies the fix
- [ ] **Unit tests**: Cover the fixed logic path
- [ ] **Integration tests**: If the bug spans API ↔ data layer
- [ ] **E2E tests** (mandatory if UI-facing): Verify the user journey that was broken now works
- [ ] **Edge cases**: Test around the boundary conditions that triggered the bug

## Related Issues
- Caused by: #<NNN>
- Related to: #<NNN>

/label ~"To Do" ~"Bug"
```

---

## 4. Issue Template: Task

**File**: `.gitlab/issue_templates/Task.md`

```markdown
## Title
[TASK-XXX] <Short, actionable task title>

## Context
<Why this task exists. Reference user story, BRD, SRS, or technical requirement.>

## Objective
<What must be accomplished>

## Acceptance Criteria
- [ ] <Criterion 1>
- [ ] <Criterion 2>
- [ ] <Criterion 3>

## Testing Strategy
- [ ] **Unit tests**: Cover service/business logic layer
- [ ] **Integration tests**: Cover API endpoints + data layer (if applicable)
- [ ] **E2E tests** (mandatory if frontend-facing): Cover user journeys
- [ ] **Edge cases covered**: Error paths, boundary conditions, permission scenarios

## E2E Test Requirements (Mandatory for UI / User-Journey Tasks)

If this task involves **UI components, user interactions, or multi-step workflows**, the E2E coverage from the Feature template applies. See [Feature template](#2-issue-template-feature) for the full E2E checklist.

## Implementation Quality Requirements
- [ ] **NO stub implementations**: Every method has complete logic
- [ ] **NO simplified implementations**: All edge cases and validation implemented
- [ ] **NO temporary quick-fixes**: Production-ready only
- [ ] **NO mock/fake/placeholder data**: Real APIs/databases only

## Source References
- User Story: `docs/business/user-stories/US-<NNN>-<feature>.md`
- Related Issue: #<NNN>
- Related MR: !<NNN>

## Area / Component
- [ ] Backend (.NET)
- [ ] Frontend (Next.js / Angular / MAUI)
- [ ] Infrastructure / DevOps
- [ ] Security
- [ ] Data / Performance
- [ ] Documentation
- [ ] UX / Design

## Dependencies
- [ ] <Issue or system dependency>

## Story Points
<Fibonacci estimate>

## Priority
- [ ] Critical
- [ ] High
- [ ] Medium
- [ ] Low

## Verification
<How will completion be verified?>

## AC Verification
All acceptance criteria MUST be verified against source code per [AC-VERIFICATION-PROCESS.md](./AC-VERIFICATION-PROCESS.md):
- [ ] Each AC has corresponding implementation artifact
- [ ] Each AC has passing test coverage
- [ ] Edge cases implemented (not just happy path)
- [ ] Story status updated in catalog and inventory after completion

/label ~"To Do"
/milestone %"Sprint-<X>"
```

---

## 4.5 Issue Template: Release (REL-XXX)

**File**: `.gitlab/issue_templates/Release.md`

A Release (REL-XXX) issue bundles a set of feature/bug issues into a single deployable release for the develop → uat → main promotion chain (GIT-WORKFLOW-STANDARDS.md §2.1.2). It is created by Ethan or Emma at promotion time and is the canonical location for UAT soak sign-offs.

```markdown
## Title
[REL-XXX] <Sprint / release name> — promotion to UAT and Production

## Release Scope
List of bundled issues and their merge status:
- [ ] #<iid> — <feature/bug title> (merged into develop)
- [ ] #<iid> — <feature/bug title> (merged into develop)

## Release Notes
<Business-facing summary of what ships in this release. Used for the release-notes page and stakeholder comms.>

## Promotion Plan
- [ ] `develop → uat` promotion MR created (references this issue)
- [ ] `uat → main` release MR created after UAT soak gate satisfied

## UAT Soak Checklist (§2.1.2 rule 3 — ALL mandatory before uat → main)
- [ ] UAT deployment pipeline green on the exact SHA being promoted
- [ ] UAT health check passed (`./oelite-stack.sh cluster UAT health` or service health endpoint)
- [ ] Olivia validation sign-off recorded **on this release issue**
- [ ] Isabella business validation sign-off recorded **on this release issue**
- [ ] Same SHA-tagged image confirmed for `deploy_prod` (artifact continuity — no rebuilds)

## Observability Evidence (DEPLOYMENT-OBSERVABILITY-STANDARD.md §6 — required closure input)
- [ ] Post-deploy health comment recorded **on this issue** by Ethan/Emma: deployed SHA, rollout completion evidence, health-check result, incidents (or "none")

## Rollback Plan
- Rollback owner: <agent/role>
- Image tag to roll back to: `<sha-tag>` (immutable SHA tag from `develop` merge)
- Rollback procedure: `kubectl rollout undo deployment/<name> -n oelite-prod` (see GIT-WORKFLOW-STANDARDS.md §2.1.3)
- DB migration rollback plan: <forward-only + compensating migration | n/a>

## Go/No-Go Decision
- Decision owner: <human business owner or Emma delegate>
- Go/No-Go recorded on this issue: YES / NO

## Deploy Verification Steps
- [ ] Production deploy MR merged and verified via `mr-status`
- [ ] `kubectl rollout status deployment/<name> -n oelite-prod` succeeded
- [ ] Health endpoint returns 200 post-deploy
- [ ] Release notes published (Isabella)

/label ~"Release"
```

---

## 5. Merge Request Template

**File**: `.gitlab/merge_request_templates/Default.md`

```markdown
## Related Issue
Closes #<issue-iid>

## Summary
<What changed and why. Keep to 3-5 bullet points.>

## Changes
- <Change 1>
- <Change 2>
- <Change 3>

## Verification
- [ ] Build passes (`dotnet build` / `npm run build` / `ng build`)
- [ ] Unit tests pass
- [ ] Integration tests pass against real Docker infrastructure
- [ ] **Local full E2E evidence (user-facing changes)**: full E2E suite ran locally against the shared oelite-stack BEFORE marking MR Ready — command + pass/fail counts + screenshot/trace paths recorded in this MR (E2E does NOT run in MR pipelines per `CI-PIPELINE-EFFICIENCY-STANDARD.md` §2.2; CI runs E2E only at promotion gates per §2.3 — no automatic E2E on `develop` pushes)
- [ ] **AC Verification**: All acceptance criteria verified per [AC-VERIFICATION-PROCESS.md](./AC-VERIFICATION-PROCESS.md)
- [ ] **NO stub implementations**: Every method/endpoint/component has full production-ready logic (no `throw new NotImplementedException()`, no empty method bodies, no `// TODO: implement later` comments)
- [ ] **NO simplified implementations**: All business logic, error handling, validation, and edge cases are implemented per acceptance criteria (no "happy path only", no "basic version for now")
- [ ] **NO temporary quick-fixes**: All solutions are permanent and production-ready (no "quick fix", "temporary workaround", "hack", "for now" comments or code)
- [ ] **NO placeholder/fake/mock data**: All data comes from real APIs/databases (no hardcoded strings, no mock objects in production code, no sample/test data)
- [ ] Code follows OElite coding standards
- [ ] Directory scope respected (no changes outside assigned scope)
- [ ] Commit messages follow convention (title + bulleted body)
- [ ] No secrets, PATs, or credentials in committed files
- [ ] No `as any`, `@ts-ignore`, or type-error suppression (frontend)
- [ ] No raw `MongoDB.Driver`, `BsonDocument`, or manual DI (backend)
- [ ] Health endpoint verified if service is runnable

### E2E Test Coverage Verification (For UI Features - Olivia Mandate)

**🚨 MANDATORY: Run E2E Quality Check Script Before Approving MR**

```bash
# Run from target repo root
../../coding-standards/scripts/e2e-quality-check.sh --dir tests/e2e

# For CI pipelines
../../coding-standards/scripts/e2e-quality-check.sh --ci
```

The script automates detection of prohibited patterns. Exit code `1` = violations found → MR MUST be rejected.

#### E2E Test Quality Checklist
- [ ] **E2E quality check script passed**: Zero violations from `e2e-quality-check.sh`
- [ ] **API integration tests**: Verify request payloads, response data mapping, error handling, loading states
- [ ] **Read-only response observation**: Every data-driven test observes real API responses with `page.waitForResponse` / `page.on('response')` and verifies real response data and persistence (MANDATORY)
- [ ] **`page.route()` exception**: Only explicitly-approved, documented fault-injection tests tagged `@fault-injection`; mock fulfillment of application data remains prohibited
- [ ] **No tautological assertions**: Zero `expect(body).toBeVisible()`, `expect(html).toBeVisible()`, or `toHaveURL()` without expected URL
- [ ] **Button-works verification**: Every interactive element tested by clicking AND verifying outcome (not just existence)
- [ ] **Data persistence chain**: CRUD tests verify data survives `page.reload()` (proves backend persistence)
- [ ] **Cross-component business logic**: Conditional fields, derived values, and field interactions tested
- [ ] **UI layout tests**: Verify responsive breakpoints, design token compliance, Shadcn component usage
- [ ] **Interactive element tests**: Verify all buttons/links, form validation, keyboard navigation, focus management
- [ ] **Full-stack tests**: Verify data persistence, authentication/authorization, multi-step workflows
- [ ] **Accessibility tests**: Verify WCAG 2.1 AA compliance (ARIA labels, keyboard navigation, focus states, aXe scan, touch targets)
- [ ] **Business logic validation tests**: Verify UI enforces business rules before API submission, derived/calculated values correct, state machine transitions valid
- [ ] **User journey tests**: Happy path, branching, error recovery, permission-based, cancellation/rollback flows
- [ ] **State management tests**: Cache invalidation, optimistic updates, stale data handling, error boundary in cache
- [ ] **Playwright evidence captured**: Screenshots/videos for critical journeys, network logs, console verification
- [ ] **Coverage mapping**: Each E2E test maps to user story acceptance criteria (US-XXX/AC-YYY)
- [ ] **Console log verification**: No JS errors or warnings in browser console during test execution

**REVIEWER MANDATE**: If ANY stub/fake/simplified/temporary implementation is detected, the MR MUST be rejected with specific citations. Approval without verifying full implementation is a code review failure.

**E2E MANDATE**: If UI feature lacks comprehensive E2E coverage (API + layout + interactive + full-stack validation), the MR MUST be rejected. "Unit tests pass" is NOT sufficient for user-facing features.

## Commands Executed
```bash
# Build
<command>

# Tests
<command>

# Health check
curl -f http://localhost:<port>/health
```

## Screenshots (if UI changes)
<Before/After screenshots or Playwright evidence>

## Documentation Impact
- [ ] No documentation changes needed
- [ ] BRD/SRS updated
- [ ] API docs updated
- [ ] User guide updated
- [ ] README updated

## Reviewer
<Per workflow chain: Grace (backend), Felix (frontend), Maya (security), Marcus (architecture)>

### Post-Approval Actions (Reviewer or Emma)
- [ ] **Merge verified**: `mr-status <project> <mr-iid>` confirms `merged` state
- [ ] **Worktree cleaned up**: `worktree-cleanup <worktree-id>` (optionally `--delete-branch --mr <iid> --expect-sha <reviewed-sha>`) ran successfully in the same session as merge verification (per `GIT-WORKFLOW-STANDARDS.md` §1.8 — hygiene gate). Verify with `worktree-list` showing no entries for the implementing agent.
- [ ] **Issue labeled `Done`** (after Isabella business validation)
- [ ] **Issue closed in GitLab**: `issue-status <project> <issue-iid> emma closed` — in same session as merge verification

/label ~"PR Review"
```

### 5.1 Merge Request Template: Release Promotion

**File**: `.gitlab/merge_request_templates/Release-Promotion.md`

Use for `develop → uat` and `uat → main` promotion MRs per `GIT-WORKFLOW-STANDARDS.md` §2.1.2.

```markdown
## Release Issue
Closes #<release-iid>

## Promotion
- [ ] Direction: `develop → uat` (release candidate) / `uat → main` (production release)
- [ ] Source branch is the ONLY permitted source (`uat` ← `develop`; `main` ← `uat`) — §2.1.2

## Included Changes
<Release notes: merged issues, story refs (US-XXX/BUG-XXX), known issues.>

## Deployment Gates (§2.1.2)

### For develop → uat:
- [ ] `develop` CI pipeline green on merge SHA
- [ ] Image tagged with commit SHA in registry (artifact continuity)
- [ ] `deploy_uat` job configured with `rules: if $CI_COMMIT_BRANCH == "uat"`

### For uat → main (UAT soak gate — ALL mandatory):
- [ ] UAT deployment pipeline green on the exact SHA being promoted
- [ ] UAT health check passed (`./oelite-stack.sh cluster UAT health` / service health endpoints)
- [ ] Olivia E2E/validation sign-off recorded on the release issue
- [ ] Isabella business validation recorded on the release issue
- [ ] `deploy_prod` deploys the same SHA-tagged image — no rebuilds
- [ ] Production deploy is `when: manual` + branch-gated to `main`

## Rollback Plan
<Image tag to roll back to; `kubectl rollout undo` procedure.>

## Reviewer
Ethan (or Emma). Implementing agents MUST NOT create promotion MRs.

/label ~"PR Review" ~"Release"
```

---

## 6. Required Labels Reference

Every OElite GitLab project MUST have the following labels:

| Label | Color | Meaning | Who Sets |
|-------|-------|---------|----------|
| `To Do` | `#666666` | Issue created, not yet started | Emma (on creation) |
| `In Progress` | `#0075CA` | Agent actively working | Assignee |
| `PR Review` | `#FCA326` | MR created, awaiting review | Assignee |
| `Ready to Merge` | `#009966` | MR approved + CI green | Reviewer |
| `Done` | `#3CB371` | MR merged + business validation passed | Emma |
| `Blocked` | `#FF0000` | External dependency blocking progress | Assignee |
| `Bug` | `#DC3545` | Defect or regression | Emma / Reporter |
| `Release` | `#6F42C1` | Promotion/release MR or release issue | Ethan / Emma |
| `Priority::Critical` | `#FF0000` | Must be resolved immediately | Emma |
| `Priority::High` | `#FF8C00` | Significant business impact | Emma |
| `Priority::Medium` | `#FFD700` | Normal priority | Emma |
| `Priority::Low` | `#90EE90` | Can be deferred | Emma |

---

## Related Documentation

- `AGENTS.md` — OElite team roles and workflow chains
- [GIT-WORKFLOW-STANDARDS.md](./GIT-WORKFLOW-STANDARDS.md) — GitLab workflow and issue lifecycle
- [TASK-TEMPLATES.md](./TASK-TEMPLATES.md) — Task, bug, and sprint templates
- [DOC-STANDARDS.md](../6_documentation_standards/DOC-STANDARDS.md) — Documentation templates

## Change History

| Date | Author | Version | Changes |
|------|--------|---------|---------|
| 2026-07-23 | Sisyphus | 1.2.0 | Added Testing Strategy, E2E Test Requirements, and Implementation Quality Requirements to Feature template; added Testing Strategy to Bug template; added Testing Strategy + Implementation Quality Requirements to Task template; added console log verification to MR E2E checklist |
| 2026-07-22 | Orchestrator / Isabella | 1.1.0 | Added AC verification checklist from AC-VERIFICATION-PROCESS.md to all templates |
| 2026-06-29 | Emma / Isabella | 1.0.0 | Created dedicated ISSUE-MR-TEMPLATES.md for GitLab issue and MR templates |
| 2026-09-02 | Isabella (per TASK-008) | 1.3.0 | Added `worktree-cleanup` step to MR Post-Approval Actions — hard-gate enforcement for post-merge cleanup per `GIT-WORKFLOW-STANDARDS.md` §1.8 |
| 2026-11-02 | Ethan (per TASK-91) | 1.4.0 | Added §5.1 Release Promotion MR template — `develop → uat → main` promotion MRs with UAT soak gate and artifact-continuity checklist per `GIT-WORKFLOW-STANDARDS.md` §2.1.2; installation tree updated |
