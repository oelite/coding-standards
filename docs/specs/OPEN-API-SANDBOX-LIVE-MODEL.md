# Open-API Sandbox/Live Two-Mode Account Model — General Product Specification

> **Repository**: coding-standards
> **Last Updated**: 2026-11-13
> **Maintained by**: Isabella (Business Analyst) — generalized per stakeholder directive (2026-11-13)
> **Status**: Draft (pending Marcus architecture + Emma product review)
> **Version**: 2.0.0-draft (generalization lineage: M2M-SANDBOX-LIVE-MODEL.md 1.0.0-draft)

---

## Overview

This specification defines the **general, product-neutral model for Sandbox/Live two-mode account architecture** for **ALL OElite applications that offer an Open/public API** — external developers, customers, partners, or AI agents — not only M2M-capable products.

It implements the stakeholder directive (2026-11-13, verbatim intent):

> "our coding-standards only specified sandbox & live mode requirements for M2M — but it was our intention to require Sandbox & Live mode architecture for all applications that offers Open API or public APIs"

### Scope of adoption

| Application class | Governing documents |
|---|---|
| **M2M products** (Origin Auth, Apex Billing, Orion, Kortex) | This spec **via** `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (doc 19) + `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (the M2M instance of this general spec — remains authoritative for M2M) + doc 20 |
| **ALL OTHER Open/public API applications** (Venus family public surfaces, and every future product publishing an Open/public API) | **This spec directly**, plus `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` (doc 20 — the platform engineering standard) |

**Definition of "Open/public API application"**: any platform exposing an OpenAPI-documented HTTP API intended for external developers, customers, partners, or AI agents (including MCP servers and agent adapters), any machine-credential issuance path reachable without a pre-existing first-party trust relationship, or any self-service sign-up/enrollment endpoint (doc 20 §1.3). Internal-only surfaces are exempt per doc 20 §1.4 (`slm-exemption` process, Marcus sign-off, annual re-affirmation).

This spec generalizes `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (1.0.0-draft). **Every ratified security control is carried verbatim where generalizable.** M2M-specific protocol artifacts are replaced with provider-neutral equivalents parameterized per product (§9, mapping table §9.6). Nothing in the M2M spec is repealed — it remains the M2M instance.

## Table of Contents

1. [Terminology](#1-terminology)
2. [Two-mode lifecycle](#2-two-mode-lifecycle)
3. [Per-mode capability model](#3-per-mode-capability-model)
4. [Portal activation ceremony](#4-portal-activation-ceremony)
5. [Per-application activation checklists](#5-per-application-activation-checklists)
6. [Mode-transition rules](#6-mode-transition-rules)
7. [Data retention (never-delete)](#7-data-retention-never-delete)
8. [Quota and ceiling semantics per mode](#8-quota-and-ceiling-semantics-per-mode)
9. [Protocol artifacts (provider-neutral)](#9-protocol-artifacts-provider-neutral)
10. [Ratified security conditions carried verbatim](#10-ratified-security-conditions-carried-verbatim)
11. [Security surfaces for Maya supplementary glance](#11-security-surfaces-for-maya-supplementary-glance)
12. [Testing and conformance](#12-testing-and-conformance)
13. [Open review questions (Marcus + Emma)](#13-open-review-questions-marcus--emma)
14. [Related documentation](#14-related-documentation)

---

## 1. Terminology

**Stakeholder terminology is authoritative: `Sandbox` and `Live`.** All internal naming, config keys, API fields, audit payloads, docs, and portal UI MUST use these two terms.

| Stakeholder term | Internal mode enum | Replaces (legacy wording) |
|---|---|---|
| **Sandbox** | `sandbox` | `sandbox_active`, `Tier-0`, `threshold tier` |
| **Live** | `live` | `verified`, `verified_tierN`, `escalated tiers` |

Mapping rules (carried unchanged from the M2M spec §1):

- Sandbox ≡ Tier-0 `sandbox_active` — the immediate, fully-operational mode issued at enrollment.
- Live ≡ the verified/escalated tier(s). Where a provider needs **graduated Live levels**, these are **Live sub-levels** (`live` + per-provider `liveLevel` field), NOT extra top-level modes. The mode enum stays two-valued; sub-levels are provider-owned configuration.
- `email_verified` is NOT a mode — it is an **activation-checklist item state** (§5) and the abuse-hygiene timer's reset signal.
- All ratified controls referenced by old names apply unchanged to the renamed modes.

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

- **PROVISIONED** is the transient issuance instant, not an account state: the open enrollment call returns an enrollment record + statusUrl + onboarding secret AND enables immediate sandbox-scoped credential/ principal creation in the same flow — one open API call → credentials → consuming, zero human steps (ruling 95677 §1, carried unchanged).
- **SANDBOX** is the account's operating mode from that instant: FULL programmatic operations within sandbox ceilings — principal/credential registration, API consumption, catalogue/quote browsing (where offered), sandbox resource provisioning. The third party completes **full onboarding & integration** without any human step.
- **LIVE** is reached ONLY through the human portal activation ceremony (§4). It is an **additive unlock** — see §6.

Mode is a **separate lifecycle dimension** from provisioning state, compliance case, principal state, and credential lifecycle — never one status field (doc 19 §9.2 separate-dimensions mandate, generalized). A `sandbox` account in registration state `active` has full sandbox-scoped operational access; `sandbox` is its MODE, not a non-active registration state.

### 2.2 Mode-change events

Every mode transition emits `<product>.account.mode_changed` (§9.4) plus the specific `activated_live` / `reverted_to_sandbox` / `expired_sandbox` companion events, in the product's audit-event family, with full attribution (GR9).

---

## 3. Per-mode capability model

Capabilities are **provider-owned, config-declared** per mode. The table below is the normative floor; providers extend, never weaken.

| Capability | Sandbox | Live |
|---|---|---|
| Principal/credential registration | ✅ sandbox scope allowlist only, ≤ 3 principals (Maya cap) | ✅ full provider scope registry |
| Authentication / token issuance | ✅ audience/scope restricted, ≤ 900 s tokens | ✅ unchanged mechanics; expanded scopes/budgets permitted |
| API consumption of product resources | ✅ sandbox-isolated resources, data-layer enforced (§6) | ✅ production resources per entitlements |
| Catalogue / plans / quotes discovery (where offered) | ✅ | ✅ |
| Subscription **creation/commitment** (where offered) | ❌ (per-provider commercial gates; GR8) | ✅ per plan + delegation authority |
| Payment processing / payout (where offered) | ❌ | ✅ only after the provider's own compliance decisions (never automatic — GR8) |
| KYB/KYC evidence submission (where offered) | ✅ API path — machines submit evidence, never fabricate results | reviewed/processed per provider |
| Portal activation ceremony | available (initiate) | n/a (completed) |
| Sandbox data/credentials/history | owned | **retained unchanged** (§7) |
| Financial / regulatory privilege | ❌ never (GR8) | only via provider's separate compliance decisions |

**Invariants (verbatim, ratified):**

> Open enrollment MUST yield a Sandbox-mode account whose capability ceiling is config-enforced per provider; no scope beyond the sandbox allowlist is grantable until the Live activation ceremony completes; principal creation under a Sandbox account is sandbox-only.

> Capability ceiling enforced at data layer regardless of verification state; verification gates ESCALATION only.

---

## 4. Portal activation ceremony

**Two factors, in sequence (ratified direction): Factor 1 — onboarding secret (account-ownership proof) + Factor 2 — email magic-link verification (identity confirmation).**

Rationale (carried from the M2M spec §4, generalized):

1. **The portal must authenticate the ACCOUNT OWNER**, not just a human. The only proof of account ownership the third party holds from provisioning is the **onboarding secret** (32-byte RNG, show-once, never retrievable). A portal that accepts merely an email address would let anyone who knows (or guesses/farms) the enrollment email hijack the activation step — the ceremony is precisely the step that unlocks higher capability, so it MUST bind to the provisioning-time secret.
2. **Email magic link alone is insufficient** (possession of a mailbox ≠ ownership of the enrollment), but **email verification remains mandatory within the ceremony** — it is a ratified escalation gate (ruling 95677 §2a) and it confirms a reachable, attributable human contact.
3. **Show-once tension, resolved**: the portal offers a **secret-replacement flow** — statusUrl-reachable, requires proof of enrollment reference + the original contact email + the PoW/challenge posture, and issues a replacement secret **only to the verified contact email**, revoking any outstanding secret. Client credentials are independent of the onboarding secret and are NOT re-issued. This keeps the ceremony ownership-bound without a portal-only dead end (GR1).
4. **Provider optionality**: providers with higher thresholds MAY add a second human factor (existing admin-user flow, ID-document liveness at KYB step) — provider-owned checklist items (§5), never a weakening of the floor.

### Ceremony flow (normative floor)

1. Human navigates to the provider's portal. Portal presents **Sandbox-mode account activation** entry.
2. **Factor 1 — onboarding secret**: portal prompts for the onboarding secret (or the activation token derived from it via the statusUrl deep-link, §9.3). Argon2id verification server-side; constant-time comparison; never logged.
3. **Factor 2 — email verification**: portal sends a single-use, time-bounded (≤ 15 min) magic link / code to the enrollment contact email; the human completes verification in-session.
4. **Checklist execution**: portal renders the provider's required-activation checklist (§5) — each item a config-declared step with its own state machine. Machines may pre-complete API-submittable items earlier via statusUrl; the portal shows live checklist state.
5. **Completion + mode change**: when ALL required items are `approved`/`complete`, the portal commits the mode transition `sandbox → live`, emits `<product>.account.mode_changed`, and the account gains Live capability **additively** (§6).
6. **Audit**: the entire ceremony is audited (`activation_started | checklist_item_completed | activation_completed | activation_failed`) with human principal attribution (GR9).

### Ceremony security posture

- Rate-limit portal activation attempts per enrollment reference and per IP (fail-closed).
- The ceremony NEVER relaxes sandbox ceilings mid-ceremony: capability unlocks atomically at completion, not per-item.
- Failed checklist items leave the account in Sandbox — **never revoked for failing activation** (§6.4).
- No detection logic leaks in error messages.

---

## 5. Per-application activation checklists

The required-activation checklist is **provider-owned and config-defined** (`<Product>:Activation:Checklist` — ordered item list: id, kind, required flag, evidence class, config). The "no universal KYB" principle applies: each provider declares what Live requires. The platform enforces the MECHANISM (checklist state machine, ceremony, audit); providers declare the CONTENT.

Illustrative checklist content (config; each adopting application declares its own):

| Provider type | Illustrative Live requirements |
|---|---|
| IAM/identity | verified contact email ✓ (Factor 2) · contact/organization details · subscription confirmation · security enhancement (MFA) |
| Financial/billing | verified email + contact details · KYB/KYC evidence · payment method · payout setup — commercial decisions remain separately gated |
| Compute/execution | verified email + contact details · usage-terms acknowledgment · optional payment for expanded quotas |
| Edge/security | verified email + contact details · domain ownership verification · subscription confirmation |
| Content/media, data, or any other public-API application | provider-declared per its business nature; no universal KYB |

**Checklist framework rules** (carried unchanged):

- Each item has states `not_started · pending · information_required · verification_in_progress · manual_review · complete · rejected · expired`.
- API-submittable items expose `action_required` descriptors on statusUrl with machine-readable requirement IDs and secure action URLs — the portal is never the ONLY path (GR1).
- Items requiring human-only judgment (KYB review, sanctions) are portal/admin-review completable; the API reports their status.
- Checklist content changes are provider config, versioned, and audited; an in-flight activation completes against the checklist version it started with.

---

## 6. Mode-transition rules

### 6.1 Sandbox → Live is ADDITIVE

The transition **adds** capability; it **never removes, resets, or degrades** anything:

- Sandbox state, history, audit trail, credentials, principals, sandbox resources, quota meters, and subscription context are **retained unchanged** (§7).
- Sandbox-scoped credentials remain valid and usable in Live (same credential lifecycle, expanded scope registry per provider).
- No re-provisioning, no new enrollment, no identity re-issuance.

### 6.2 One-way until failure; failure is safe

- `sandbox → live` is the only capability-expanding transition, and it requires the completed human ceremony (§4). No API path, delegation grant, agent action, or config flag performs it without the ceremony (no automatic financial/regulatory privilege — GR8; machines never approve regulated activities).
- `live → sandbox` (revert) exists ONLY for provider-initiated compliance restriction (`restricted`) or admin security action — never automatic, always audited, always preserving data (§7).

### 6.3 Liveness of the abuse-hygiene timer

The unverified-account revoke-timer (ruling 95677 §2b, Maya-concurred) applies to the **email-verification checklist item**, not to the mode as a whole:

- A Sandbox account whose email verification item is never completed within the config TTL is auto-revoked (never deleted, tombstone + audit) exactly as ratified. Completing email verification (in the ceremony or earlier via API) resets the timer.
- Disposable-domain enrollments keep the shortened 48h timer until verified.

### 6.4 Live-activation failure never revokes

**Normative**: an account that fails or abandons the Live activation ceremony (incomplete checklist, rejected KYB, expired evidence, timeout) **remains in Sandbox with full Sandbox capability**. Failing activation is not a violation; the account continues consuming exactly as before, with `action_required` status and a re-attempt path. Auto-revocation applies ONLY via the ratified timer and abuse-quarantine mechanisms (§10) — never as a consequence of a failed activation attempt.

### 6.5 Transition atomicity

The mode flip is a single atomic, audited state change: all checklist items `complete` → mode becomes `live` → capability expansion effective on the next token/validation cycle. No partial-Live states exist at the mode level (provider Live sub-levels handle graduated capability AFTER the flip).

---

## 7. Data retention (never-delete)

- **BR-33-006 (never-delete)** carries across the mode transition unchanged: no artifact — credential metadata, audit events, sandbox resources, provisioning history, evidence, quotes, webhook subscriptions — is deleted at Sandbox → Live or at Live → Sandbox.
- Sandbox-created resources remain owned, reachable, and intact in Live; the account simply gains ADDITIONAL production capability.
- Evidence submitted pre-Live (e.g. KYB documents) is encrypted, access-restricted, retention-managed — never deleted by the transition.
- Expiry/quarantine remains the ONLY terminal (auto-revoke, tombstone + audit, revoke-never-delete; revocation propagates to token validation).

---

## 8. Quota and ceiling semantics per mode

| Dimension | Sandbox | Live |
|---|---|---|
| Request quota | finite, small, provider-config (**MUST be finite — zero/absent config refuses to start**), atomic reservation | plan-entitled quotas |
| Principals/clients | ≤ 3 per account (Maya cap) | provider-config per plan |
| Scope registry | sandbox allowlist only | full provider registry |
| Token budget | ≤ 900 s, audience/scope restricted | ≤ 900 s unchanged; expanded scopes/budgets per plan |
| Data-plane reach | sandbox-isolated resources only, data-layer enforced on EVERY query | production + sandbox resources per entitlements |
| Financial privilege | none (GR8) | per provider compliance decisions |

- **Quota meters are not reset at transition**: Sandbox usage counts toward the account's lifetime history; Live entitlements replace the sandbox ceiling going forward.
- Ceilings are config-enforced and fail-closed (missing/invalid ceiling config refuses startup — Maya structural-clamp pattern extended to all mode ceilings).
- Downgrade/revert (`live → sandbox`, §6.2) applies downgrade semantics: calculate impact, notify, grace policy, prevent new over-limit usage, preserve data.

---

## 9. Protocol artifacts (provider-neutral)

### 9.1 M2M → general mapping table

| M2M-specific artifact (M2M-SANDBOX-LIVE-MODEL.md) | General equivalent (this spec) |
|---|---|
| `enrollment secret` | **`onboarding secret`** — show-once, 32-byte RNG, Argon2id at rest, never retrievable; the provisioning-time ownership proof. The M2M instance retains the name `enrollment secret`. |
| DCR / RFC 7591 machine-client registration (enrollment secret as IAT) | **Product-scoped principal/credential registration** gated by the onboarding secret as the bootstrap trust mechanism (doc 19 §3.2 pattern generalized); products without machine clients substitute their own first-credential issuance path. |
| `m2m.account.*` / `m2m.enrollment.*` events | **`<product>.account.*` / `<product>.enrollment.*` event family** — same envelope requirements (signed, timestamped, `evt_…`, at-least-once, SSRF-protected). M2M products emit `m2m.account.mode_changed`; other products emit e.g. `aveniq.account.mode_changed`. |
| `M2m:Activation:Checklist` / `M2m:Enrollment:UnverifiedTtl` config keys | **`<Product>:Activation:Checklist` / `<Product>:Enrollment:UnverifiedTtl`** (e.g. `Obelisk:Activation:Checklist`). |
| `mc_…` machine principal identifiers | Product-appropriate principal identifiers; non-M2M products using human developer accounts use their existing principal model with the mode dimension added. |

### 9.2 Enrollment response (general shape)

```json
{
  "enrollmentId": "enr_…",
  "statusUrl": "https://…/v1.0/enrollment/enr_…",
  "onboardingSecret": "<show-once, never retrievable>",
  "mode": "sandbox",
  "modeChangedAt": null,
  "activation": {
    "required": true,
    "checklistUrl": "https://…/portal/activate/enr_…",
    "checklistVersion": "clv_…",
    "items": [{ "id": "email_verification", "kind": "email_verify", "required": true, "state": "not_started" }, "…provider-defined"]
  },
  "credentials": [{ "principalId": "…", "scopes": ["sandbox:…"], "credential": "<show-once>" }]
}
```

`onboardingSecret` is the only secret shown once; principal credentials are shown once at creation time. Replay never re-delivers secret material.

### 9.3 statusUrl states

`GET /v1.0/enrollment/{id}` (onboarding secret as bearer) returns:

| State | Meaning |
|---|---|
| `sandbox_operational` | mode=sandbox; account consuming; timer status included |
| `action_required` | checklist item(s) pending; machine-readable requirement descriptors + secure action URLs |
| `activation_in_progress` | ceremony started; checklist items resolving |
| `live` | mode=live; activation completed (timestamped, audited) |
| `activation_failed` | item rejected/expired; account REMAINS sandbox_operational (§6.4); re-attempt path included |
| `expired` | ratified timer fired; tombstone; revoked-never-deleted |
| `quarantined` | abuse quarantine; appeal path documented, no detection-logic leak |

### 9.4 Portal deep-link from statusUrl

`statusUrl` responses include `activation.checklistUrl` — a **portal deep-link** carrying a short-lived (≤ 10 min), single-use, signed activation token (bound to enrollmentId, NOT the onboarding secret itself). If the token expired, the portal re-prompts for the enrollment reference + onboarding secret directly. **No long-lived secret material in URLs, ever.**

### 9.5 Webhook / audit events

Events in the `<product>.*` family (signed, timestamped, `evt_…`, at-least-once, SSRF-protected):

| Event | Fired on |
|---|---|
| `<product>.account.mode_changed` | ANY mode transition (payload: previousMode, newMode, reason, checklistVersion, actor class `machine|human|admin|system`) |
| `<product>.account.activated_live` | ceremony completion (subclass of mode_changed) |
| `<product>.account.reverted_to_sandbox` | provider-initiated revert (§6.2) |
| `<product>.account.expired_sandbox` | ratified timer fired |
| `<product>.account.activation_started` | ceremony Factor 1+2 passed |
| `<product>.account.checklist_item_completed` | per item (id, kind, actor) |
| `<product>.account.activation_failed` | checklist rejection/failure — account stays sandbox (§6.4) |

All carry full attribution (GR9): human principal for ceremony events, machine actor + delegation where applicable, organisation, correlation ID.

### 9.6 Error codes (general registry additions)

`ACTIVATION_REQUIRED` · `ACTIVATION_IN_PROGRESS` · `ACTIVATION_FAILED` · `CHECKLIST_ITEM_REQUIRED` · `ONBOARDING_SECRET_INVALID` (generic — no enumeration oracle distinguishing expired/revoked/incorrect) · `SANDBOX_MODE_LIMIT`

M2M products retain the `ENROLLMENT_SECRET_INVALID` name per the M2M spec; both names denote the same constant-response semantics.

---

## 10. Ratified security conditions carried verbatim

**These carry into this spec UNCHANGED from Maya ruling 95710 — reopened only if Tier-0 ceilings rise, TTL lengthens beyond 30d, or the challenge is disabled:**

1. **Unverified TTL: 14 days default** (range 7–30d, hard max 30d, `<Product>:Enrollment:UnverifiedTtl` clamped at startup, fail-closed on >30d or ≤0; disposable-domain default 48h).
2. **Velocity caps** (config-enforced minimums, fail-closed 429 + `<product>.security.risk_detected`): ≤ 5 enrollments/hour/IP, ≤ 3 per email, ≤ 10/day per fingerprint, ≤ 40/day per /24; aliasing normalized before counting.
3. **PoW/CAPTCHA non-disableable** — config may only strengthen, never disable, without Marcus+Maya sign-off; difficulty calibrated to ≥1s attacker CPU per solution.
4. **Five bypass tests** (DoD): repository-level sandbox-filter proof; cross-account probe denial with leakage checks; concurrency quota race; token-level revocation propagation; idempotent-replay creates nothing new.
5. **Revocation propagation**: expiry/quarantine revokes credentials such that already-issued tokens fail validation within one token-TTL (Redis blacklist/introspection rejection) — status flip alone insufficient.
6. **Farm detection**: ≥3 accounts sharing fingerprint (or /24 + payload shape) in 24h → correlated-batch flag; durable daily scan; batch-quarantine with audit naming all actors; documented appeal path without leaking detection logic.
7. **Revocation-propagation to token validation & revoke-never-delete** terminals with tombstone + full audit.
8. Principals ≤ 3 per Sandbox account; finite metered daily sandbox quota; absent/zero quota config refuses to start.

Marcus ruling 95677 carries verbatim: inverted trust order (immediate sandbox issuance, zero human steps), email verification as escalation gate + abuse-hygiene timer, GR2 preserved (onboarding secret IS the trust mechanism — low-threshold, not absent), GR7/GR8 unchanged.

---

## 11. Security surfaces for Maya supplementary glance

Maya's adjudication (95710) is NOT reopened. These surfaces are NEW relative to her ruling in the GENERAL scope and require a supplementary glance before finalization:

1. **Portal activation ceremony** (§4) generalized to non-M2M products: onboarding-secret-as-portal-factor sufficiency; activation-token design; brute-force posture on the secret entry point; session handling.
2. **Onboarding-secret replacement flow**: email-bound reissuance of a capability-unlocking secret — abuse window if the contact mailbox is compromised. Mitigations: re-verification of PoW/challenge posture, velocity caps on replacement, revocation of outstanding secret on replacement, audit + human attribution.
3. **Deep-link activation token**: signed single-use URL token — replay/forwarding risk; mitigations: ≤10 min TTL, single-use, enrollment-bound, no secret material.
4. **`ONBOARDING_SECRET_INVALID` generic error**: confirm no enumeration oracle across invalid/expired/revoked states.

---

## 12. Testing and conformance

Every Open/public API application adopting this spec adds (generalization of the M2M spec §12; extends doc 20 §8):

| Suite | Minimum verification |
|---|---|
| Mode lifecycle | provisioned→sandbox immediate full-ops; zero-human-step credential issuance replayed (idempotent, no new principals); sandbox ceilings enforced at data layer under concurrency |
| Activation ceremony | checklist completion → atomic mode flip; partial completion grants NOTHING; failed activation leaves sandbox intact + re-attempt path; ceremony audit attribution (human principal) |
| Additivity | post-Live: sandbox credentials/history/resources intact and usable; no reset of quota history; BR-33-006 no-deletion verified across transition |
| Transition security | mode flip requires ceremony completion — no API/delegation/config path bypasses it (GR8); revert is provider-initiated only |
| Timer integration | ratified TTL/quarantine/velocity controls fire per §10; email-verification item completion resets timer; disposable-domain 48h path |
| Webhooks/events | `<product>.account.mode_changed` envelope, signature, replay detection; statusUrl state machine conformance |
| Ceremony auth | onboarding secret verification (constant-time, Argon2id, never logged); activation token single-use/expiry; replacement flow revokes outstanding secret |

---

## 13. Open review questions (Marcus + Emma)

**Marcus (architecture):**
1. Does the generalization disturb the ratified XIP-1 pair lane? — Spec position: NO; XIP-1 first-party pairs bypass open enrollment entirely and are unaffected; Sandbox/Live governs the third-party open lane only.
2. Does the general scope require any change to doc 19/doc 20 ratified content? — Spec position: NO; this spec is additive — doc 20 already declares all-public-API scope at the engineering-standard level; this spec completes the product-spec layer. M2M-SANDBOX-LIVE-MODEL.md remains the M2M instance without modification.
3. For products whose public API has no machine-client concept, is the principal/credential registration path (§9.1) sufficient as the bootstrap mechanism? — flagged for confirmation.
4. Mode as a separate lifecycle dimension (§2.1) — confirm it composes with each product's existing provisioning state machines without conflict.

**Emma (product):**
1. Should every non-M2M public-API product (Venus family, future products) file scope/exemption declarations now, or on first public-API release? — Spec position: on first public-API release, with the doc 20 §1.4 `slm-exemption` process for internal-only surfaces.
2. Checklist content ownership per non-M2M product — provider product owner declares; confirm governance route.

---

## 14. Related documentation

- `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` (doc 19 — normative parent for M2M)
- `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` (doc 20 — engineering standard for ALL public-API platforms)
- `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (1.0.0-draft — the M2M instance of this general spec; remains authoritative for M2M)
- `agents/skills/sandbox-live-mode-standard/SKILL.md` · `agents/skills/m2m-product-standard/SKILL.md`
- `agents/skills/cross-service-integration-pattern/SKILL.md` (XIP-1)
- `6_documentation_standards/REQUIREMENTS-AUTHORITY.md`
- GitLab: oelite/uranus/origin-auth #1832 (epic, rulings 95677/95710); oelite/coding-standards #139, #143 (this generalization)

---

## Change History

| Date | Author | Version | Changes |
|------|--------|---------|---------|
| 2026-11-13 | Isabella | 2.0.0-draft | Generalized the Sandbox/Live two-mode model from M2M-only (M2M-SANDBOX-LIVE-MODEL.md 1.0.0-draft) to ALL Open/public API applications per stakeholder directive 2026-11-13; provider-neutral protocol artifacts with M2M→general mapping table (§9); ratified security controls (95677/95710) carried verbatim; M2M spec retained as the M2M instance. |
