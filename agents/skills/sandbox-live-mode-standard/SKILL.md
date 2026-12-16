# Sandbox/Live Two-Mode Standard (OELITE-ENG-SLM-001)

## Purpose

Ecosystem infrastructure standard for **every OElite platform exposing an OpenAPI/API for public consumption**: the Sandbox/Live two-mode account model — zero-human-step sandbox enrollment with data-layer-enforced capability ceilings, human portal activation ceremony unlocking Live mode, additive transitions (failed activation never revokes), config-driven per-mode ceilings/checklists (never code-branch), and the five mandatory data-layer bypass tests as standard DoD.

Canonical document: `coding-standards/1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md`
General product spec: `coding-standards/docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft — ALL Open/public API applications)
M2M instance spec: `coding-standards/docs/specs/M2M-SANDBOX-LIVE-MODEL.md` (v1.0.0-draft; rulings origin-auth #1832 notes 95677 / 95710)

## When to Load

- **Default loaders:** Marcus (architecture), Daniel (any enrollment/activation implementation), Maya (security review of ceilings/bypass tests), Ethan (ceremony hosting/observability)
- **On-demand loaders:** Grace (review), Olivia (test planning), Emma (orchestration), Isabella (requirements/docs)
- **Trigger phrases:** "sandbox", "live mode", "two-mode", "enrollment", "activation ceremony", "activation checklist", "sandbox ceiling", "capability ceiling", "tier upgrade", "portal activation", "statusUrl", "unverified TTL", "revoke timer", "farm detection", "batch quarantine", "public consumption surface", "open API mode", "public API sandbox", "slm-exemption"

Boundary with `m2m-product-standard` (doc 19): doc 19 governs product-level M2M identity/commercial/provisioning generally; **this standard governs the two-mode account lifecycle on top of it** — load both for any enrollment/activation/tier work. For non-M2M public-API applications, this standard + the general spec (`docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md`) apply directly without doc 19. XIP-1 pair lanes bypass open enrollment (unchanged).

## Standards & Rules

Full normative text is in doc 20. Non-negotiables to apply during design/implementation/review:

1. **Scope**: every platform with a public consumption surface (OpenAPI for external developers/customers/partners/agents, or any open enrollment path) MUST implement the two-mode model — **this is a platform-general requirement for ALL Open/public API applications, not only M2M products** (see `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md`); internal-only surfaces need an `slm-exemption` issue with Marcus sign-off, re-affirmed annually (doc 20 §1.3–1.4).
2. **Zero-human-step sandbox**: one open, challenge-gated, idempotent API call → enrollment record + statusUrl + enrollment secret + immediate sandbox-tier machine client. No email/verification gate before first sandbox call (inverted trust order, ruling 95677).
3. **Data-layer ceilings**: sandbox capability ceiling (≤ 3 clients, finite small quota, scope allowlist, rate budgets, metering, isolation) is per-provider config enforced at the data layer on every repository query regardless of verification state; verification gates ESCALATION only. Absent/zero config refuses to start. No `if (mode == …)` business branches.
4. **Five bypass tests are DoD** (generalized from Maya 95710): (1) repository query without mode filter fails; (2) cross-mode ID probe leaks nothing; (3) quota race under concurrency cannot exceed cap; (4) pre-revocation tokens die post-revoke; (5) idempotent replay mints no new quota-bearing principals.
5. **Additive transition, failure never revokes**: Sandbox→Live preserves state/history/credentials/meters; failed/abandoned activation leaves the account fully Sandbox; revocation only via the mandatory unverified-TTL timer (14d default, 30d hard max, fail-closed startup clamp per doc 18 pattern) or abuse quarantine — both revoke-never-delete with token-propagating revocation.
6. **Ceremony**: Live is unlocked only by a human portal ceremony with two factors — enrollment secret (Factor 1) + email magic link (Factor 2) — single-use ≤ 10-min activation tokens, no secrets in URLs, secret-replacement flow for show-once loss.
7. **Checklist as CONFIG**: per-provider checklist content (each adopting application declares its own — Origin Auth / Apex / Orion / Kortex / Venus / any public-API product; no-universal-KYB preserved) evaluated by a shared service; fail-closed startup validation; mode flip emits signed `<product>.account.mode_changed` webhook (`m2m.account.mode_changed` for M2M products).
8. **API + observability**: enrollment endpoint family per doc 20 §6.1; error codes `ACTIVATION_REQUIRED`, `ACTIVATION_IN_PROGRESS`, `ACTIVATION_FAILED`, `CHECKLIST_ITEM_REQUIRED`, `ENROLLMENT_SECRET_INVALID` / `ONBOARDING_SECRET_INVALID`, `SANDBOX_MODE_LIMIT`; velocity metrics + daily farm-detection scan job + batch quarantine + appeal path; per-mode metering that never resets on transition.

**Generalization note (coding-standards #143)**: the Sandbox/Live model is required for ALL applications offering Open/public APIs. M2M products (Origin Auth, Apex, Orion, Kortex) implement it via doc 19 + `docs/specs/M2M-SANDBOX-LIVE-MODEL.md`; all other Open/public API applications adopt it directly via `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (provider-neutral artifacts: `onboarding secret`, `<product>.account.*` events, `<Product>:Activation:Checklist` config keys).

## Verification

- [ ] Scope/exemption declaration filed and signed off for the platform (doc 20 §1.4)
- [ ] Open enrollment call yields credentials with zero human steps; challenge enforced and non-disableable
- [ ] All five bypass tests implemented and passing (repository-level proof included)
- [ ] Sandbox ceilings config-enforced, fail-closed on absent config; no code-branch mode logic
- [ ] TTL clamp guard refuses > 30d / ≤ 0 / absent; expiry revokes with token-propagation + tombstone + audit
- [ ] Failed activation leaves account fully sandbox (test exists); transition is additive (meters/history preserved)
- [ ] Ceremony requires both factors; activation tokens single-use ≤ 10 min; no secret material in URLs
- [ ] Checklist is config with fail-closed startup validation; `m2m.account.mode_changed` webhook signed and fired on flip
- [ ] Velocity metrics + farm-detection scan job + quarantine + appeal path live with dashboard wiring (incl. per-ASN default)
- [ ] Fleet admission budgets configured fail-closed; shaped saturation never degrades Live; sandbox capacity isolation configured (doc 20 §7.4)
- [ ] Zero-activity TTL configured (shortens only, never lengthens the 14d/30d clamp)
- [ ] OpenAPI documents mode enum, checklist types, statusUrl states, error registry; conformance suites pass
- [ ] Marcus (architecture) + Maya (security) sign-off recorded on the platform's adoption issue/MR
