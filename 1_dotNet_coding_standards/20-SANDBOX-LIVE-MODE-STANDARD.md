# 20. Sandbox/Live Two-Mode Standard for Public-API Platforms

**Document ID**: OELITE-ENG-SLM-001
**Status**: Active (since 2026-11-11)
**Version**: 1.1
**Owner**: Marcus (architecture), Maya (security), Ethan (infrastructure), Isabella (requirements authority)
**Source issue**: coding-standards #139 · Definitive product spec: `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (general, v2.0.0-draft — ALL public-API applications); M2M instance: `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (v1.0.0-draft, MR !151) · Parent epic: origin-auth #1832 (rulings 95677 Marcus / 95710 Maya)
**Related**: `19-M2M-INTEGRATION-STANDARD.md` (doc 19 — identity, isolation, provisioning, audit), `agents/skills/m2m-product-standard/SKILL.md`, `agents/skills/sandbox-live-mode-standard/SKILL.md`, `agents/skills/cross-service-integration-pattern/SKILL.md` (XIP-1), `18-DYNAMIC-PEER-CREDENTIALS.md` (TTL clamp pattern), `16-SHARED-LOCAL-INFRASTRUCTURE.md`
**Applies to**: **Every OElite platform exposing an OpenAPI/API surface for public consumption** — not only the four M2M products. Currently: Origin Auth, Apex Billing, Orion, Kortex, and the Venus family (Aveniq, Obelisk, Sip, Stela) wherever they publish a public API; all future products.

**Note**: The Sandbox/Live two-mode model is now a **platform-general** requirement for ALL applications offering Open/public APIs, not only M2M products. See `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft) for the generalized product specification, and `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (v1.0.0-draft) for the M2M instance. M2M products implement the general model via doc 19 + the M2M instance spec + this standard.

---

## 1. Purpose and Scope

This standard defines the mandatory **Sandbox/Live two-mode account and capability model** for every OElite platform that provides an API for public consumption. It operationalizes the stakeholder directive ratified on epic #1832 (notes 95677 / 95710 / 95779):

> Full sign-up automation with human verification at a later point — system automation and integration MUST NOT be blocked by registration and credentials.

### 1.1 The two modes (normative definitions)

| Mode | Definition | Human steps at entry |
|---|---|---|
| **Sandbox** | Full operational capability within **data-layer-enforced ceilings**: zero human intervention at provisioning — one open API call yields an enrollment record, credentials, and an immediately usable sandbox-tier principal | **Zero** |
| **Live** | Escalated capability unlocked **only by a human portal activation ceremony** performed by an account owner using details obtained during M2M provisioning | Ceremony (two-factor), then provider-defined checklist |

**Note**: The two-mode model is now a **platform-general** requirement for ALL applications offering Open/public APIs, not only M2M products. See `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` for the generalized product specification. |

### 1.2 The five invariants (acceptance criteria for all adopting platforms)

1. **Zero-human-step sandbox**: `POST /v1.0/enrollment` (open, challenge-gated, `Idempotency-Key` required) returns enrollment record + `statusUrl` + enrollment secret AND enables immediate sandbox-tier machine-client registration — one open call → credentials → consuming. No email verification, no approval queue, no portal visit before first successful sandbox API call.
2. **Data-layer ceilings, not code branches**: the sandbox capability ceiling (quotas, scopes, rate budgets, metering rates, data isolation) is **config-enforced per provider and enforced at the data layer on every repository query, regardless of verification state**. Verification gates ESCALATION only.
3. **Additive transition**: Sandbox → Live never loses sandbox state, history, credentials, clients, or meters. Live is layered on top of Sandbox, not a replacement of it.
4. **Failure never revokes**: failed or abandoned activation leaves the account **fully Sandbox — never revoked for failing activation**. Revocation occurs only via the ratified abuse-hygiene timer or abuse quarantine, both with tombstone + full audit and never-delete semantics (doc 19 §9.3, BR-33-006).
5. **Config-driven, never code-branch**: every per-mode difference (ceilings, quotas, scopes, rate budgets, metering rates, checklist content) is provider configuration evaluated by shared services. Product code MUST NOT contain `if (mode == Sandbox)` business-branch logic beyond loading the mode's config profile.

### 1.3 Definition of "public consumption surface"

A platform **MUST** adopt this standard when it exposes any of the following to parties other than first-party OElite services and first-party employees:

- An OpenAPI-documented HTTP API intended for external developers, customers, partners, or AI agents (including MCP servers and agent adapters);
- A machine-credential issuance path reachable without a pre-existing first-party trust relationship (no XIP-1 provision-ring membership, no enterprise provisioning integration);
- A self-service sign-up or enrollment endpoint.

First-party-only surfaces (internal admin APIs, service-to-service pairs already governed by XIP-1 pair lanes, CI-internal endpoints) are **exempt by default** — they are not public consumption surfaces.

### 1.4 Exemption process

A platform claiming that a given API surface is internal-only MUST:

1. Open a GitLab issue on its own repo tagged `slm-exemption` declaring each exempt route group, the trust mechanism that gates it (XIP-1 token, per-developer IAM client per doc 18, admin session), and why no external party can reach it.
2. Obtain **owner sign-off from Marcus (architecture)** — recorded as an issue comment — confirming the surface has no public enrollment path and no delegation from a public-consumption principal.
3. Re-affirm annually or on any route-group change. An exempt surface that later acquires an open enrollment path immediately falls under this standard.

A platform MAY be fully exempt (e.g. a pure internal tool with zero external API) with a single platform-level declaration using the same process.

---

## 2. Mode Semantics

### 2.1 Sandbox mode

Sandbox grants **full operational capability within ceilings**: the sandbox principal can register machine clients, call the product's real APIs, consume real resources (per provider policy), and integrate end-to-end. Sandbox is a *capability bound*, not a feature amputation — nothing in the sandbox flow is simulated, mocked, or deferred (zero-mock-data principle applies unchanged).

Sandbox ceilings (all config-per-provider, all data-layer enforced):

| Ceiling dimension | Requirement |
|---|---|
| Machine clients | ≤ 3 per sandbox account (Maya 95710 §2 clamp; config-enforced, fail-closed on absent config) |
| Request quota | Finite metered daily request quota, provider-set — **MUST be finite and small; zero/absent quota config refuses to start** |
| Scopes | Sandbox allowlist only — no scope beyond the allowlist is grantable until activation completes |
| Rate budgets | Per-mode rate limits, fail-closed 429 on breach |
| Metering rates | Sandbox metering may differ (e.g. free tier); meters accumulate, never reset on transition |
| Data isolation | Sandbox principals see only sandbox-scoped resources of their own organisation — §6 isolation extended with the mode dimension (§3) |
| Financial/regulatory privilege | **None** (GR8) — Apex's four decisions (subscription ≠ merchant approval ≠ payment-processing eligibility ≠ payout eligibility) individually gated at every tier |

### 2.2 Live mode

Live is unlocked by the **activation ceremony** (§5) plus completion of the **provider-defined activation checklist** (§5.3). Live capability is graduated via provider-defined `liveLevel` sub-levels (e.g. Apex's progressive commercial unlock) — but the **mode enum stays two-valued** (`sandbox | live`); sub-levels are configuration inside Live, never a third mode.

### 2.3 Transition semantics

- **Sandbox → Live is additive**: sandbox history, credentials, clients, meters, and audit trail are preserved verbatim; plan entitlements replace sandbox ceilings; meters are NOT reset.
- **Live failure → stays Sandbox**: checklist rejection, expired activation tokens, abandoned ceremonies all leave the account sandbox-active. `action_required` states may recur, but capability never drops below sandbox baseline due to activation failure.
- **Re-entry**: an account may cycle `(action_required → live)*` per doc 19 §9.2; each cycle re-evaluates the checklist; prior checklist completions are retained (items are immutable once approved unless re-verification is provider-configured, e.g. KYB expiry).
- **Downgrade**: Live → Sandbox (provider-initiated suspension of a Live capability, e.g. compliance restriction) restricts the affected **capabilities**, not the whole account, per doc 19 §11.1; emitted as `m2m.account.reverted_to_sandbox` with reason code.

### 2.4 Mode ≠ registration state

Mode is a **separate lifecycle dimension** alongside the registration state machine of doc 19 §9.2 (doc 19 already mandates separate lifecycle dimensions per concern — mode is one more). The doc-19 §3.3 rule "identities in any state other than `active` receive no operational access" is mapped as follows: `sandbox_active` (and `live`) ARE operational-access registration states; `enrolled` (pre-client-creation) is not. The mode dimension never gates registration state and vice versa — a sandbox account in registration state `active` with mode `sandbox` has full sandbox operational access.

---

## 3. Data-Layer Enforcement Architecture

The mode dimension is enforced **at the data layer**, exactly as tenant isolation is (doc 19 §6). A code-level scope check alone is insufficient — this is the primary architectural control of the entire model.

### 3.1 Mandatory pattern: mode-dimension filtering on every repository query

Tenant isolation per doc 19 §6 (`Region` / `IOwnedEntity` filtering on EVERY repository query) is **extended with the mode dimension**:

- Entities whose visibility or quota depends on mode carry a mode field (`mode: sandbox | live`, plus `liveLevel` where applicable) as part of their ownership/scoping key.
- Every repository query for mode-sensitive collections filters on `(organisation, region, mode)` atomically — the mode filter is not optional, not caller-supplied, and not derived from client claims; it is resolved server-side from the authenticated principal's entitlement record (GR7).
- A query constructed **without** the sandbox filter MUST fail (parameter-required API design or repository guard), so omission is a compile-time/runtime error, not a silent broad read. This mirrors Maya's bypass-test (1) below.
- Quota counters are reservation-atomic (doc 19 §9.4): parallel requests racing the boundary cannot exceed the cap.

### 3.2 Server-side entitlement/quota enforcement per mode

On **every request** (not frontend visibility, client flags, agent instructions, or cached data — GR7 / doc 19 §9.4):

1. Resolve the principal's mode + ceiling profile from the entitlement service (cache `IRestmeCache` with TTL + invalidation on write, per doc 19 §8.4).
2. Check: scope ∈ mode allowlist · quota remaining > 0 (atomic reserve) · rate budget not breached.
3. Breach → fail-closed rejection with the canonical error codes (§6.4). Never silently degrade, never serve partial results outside the ceiling.

**Burst-shape requirement (agent-traffic profile).** Sandbox quotas and rate budgets MUST be **token-bucket shaped**: a small config-declared burst allowance over a sustained floor — never a single flat counter that an exploratory AI agent can exhaust in one burst. Rationale: agent traffic is bursty and probing-heavy; a flat quota incentivizes quota-exhaust-then-re-enroll churn (re-enrollment churn is itself an abuse vector — farm detection §7.2 and the velocity caps §7.1 still apply to it). The bucket shape is per-provider config evaluated by the same shared services (invariant 5); it MUST NOT lengthen the daily quota total, only distribute it.

### 3.3 The five mandatory bypass tests (standard DoD)

Maya's adjudication (95710 §1(d)) is **generalized as the Definition of Done for any platform adopting the two-mode model**. All five are required, named, and integration-tested:

| # | Test | Proves |
|---|---|---|
| 1 | **Repository-level proof**: a query for a mode-sensitive collection constructed without the mode filter fails | The filter is structural, not incidental |
| 2 | **Cross-mode probe**: a valid non-sandbox (Live) resource ID presented by a sandbox principal returns denial with no data leakage — nested + list/search leakage checks per doc 19 §14 | Knowing a resource ID grants nothing across the mode boundary |
| 3 | **Concurrency race**: parallel requests racing the quota boundary cannot exceed the cap | Atomic reservation, not check-then-act |
| 4 | **Token-level revocation**: tokens issued pre-revocation fail validation post-revoke (within one token TTL of the revoke event — Redis blacklist / introspection rejection, doc 19 §8.4) | Revocation propagates to token validation, not just account status |
| 5 | **Idempotent-replay quota**: replaying an enrollment/credential-creation request mints no additional quota-bearing principals (replay strips secret material per doc 19 §4.4) | Replay cannot be used to farm ceilings |

---

## 4. Mode Lifecycle State Machine

### 4.1 Account-mode state machine

```
provisioned → sandbox_active → (action_required → live)*

Terminal (never deleted, tombstone + audit):
  revoked_expired_sandbox   — unverified within TTL (abuse-hygiene timer)
  revoked_quarantined       — abuse quarantine / farm-detection batch
```

- `provisioned`: enrollment record exists; no machine client yet. Transient (≤ one enrollment call).
- `sandbox_active`: full sandbox operational access. Immediate upon enrollment (inverted trust order, ruling 95677).
- `action_required`: activation ceremony started / checklist item outstanding. Sandbox access UNAFFECTED.
- `live`: checklist complete; Live entitlements active. `liveLevel` sub-levels config-driven.
- Async lifecycle per doc 19 §8: durable jobs (mercury Backplane / Restme queues) drive every transition; never fire-and-forget. Submission (202 + statusUrl) ≠ completion; clients verify resulting status.
- **Never-delete reconciliation on transition**: every transition is journaled (`m2m.account.mode_changed` + checklist events); a failed transition job re-syncs or fails cleanly for admin review — it never deletes the account, credentials, or history (XIP-1 §4 / doc 19 §9.3 semantics).
- **Revocation propagation**: terminal transitions revoke issued credentials such that ALREADY-ISSUED access tokens fail validation (§3.3 test 4, doc 19 §8.4).

### 4.2 TTL clamp pattern (fail-closed startup guard)

The abuse-hygiene timer for unverified sandbox accounts follows the doc-18 dynamic-peer-credential clamp pattern, generalized:

- Config: `M2m:Enrollment:UnverifiedTtl` — default **14 days**, permitted range 7–30d, **hard max 30d**. Disposable-domain enrollments: default **48h**.
- **Startup guard**: a configured value above the hard max, or ≤ 0, or **absent**, refuses to start (fail-closed) — naming the config key, the value, and the clamp bound. The clamp is applied to the effective value used by the revoke-timer job, so a misconfiguration can never silently extend account lifetimes.
- The timer is **mandatory**: it is not config-flippable-off without Marcus + Maya sign-off (condition (i), ruling 95681 — structural, per this clamp).
- Expiry → auto-REVOKE (never delete): credentials revoked with token-propagation (§3.3 test 4), tombstone retained, full `m2m.enrollment.*` audit naming the enrollment actor, IP, and fingerprint.
- **Zero-activity fast expiry (additive, never lengthens)**: an enrollment that has made **zero successful authenticated API calls** MAY expire on a shortened effective TTL — config `M2m:Enrollment:ZeroActivityTtl`, default **72h**. Constraints: the effective TTL MUST be ≤ the account's `UnverifiedTtl` (it may only SHORTEN a lifetime, never extend one — the ratified 14d/30d clamp, mandatory timer and disposable-domain 48h path are unchanged); the first successful authenticated sandbox call reverts the account to the standard `UnverifiedTtl` timer; a configured value MUST be > 0 and ≤ the account's `UnverifiedTtl` (an out-of-bounds value refuses to start, same clamp guard; absent/unset means the optional control is off and the standard timer applies). Expiry path is identical: revoke with token-propagation, tombstone, audit. Junk registrations therefore cost bounded hours, not bounded weeks.
- Challenge (PoW/CAPTCHA) difficulty has a documented config minimum calibrated to ~≥1 s attacker CPU per solution; **it cannot be disabled by config** — it may only be strengthened without Marcus+Maya sign-off.

---

## 5. Activation Ceremony

### 5.1 Ceremony authentication (recommended pattern — ratified direction, note 95779)

The portal activation ceremony authenticates the account owner using **details obtained during M2M provisioning** — no new credential class, no portal-only dead end (GR1):

1. **Factor 1 — enrollment secret** (account-ownership proof): the show-once secret issued at enrollment. If lost, the **secret-replacement flow** (email-bound, anti-abuse-challenge-gated, revokes all outstanding secrets, show-once re-delivery) covers recovery without human support.
2. **Factor 2 — email magic link** (identity confirmation): single-use, ≤ 10-minute TTL, sent to the enrolled address. Email-only would let a mailbox holder hijack the capability-unlocking step; secret-only lacks the ratified email-verification escalation gate — **both factors, in sequence, are required**.

Portal deep-links carry a **single-use signed activation token (≤ 10 min)**; **no secret material in URLs**, ever. Activation-token signing keys rotate; stale tokens rejected fail-closed.

### 5.2 Checklist as CONFIG

The provider-defined activation checklist is **configuration, not code** (`M2m:Activation:Checklist`), preserving doc 19 §11.1's no-universal-KYB principle — the platform enforces the MECHANISM; providers declare the CONTENT:

| Provider | Illustrative checklist content (config) |
|---|---|
| Origin Auth | verified email/contact · subscription · security enhancement |
| Apex Billing | KYB/KYC evidence · payment setup · merchant application · sanctions screening — **four separate decisions intact** |
| Orion | verified email · application id · usage terms |
| Kortex | verified email · domain ownership · subscription |

Checklist item types: `email_verification`, `contact`, `subscription`, `payment`, `kyb_kyc`, `security_enhancement`, `domain_ownership`, `usage_terms` — extensible per provider. Each item records: type, required-for-`liveLevel`, evidence reference (encrypted, access-restricted per doc 19 §11.1), evaluation result, approver (machine-evaluated or human-review), decision timestamp.

**Checklist evaluation service** (per platform, auto-discovered `IOEliteService`): evaluates machine-checkable items automatically (email verified, subscription active, domain TXT record), routes human-review items to the provider's existing compliance workflow (doc 19 §11.1 states apply unchanged). Items are immutable once approved unless the item declares re-verification (e.g. KYB expiry).

**Config storage**: checklist config lives in the platform's `BaseAppConfig` configs-only pattern; **startup validation is fail-closed** — a missing or malformed checklist (or a `liveLevel` referencing an unknown item) refuses to start (Ethan review point, epic #1832; same pattern as §4.2).

### 5.3 Ceremony events and visibility

- Every checklist item completion emits `m2m.account.checklist_item_completed`; ceremony start/failure emit `m2m.account.activation_started` / `activation_failed`.
- The **mode flip** emits the canonical audit + webhook event **`m2m.account.mode_changed`** (full attribution: org, actor, human principal where relevant, from/to mode, `liveLevel`, correlation ID) with the signed webhook envelope per doc 19 §10.2. Companion events: `activated_live`, `reverted_to_sandbox`, `expired_sandbox`, per the doc-19 webhook family conventions.
- **statusUrl states** (async per doc 19 §9): `sandbox_operational · action_required · activation_in_progress · live · activation_failed · expired · quarantined`.
- **Portal deep-link**: enrollment response and statusUrl payload include a deep-link to the portal's activation page (single-use signed activation token, ≤ 10 min). Agents retrieve the URL programmatically; humans complete the ceremony — Rule 1 (no portal dependency) is preserved because every automatable step up to the ceremony is programmatic and the ceremony is itself a product capability with a documented API-visible state.

---

## 6. API Surface Requirements

### 6.1 Enrollment endpoints (common shape per epic #1832)

Adopt the common enrollment surface (routes adapted to product domain, doc 19 §4.2 conventions):

```
POST   /api/v{version}/enrollment                    # open, challenge-gated, Idempotency-Key
GET    /api/v{version}/enrollment/{id}               # statusUrl target (mode + activation state)
POST   /api/v{version}/enrollment/{id}/clients       # enrollment secret as IAT → sandbox machine client
POST   /api/v{version}/enrollment/{id}/secret-replacement
GET    /api/v{version}/enrollment/{id}/activation    # portal deep-link + checklist state (owner-authenticated)
```

Enrollment response: enrollment record + `statusUrl` + enrollment secret (show-once, 32-byte RNG, Argon2id at rest) + `mode` and `activation` fields (mode enum, checklist summary, portal deep-link). **Idempotent replay MUST NOT re-deliver secret material** and MUST NOT mint additional quota-bearing principals (§3.3 test 5).

### 6.2 Mode status visibility

Enrollment records and `statusUrl` expose: current `mode`, `liveLevel` (when live), activation state, checklist progress (item states only — never evidence content or detection internals), expiry timestamp of the unverified-TTL timer. Machine clients can programmatically determine "am I sandbox, and what must a human do to go live" at any time (Rule 1 + Rule 10).

### 6.3 OpenAPI publication requirements (Rule 10)

- Enrollment, activation, and mode-status endpoints are documented in the platform's version-controlled OpenAPI 3.x document, updated alongside implementation, consistent with deployed behavior — including the mode enum, checklist item types, statusUrl state enum, and error codes.
- Versioned routes per doc 06 / doc 19 §4.1 (`api/v{version:apiVersion}`); mode semantics are part of the contract, not implicit behavior.
- Conformance tests cover the enrollment → sandbox → activation journey (§8).

### 6.4 Canonical error registry extensions

Added to the doc-19 §4.3 registry (machine consumers switch on `code`):

```
ACTIVATION_REQUIRED          # capability requested is Live-only; account is sandbox
ACTIVATION_IN_PROGRESS       # ceremony started; checklist outstanding
ACTIVATION_FAILED            # checklist item rejected; account remains sandbox-active
CHECKLIST_ITEM_REQUIRED      # named item(s) outstanding, with secure action URL + expiry
ENROLLMENT_SECRET_INVALID    # unknown/expired/replaced secret (constant-response — no enumeration oracle)
SANDBOX_MODE_LIMIT           # sandbox ceiling breached (quota/client count/scope allowlist)
```

All responses use the OElite envelope (`OEliteApiOutputFormatter`) per doc 19 §4.3. Error responses never expose risk thresholds, detection logic, or investigation details (§11.2 adaptive-response rule).

---

## 7. Observability and Abuse Prevention

### 7.1 Velocity metrics (standard, generalized from Maya condition (b))

Every adopting platform emits the registration/enrollment velocity metrics to its §10.3 monitoring (doc 19), with config-enforced thresholds (baseline minimums, tunable per provider — fail-closed on absent config):

| Metric dimension | Baseline threshold (default) |
|---|---|
| Per source IP | ≤ 5 enrollments/hour |
| Per email address (alias-normalized: plus-addressing, dot-tricks, known alias domains normalized BEFORE counting) | ≤ 3 |
| Per TLS/HTTP fingerprint | ≤ 10/day |
| Per /24 | ≤ 40/day |
| Per ASN | ≤ 200/day (default) · per email-domain: provider-set, config-enforced |

Breach → fail-closed `429` + `Retry-After` + `m2m.security.risk_detected` audit. Detection applied at enrollment AND re-evaluated at escalation (an account whose email domain is later classified disposable is re-flagged before any tier upgrade processes).

### 7.2 Farm-detection scan job pattern

- A durable daily scan job (mercury Backplane pattern) correlates unverified sandbox accounts by TLS/HTTP fingerprint, /24, email-domain cluster, and PoW-solution-time distribution.
- Signal: ≥ 3 accounts sharing a fingerprint (or /24 + similar payload shape) within 24 h → correlated-batch flag.
- Correlated batches above threshold are **batch-quarantined**: revoke (token-propagating) + tombstone + audit naming all enrollment actors. Quarantined accounts have a documented human appeal path that does not leak detection logic.
- Disposable-domain list refreshed by a durable job; detection is a signal (shortened TTL), not a hard reject, per ruling 95677 §3(2).

### 7.3 Metering per mode and dashboards

- Metering runs per mode with per-mode rates; meters accumulate across the transition (never reset); Live meters feed plan entitlement billing.
- Dashboards/alerts per doc 19 §10.3 extended with: enrollment rate, sandbox-activation conversion, checklist completion/failure rates, unverified-TTL expiry rate, quarantine rate, farm-signal detections, per-mode quota saturation, mode-flip latency.
- Alert wiring is release DoD (condition (ii), ruling 95681) — defined metrics with no dashboard/alert are an incomplete adoption.

### 7.4 Aggregate fleet admission control and capacity isolation (additive, success-driven saturation)

Per-account ceilings (§2.1) bound one tenant; they do not bound the **aggregate sandbox fleet** created by an open agent funnel. A *successful* funnel can saturate the platform with legitimate enrollments (success-driven DDoS), not only a malicious one. This section adds the fleet-level bulkhead — additive to, and never weakening, the per-account ceilings, velocity caps, TTL clamp or challenge posture.

- **Fleet budgets (mandatory config, fail-closed on absent).** Every adopting platform MUST configure aggregate sandbox-tier budgets: (a) a maximum count of live sandbox accounts/enrollments (`M2m:Capacity:MaxSandboxAccounts`); (b) a global sandbox-tier request budget per minute across all sandbox principals (`M2m:Capacity:SandboxRequestsPerMinute`). Both are provider config evaluated by shared services (invariant 5); absent/zero config refuses to start under the existing fail-closed config guard.
- **Shaped saturation, never silent, never cross-tier.** On fleet-budget breach the platform sheds sandbox load in priority order: (1) reject **new** enrollment/enrollment-client creation first with a constant-response `429` + `Retry-After` and the canonical code (`SANDBOX_MODE_LIMIT` or `RATE_LIMIT_EXCEEDED`, §6.4 — never a distinguishing oracle); (2) only if still saturated, throttle existing sandbox principals with `429` + `Retry-After`. Existing **Live** principals MUST NOT be degraded by sandbox-fleet saturation. Saturation emits `m2m.security.risk_detected` with reason code `sandbox_fleet_capacity` (constant external message).
- **Capacity isolation (SHOULD).** Sandbox workloads SHOULD be placed on a lower resource class or dedicated pool (per-provider config, real resources — zero-mock unchanged) so sandbox fleet traffic cannot contend with Live production capacity. This is the "separate room" complement to the per-account "small ceiling" controls.
- **Economic relief valve (design intent, not a normative billing rule).** The primary long-run capacity relief is graduation: serious usage crosses the Live activation ceremony and paid entitlement (commercial terms are provider policy — assessment OELITE-ARCH-ASSESS-121 D-4, not re-litigated here). Platform dashboards MUST expose sandbox-fleet saturation alongside Live conversion so the funnel can be tuned.
- **Metrics:** `enrollment_fleet_saturation` (current/warn/max), `sandbox_tier_requests_per_minute`, `fleet_rejections_total` (by reason), `cold_account_expiries_total`.

---

## 8. Testing and Conformance (extends doc 19 §14 + doc 14)

Minimum automated suites for any adopting platform (integration tests against the shared oelite-stack per doc 16, `[Trait("Category","Integration")]`):

| Suite | Minimum verification |
|---|---|
| Enrollment | open call → immediate sandbox credentials; challenge enforced and non-disableable; velocity caps fire (incl. per-ASN default); idempotent replay strips secrets and mints nothing new |
| Sandbox ceilings | all five bypass tests (§3.3); quota atomicity under concurrency; scope allowlist enforcement at data layer; burst-token-bucket shape honored (burst floor + sustained refill) |
| Fleet admission (§7.4) | fleet-budget saturation rejects new enrollments with shaped constant-response `429` + `Retry-After` and emits `sandbox_fleet_capacity`; existing Live principals unaffected; fail-closed startup on absent fleet-budget config |
| TTL timer | clamp guard (refuses > 30d / ≤ 0 / absent); expiry revokes with token-propagation (§3.3 test 4); tombstone + audit; disposable-domain shortened TTL; zero-activity shortened TTL (default 72h, never lengthens; first successful call reverts to standard timer) |
| Activation ceremony | two-factor sequence required; activation-token single-use + ≤ 10 min; no secret material in URLs; secret-replacement revokes outstanding secrets; failed/abandoned activation leaves account fully sandbox (invariant 4) |
| Checklist | config-driven evaluation; fail-closed startup on malformed checklist; item immutability; re-verification items honored; mode flip emits `m2m.account.mode_changed` webhook (signed, constant-time verify) |
| Transition | additive transition preserves state/history/credentials/meters; never-delete reconciliation on failed transition job; downgrade restricts capabilities not whole account |
| API conformance | OpenAPI validity incl. mode/checklist/statusUrl enums; error registry codes (§6.4); versioned routes |

---

## 9. Compliance Checklist (Verification — per-platform adoption)

Mirror of the m2m-product-standard skill checklist. A platform is two-mode compliant only when **all** items hold (each item testable):

- [ ] **Scope declaration**: platform declares its public consumption surfaces and files `slm-exemption` issues (with Marcus sign-off) for any exempt surface (§1.3–1.4)
- [ ] **Zero-human-step sandbox**: one open API call → enrollment record + statusUrl + enrollment secret + immediate sandbox client registration; no email/verification gate before first sandbox call (§2.1, invariant 1)
- [ ] **Ceilings config-enforced**: client cap ≤ 3, finite small request quota, scope allowlist, rate budgets, metering rates — all per-provider config, absent/zero config refuses to start (§2.1)
- [ ] **Data-layer mode filtering**: mode dimension on every mode-sensitive repository query; omission is a structural failure (§3.1); **all five bypass tests pass** (§3.3)
- [ ] **Server-side per-mode entitlement enforcement** on every request, cache-invalidation on write (§3.2)
- [ ] **No code-branch mode logic**: per-mode differences resolved from config profiles by shared services; no `if (mode == …)` business branches (invariant 5)
- [ ] **State machine**: §4.1 states + terminals; async durable jobs; never-delete reconciliation; revocation propagates to token validation (§4.1)
- [ ] **TTL clamp**: 14d default / 7–30d range / 30d hard max; fail-closed startup guard; timer mandatory; disposable-domain 48h (§4.2)
- [ ] **Challenge**: PoW/CAPTCHA with documented config minimum (~≥1 s attacker CPU); non-disableable without Marcus+Maya sign-off (§4.2)
- [ ] **Ceremony**: two-factor (enrollment secret + email magic link); single-use ≤ 10-min activation tokens; no secrets in URLs; secret-replacement flow (§5.1)
- [ ] **Checklist as CONFIG**: per-provider content; fail-closed startup validation; evaluation service; item immutability (§5.2)
- [ ] **Events**: `m2m.account.mode_changed` + companion events; signed webhooks per doc 19 §10.2; statusUrl states per §5.3
- [ ] **API surface**: enrollment endpoints per §6.1; mode status visibility; OpenAPI publication incl. mode semantics; error registry extensions (§6.4)
- [ ] **Velocity metrics + farm detection**: §7.1 thresholds config-enforced (incl. per-ASN default); alias normalization before counting; daily scan job; batch quarantine + appeal path; dashboard/alert wiring live (§7)
- [ ] **Fleet admission + capacity isolation (§7.4)**: aggregate sandbox account/request budgets configured fail-closed; shaped constant-response saturation that never degrades Live; sandbox capacity isolation configured where applicable; fleet metrics live
- [ ] **Metering**: per-mode rates; meters never reset on transition (§7.3)
- [ ] **Test suites**: all §8 suites passing, integration against the shared stack
- [ ] **Sign-off**: Marcus (architecture) + Maya (security) recorded on the platform's adoption issue/MR

---

## 10. Migration / Adoption Path

### 10.1 Dependency

Adoption depends on **doc-19 amendment (#139, Isabella — REQUIREMENTS-AUTHORITY)** landing: Tier-0/Sandbox open enrollment as an approved §3 bootstrap mechanism, GR2 refinement wording, §3.3 sandbox-as-operational-state mapping, and the sandbox invariant. Implementation merge of adopting platforms is gated on it (Rule 10). The definitive product specs are `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft, general — ALL public-API applications) and `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (v1.0.0-draft, M2M instance); where this standard and a provider's local interpretation conflict, the specs + rulings 95677/95710 govern.

### 10.2 Rollout ordering

| Order | Platform | Role | Notes |
|---|---|---|---|
| 1 | **Origin Auth** (origin-auth #1833, epic #1832) | **Reference implementation** | IAM/token authority; enrollment + ceremony + mode-dimension isolation proven here first |
| 2 | **Apex Billing** (apex #973) | Second adopter | Four separate commercial decisions preserved at every tier; graduated `liveLevel` showcase |
| 3 | **Orion** (orion #210) | Third adopter | Workspace provisioning under sandbox ceilings; worker-identity scoping |
| 4 | **Kortex** | Fourth adopter | Edge/proxy surface; email + domain-ownership + subscription checklist |
| 5 | **Venus family — Aveniq, Obelisk, Sip, Stela** | Consumers / adapters | Adopt per their surfaces: Obelisk follows its tracked integration tickets (#284 lineage); Sip and Stela adopt where they expose public API surfaces (currently none identified — exemption declaration first, per §1.4); Venus consumers inherit mode status from their upstream providers via ratified pair lanes (XIP-1 lanes bypass open enrollment and are unchanged) |

Each adopter: (1) file the scope/exemption declaration; (2) spec + conformance tests; (3) implementation MR with the §9 checklist as the MR's Definition of Done; (4) Marcus + Maya sign-off recorded before merge (per epic #1832 evidence requirements).

### 10.3 Pair-lane reconciliation (non-disruption)

The ratified XIP-1 pair lanes and the #1831 grant-based trusted lane are **unchanged** by this standard: first-party service pairs bypass open enrollment (their trust mechanism already satisfies §3.2 of doc 19) and MAY be born Live where the pair contract declares verified status. Mode is additive to the pair lane, never a replacement.

---

## 11. References

- Doc 19 (`19-M2M-INTEGRATION-STANDARD.md`) — identity, GR1–GR10, §6 isolation, §8.4 propagation, §9 lifecycle, §10 audit/webhooks, §11 compliance/abuse
- Definitive product specs: `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft, general — ALL public-API applications); `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (v1.0.0-draft, M2M instance); epic #1832 rulings 95677 (Marcus) / 95710 (Maya) / 95779 (Emma spec)
- Doc 18 — TTL clamp / fail-closed startup guard pattern; doc 16 — shared-stack integration testing
- `agents/skills/sandbox-live-mode-standard/SKILL.md` · `agents/skills/m2m-product-standard/SKILL.md` · `agents/skills/cross-service-integration-pattern/SKILL.md`
- RFC 9700, RFC 8693, OWASP API Security Top 10 (via doc 19 §5/§17)

---

## Change History

| Date | Author | Change |
|---|---|---|
| 2026-11-11 | Marcus | Initial standard from coding-standards #139 / epic #1832: Sandbox/Live two-mode model as ecosystem infrastructure standard for all public-API platforms — mode semantics + five invariants (§1–2), data-layer mode-dimension enforcement + five generalized bypass tests (§3), state machine + TTL clamp (§4), activation ceremony with two-factor recommendation and config-driven checklists (§5), API surface + error registry (§6), velocity/farm-detection observability (§7), conformance suites (§8), adoption checklist (§9), rollout ordering Origin Auth → Apex → Orion → Kortex → Venus (§10). |
| 2026-11-13 | Isabella | Coding-standards #143: added cross-references to the generalized product spec `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft) — the two-mode model now covers ALL Open/public API applications; M2M-SANDBOX-LIVE-MODEL.md remains the M2M instance. No ratified content changed. |
| 2026-12-16 | Marcus | Coding-standards #318: additive aggregate/anti-abuse controls for the open agent funnel — per-ASN velocity baseline default (≤200/day, §7.1); burst-shape token-bucket requirement for sandbox quotas/rate budgets (§3.2); zero-activity fast expiry `M2m:Enrollment:ZeroActivityTtl` default 72h (shortens only — 14d/30d clamp unchanged, §4.2); new §7.4 aggregate fleet admission control (mandatory fleet budgets, shaped constant-response saturation that never degrades Live, sandbox capacity isolation SHOULD, economic relief-valve note), suite and checklist entries (§8/§9). Additive only; no ratified Golden Rule, ceiling, TTL maximum or challenge posture weakened. |
