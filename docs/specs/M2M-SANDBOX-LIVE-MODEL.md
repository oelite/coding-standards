# M2M Sandbox/Live Two-Mode Account Model — Definitive Product Specification

> **Repository**: coding-standards
> **Last Updated**: 2026-11-15
> **Maintained by**: Isabella (Business Analyst) — authored by Emma (Product & Delivery Coordination) per stakeholder directive
> **Status**: Ratified/Final — Marcus concurrence (note 105156) + Ethan concurrence (note 105160) + Maya §11 PASS (note 105155) all recorded on oelite/helios/kortex #388. **This finalization does NOT unblock implementation** — implementation remains gated on the verified provider lane (origin-auth #1693/#1833) per Marcus ruling 103093.
> **Version**: 1.0.0

---

## Overview

This specification defines the **definitive product model for M2M account modes** across all OElite M2M-capable products (Origin Auth, Apex Billing, Orion, Kortex, and future products). It supersedes the Tier-N naming in epic `oelite/uranus/origin-auth` #1832 and rulings 95677/95710 **in terminology only** — every ratified security control carries forward unchanged.

It implements the stakeholder directive (2026-11-11, verbatim intent):

1. **Any anonymous party can consume M2M onboarding for account provisioning.** Newly provisioned accounts are marked **Sandbox mode**, allowing FULL operations so the third-party system completes full onboarding & integration with ZERO human intervention.
2. **Switching Sandbox → Live mode requires a human** to log onto the M2M provider's portal (Origin Auth dashboard, Apex dashboard, etc.) using details obtained during M2M provisioning, and provide all required account details (email verification, contact details, subscription confirmation, payment method, etc. — examples only; full required/custom KYB/KYC differs per provider's business nature, security/capacity/subscription levels).

**Normative parent**: `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (doc 19). This spec refines doc 19's product layer; it repeals nothing in doc 19. Where this spec and #139's earlier Tier-0 amendment wording conflict, **this spec governs** (see §9 Isabella instruction).

## Table of Contents

1. [Terminology and mapping to ratified rulings](#1-terminology-and-mapping)
2. [Two-mode lifecycle](#2-two-mode-lifecycle)
3. [Per-mode capability model](#3-per-mode-capability-model)
4. [The portal activation ceremony](#4-portal-activation-ceremony)
5. [Per-provider activation checklists](#5-per-provider-activation-checklists)
6. [Mode-transition rules](#6-mode-transition-rules)
7. [Data retention and never-delete across transitions](#7-data-retention)
8. [Quota and ceiling semantics per mode](#8-quota-and-ceiling-semantics)
9. [Protocol artifacts](#9-protocol-artifacts)
10. [Ratified security conditions carried verbatim](#10-ratified-security-conditions)
11. [New security surfaces (Maya supplementary glance — PASSED)](#11-new-security-surfaces)
12. [Testing and conformance additions](#12-testing-and-conformance)
13. [Review questions (RESOLVED — Marcus + Ethan concurrence recorded)](#13-open-review-questions)
14. [Related documentation](#14-related-documentation)

---

## 1. Terminology and mapping

**Stakeholder terminology is authoritative: `Sandbox` and `Live`.** All internal naming, config keys, API fields, audit payloads, docs, and portal UI MUST use these two terms.

| Stakeholder term | Internal mode enum | Replaces (epic #1832 / rulings wording) |
|---|---|---|
| **Sandbox** | `sandbox` | `sandbox_active`, `Tier-0`, `threshold tier` |
| **Live** | `live` | `verified`, `verified_tierN`, `escalated tiers` |

Mapping rules:

- Sandbox ≡ Tier-0 `sandbox_active` — the immediate, fully-operational mode issued at enrollment.
- Live ≡ the verified/escalated tier(s). Where a provider needs **graduated Live levels** (e.g. Apex pre-verification browsing vs full commercial), these are **Live sub-levels** (`live` + per-provider `liveLevel` field), NOT extra top-level modes. The mode enum stays two-valued; sub-levels are provider-owned configuration.
- `email_verified` is NOT a mode — it is an **activation-checklist item state** (§5) and the abuse-hygiene timer's reset signal.
- All ratified controls referenced by old names (sandbox-tier ceilings, Tier-0 quotas, revoke-timer) apply unchanged to the renamed modes.

---

## 2. Two-mode lifecycle

### 2.1 State model

```
PROVISIONED ──▶ SANDBOX (full-ops, zero human steps)
    │
    │  (human portal activation ceremony, §4 — optional, never forced)
    ▼
LIVE (additive capability unlock)
```

- **PROVISIONED** is the transient issuance instant, not an account state: `POST /enrollment` returns enrollment record + statusUrl + enrollment secret AND enables immediate sandbox machine-client registration in the same flow — one open API call → credentials → consuming, zero human steps (ruling 95677 §1, carried unchanged).
- **SANDBOX** is the account's operating mode from that instant: FULL programmatic operations within sandbox ceilings — machine client registration (RFC 7591 DCR with the enrollment secret as IAT), client_credentials consumption, catalogue/quote browsing, sandbox resource provisioning. The third party completes **full onboarding & integration** without any human step.
- **LIVE** is reached ONLY through the human portal activation ceremony (§4). It is an **additive unlock** — see §6.

This is orthogonal to, and composes with, doc 19 §9.2's provisioning state machine (`pending → validating → action_required → approved → provisioning → active`). Mode is a **separate lifecycle dimension** (doc 19 §9.2 mandates separate dimensions — never one status field):

| Dimension | Values | Owner |
|---|---|---|
| Account mode | `sandbox` / `live` | this spec |
| Provisioning request | doc 19 §9.2 states | doc 19 §9 |
| Compliance case | doc 19 §11.1 states | per provider |
| Machine client | doc 19 §3.3 states | doc 19 §3 |
| Credential | doc 19 §5.3 lifecycle | doc 19 §5 |

**Doc 19 §3.3 mapping (per Maya's wording flag 2, ruling 95710):** the amendment must explicitly map `sandbox` as an **operational-access state** within §3.3 — an account in `sandbox` mode with active, unrevoked credentials receives full sandbox-scoped operational access. "Identities in any state other than `active` receive no operational access" is satisfied because a sandbox account's registration state IS `active`; `sandbox` is its MODE, not a non-active registration state.

### 2.2 Mode-change events

Every mode transition emits `m2m.account.mode_changed` (§9.4) plus the specific `m2m.account.activated_live` / `m2m.account.reverted_to_sandbox` / `m2m.account.expired_sandbox` events, all in the `m2m.enrollment.*` / `m2m.account.*` audit family with full attribution (GR9).

---

## 3. Per-mode capability model

Capabilities are **provider-owned, config-declared** per mode. The table below is the normative floor; providers extend, never weaken.

| Capability | Sandbox | Live |
|---|---|---|
| Machine client registration (DCR, RFC 7591, enrollment secret as IAT) | ✅ sandbox scope allowlist only, ≤ 3 clients (Maya cap) | ✅ full provider scope registry |
| Authentication (client_credentials, token issuance) | ✅ audience/scope restricted, ≤ 900 s tokens | ✅ unchanged mechanics; expanded scopes/budgets permitted |
| API consumption of product resources | ✅ sandbox-isolated resources, data-layer enforced (§6) | ✅ production resources per entitlements |
| Catalogue / plans / quotes discovery | ✅ | ✅ |
| Subscription **creation/commitment** | ❌ (Apex four-decision gates; GR8) | ✅ per plan + delegation authority |
| Payment processing / payout | ❌ | ✅ only after the provider's own compliance decisions (never automatic — GR8) |
| KYB/KYC evidence submission | ✅ (API path, per doc 19 §11.1 — machines submit evidence, never fabricate results) | reviewed/processed per provider |
| Portal activation ceremony | available (initiate) | n/a (completed) |
| Sandbox data/credentials/history | owned | **retained unchanged** (§7) |
| Financial / regulatory privilege | ❌ never (GR8) | only via provider's separate compliance decisions |

**Invariants (verbatim, ratified):**

> Open enrollment MUST yield a Sandbox-mode account whose capability ceiling is config-enforced per provider; no scope beyond the sandbox allowlist is grantable until the Live activation ceremony completes; machine-principal creation under a Sandbox account is sandbox-only.

> Capability ceiling enforced at data layer regardless of verification state; verification gates ESCALATION only.

---

## 4. Portal activation ceremony (Sandbox → Live)

**RECOMMENDATION (Emma, product): enrollment secret as the primary portal-authentication factor + email magic-link verification as the identity-confirmation factor — BOTH, in sequence.**

Rationale:

1. **The portal must authenticate the ACCOUNT OWNER**, not just a human. The only proof of account ownership the third party holds from M2M provisioning is the **enrollment secret** (32-byte RNG, show-once, never retrievable). A portal that accepts merely an email address would let anyone who knows (or guesses/farms) the enrollment email hijack the activation step — the ceremony is precisely the step that unlocks higher capability, so it MUST bind to the provisioning-time secret.
2. **Email magic link alone is insufficient** (possession of a mailbox ≠ ownership of the enrollment), but **email verification remains mandatory within the ceremony** — it is a ratified escalation gate (ruling 95677 §2a) and it confirms a reachable, attributable human contact.
3. **Show-once tension, resolved**: the enrollment secret was shown once at provisioning. If the third party did not retain it, the ceremony cannot degrade into "just email us". Resolution: the portal offers a **secret-replacement flow** — `statusUrl`-reachable, requires proof of enrollment reference + the original contact email + the PoW/challenge posture, and issues a replacement secret **only to the verified contact email**, revoking any outstanding secret and requiring re-authentication of machine clients is NOT triggered (client credentials are independent of the enrollment secret). This keeps the ceremony ownership-bound without a portal-only dead end (GR1).
4. **Provider optionality**: providers with higher thresholds (Apex) MAY add a second human factor (existing admin-user flow, ID-document liveness at KYB step) — provider-owned checklist items (§5), never a weakening of the floor.

### Ceremony flow (normative floor)

1. Human navigates to the provider's portal. Portal presents **Sandbox-mode account activation** entry.
2. **Factor 1 — enrollment secret**: portal prompts for the enrollment secret (or the activation token derived from it via the statusUrl deep-link, §9.3). Argon2id verification server-side; constant-time comparison; never logged.
3. **Factor 2 — email verification**: portal sends a single-use, time-bounded (≤ 15 min) magic link / code to the enrollment contact email; the human completes verification in-session.
4. **Checklist execution**: portal renders the provider's required-activation checklist (§5) — each item a config-declared step with its own state machine (email verification, contact details, subscription confirmation, payment method, KYB/KYC evidence, security enhancement). Machines may pre-complete API-submittable items earlier via statusUrl; the portal shows live checklist state.
5. **Completion + mode change**: when ALL required items are `approved`/`complete`, the portal commits the mode transition `sandbox → live`, emits `m2m.account.mode_changed`, and the account gains Live capability **additively** (§6).
6. **Audit**: the entire ceremony is audited (`m2m.account.activation_started | checklist_item_completed | activation_completed | activation_failed`) with human principal attribution (the ceremony is the first human-attributed event in the account's life — GR9 makes it fully attributable).

### Ceremony security posture

- Rate-limit portal activation attempts per enrollment reference and per IP (BR-14 posture, fail-closed).
- The ceremony NEVER relaxes sandbox ceilings mid-ceremony: capability unlocks atomically at completion, not per-item.
- Failed checklist items leave the account in Sandbox — **never revoked for failing activation** (§6.4).
- No detection logic leaks in error messages (doc 19 §11.2).

---

## 5. Per-provider activation checklists

The required-activation checklist is **provider-owned and config-defined** (`M2m:Activation:Checklist` — ordered item list: id, kind, required flag, evidence class, config). Doc 19's "no universal KYB" principle (§11.1) applies: each provider declares what Live requires. The platform enforces the MECHANISM (checklist state machine, ceremony, audit); providers declare the CONTENT.

### Origin Auth (IAM provider — business nature: identity infrastructure)

Required for Live: verified contact email ✓ (ceremony Factor 2) · contact/organization details · subscription confirmation (plan selection + payment method for paid tiers; free Live tier permitted by config) · security enhancement (MFA enrollment / 2FA binding on the portal admin principal). No KYB (no money movement).

### Apex Billing (financial provider — business nature: regulated billing)

Required for Live: verified email + contact details · **KYB/KYC verified identity evidence** (document upload + review state machine + human/admin approval) · valid payment method (subscription funding) · payout setup (bank ownership verification + sanctions screening) — Apex's **four separate decisions** (subscription ≠ merchant approval ≠ payment-processing eligibility ≠ payout eligibility) remain individually gated within Live; Live sub-levels reflect progressive commercial unlock. All existing Apex compliance flows are reused, exposed programmatically via statusUrl (action_required descriptors) AND completable via the portal.

### Orion (execution platform — business nature: compute/workflow)

Required for Live: verified email + application/contact details · execution-environment acknowledgment (resource-usage terms) · optional payment for expanded quotas. Sandbox → Live primarily unlocks production environments, higher execution quotas, longer-lived workers. Production-environment isolation is ALWAYS enforced at the data layer regardless of mode (epic #1832 Orion section).

### Kortex (edge/security provider — business nature: infrastructure edge)

Required for Live: verified email + contact details · traffic-domain ownership verification (zone/domain control — provider-specific) · subscription confirmation for managed tiers. Live unlocks production traffic policy, higher rate-limit tiers, WAF config authority. Kortex does NOT own other products' commercial compliance (doc 19 §13).

**Checklist framework rules:**
- Each item has states `not_started · pending · information_required · verification_in_progress · manual_review · complete · rejected · expired` (doc 19 §11.1 states).
- API-submittable items expose `action_required` descriptors on statusUrl with machine-readable requirement IDs and secure action URLs (doc 19 §4.3) — the portal is never the ONLY path (GR1).
- Items requiring human-only judgment (KYB review, sanctions) are portal/admin-review completable; the API reports their status.
- Checklist content changes are provider config, versioned, and audited; an in-flight activation completes against the checklist version it started with.

---

## 6. Mode-transition rules

### 6.1 Sandbox → Live is ADDITIVE

The transition **adds** capability; it **never removes, resets, or degrades** anything:

- Sandbox state, history, audit trail, credentials, machine clients, sandbox resources, quota meters, and subscription context are **retained unchanged** (§7).
- Sandbox-scoped credentials remain valid and usable in Live (same credential lifecycle, expanded scope registry per provider).
- No re-provisioning, no new enrollment, no identity re-issuance.

### 6.2 One-way until failure; failure is safe

- `sandbox → live` is the only capability-expanding transition, and it requires the completed human ceremony (§4). No API path, delegation grant, agent action, or config flag performs it without the ceremony (no automatic financial/regulatory privilege — GR8; machines never approve regulated activities — doc 19 §11.1).
- `live → sandbox` (revert) exists ONLY for provider-initiated compliance restriction (doc 19 §11.1 `restricted`) or admin security action — never automatic, always audited, always preserving data (§7).

### 6.3 Liveness of the abuse-hygiene timer

The unverified-account revoke-timer (ruling 95677 §2b, Maya-concurred) applies to the **email-verification checklist item**, not to the mode as a whole:

- A Sandbox account whose email verification item is never completed within the config TTL is auto-revoked (never deleted, tombstone + audit) exactly as ratified. Completing email verification (in the ceremony or earlier via API) resets the timer.
- Disposable-domain enrollments keep the shortened 48h timer until verified.

### 6.4 Live-activation failure never revokes

**Normative**: an account that fails or abandons the Live activation ceremony (incomplete checklist, rejected KYB, expired evidence, timeout) **remains in Sandbox with full Sandbox capability**. Failing activation is not a violation; the account continues consuming exactly as before, with `action_required` status and a re-attempt path. Auto-revocation applies ONLY via the ratified timer and abuse-quarantine mechanisms (§10) — never as a consequence of a failed activation attempt.

### 6.5 Transition atomicity

The mode flip is a single atomic, audited state change: all checklist items `complete` → mode becomes `live` → capability expansion effective on the next token/validation cycle. No partial-Live states exist at the mode level (provider Live sub-levels handle graduated capability AFTER the flip).

---

## 7. Data retention across transitions (never-delete)

Per doc 19 §9.3 and XIP-1 never-delete reconciliation:

- **BR-33-006 (never-delete)** carries across the mode transition unchanged: no artifact — credential metadata, audit events, sandbox resources, provisioning history, evidence, quotes, webhook subscriptions — is deleted at Sandbox → Live or at Live → Sandbox.
- Sandbox-created resources remain owned, reachable, and intact in Live; the account simply gains ADDITIONAL production capability.
- Evidence submitted pre-Live (e.g. KYB documents) is encrypted, access-restricted, retention-managed per doc 19 §11.1 — never deleted by the transition.
- Expiry/quarantine remains the ONLY terminal (auto-revoke, tombstone + audit, revoke-never-delete — ruling 95677 §2b / 95710 §1a sharpening 1: revocation propagates to token validation).

---

## 8. Quota and ceiling semantics per mode

| Dimension | Sandbox | Live |
|---|---|---|
| Request quota | finite, small, provider-config (Maya §2: MUST be finite — zero/absent config refuses to start), atomic reservation (§9.4) | plan-entitled quotas (doc 19 §9.4) |
| Machine clients | ≤ 3 per account (Maya cap) | provider-config per plan |
| Scope registry | sandbox allowlist only (BR-27-016 reuse) | full provider registry |
| Token budget | ≤ 900 s, audience/scope restricted | ≤ 900 s unchanged; expanded scopes/budgets per plan |
| Data-plane reach | sandbox-isolated resources only, data-layer enforced on EVERY query (§6) | production + sandbox resources per entitlements |
| Financial privilege | none (GR8) | per provider compliance decisions |

- **Quota meters are not reset at transition**: Sandbox usage counts toward the account's lifetime history; Live entitlements replace the sandbox ceiling going forward. Nothing about the transition grants retroactive forgiveness or burns history.
- Ceilings are config-enforced and fail-closed (missing/invalid ceiling config refuses startup — Maya structural-clamp pattern extended to all mode ceilings).
- Downgrade/revert (`live → sandbox`, §6.2) applies doc 19 §9.4 downgrade semantics: calculate impact, notify, grace policy, prevent new over-limit usage, preserve data.

---

## 9. Protocol artifacts

### 9.1 Enrollment response (extends epic #1832 common surface — unchanged fields plus mode)

```json
{
  "enrollmentId": "enr_…",
  "statusUrl": "https://…/v1.0/enrollment/enr_…",
  "enrollmentSecret": "<show-once, never retrievable>",
  "mode": "sandbox",
  "modeChangedAt": null,
  "activation": {
    "required": true,
    "checklistUrl": "https://…/portal/activate/enr_…",
    "checklistVersion": "clv_…",
    "items": [{ "id": "email_verification", "kind": "email_verify", "required": true, "state": "not_started" }, "…provider-defined"]
  },
  "clients": [{ "clientId": "mc_…", "scopes": ["sandbox:…"], "credential": "<show-once>" }]
}
```

`enrollmentSecret` is the only secret shown once (doc 19 §5.3); client credentials are shown once at client-creation time. Replay never re-delivers secret material (doc 19 §4.4).

### 9.2 statusUrl states

`GET /v1.0/enrollment/{id}` (enrollment secret as bearer) returns:

| State | Meaning |
|---|---|
| `sandbox_operational` | mode=sandbox; account consuming; timer status included |
| `action_required` | checklist item(s) pending; includes machine-readable requirement descriptors + secure action URLs (doc 19 §4.3) |
| `activation_in_progress` | ceremony started; checklist items resolving |
| `live` | mode=live; activation completed (timestamped, audited) |
| `activation_failed` | item rejected/expired; account REMAINS sandbox_operational (§6.4); re-attempt path included |
| `expired` | ratified timer fired; tombstone; revoked-never-deleted |
| `quarantined` | abuse quarantine (ruling 95710 §1b); appeal path documented, no detection-logic leak |

### 9.3 Portal deep-link from statusUrl

`statusUrl` responses include `activation.checklistUrl` — a **portal deep-link** carrying a short-lived (≤ 10 min), single-use, signed activation token (bound to enrollmentId, NOT the enrollment secret itself — the secret is entered by the human at Factor 1). This lets the machine hand its human operator the exact entry point without embedding long-lived secrets in URLs (doc 19 §5 prohibited list). If the token expired, the portal re-prompts for the enrollment reference + enrollment secret directly.

### 9.4 Webhook / audit events

New events in the `m2m.*` family (doc 19 §10 envelope: signed, timestamped, `evt_…`, at-least-once, SSRF-protected):

| Event | Fired on |
|---|---|
| `m2m.account.mode_changed` | ANY mode transition (payload: previousMode, newMode, reason, checklistVersion, actor class `machine|human|admin|system`) |
| `m2m.account.activated_live` | ceremony completion (subclass of mode_changed) |
| `m2m.account.reverted_to_sandbox` | provider-initiated revert (§6.2) |
| `m2m.account.expired_sandbox` | ratified timer fired |
| `m2m.account.activation_started` | ceremony Factor 1+2 passed |
| `m2m.account.checklist_item_completed` | per item (id, kind, actor) |
| `m2m.account.activation_failed` | checklist rejection/failure — account stays sandbox (§6.4) |

All carry full attribution (GR9): human principal for ceremony events, machine actor + delegation where applicable, organisation, correlation ID.

### 9.5 New error codes (doc 19 §4.3 registry additions)

`ACTIVATION_REQUIRED` · `ACTIVATION_IN_PROGRESS` · `ACTIVATION_FAILED` · `CHECKLIST_ITEM_REQUIRED` · `ENROLLMENT_SECRET_INVALID` (generic — no enumeration oracle distinguishing expired/revoked/incorrect) · `SANDBOX_MODE_LIMIT`

---

## 10. Ratified security conditions carried verbatim

**These carry into this spec UNCHANGED (Maya ruling 95710 — reopened only if Tier-0 ceilings rise, TTL lengthens beyond 30d, or the challenge is disabled):**

1. **Unverified TTL: 14 days default** (range 7–30d, hard max 30d, `M2m:Enrollment:UnverifiedTtl` clamped at startup, fail-closed on >30d or ≤0; disposable-domain default 48h).
2. **Velocity caps** (config-enforced minimums, fail-closed 429 + `m2m.security.risk_detected`): ≤ 5 enrollments/hour/IP, ≤ 3 per email, ≤ 10/day per fingerprint, ≤ 40/day per /24; aliasing normalized before counting.
3. **PoW/CAPTCHA non-disableable** — config may only strengthen, never disable, without Marcus+Maya sign-off; difficulty calibrated to ≥1s attacker CPU per solution.
4. **Five bypass tests** (DoD): repository-level sandbox-filter proof; cross-account probe denial with leakage checks; concurrency quota race; token-level revocation propagation; idempotent-replay creates nothing new.
5. **Revocation propagation**: expiry/quarantine revokes credentials such that already-issued tokens fail validation within one token-TTL (Redis blacklist/introspection rejection) — status flip alone insufficient.
6. **Farm detection**: ≥3 accounts sharing fingerprint (or /24 + payload shape) in 24h → correlated-batch flag; durable daily scan; batch-quarantine with audit naming all actors; documented appeal path without leaking detection logic.
7. **Revocation-propagation to token validation & revoke-never-delete** terminals with tombstone + full audit.
8. Machine clients ≤ 3 per Sandbox account; finite metered daily sandbox quota; absent/zero quota config refuses to start.

Marcus ruling 95677 carries verbatim: inverted trust order (immediate sandbox issuance, zero human steps), email verification as escalation gate + abuse-hygiene timer, GR2 preserved (enrollment secret IS the trust mechanism — low-threshold, not absent), GR7/GR8/§6 unchanged.

---

## 11. New security surfaces (Maya supplementary glance — PASSED)

**RESOLVED (2026-11-15)**: Maya's supplementary glance PASSED all four surfaces as **ADEQUATE** with confirmed mitigations — note 105155 on oelite/helios/kortex #388. Ruling 95710 is NOT reopened and remains unchanged (no weakening trigger met: no sandbox ceiling rise, no TTL lengthening beyond 30d, challenge not disabled).

1. **Portal activation ceremony** (§4): **ADEQUATE** (note 105155). Two-factor floor sufficient; brute-force posture confirmed (32-byte RNG, Argon2id, constant-time, never logged, fail-closed rate limiting); session handling confirmed (≤15 min single-use magic link, ceilings never relax mid-ceremony, atomic unlock at completion).
2. **Enrollment-secret replacement flow** (§4 rationale): **ADEQUATE** (note 105155). Mitigations confirmed: PoW/challenge re-verification, velocity caps on replacement, revocation of outstanding secret on replacement, show-once re-delivery only to the verified enrolled contact email, full audit + human attribution (GR9). Residual risk (compromised mailbox can request replacement) is inherent and bounded — a stolen replacement secret alone cannot reach Live (Factor 1 + Factor 2 still required); machine client credentials independent.
3. **Deep-link activation token** (§9.3): **ADEQUATE** (note 105155). Signed, single-use, ≤10 min TTL, enrollmentId-bound, no secret material; replay/forwarding bounded. Doc 20 §5.1's rotating activation-token signing keys with fail-closed stale-token rejection included in implementation and the §12 "Ceremony auth" suite.
4. **`ENROLLMENT_SECRET_INVALID` generic error** (§9.5): **ADEQUATE** (note 105155). Generic constant-response across unknown/expired/replaced/incorrect states — no enumeration oracle; combined with §4 rate-limit posture, guessing not viable.

**Implementer requirement (Maya, note 105155 — normative)**: all four surfaces land in the §12 conformance suites (Ceremony auth row) and the doc 20 §9 adoption checklist before Maya sign-off on the adopting platform's MR (Origin Auth #1833 first, Kortex fourth per doc 20 §10.2 rollout ordering).

---

## 12. Testing and conformance additions

Extends doc 19 §14 — every M2M product implementing this spec adds:

| Suite | Minimum verification |
|---|---|
| Mode lifecycle | provisioned→sandbox immediate full-ops; zero-human-step credential issuance replayed (idempotent, no new principals); sandbox ceilings enforced at data layer under concurrency |
| Activation ceremony | checklist completion → atomic mode flip; partial completion grants NOTHING; failed activation leaves sandbox intact + re-attempt path; ceremony audit attribution (human principal) |
| Additivity | post-Live: sandbox credentials/clients/history/resources intact and usable; no reset of quota history; BR-33-006 no-deletion verified across transition |
| Transition security | mode flip requires ceremony completion — no API/delegation/config path bypasses it (GR8); revert is provider-initiated only |
| Timer integration | ratified TTL/quarantine/velocity controls fire per §10; email-verification item completion resets timer; disposable-domain 48h path |
| Webhooks/events | `m2m.account.mode_changed` envelope, signature, replay detection; statusUrl state machine conformance |
| Ceremony auth | enrollment secret verification (constant-time, Argon2id, never logged); activation token single-use/expiry; **activation-token signing-key rotation with fail-closed stale-token rejection (doc 20 §5.1 — Maya note 105155)**; replacement flow revokes outstanding secret; **replacement secret delivered ONLY to the verified enrolled contact email — never to an address supplied in-request (Maya note 105155)**; **`ENROLLMENT_SECRET_INVALID` identical response shape, timing, and HTTP status across all failure states (unknown/expired/replaced/incorrect) — no distinguishing detail in `details` or correlation handling (Maya note 105155)**. All four §11 surfaces MUST appear in this suite AND the doc 20 §9 adoption checklist before Maya sign-off on the adopting platform's MR. |

---

## 13. Review questions (RESOLVED — Marcus + Ethan concurrence recorded on kortex #388)

**All questions RESOLVED 2026-11-15.** Marcus concurrence note 105156; Ethan concurrence note 105160. Spec finalization only — implementation remains gated on the verified provider lane (origin-auth #1693/#1833) per ruling 103093; nothing here unblocks implementation.

**Marcus (architecture) — CONCUR, note 105156:**
1. **RESOLVED (105156)**: two-mode model does NOT disturb the ratified XIP-1 pair lane (note 95677 §6, UAT #1119 unaffected). XIP-1 first-party pairs bypass open enrollment entirely (operator-minted Provisioning Token, doc 19 §1.3 Scenario A); Sandbox/Live governs the third-party open lane only. Consistent with ruling 103093 Ruling 1.
2. **RESOLVED (105156)**: #1831 trusted grant lane NOT disturbed — ACs untouched. The NEW statement is CONFIRMED: a trusted-lane account MAY be born Live (verified partners skip open enrollment). Additive only.
3. **RESOLVED (105156)**: mode as a separate lifecycle dimension (§2.1) is doc 19 §9.2's mandate APPLIED — account mode composes orthogonally with provisioning, compliance, machine-client, and credential dimensions; never one status field. No conflict.
4. **RESOLVED (105156)**: no AC inversion on #1833/#973/#210. #1833 AC-1 (unverified enrollment → client registration rejected, no credential) is unchanged; §6.4 refines action_required semantics and aligns with #1833's unverified-account expiry (tombstone + revoke-never-delete).

Marcus also verified §10 ratified conditions VERBATIM against rulings 95677/95710 — nothing weakened.

**Ethan (infrastructure/ops) — CONCUR, note 105160:**
1. **RESOLVED (105160)**: ceremony hosting per doc 19 §8.1 — admin portal and M2M API invoke the same application services inside the existing product deployment (Origin Auth dashboard, Apex dashboard, etc.); no separate host, no new cluster, no per-ceremony infra. Activation-token signing: K8s secret with rotation + key versioning + fail-closed rejection of tokens signed with superseded keys. Secret entry-point rate limiting enforced at the product layer (plus Kortex edge for Kortex-hosted portals), fail-closed 429.
2. **RESOLVED (105160)**: audit via existing append-only store (doc 19 §10.1), tamper-evident, no secrets in logs. Ops: per-event-type counters via product /metrics endpoint, Prometheus scrape through existing Kortex prometheus/ stack; alerts on activation-failure-rate spikes, ceremony latency SLO, rate-limit triggers, anomalous mode_change volume; retention follows the shared stack (ClickHouse via IRestme) — no per-repo retention store; ceremony funnel + mode-transition dashboards on existing Prometheus/Grafana. Product must surface the ceremony metrics.
3. **RESOLVED (105160, now NORMATIVE)**: `M2m:Activation:Checklist` stored in **BaseAppConfig configs-only pattern** (doc 19 §8.3) — per-deployment env config; versioning via the `checklistVersion` field within the config (matching §9.1) with audited config-change records, NOT separate versioned config documents. **Fail-closed startup validation (structural clamp) is normative**: on startup (OeApp.RunWebAppAsync), validate the checklist is present, non-empty, well-formed (each item has valid id/kind/required/evidenceClass) with at least one required item; missing/invalid config refuses startup — a product cannot safely reach Live activation without a valid checklist.

---

## 14. Related documentation

- `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (doc 19 — normative parent)
- `agents/skills/m2m-product-standard/SKILL.md` (registry entry; rule 3 sync per #139)
- `agents/skills/cross-service-integration-pattern/SKILL.md` (XIP-1)
- `6_documentation_standards/REQUIREMENTS-AUTHORITY.md`
- GitLab: oelite/uranus/origin-auth #1832 (epic), #1833, #1831; oelite/jupiter/apex #973; oelite/uranus/orion #210; oelite/coding-standards #139 (doc-19 amendment — this spec governs conflicts)

---

## Change History

| Date | Author | Version | Changes |
|------|--------|---------|---------|
| 2026-11-11 | Emma | 1.0.0-draft | Definitive Sandbox/Live two-mode product spec per stakeholder directive; adopts stakeholder terminology over Tier-N; portal activation ceremony; per-provider checklists; additive transition + never-delete; carries rulings 95677/95710 verbatim. |
| 2026-11-15 | Isabella | 1.0.0 | **Ratified/Final** — concurrence gates recorded on oelite/helios/kortex #388: Marcus CONCUR (note 105156 — §13 Q1–Q4 resolved, §10 verified verbatim), Ethan CONCUR (note 105160 — §13 ops Q1–Q3 resolved; BaseAppConfig configs-only checklist storage + fail-closed startup validation now normative), Maya PASS §11 (note 105155 — all 4 surfaces adequate; implementation notes carried into §12 Ceremony auth suite + doc 20 §9 checklist requirement). No ratified control altered. Implementation remains gated on the verified provider lane (origin-auth #1693/#1833) per ruling 103093. |
