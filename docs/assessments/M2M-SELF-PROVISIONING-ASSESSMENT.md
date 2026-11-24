# M2M Self-Provisioning & Dependency Architecture — Assessment (coding-standards #121)

**Document ID**: OELITE-ARCH-ASSESS-121
**Status**: Assessment deliverable — input to review; NOT a standard amendment
**Version**: 1.0 (2026-11-24)
**Owner**: Marcus (architecture)
**Source issue**: coding-standards #121 ([TASK-115])
**Assessed standard**: OELITE-ENG-M2M-001 (`1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md`, doc 19, issue #112 lineage) + its ratified companions: doc 20 (`20-SANDBOX-LIVE-MODE-STANDARD.md`), `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` v1.0.0, XIP-1 (`agents/skills/cross-service-integration-pattern/SKILL.md`, design authority origin-auth #1693 notes 58785/58786)
**Referenced implementation**: Origin Auth Provisioning API v1 (origin-auth #1693 — currently research+spec phase per the issue's stated deliverable; XIP-1 reference provider)
**Referenced product contracts**: doc 19 §13 product table; doc 20 §10.2 rollout ordering (Origin Auth #1833 → Apex #973 → Orion #210 → Kortex → Venus)
**Reviewer audience**: Marcus, Maya, Daniel, Ethan, Olivia, Isabella, Emma (per AC-6 of #121)

> **Boundary of this document.** Per the #121 assessment-phase constraints: this document only assesses and proposes. It does **not** amend doc 19 or any ratified companion (those require separate review per the standards-change process), does **not** implement anything, and does **not** create child issues on GitLab (§7 lists them for the parent to dispatch). Every proposed change below is checked against the ratified content of doc 19/doc 20/M2M-SANDBOX-LIVE-MODEL/XIP-1 and the stakeholder directives they operationalize (epic #1832 rulings 95677/95710/95779, spec concurrence notes 105155/105156/105160, Marcus ruling 103093 provider-lane gating). Nothing here contradicts OELITE-ENG-M2M-001.

---

## 1. Executive summary

Doc 19 (with doc 20, the ratified M2M Sandbox/Live spec, and XIP-1) already covers a substantial share of issue #121's scope: bootstrap trust and anti-abuse for unknown applications, idempotency/replay semantics with no secret re-disclosure, separate lifecycle dimensions, capability-level compliance gating, audit/webhook/observability, and a phased rollout with release gates. That coverage is real and normative — the assessment below does not re-litigate it.

Five areas are genuinely under-specified for the full #121 scope:

1. **G-1 — Cross-product onboarding during Scenario B for a represented third party** (largest gap). The standard has exactly two provisioning lanes: the open third-party lane (doc 20 enrollment, org acts for itself) and the first-party XIP-1 pair lane (platform-operator trust). There is no normative lane for the case where **product A provisions product B's tenant/account on behalf of a third-party organisation registering with A** — e.g. Apex Billing provisioning an Origin Auth tenant for a new merchant, or Orion provisioning an Apex merchant/billing account for a new workspace customer. Neither existing lane covers it, and doc 19 §1.2 (Golden Rule 4 — no central application dependency; cross-product integration is an explicit business integration) forbids solving it with a shared control plane.
2. **G-2 — Cross-product dependency resilience.** Doc 19 §9.3 mandates durable orchestration + compensation + reconciliation in general terms and XIP-1 mandates pair-level reconciliation, but there is no normative text for dependency **cycles** (Origin Auth ↔ Apex mutual needs), minimum viable bootstrap per product, bounded degraded modes, circuit breakers, or fail-closed handling for payment/transaction integrity when a dependency's state is unknown.
3. **G-3 — Resumable provisioning and client-side persistence.** Idempotency and replay are normative (doc 19 §4.4, XIP-1 §2), but the standard never states the **durability contract**: what the calling application must persist before/after each call (provider base URL, enrollment reference, enrollment secret or its recovery path, idempotency keys, credential metadata), what its stable external identity is across process restarts, and how a third-party app recovers a **totally lost machine credential** (rotation requires valid auth; doc 20 §5.1 secret-replacement covers only the enrollment secret).
4. **G-4 — Human action-required as a first-class lifecycle dimension with capability disclosure.** `action_required` exists as a provisioning state (§9.2) and via checklist/statusUrl (doc 20), but the standard does not require action-required payloads to enumerate **currently allowed vs. gated capabilities** (action type, secure expiring action reference, allowed set) as a machine-readable surface in its own right.
5. **G-5 — Dependency-failure conformance.** Doc 19 §14's test matrix omits a dependency-failure suite (AC-5 of #121 explicitly names one), and there is no shared, machine-readable conformance artifact that products reuse (§1.2 permits reuse; nothing defines the artifact).

Recommendation: a single doc-19 amendment issue (with doc 20 cross-references, additive only) covering §3.4 (trusted-lane new-org cross-product onboarding contract), §4.4 extension (resumability + client persistence), §9.2 extension (action-required dimension), a new §9.5 (cross-product dependency resilience), and §14 extension (dependency-failure suite) — then product child issues in the ratified rollout order (Origin Auth reference → Apex → Orion), gated on the verified provider lane per ruling 103093. KYB/KYC gate **content**, born-Live eligibility for non-pair trust mechanisms, and commercial terms are stakeholder/policy decisions and are flagged in §8, not proposed as code.

---

## 2. Method and sources

- Line-by-line mapping of #121's six ACs and eight scope bullets against: doc 19 v1.0 (incl. §0 sandbox cross-ref, §4.5 naming rule), doc 20 v1.0, `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` v1.0.0 (ratified; implementation gated on provider lane per ruling 103093), XIP-1 skill, `m2m-product-standard` and `architecture-design` skills.
- Reference-implementation status checked via GitLab: origin-auth #1693 (Provisioning API v1: `POST /v1.0/provision/bootstrap`, `billing-link`, `credentials/rotate`; idempotency keyed `(external_id, clientInstanceId)`; show-once `api_key`; `credentialsAlreadyIssued` replay flag; jti reuse auto-revoke; ≤1h token TTL) — issue open, research+spec phase; the #1693 "deliverable THIS phase" is research + product spec, not implementation.
- Product-contract status: doc 19 §13 rows and doc 20 §10.2 ordering are the only product-level contracts in the standard; Apex Billing has no endpoint-level M2M contract in the standard yet (§6.3 below); Orion's contract surfaces are the origin-auth observability migration contract §8.7 (MR !1368) + doc 19 §4.5 naming.

---

## 3. Scope-area gap map

| # | #121 scope area | Current-standard state | Verdict | Where it lives today |
|---|---|---|---|---|
| S1 | Scenario B new-org registration; Apex → Origin Auth tenant/application; Orion → Apex merchant/billing account | Scenario B flow described but not normative (§3.1); bootstrap trust gate normative (§3.2); open-lane sandbox enrollment ratified (doc 20); XIP-1 covers **first-party pair** provisioning only | **PARTIAL / GAP for represented third party** (G-1) | doc 19 §3.1–3.2, §1.2, §1.3; doc 20 §2, §10.3; XIP-1 §1–2 |
| S2 | Bootstrap trust + anti-abuse for previously unknown applications | Trust-mechanism gate, show-once enrollment secret, PoW challenge non-disableable, TTL clamp, velocity caps, farm detection all ratified | **SATISFIED** (minor: doc 19 §3.2 could cross-ref doc 20 §7 velocity controls explicitly) | doc 19 §3.2, §11.2; doc 20 §4.1–4.2, §7; rulings 95677/95710 |
| S3 | Stable external identity; idempotency; replay; credential delivery; recovery; client-side persistence | Idempotency/replay + no-secret-re-disclosure normative; show-once credentials normative; enrollment-secret recovery ratified; machine-credential total-loss recovery and client persistence obligations absent | **PARTIAL** (G-3) | doc 19 §4.4, §5.3; XIP-1 §2; doc 20 §5.1, §9.3 |
| S4 | Separate lifecycle dimensions (software account / subscription / machine access / compliance / merchant-payment-payout / human action-required) | §9.2 mandates separate dimensions for machine client, delegation, provisioning request, subscription, product resource, compliance case, capability, financial eligibility; four Apex decisions explicit (§11.1); human action-required is a state inside provisioning + checklist items, not its own dimension | **SATISFIED / MINOR GAP** (G-4) | doc 19 §9.2, §11.1, §4.3; doc 20 §2.4, §5, §6.2 |
| S5 | Origin Auth ↔ Apex dependency cycles; minimum viable bootstrap; degraded modes; circuit breakers; transaction/payment safety; reconciliation; source-of-truth ownership | GR4 (product-owned, no central dependency) and §9.3 (durable jobs, compensation, never-delete reconciliation, drift recorded) are normative; XIP-1 mandates source-of-truth matrix + reconciliation for pairs; cycles, minimum viable bootstrap, bounded degraded mode, circuit breakers, fail-closed payment safety **not specified** | **GAP** (G-2) | doc 19 §1.2, §9.3; XIP-1 §3–4 |
| S6 | Cross-product onboarding contracts; conformance tests; readiness gates; phased rollout | OpenAPI + error registry + event envelope normative; §14 seven test suites normative; §15 DoD normative; doc 20 §10.2 rollout ordering ratified; dependency-failure suite and shared conformance artifact absent; product readiness gate not tied to dependency availability | **PARTIAL** (G-5) | doc 19 §4.3, §12, §14–16; doc 20 §10.2 |

---

## 4. AC-by-AC assessment and proposed normative changes

For each AC of #121: what the standard already answers (cited), what is missing, and the proposed normative change (for the amendment issue, not applied here). Each proposal is additive to OELITE-ENG-M2M-001 and compatible with rulings 95677/95710/95779, 103093, and notes 105155/105156/105160.

### AC-1 — Approved bootstrap mechanism → one idempotent provisional org/account + scoped machine credential, no portal navigation

**Already covered.** Doc 19 §3.2 enumerates the approved bootstrap mechanisms (admin session, invitation token, org-issued credential, federated workload identity, device grant, signed time-limited registration grant, XIP-1 enterprise provisioning) and prohibits anonymous machine trust. Doc 20 invariant 1 guarantees the open lane is zero-human-step to sandbox. XIP-1 §2 guarantees the pair lane is idempotent with show-once secrets. Golden Rule 1 prohibits portal-only automatable steps; Golden Rule 7 requires provisioning controls.

**Gap (G-1).** For the trusted third-party lane, the standard does not normatively define the **response contract** for a *new organisation*: one idempotent provisional org/account creation-or-return, statusUrl, scoped credential issuance, and which doc-20 mode the account lands in. XIP-1's bootstrap contract is pair-scoped (partner-issued Provisioning Token); doc 20's enrollment is the open untrusted lane. "Previously unknown but trusted application presents an approved bootstrap mechanism" is a third case.

**Proposed change (doc 19 amendment — new §3.4 "Trusted-lane new-organisation onboarding contract"):**

- GIVEN an approved bootstrap trust mechanism from §3.2 (other than the doc-20 open lane and the XIP-1 pair lane), WHEN a previously unknown application requests new-organisation onboarding with minimal required data, THEN the provider MUST create or return **exactly one** provisional organisation and account, idempotently keyed on a provider-declared key pair (candidate shape: `(bootstrap-mechanism reference, application stable external identity)`), returning `org_…`, `prov_…`/`enr_…` reference, `statusUrl`, and one scoped machine credential — with no portal navigation before first sandbox-capable API call (GR1; doc 20 invariant 1 applies as the capability floor).
- The account's mode on creation defaults to `sandbox` per doc 20; a trusted-lane account MAY be born `live` **only** where a ratified pair contract declares verified status (doc 20 §10.3 / concurrence note 105156 Q2 — unchanged; extension is a policy decision, §8 D-1).
- Anti-abuse controls of doc 20 §4.2/§7 apply to this lane (velocity caps, challenge posture, TTL clamp) with provider-config thresholds.
- Provider-initiated downstream provisioning on behalf of the represented org (Apex → Origin Auth tenant; Orion → Apex merchant) MUST use the pattern of the new §3.5/§9.5 (below): the representing product issues a scoped, budget-capped, tenant-allowlisted downstream provisioning credential derived from the represented org's consent trail — never a platform-admin credential (XIP-1 §5 least-privilege rule carried into doc 19).

**Rationale.** Makes the AC-1 journey implementable without inventing a new trust class: it reuses §3.2's enumerated mechanisms, doc 20's mode model, and XIP-1's proven anti-abuse list. Golden Rule 4 is preserved because each product still owns its provisioning; the representing product merely acts as an authenticated bootstrap client.

### AC-2 — Retry after timeout/restart with stable external identity + idempotency key → original operation, no duplicates, no secret re-disclosure

**Already covered.** Doc 19 §4.4 (idempotency keys on consequential mutations; same key + equivalent payload replays the original result; same key + different payload → `409 IDEMPOTENCY_KEY_CONFLICT` + audit alarm; **replay MUST NOT re-deliver secret material**); XIP-1 §2 (`(external_id, clientInstanceId)` keying; `credentialsAlreadyIssued: true` on replay; rotation-only re-secret); doc 20 §3.3 test 5 (replay mints no additional quota-bearing principals) and §5.1 secret-replacement.

**Gaps (G-3).**
1. No normative **client-side persistence obligation** — the AC's "reuses its stable external identity" has no definition of what the application must durably persist and in what order relative to the calls it makes.
2. No normative definition of the **stable external identity** for the trusted/open lane (XIP-1's `external_id` is pair-level).
3. **Machine-credential total-loss recovery** is unspecified: rotation (§5.3) and XIP-1 rotate require valid authentication; a third-party app that loses its only machine credential has no ratified re-establishment path (the doc 20 §5.1 secret-replacement flow covers the enrollment secret only).

**Proposed changes (doc 19 amendment — extend §4.4 with "Provisioning resumability and client persistence"):**

- Provider-side: every provisioning/enrollment/credential operation MUST be resumable for its defined retention window: repeating the call with the same stable external identity + idempotency key returns the original resource/operation (including terminal states), never a duplicate tenant/account/subscription, and never secret re-disclosure (existing §4.4 rule restated as the resumability contract).
- Client-side (normative "MUST persist before proceeding" checklist for integrating applications, published in each product's M2M docs): provider base URL + API version; provider-assigned stable references (enrollment/`prov_` IDs); the show-once secrets at issuance time or the documented recovery path reference; the client's own stable external identity (application-level install/tenant key, defined by the app — the provider must not require it to change across retries); idempotency keys; credential metadata (`crd_…`) — but never secret material in logs or telemetry (§10.1).
- Credential-loss recovery: GIVEN an application that retains its enrollment reference (or pair-lane Provisioning Token channel) but has lost all machine credentials, WHEN it completes the provider's recovery flow (enrollment-secret-authenticated or XIP-1 rotate for pairs), THEN the provider issues a replacement scoped credential with show-once delivery, revokes the lost credential set with token-propagation (doc 19 §8.4 / spec §10.5), and audits the recovery event. Constant-response recovery errors (no enumeration oracle), mirroring `ENROLLMENT_SECRET_INVALID` semantics (spec §9.5 / note 105155).
- If the application lost the enrollment secret itself: doc 20 §5.1 secret-replacement is the recovery path — unchanged.

**Rationale.** AC-2 is otherwise unimplementable deterministically: retries work, but the standard never tells integrators what durability they must guarantee, and "stable external identity" is undefined off the pair lane. The additions restate and extend existing §4.4/XIP-1 semantics rather than introducing new primitives.

### AC-3 — Human-verification gate → explicit action-required status, action type, secure expiring action reference, allowed capabilities; no silent failure; no premature regulated privileges

**Already covered.** Doc 19 §4.3: errors identify the action explicitly (`verify_identity`, `complete_kyb`, …) with secure action URL and expiry; `VERIFICATION_REQUIRED` / `COMPLIANCE_REVIEW_REQUIRED` codes exist. §9.2: `action_required` is a first-class provisioning state. §11.1: compliance restricts capabilities, not the product; machines submit evidence, never approve regulated activities. Golden Rule 8 + doc 20 §3: no financial/regulatory privilege at any tier without the provider's separate compliance decisions; Apex's four decisions individually gated. Doc 20 §6.2: mode/checklist state machine-visible. Doc 20 §6.4: `CHECKLIST_ITEM_REQUIRED`, `ACTIVATION_*` error codes with secure action URL + expiry.

**Gap (G-4, minor).** No requirement that action-required payloads enumerate the **currently allowed capability set** (what the principal may still do) alongside the required actions. Machines can infer it from mode/entitlements, but AC-3's "allowed capabilities" is explicit.

**Proposed change (doc 19 amendment — extend §9.2):** make "human action-required completion" an explicitly named lifecycle dimension alongside the §9.2 list (it already behaves like one via `action_required` + checklist items); REQUIRE statusUrl / error payloads in `action_required` condition to include: action type, machine-readable requirement ID(s), secure expiring action reference (existing §4.3 rule), **and the current allowed-capability set** (capability-level, per §11.1) so a client can compute what remains available without probing. No silent failure and no premature privilege are already normative — cite, don't restate.

**Rationale.** Small additive change; removes the only unspecified element of AC-3 without touching GR8 or the four-decision model.

### AC-4 — Origin Auth ↔ Apex mutual dependency unavailable during bootstrap/runtime → dependency-free bootstrap path, bounded degraded mode, fail-closed unsafe operations, durable retry + reconciliation, no payment/transaction integrity loss

**Already covered.**
- Doc 19 §1.2 Golden Rule 4 / §1.3: every product owns its M2M; no central provisioning app; integration with another product is an explicit business integration, never an architectural prerequisite. This already **implies** each product must be locally operational — the dependency-free bootstrap path is the GR4 consequence.
- Doc 19 §9.3: provisioning spans services; partial failure handled with durable orchestration (mercury Backplane / Restme queues — never fire-and-forget), bounded retries, compensating operations, and reconciliation jobs; XIP-1 §4: webhook-first + polling fallback + background reconciliation + drift recorded to audit (`cross_service_drift`); never-delete: re-sync attaches missing links or fails cleanly for admin review.
- XIP-1 §3: source-of-truth matrix is mandatory per data domain before implementation.
- Doc 19 §11.1/GR8: financial capabilities are separately gated — degraded operation must not flip them on.

**Gaps (G-2) — the standard has the pieces but no normative assembly for dependency failure:**
1. No definition of **minimum viable bootstrap** per product (what a product must be able to provision locally, with zero cross-product calls, to remain GR4-conformant when the partner is down).
2. No **bounded degraded mode**: what a product may continue doing while a partner is unreachable (e.g. Apex continues subscription/merchant workflows in local-authority mode, queues the Origin Auth tenant/link; links created later), with a bounded window and explicit `m2m.*` degraded-state events.
3. No **circuit-breaker / fail-closed** semantics for cross-product calls, especially where payment/transaction integrity depends on a dependency's state (fail-closed when the dependency's state is unknown; never guess entitlement or billing state).
4. Dependency **cycles**: Origin Auth ↔ Apex both need each other's artifacts at some lifecycle points (Apex needs tenant/application/credentials from Origin Auth; Origin Auth's commerce-facing checklist items reference subscription/payment state from Apex per doc 20 §5.2 Origin Auth row). No ratified pattern says which side is authoritative per dimension and how the cycle is cut at bootstrap time.

**Proposed change (doc 19 amendment — new §9.5 "Cross-product dependency resilience"):**

- **Minimum viable bootstrap (normative per product, extends GR4):** each M2M product MUST be able to complete a brand-new organisation's bootstrap to sandbox-operational using only local authority: its own org/account/credential issuance plus its own domain resources — without any call to another OElite product. Cross-product artifacts (tenant in Origin Auth, billing account in Apex, merchant link) are **eventually-linked**: created/linked asynchronously via the XIP-1 lane with durable retry; the journey MUST NOT block on them for sandbox capability (GR1 + doc 20 invariant 1 compatible).
- **Cycle-cut rule:** for each data domain the pair's source-of-truth matrix (XIP-1 §3) names exactly one owner; where both products need a peer artifact, the consumer stores the peer's external ID (XIP-1 cross-reference store) and MUST NOT block on the peer's availability for its own primary lifecycle. Concretely for Origin Auth ↔ Apex: identity/tenant/credential ownership → Origin Auth; subscription/merchant/payment/payout ownership → Apex; each degrades independently.
- **Bounded degraded mode:** a product operating without a reachable partner MUST (a) emit a durable degraded-state event (`m2m.dependency.degraded`, reason code, correlation), (b) operate only in local-authority scope — new regulated/financial capabilities remain gated (GR8), (c) queue all partner mutations durably with bounded retries (doc 19 §9.3), and (d) cap the degraded window by provider config; exceeding it escalates to `action_required`-style admin-visible state, never silent divergence.
- **Circuit breaker + fail-closed:** cross-product runtime calls (entitlement/verification lookups, payment-instrument validation, webhook fan-out) use bounded circuit breakers with fail-closed defaults for safety-critical reads: when the dependency state is unknown, operations that could create payment/transaction integrity loss (charging, payout, entitlement escalation, merchant activation) MUST be refused with a stable error code (`DEPENDENCY_UNAVAILABLE` — proposed registry addition; fail-closed, with `Retry-After`), while read-only/low-risk operations MAY proceed within the degraded cap.
- **Reconciliation:** restate XIP-1 §4 as normative for every M2M pair lane (webhook-first, polling fallback, background reconciliation, drift to audit, never-delete compensation) — currently XIP-1 is a skill; the amendment binds it into doc 19 §9 for M2M products.
- **Payment/transaction safety:** no payment, payout, or financial-record mutation may be committed on cached or assumed cross-product state (extends doc 19 §8.4 stale-cache rule to cross-product dependencies).

**Rationale.** This composes GR4 + §9.3 + XIP-1 into one normative section rather than inventing mechanisms; every element is traceable to an existing ratified rule. It also keeps Apex's four decisions intact under degraded operation.

### AC-5 — Conformance tests verify authn, tenant isolation, idempotency, lifecycle, credentials, audit, webhook, dependency-failure, compliance gates against stable machine-readable contracts

**Already covered.** Doc 19 §14 defines seven minimum suites (authentication, delegation, tenant isolation, provisioning incl. idempotent replay and partial-failure recovery, compliance gating, abuse, API conformance incl. envelopes/error codes/versioning/idempotency/event envelope/webhook signatures/OpenAPI validity) — all against doc 19 §12's OpenAPI requirement and §4.3's registry. Doc 20 §8 adds the mode/enrollment/ceremony/transition suites and the five bypass tests. Doc 19 §15 makes conformance tests a release gate.

**Gaps (G-5).**
1. **Dependency-failure suite absent** from §14 (AC-5 names it): no minimum verification for degraded mode, circuit-breaker fail-closed behaviour, queued-partner-mutation replay after recovery, reconciliation correctness, and no-payment-integrity-loss under dependency outage.
2. **Shared machine-readable conformance artifact undefined**: §1.2 says products MAY reuse approved conformance tests, but nothing defines the artifact (suite manifest keyed to contract versions: OpenAPI version, error-registry version, event-schema version, checklist-kind registry version).

**Proposed changes (doc 19 amendment — extend §14):**

- Add suite 8 "Cross-product dependency failure": partner outage during bootstrap → local minimum-viable bootstrap still completes; degraded-mode events emitted; window cap enforced; circuit breaker fails closed for payment/payout/entitlement-escalation on unknown state (`DEPENDENCY_UNAVAILABLE`), read-only continues; queued partner mutations replay exactly-once-effectively after recovery (idempotent, XIP-1 keyed); reconciliation job produces drift records, never silent gaps or partner-resource deletion (XIP-1 §4); mode/credential revocation propagation still verified during outage (doc 20 §3.3 test 4 semantics do not depend on the partner).
- Define the conformance artifact: a versioned, machine-readable conformance manifest (JSON) per product declaring implemented suites, the contract versions they verify, and pass evidence references — published alongside the OpenAPI doc; products MAY reuse a shared suite implementation (per §1.2) keyed to the manifest.
- AC-5's "webhook" and "audit" rows already exist in §14 suite 7 / §10 — cite unchanged.

**Rationale.** Fills exactly the named AC-5 hole; the shared manifest turns "MAY reuse" into an actionable artifact without mandating a central test service (GR4-safe).

### AC-6 — Assessment documents gaps, normative changes, ADRs, child issues, ownership, dependencies, rollout order

Satisfied by this document (§5 risk register, §6 dependency architecture, §7 child-issue breakdown with ownership and rollout order, §8 human decisions). ADR-level decisions that the amendment issue must carry: (1) trusted-lane idempotency key shape; (2) stable external identity definition for the non-pair lane; (3) `DEPENDENCY_UNAVAILABLE` code admission to the §4.3 registry; (4) degraded-window config key and default. Each is one-decision-per-ADR per the architecture-design skill §7.

---

## 5. Gap and risk register

| ID | Gap / risk | Severity | Disposition |
|---|---|---|---|
| G-1 | No normative lane for represented-third-party cross-product provisioning (Scenario B across products) | **High** — blocks Apex→Origin Auth and Orion→Apex journeys AC-1 depends on | Doc 19 §3.4 amendment + product child issues (§7) |
| G-2 | No dependency-resilience assembly (minimum viable bootstrap, degraded mode, circuit breakers, fail-closed payment safety); XIP-1 reconciliation is skill-level, not doc-19-normative | **High** — AC-4 wholly dependent | Doc 19 §9.5 amendment; binds XIP-1 §4 into §9 |
| G-3 | Client persistence + stable-external-identity undefined off pair lane; machine-credential total-loss recovery unspecified | **High** — AC-2 not deterministically implementable | Doc 19 §4.4 extension |
| G-4 | Action-required payloads lack allowed-capability disclosure; action-required not a named dimension | **Medium** | Doc 19 §9.2 extension (small) |
| G-5 | No dependency-failure conformance suite; no shared conformance manifest | **Medium** | Doc 19 §14 extension |
| R-1 | Origin Auth Provisioning API v1 (#1693) is research+spec phase; implementation gated on owner ratification and the verified provider lane (ruling 103093) | Medium — sequencing risk, not a design gap | Product children scheduled after amendment; provider lane first (doc 20 §10.2 order) |
| R-2 | Apex Billing has no endpoint-level M2M contract in the standard (doc 19 §13 is descriptive; apex #973 not started) | Medium | Apex child issue owns the contract; amendment must not over-specify Apex internals (no universal KYB, §11.1) |
| R-3 | Born-Live extension to non-pair trust mechanisms would weaken ratified sandbox posture if done by config alone | High if done wrongly | Flagged as human decision D-1; default remains sandbox |
| R-4 | Degraded-mode window could silently become permanent without the cap + escalation | Medium | §9.5 amendment includes cap + admin-visible escalation |
| R-5 | Stale-worktree hygiene: marcus-165 worktree exists with no MR (noted by worktree-create) | Low — process | Emma/marcus periodic `worktree-check-stale` |

---

## 6. Dependency-cycle and failure-mode architecture (assessment view)

Reference architecture implied by the standard's own rules — for the amendment issue to normativize (§4 AC-4), and for product teams to design against:

```
Third-party app ──(approved bootstrap mechanism, §3.2)──▶ Product A (e.g. Apex)
   Product A: local minimum-viable bootstrap (org/account + scoped credential)   ← GR4
   Product A ──(scoped, budget-capped downstream provisioning credential)──▶ Product B (Origin Auth)
   Product B: tenant + machine client creation (XIP-1-shaped contract, #1693 reference)
   Cross-reference IDs written on both sides (XIP-1 §3) — source-of-truth matrix per domain
   Link/verify mutations → durable queue (mercury Backplane) → webhook-first sync → reconciliation
   Dependency outage: degraded mode (bounded) · circuit breakers · fail-closed financial ops
   Payment integrity: never commit on unknown/cached cross-product state (§8.4 extension)
```

Key failure modes and required behaviour:

| Failure | Required behaviour (source) |
|---|---|
| Partner down during bootstrap | Local bootstrap completes; partner artifacts queued; sandbox capability unaffected (GR4 + doc 20 invariant 1) |
| Partner down at runtime, financial op | Circuit breaker fail-closed → `DEPENDENCY_UNAVAILABLE` + `Retry-After`; no charge/payout on unknown state (proposed §9.5) |
| Provisioning step fails after partner created its resource | Compensating soft-delete/archive + audit; re-sync never deletes partner resource (XIP-1 §4, doc 19 §9.3) |
| Lost correlation / drift | Reconciliation job records drift (`cross_service_drift`), attaches missing link or fails cleanly for admin review (XIP-1 §4) |
| Credential lost by third party | Recovery flow per proposed §4.4 extension; revocation propagates to token validation (spec §10.5) |
| Revocation while degraded | Revocation is local-authority; token-level propagation must not depend on the partner (doc 19 §8.4; doc 20 §3.3 test 4) |
| Human gate reached while degraded | `action_required` status remains visible (local state); ceremony unaffected (product-local per note 105160 Q1) |

---

## 7. Proposed child issues (for the parent #121 to dispatch — NOT created in this phase)

Ordering follows the ratified rollout (doc 20 §10.2) and ruling 103093 (implementation gated on the verified provider lane).

| # | Child issue (suggested title) | Repo | Owner | Depends on | Scope summary |
|---|---|---|---|---|---|
| C-1 | [TASK] Doc-19 amendment: trusted-lane cross-product onboarding (§3.4), resumability/persistence (§4.4), action-required dimension (§9.2), dependency resilience (§9.5), dependency-failure suite (§14) — with doc 20 cross-refs | coding-standards | Marcus (author), Maya + Isabella + Emma review | This assessment | Normative text per §4 above; ADRs for the four named decisions; error-registry addition `DEPENDENCY_UNAVAILABLE` |
| C-2 | [FEATURE] Origin Auth: trusted-lane new-org onboarding endpoint + resumability + credential-loss recovery on Provisioning API | uranus/origin-auth | Daniel; Maya security review mandatory | C-1; #1693 ratification; #1833 provider lane | Extends Provisioning API v1 (bootstrap/billing-link/rotate) with §3.4 contract; reference implementation for C-3/C-4 |
| C-3 | [FEATURE] Apex Billing: M2M onboarding contract (billing-account + merchant application + four-decision action_required surfaces) and dependency-resilient bootstrap | jupiter/apex | Daniel; Maya security review; Victor perf review for metering | C-1, C-2 | Apex-side of G-1/G-2; four separate decisions preserved in every payload; no universal KYB — checklist content is provider config (doc 20 §5.2) |
| C-4 | [FEATURE] Orion: workspace provisioning + Apex merchant/billing-account provisioning via XIP-1 lane | uranus/orion | Daniel; Ethan infra review | C-1, C-3 | Orion-side of G-1; worker identities scoped, never inherited (doc 19 §13); §4.5 naming rules |
| C-5 | [INFRA] Shared durable retry / reconciliation / circuit-breaker pattern packaging (mercury Backplane jobs) | mercury/runners + coding-standards skill update | Ethan | C-1 | Reusable degraded-mode + reconciliation job pattern; not a central service (GR4) |
| C-6 | [TEST] Conformance manifest + dependency-failure suite implementation guide | coding-standards (+ per-product) | Olivia | C-1 | Suite 8 verification steps; manifest schema; per-product application in C-2/C-3/C-4 |
| C-7 | [DOCS] Onboarding-flow reference documentation for Origin Auth and Apex Billing journeys | coding-standards docs + product repos | Isabella | C-2, C-3 | Reference flows per #121 deliverables; REQUIREMENTS-AUTHORITY applies to any factual wording |

Each child must meet Definition of Ready (TASK-TEMPLATES §1) when created, inherit the #121 authorization clause, and carry mandatory Maya review for all new auth surfaces (workflow.md Identity/Auth triggers; XIP-1 §5).

---

## 8. Human business decisions required (flagged, not proposed as code or standard text)

| ID | Decision | Why it is policy, not engineering | Default if undecided |
|---|---|---|---|
| D-1 | May a trusted-lane (non-XIP-1-pair) account be born **Live** rather than Sandbox? Which trust mechanisms qualify? | Commercial risk acceptance; ratification posture currently grants born-Live only to ratified pair lanes (doc 20 §10.3, note 105156 Q2). Extending is a stakeholder call on risk appetite. | Sandbox (doc 20 default) |
| D-2 | Apex KYB/KYC checklist **content**, escalation thresholds, jurisdictions for sanctions screening, document classes | Regulatory/compliance policy per jurisdiction; doc 19 §11.1 mandates "no universal KYB" — the platform enforces the mechanism, the business declares the content (doc 20 §5.2) | Apex's existing compliance flows (doc 19 §13) |
| D-3 | Whether Apex may create Origin Auth tenants for **sub-merchants** of its merchants (nested commercial model), and any tenant-count/allowlist budgets for downstream provisioning | Business model + commercial terms; XIP-1 §5 provides the technical budget mechanism but values are commercial | Not enabled until decided |
| D-4 | Commercial terms of cross-product provisioning (who bears cost; control plane remains free per XIP-1 anti-pattern; metering only data plane) | Pricing/commercial | Control plane free (XIP-1 rule) |
| D-5 | Velocity-cap values, TTL values, degraded-window values per provider | Already framework-governed (ratified minimums/fail-closed ranges); specific per-provider values are business config | Ratified defaults (14d TTL etc.) |
| D-6 | Data-residency/region constraints for cross-provisioned tenants (e.g. Apex EU merchant → which Origin Auth region) | Regulatory/GDPR | Follow `Region` pinning rules (architecture-design §10.3) |
| D-7 | Kortex scope: confirm Kortex adopts §3.4/§9.5 only as an edge consumer (it owns no other product's commercial subscription per doc 19 §13) | Product-boundary confirmation | Per doc 19 §13 |

Note on #121 AC-3's phrase "operates before human completion of KYB/KYC/terms/billing verification where safe": "where safe" is precisely D-2 + D-1 — the engineering answer is the ratified Sandbox ceilings + capability-level gating (doc 20 §3, GR8), which already makes pre-verification operation safe *by construction within ceilings*. No new engineering mechanism is needed for that clause beyond G-1/G-4.

---

## 9. Explicit non-goals of this document

- No standard text amended: all §4 proposals go to child issue C-1 for separate review (Marcus authorship; Maya/Isabella/Emma review per the standards-change process).
- No child issues created on GitLab in this phase (§7 is the breakdown for the parent).
- No implementation, no code, no product-repo changes.
- No re-ratification of settled rulings: sandbox ceilings, TTL clamp, challenge posture, ceremony, four-decision model, XIP-1 semantics, technology-abstraction naming are cited as-is.
- Technical conformance to doc 19 does not establish legal/regulatory compliance (doc 19 §17 — carried).

---

## 10. References

- OELITE-ENG-M2M-001 — `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (doc 19; source issue #112)
- OELITE-ENG-SLM-001 — `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` (doc 20; source #139)
- `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` v1.0.0 (ratified; concurrence notes 105155/105156/105160 on helios/kortex #388)
- XIP-1 — `agents/skills/cross-service-integration-pattern/SKILL.md` (design authority origin-auth #1693 notes 58785/58786)
- Origin Auth Provisioning API v1 — origin-auth #1693 (open; research+spec phase); #1833 (sandbox adoption, provider lane); #1832 epic rulings 95677/95710/95779/95681
- Apex Billing — doc 19 §13; doc 20 §10.2 (apex #973); four-decision model doc 19 §11.1
- Orion — origin-auth contract §8.7 (MR !1368); doc 19 §4.5 (coding-standards #147); doc 20 §10.2 (orion #210)
- coding-standards #121 (this task), #112 (doc 19), #139 (doc 20), #143 (doc-20 generalization), #147 (naming rule)
- Skills: `m2m-product-standard`, `cross-service-integration-pattern`, `architecture-design`

---

## Change History

| Date | Author | Change |
|---|---|---|
| 2026-11-24 | Marcus | Initial assessment from coding-standards #121: scope-area gap map (§3), AC-by-AC analysis + proposed normative changes (§4), risk register (§5), dependency-cycle architecture (§6), child-issue breakdown (§7), human-decision flags (§8). |
