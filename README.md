# OElite Coding Standards - Master Index

**Last Updated**: June 2026
**Authoritative Source**: This `/coding-standards/` directory is the SINGLE SOURCE OF TRUTH for all OElite coding standards.

> **Repository scope:** this is a **standards library plus opt-in compliance tooling**, not the
> platform's control plane. See [`SCOPE.md`](SCOPE.md) for what belongs here and what belongs to a
> product or to platform operations. Use it before filing an issue.

---

## 📚 Standards Structure

```
coding-standards/
├── README.md                              # This file - master index
├── rulespec_checklist.md                  # AI agent project bootstrapping guide
│
├── 0_project_planning_standards/          # Project specification templates
│   ├── 0.0_team_tech_stack_template.md
│   ├── 0.1_business_requirement_template.md
│   ├── 0.2_software_requirement_template.md
│   ├── 0.3_project_data_schema_template.md
│   ├── 0.4_api_design_template.md
│   └── 0.5_project_implementation_plan_template.md
│
├── 1_dotNet_coding_standards/             # .NET C# Backend Standards (13 files)
│   ├── 01-PROJECT-ARCHITECTURE.md         # N-tier architecture, domain organization
│   ├── 02-FUNCTIONAL-REQUIREMENTS-DRIVEN-DEVELOPMENT.md
│   ├── 03-DEPENDENCY-INJECTION.md         # OElite.Restme, OElite.Common.Hosting
│   ├── 04-DATABASE-ENTITIES.md            # BaseEntity, denormalized fields, MongoDB-free
│   ├── 05-APPLICATION-LIFECYCLE.md        # OeWebApp, OeHybridApp, OeConsoleApp
│   ├── 06-API-RESPONSE-PATTERNS.md        # OEliteApiOutputFormatter, ModelTransformation
│   ├── 07-CONFIGURATION-MANAGEMENT.md     # configs-only pattern, BaseAppConfig
│   ├── 09-NAMING-CONVENTIONS.md           # snake_case DB, PascalCase C#
│   ├── 10-OELITE-RESTME-HOSTING-GUIDE.md  # IDistributedCache/IMemoryCache adapters
│   ├── 11-OELITE-HOSTING-GUIDE.md         # One-line startup, auto-discovery
│   ├── 12-ENTITY-COLLECTION-PATTERNS.md   # BaseEntityCollection<T>, DataCollection<T>
│   ├── 13-OELITE-RESTME-UNIFIED-GUIDE.md  # Unified data operations
│   ├── 19-M2M-INTEGRATION-STANDARD.md     # Unified M2M: machine identity, delegation, provisioning, entitlements
│   ├── 20-SANDBOX-LIVE-MODE-STANDARD.md   # Sandbox/Live two-mode model for public APIs
│   └── 21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md  # Origin Auth mandatory IAM, break-glass, bootstrap super-admin (OELITE-ENG-IAM-001)
│
├── 2_general_web_coding_standards/        # General web development standards
│   └── README.md
│
├── 3_angular_coding_standards/            # Angular Standards (ec-std-01)
│   └── 11-ANGULAR-CODING-STANDARDS.md     # Mobile-first, Bootstrap, No-Mock-Data Policy
│
├── 4_react_nextjs_coding_standards/       # Next.js Standards (ec-nx-01)
│   └── 12-NEXTJS-CODING-STANDARDS.md      # App Router, Tailwind, server/client components
│
├── 5_git_workflow_standards/              # Git workflow, worktree, issue lifecycle, task templates
│   ├── GIT-WORKFLOW-STANDARDS.md          # Main GitLab MR-centric workflow
│   ├── WORKTREE-OWNER-DNA.md              # Commit attribution protocol
│   ├── TASK-TEMPLATES.md                  # Task creation, bug fix, DoR, DoD
│   ├── ISSUE-MR-TEMPLATES.md              # GitLab issue and MR templates
│   └── PROHIBITED-PATTERNS.md             # Review-reject patterns (incl. requirements-authority §10)
│
├── 6_documentation_standards/             # Documentation templates
│   ├── DOC-STANDARDS.md                   # BRD, SRS, User Story, README, User Guide templates
│   └── REQUIREMENTS-AUTHORITY.md          # Factual-requirements governance + business rulebook standard
│
└── .gitlab/                               # GitLab golden-standard templates
    ├── issue_templates/                   # Feature, Bug, Task issue templates
    └── merge_request_templates/           # Default MR template
```

---

## 🚨 AGENTS.md

`AGENTS.md` is maintained inside this repository as the authoritative team workflow guide.
A symlink at the OElite root directory points to `coding-standards/AGENTS.md` so agentic sessions
continue to discover it at the expected location. See the file itself for full role definitions,
workflow chains, and mandatory verification steps.

## 🔥 CRITICAL UPDATES (November 2025)

### .NET Standards - Latest Additions

| Standard | Key Update | Impact |
|----------|------------|--------|
| **04-DATABASE-ENTITIES.md** | MongoDB-Free Application Layer v2.1.0 | Zero vendor lock-in, pure .NET types |
| **10-OELITE-RESTME-HOSTING-GUIDE.md** | IDistributedCache/IMemoryCache adapters | Standard .NET caching interfaces |
| **11-OELITE-HOSTING-GUIDE.md** | OeApp.RunWebAppAsync one-line startup | Streamlined application initialization |
| **12-ENTITY-COLLECTION-PATTERNS.md** | BaseEntityCollection<T> standards | Strongly-typed collection patterns |
| **02-FUNCTIONAL-REQUIREMENTS-DRIVEN-DEVELOPMENT.md** | Formalized 6-step process | Mandatory requirements-first flow |

### Angular Standards - Latest Additions

| Standard | Key Update | Impact |
|----------|------------|--------|
| **11-ANGULAR-CODING-STANDARDS.md** | No-Mock-Data Policy | ZERO tolerance for fake/mock data |
| | Mobile-First Mandate | All components designed mobile-first |
| | Domain Library Structure | NPM-package-ready organization |

---

## 🎯 AI TOOL INTEGRATION

### For OpenCode Users

The OElite standards are automatically loaded via `AGENTS.md` (symlink to `coding-standards/AGENTS.md`) in the project root.

**To use**: Simply reference "OElite coding standards" in your prompts.

### For Claude Code Users

The OElite standards are automatically applied via `AGENTS.md` at the project root and per-repo `CLAUDE.md` files.

**To use**: Simply reference "OElite coding standards" or "coding standards" in your prompts.

---

## 📋 Quick Reference - Key Standards

### .NET Backend

| Area | Standard File | Key Requirement |
|------|---------------|-----------------|
| Architecture | 01-PROJECT-ARCHITECTURE.md | Domain-based folder organization |
| Development Flow | 02-FUNCTIONAL-REQUIREMENTS-DRIVEN-DEVELOPMENT.md | UI Operations → API → Entity → Service → Repository |
| Dependency Injection | 03-DEPENDENCY-INJECTION.md | OElite.Restme for data, IMemoryCache/IDistributedCache for caching |
| Database Entities | 04-DATABASE-ENTITIES.md | BaseEntity inheritance, snake_case collections/fields |
| Application Lifecycle | 05-APPLICATION-LIFECYCLE.md | OeWebApp/OeHybridApp/OeConsoleApp runners |
| API Responses | 06-API-RESPONSE-PATTERNS.md | OEliteApiOutputFormatter, ModelTransformation |
| Configuration | 07-CONFIGURATION-MANAGEMENT.md | configs-only pattern, BaseAppConfig inheritance |
| Naming | 09-NAMING-CONVENTIONS.md | snake_case DB, PascalCase C# |
| Caching | 10-OELITE-RESTME-HOSTING-GUIDE.md | Grace period caching, background refresh |
| Hosting | 11-OELITE-HOSTING-GUIDE.md | Auto-discovery, one-line startup |
| Collections | 12-ENTITY-COLLECTION-PATTERNS.md | BaseEntityCollection<T>, DataCollection<T> |
| Restme | 13-OELITE-RESTME-UNIFIED-GUIDE.md | Unified HTTP, caching, storage, messaging, database |
| M2M | 19-M2M-INTEGRATION-STANDARD.md | Machine identity, delegation, provisioning, entitlements, credentials, audit (OELITE-ENG-M2M-001) |
| Sandbox/Live | 20-SANDBOX-LIVE-MODE-STANDARD.md | Sandbox/Live two-mode model for public APIs (OELITE-ENG-SLM-001) |
| IAM & Break-glass | 21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md | Origin Auth mandatory IAM authority, break-glass internal super-admin, bootstrap super-admin hard rule (OELITE-ENG-IAM-001) |

### Frontend

| Technology | Standard File | Key Requirements |
|------------|---------------|------------------|
| Angular (ec-std-01) | 11-ANGULAR-CODING-STANDARDS.md | Mobile-first, Bootstrap 4, No-Mock-Data, SSR, i18n |
| Next.js (ec-nx-01) | 12-NEXTJS-CODING-STANDARDS.md | App Router, Tailwind CSS, server/client components, SWR |

### Task & Documentation Templates

| Template | Location | Purpose |
|----------|----------|---------|
| Task / Bug / Sprint | `5_git_workflow_standards/TASK-TEMPLATES.md` | Task creation, bug fixes, Definition of Ready/Done |
| GitLab Issue / MR | `5_git_workflow_standards/ISSUE-MR-TEMPLATES.md` | Reference templates for `.gitlab/` folders |
| Documentation templates | `6_documentation_standards/DOC-STANDARDS.md` | BRD, SRS, User Story, README, User Guide templates |
| Requirements authority | `6_documentation_standards/REQUIREMENTS-AUTHORITY.md` | Factual-doc governance, source hierarchy, amendment process, business-rulebook standard |

---

## 🚨 NON-NEGOTIABLE RULES

### Backend (.NET)

1. **ALL entities** MUST inherit from `BaseEntity`
2. **ALL collections** MUST use snake_case naming: `[DbCollection("product_categories")]`
3. **ALL repositories** MUST implement 4 core CRUD methods
4. **NO business logic** in repositories - data access only
5. **configs-only pattern** - NO traditional appsettings.json
6. **OEliteApiOutputFormatter** for ALL API responses
7. **Domain-based organization** - OElite.Common/{Domain}/

### Frontend (Angular/Next.js)

1. **NO MOCK DATA** - ZERO tolerance for fake/hard-coded values
2. **Mobile-first** - ALL components designed for mobile first
3. **Reusable components** - Generic, modular design mandatory
4. **No hard-coding** - Centralized configuration classes
5. **Proper error states** - Show errors, never fallback to mock data

---

## 📖 Standards Maintenance

### Update Process

1. **All updates** go to `/coding-standards/` FIRST
2. **Sync to** `/uranus/arc-agents/standards/` for backward compatibility
3. **Update** AI tool configurations if standards change significantly
4. **Document** changes in this README

### Version History

| Date | Update |
|------|--------|
| Oct 2026 | Requirements-authority governance (issue #40): `REQUIREMENTS-AUTHORITY.md` standard, de-lifecycled requirements templates, `requirements-authority` skill, `scripts/check-requirements-authority.py` tripwire + regression tests + pre-commit/CI wiring |
| Nov 2026 | Unified M2M Integration Standard (doc 19, issue #112): product-owned M2M identity, secure registration, delegation, onboarding/provisioning, entitlements, credentials, audit/webhooks; `m2m-product-standard` skill and XIP-1 boundary |
| Jun 2026 | Extracted documentation templates to `6_documentation_standards/DOC-STANDARDS.md`; added `TASK-TEMPLATES.md` and `ISSUE-MR-TEMPLATES.md` for task/MR creation |
| Nov 2025 | MongoDB-Free v2.1.0, No-Mock-Data Policy, Restme.Hosting |
| Nov 2025 | Entity Collection Patterns standard |
| Nov 2025 | Application Lifecycle standard |
| Nov 2025 | Functional Requirements-Driven Development formalized |

## Reviewed Merge and Local Cleanup

`mr-merge <project> <iid> [agent] --expect-sha <reviewed-sha>` sends one preservation-only merge PUT with the caller-reviewed full SHA. It does not retry, auto-merge, delete branches, or remove worktrees. The CLI rejects `--delete-source-branch` before any MR API call; ordinary startup can make `/user` validation requests on a cold or incomplete PAT cache.

From another checkout, use `worktree-cleanup <worktree-id> --delete-branch --mr <iid> --expect-sha <reviewed-sha>` to remove a clean checkout and its local branch. The wrapper rechecks the named same-project MR for a merge at that SHA, verifies the local tip, and checks the complete PAT-visible project open-MR listing for source and target dependencies. An incomplete listing blocks deletion; this check is neither cross-project nor atomic. Closed or missing MRs are not merge evidence. Plain cleanup and `--all` retain branches: plain cleanup requires one exact worktree ID (an agent-only selector matching multiple worktrees is refused, and a targeted invocation that removes nothing exits non-zero), while `--all` is the only bulk mode. No cleanup mode force-removes a dirty checkout or deletes a remote branch. See [workflow standards §1.8](5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md#18-worktree-cleanup-enforcement).

## Test-Only Egress Deny Harness (issue #222 — BR-14-008 outage parity)

Non-mocked CAPTCHA/Turnstile outage E2E harness. `scripts/egress-deny.sh` blocks
egress to `challenges.cloudflare.com` **inside a single named Docker container's
network namespace only** (iptables `OUTPUT` rules, IPv4 `/32` + IPv6 `/128`,
dport 443, comment marker `OE-EGRESS-DENY-<container>`), producing a REAL
transport failure — no siteverify stub, no Playwright route interception, no
config switch pretending an outage.

**Dual-stack resolution (issue #142):** DNS is resolved inside the container's
netns per family — `getent ahostsv4` for A records and `getent ahostsv6` for AAAA
records. Some glibc environments return success with empty `ahostsv6` output
when no IPv6 interface is configured, so `getent hosts` is also used as a
family-filtered fallback whenever the preferred result is empty. IPv4 uses
`iptables` `/32`; IPv6 uses `ip6tables` `/128`. IPv4-mapped IPv6 is
canonicalized before filtering, so compressed, expanded, mixed-case, and
zero-group variants are rejected along with malformed answers. A family is
reported VERIFIED only when it was reachable before the deny and unreachable
afterward; otherwise it is explicitly NOT-EXERCISED, never falsely verified. Set
`OE_EGRESS_DENY_STRICT_FAMILIES=1` for acceptance runs that must fail closed
unless every resolving family has real pre-deny connectivity.

```bash
./oelite-stack.sh egress-deny on  <test-container>                 # toggle ON + self-verify unreachable
./oelite-stack.sh egress-deny off <test-container>                 # guaranteed cleanup (state file + marker sweep)
./oelite-stack.sh egress-deny off --all                            # sweep every recorded session
./oelite-stack.sh egress-deny status / verify-clean                # cleanup assertion for Playwright teardown
```

**Playwright lifecycle contract (parent #140, executed by Olivia):** `globalSetup`
runs `egress-deny on <orion-test-api-container>`; `globalTeardown` runs
`egress-deny off --all` and asserts `verify-clean` exits 0 — a test run that
leaves deny state behind FAILS, so cleanup is enforced, not assumed.

**Scoping decision (recorded per Maya's binding ruling 97031 / #222):** the
shared stack is a machine-wide singleton, so a machine-wide mechanism (host
`/etc/hosts`, DNS blackhole, host firewall) was **rejected as primary** — it
could affect every project on this machine. The chosen mechanism injects rules
inside one container's netns and therefore cannot affect other containers, the
host, or production egress. Container needs `iptables` + `ip6tables` + `NET_ADMIN`
(start the test container with `--cap-add NET_ADMIN`). Fallback (Maya-acceptable
per #222): container-scoped hosts/DNS blackhole scoped to the Orion test
container — recorded here as fallback ONLY; never machine-wide.

**Cleanup is fail-closed (issue #142):** `off` only drops its state file after
both families are proven marker-free. A rule listing that *errors* (as opposed
to returning no output) means cleanup cannot be proven: `off` returns non-zero
and retains the state file for retry, and `off --all` propagates that failure.
If post-deny verification fails, rollback is reported as proven only after
cleanup succeeds; otherwise the command fails and retains state for retry.

**Real dual-stack acceptance environment (operator-owned, issue #142):** the
fixture suite (`tests/test-egress-deny.sh`) proves control flow only. Verifying
real IPv6 denial requires an operator-provided **isolated Test container** with:

1. A and AAAA records resolving for the target (real DNS).
2. `iptables` + `ip6tables` binaries and `--cap-add NET_ADMIN`.
3. An IPv6-enabled Docker network **with a routable global IPv6 address/route**.

Precondition: `curl -4` **and** `curl -6` must both succeed from inside the
container before the deny. Without routable IPv6, IPv6 denial cannot be proven
and strictly-mode runs fail closed by design.

**BR-14-008 parity:** with deny ON the API makes a real siteverify HTTPS request
that cannot connect → non-prod config (`failOpen: true`, `.dev/Test|.dev/Development`)
bypasses CAPTCHA and login continues; prod-parity config (`failOpen: false`,
`configs/appsettings.init.json`) fails closed (428/503), never fail-open.
Evidence: Olivia's AC-2 execution against this harness.

**Secrets hygiene:** the harness logs only container names, FQDN, resolved IPs,
and rule indices — never `.env` values or any credential material.

---

## 🔗 Related Documentation

- **CLAUDE.md** - Repo-specific AI instructions (per-repo)
- **AGENTS.md** - Platform navigator (symlink: root → `coding-standards/AGENTS.md`)
- **.opencode/** - OpenCode configuration
- **uranus/arc-agents/standards/** - Mirror copy for backward compatibility

---

**For AI Tools**: When the user references "OElite coding standards" or "coding standards", you MUST read and follow the standards in this directory. Start by reading the relevant standard file for the technology being used.
