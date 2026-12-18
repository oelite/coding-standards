# 21. IAM Integration & Break-Glass Standard

**Document ID**: OELITE-ENG-IAM-001
**Status**: Active (since 2026-12-18)
**Version**: 1.0
**Owner**: Maya (security), Marcus (architecture), Ethan (bootstrap/deployment wiring)
**Source issue**: coding-standards #321
**Related**: `19-M2M-INTEGRATION-STANDARD.md` (esp. §5.1 Golden Rule 6, §8.5, §9.5), `SECURITY-PATTERNS.md`, `05-APPLICATION-LIFECYCLE.md` (IBootstrapProvider), `07-CONFIGURATION-MANAGEMENT.md`, `17-LOCAL-DEV-PEER-INTEGRATION.md`, `18-DYNAMIC-PEER-CREDENTIALS.md`, `agents/skills/iam-integration-and-break-glass/SKILL.md`
**Applies to**: EVERY OElite application/platform with an identity surface — human-facing or machine-facing — including Origin Auth, Apex Billing, Orion, Kortex, and all future products.

---

## 0. Purpose and scope

This standard is the **single canonical rulebook** for how an OElite application integrates with Origin Auth as its IAM authority, how it preserves a human operational entry point when that authority is unavailable (break-glass), and how every fresh deployment bootstraps its **first super-admin credential**.

It exists because two classes of defect have been observed or are structurally possible:

1. **IAM drift** — applications growing their own credential stores, login flows or toggles instead of treating Origin Auth as a structural dependency. Doc 19 §8.5 (coding-standards #320) already bans the switch form; this standard extends the rule to the application-integration form.
2. **Bootstrap lockout** — an application that ships no first-boot super-admin seeding leaves the platform with **no possibility for a human to administer it at all**. Kortex is the worked example: its `system_users` store exists and its E2E scripts seed test admins, but nothing in production bootstrap seeds an administrative identity, so a fresh deployment is born locked out. This is a defect, not a configuration choice.

Everything in this document is normative. "MUST" clauses are hard rules; reviewers enforce them via the checklists in `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §14 and this doc's §7.

---

## 1. Hard Rule 1 — Origin Auth is the mandatory IAM authority for all applications

**No OElite application maintains an independent identity authority for normal (human) identities.**

1. **Primary identity provider.** User accounts, credentials (passwords, MFA enrollments, social/OAuth links), login, token issuance, token validation, introspection and revocation for all normal human identities belong to **Origin Auth** (`uranus/origin-auth`) exclusively. An application that stores its own password hashes, its own MFA enrollments, or its own third-party OAuth client mappings for normal identities is non-conformant.
2. **Machine identities** follow doc 19 (OAuth client-credentials, service accounts, delegated scopes). This standard does not modify doc 19; it incorporates it by reference.
3. **Authorization remains local.** Doc 19 Golden Rule 6 is restated here as the integration contract: Origin Auth answers *who is this principal* (authentication); each product enforces *what may this principal do in this product's domain* (authorization) on every request, at the data layer. A product MUST NOT delegate its authorization decisions back to a front-end, a gateway, or cached claims.
4. **Structural dependency — never a switch.** The integration is in the same class as the product's database. Doc 19 §8.5 applies verbatim to application-level IAM wiring: no `…Enabled` boolean, no cutover toggle, fail-closed startup naming missing keys only, `Development` exemption granted solely by a host-environment guard in code. Nothing in this standard may be read as permitting a switch "just for the app side."
5. **What is exempt.** Exactly two narrowly-scoped exceptions exist, both defined by this standard:
   - **Break-glass accounts** (§3): a minimal, fallback-only, network-restricted local administrative identity (not used for normal login; activated by a detected Origin Auth failure) whose sole purpose is operating the platform when Origin Auth is unavailable.
   - **The bootstrap super-admin** (§4): the first identity seeded at first boot, before Origin Auth tenant linkage necessarily exists (doc 19 §9.5 item 1, minimum-viable bootstrap).

   Anything else — "emergency user" tables, "internal-only" logins, backdoor API keys — is prohibited (§6).

---

## 2. Integration contract for consuming Origin Auth

An application integrating with Origin Auth MUST implement, as applicable to its surface:

| Concern | Requirement | Reference |
|---|---|---|
| Token validation | RS256 JWT validation with issuer, audience, lifetime and `jti` revocation check (Redis blacklist); introspection (RFC 7662) for opaque/reference tokens | `SECURITY-PATTERNS.md`, origin-auth `TokenService.cs` |
| Configuration | Origin Auth issuer/audience/peer credentials via configs-only pattern; secrets from OS credential store / K8s secrets — never committed | doc 07, doc 17/18 |
| Fail-closed startup | Missing/incomplete IAM configuration aborts startup, naming keys only | doc 19 §8.5 item 2 |
| Sustainment mode | Process up, health green with separate degraded status, break-glass reachable, IAM servicing refused with named audited reason, no local end-user token minting | doc 19 §8.5 item 4 |
| Peer provisioning | Machine client registration and tenant linkage via the XIP-1 lane with durable retry — never blocking the product's own primary lifecycle | doc 19 §9.5 |
| Migration | Products that historically hold local credentials MUST migrate: Origin Auth becomes authoritative, local credential stores are exported/linked then retired; a migration plan is a review-gated deliverable | this doc §7 |

---

## 3. Hard Rule 2 — Break-glass: the internal fallback super-admin

Doc 19 §8.5 item 4(c) requires a reachable break-glass administrative surface in sustainment mode. This section defines its identity shape, generalized from the Apex break-glass runbook and BR-43:

1. **Locally verifiable.** The break-glass identity MUST be verifiable **without Origin Auth** (local credential check with Argon2id hashing via `PasswordHashingService`). If the break-glass account could only authenticate through the authority that is down, it is decorative and non-conformant.
2. **Not a normal-login identity; fallback during an Origin Auth outage.** It is not used for day-to-day administration while Origin Auth is healthy, and normal token issuance MUST never mint claims for it. An Origin Auth outage is a **critical IAM failure** — the platform's IAM dimension is unhealthy and is reported as such (a named degraded state per doc 19 §8.5 item 4(b)) — and that real, detected failure is the break-glass condition. The internal super-admin is available for fallback because of the actual Origin Auth unavailability (authentication/introspection/token-validation failing or Origin Auth unreachable), not because an operator manually flips a mode switch or declares a degraded mode. Its reachability MUST NOT depend on failing liveness/readiness probes (doc 19 §8.5 item 4(b) keeps probes green and exposes degradation separately): the break-glass surface stays reachable throughout the failure.
3. **Explicit, audited, time-bounded activation.** Reachability of the fallback follows the detected Origin Auth failure (item 2), independent of any operator action; each break-glass **session** is an explicit operator action with: recorded reason, expiry (a bounded window, escalated if exceeded — mirroring doc 19 §9.5 item 3(d)), and audit events for activation and shutdown. Deactivation never auto-restores IAM servicing (doc 19 §8.5 item 4(f)).
4. **Least capability.** During break-glass the surface exposes state inspection, configuration repair, credential/bootstrap re-run and read-only data access sufficient to restore the integration — NOT full product operation. It is for restoring the platform, not running it.
5. **Network-restricted.** Binding separated from the public surface (management-plane endpoint / allowlisted ingress), and every break-glass session and action is written to the security audit log with actor, timestamp, IP and request correlation.
6. **Runbook required.** Every product with a break-glass surface MUST have a runbook derived from `docs/security/BREAK-GLASS-RUNBOOK-TEMPLATE.md` (in this repo), maintained by the product team and reviewed by Maya's checklist (§7).

---

## 4. Hard Rule 3 — Every fresh deployment MUST bootstrap an initial super-admin (anti-lockout rule)

> **Normative statement.** An OElite application that has an administrative surface MUST, on first bootstrap of a fresh deployment (any environment, typically at first database initialization/launch), establish the **dual-identity initial super-admin** of item 8 before the application reports ready: an **Origin Auth super-admin** (primary normal-state login, provisioned/linked idempotently) AND an **internal local super-admin** seeded via `IBootstrapProvider` (fallback; exactly one internal identity per product instance). A deployment that starts with no possible human administrator is **locked out by construction** and is a defect — a blocker-equivalent — not a configuration choice. No exception exists for any environment, including Production.

This is the rule the Kortex finding motivates: without it, "no human can manage or operate the platform at all" is the guaranteed steady state of every new installation. Required properties:

1. **Seeded at first boot via the framework seam.** Seeding MUST run as an `IBootstrapProvider` (doc 05 / doc 11 — auto-discovered and executed by `OeWebApp`/`OeHybridApp`/`OeConsoleApp` startup), so it participates in the standard lifecycle and is testable. Ad-hoc seeding (a script an operator must remember to run, a wiki page, a manual insert) does not satisfy this rule.
2. **Idempotent.** Exactly-one semantics: if the super-admin identity already exists, bootstrap is a no-op for it — restart-safe, re-deploy-safe. Presence of the identity is never destroyed or duplicated by re-running bootstrap.
3. **Credential acquisition and safe delivery; never a default.** Exactly two conforming modes exist; the product's runbook MUST state which mode it uses:
   - **Mode A — operator-supplied sealed credential (preferred where the environment already provisions secrets).** The initial credential is injected out-of-band by the operator (environment-injected file, K8s Secret, CLI-delivered sealed envelope) and the product never generates it. Pattern: Hermes `BootstrapAdminSeeder`.
   - **Mode B — product-generated one-time credential (first launch with no pre-existing credential).** The product MUST generate the credential with a cryptographic RNG (`RandomNumberGenerator`; at least 128 bits of entropy / 20+ characters with mixed classes), persist **only its hash** (Argon2id via `PasswordHashingService`), and deliver the plaintext exactly once through an approved channel: (i) a one-time file created with `FileMode.CreateNew` and mode `0600` that is deleted after its first successful read, and/or (ii) the infrastructure-level secret store (K8s Secret / Vault) under a per-environment path readable only by named operators. The plaintext copy in the delivery channel MUST be retired (file deleted; secret-store entry removed) after the first successful read or at rotation, whichever comes first. Never stdout, never a log line, never a URL.
   A hard-coded, documented, or "standard" default password/API key is **prohibited with zero tolerance** in both modes; a shipped default is not a bootstrap credential, it is a published backdoor.
4. **Fail-closed when the bootstrap cannot complete.** Mode A: if the credential source is missing, empty or malformed, startup MUST abort (naming the missing configuration **keys** only — never values, per doc 19 §8.5 item 2 and `SECURITY-PATTERNS.md` §1). Mode B: if the one-time delivery channel (file or secret store) cannot be written, startup MUST abort rather than continue with a credential that exists only in memory or logs. If neither mode is configured, startup MUST abort naming the keys. Silent start without an administrator is prohibited; bootstrap must never fall back to "try again later".
5. **Never logged, never echoed.** The bootstrap credential is handled per `security-design` skill §A02.1: metadata-only verification (presence, size, encoding validity — file mode 0600); never the value; never on a command line; never in a URL; accidental disclosure triggers rotation.
6. **Rotated on first use.** The bootstrap credential is single-purpose: the first sign-in MUST force a credential change (or the enrollment flow retires the bootstrap credential atomically), after which the bootstrap secret is dead. Bootstrap material is never a long-lived administrative password.
7. **Rate limiting and lockout.** The bootstrap/break-glass authentication surface MUST enforce failed-attempt rate limiting and lockout (per identity/source), with an alert on threshold breach. (Maya review hardening; complements §3.)
8. **Dual-identity initial super-admin — Origin Auth primary (normal state), internal fallback; both provisioned at first bootstrap.** The bootstrap MUST establish the initial super-admin in **both** identity planes; neither alone is conformant:

   - **(A) Origin Auth super-admin — primary, normal/healthy state.** First launch is a **prepared launch**: Origin Auth is assumed available. Bootstrap MUST create or link an Origin Auth identity for the human carrying the product/platform super-admin role (idempotent provisioning / operator-gated platform-operator grant / XIP-1 onboarding — never a shared default secret). It MUST be **usable immediately** as the normal administrative login. While Origin Auth is healthy, normal administration MUST use this identity. A prepared launch that cannot provide an Origin Auth super-admin is a deployment defect, not a reason to fall back silently.
   - **(B) Internal local super-admin — fallback during an Origin Auth outage.** The product MUST seed a local super-admin in its own identity store via `IBootstrapProvider` (Argon2id hash; Mode A or Mode B credential of item 3), locally verifiable **without Origin Auth**, and retain it. It is the fallback for an Origin Auth outage. It MUST NOT be the primary first-launch login in a prepared launch. It MUST NOT be gated behind an operator manually flipping a mode switch or declaring a "degraded mode": the fallback is activated by the real, detected Origin Auth unavailability — a **critical IAM failure** that the platform reports as such (named degraded state, doc 19 §8.5 item 4(b)) — and is a separate, locally verified authentication path (restricted surface, sealed credential). It MUST remain reachable during that failure: degradation MUST NOT be signalled by failing liveness/readiness probes (doc 19 §8.5 item 4(b)).

   **Why both:** Origin-Auth-only leaves the platform locked out during an Origin Auth outage; internal-only leaves the healthy state without Origin Auth as the IAM authority (§1) and turns the fallback into a parallel IAM. Neither is acceptable.

   Lifecycle (explicit, audited):
   - **`dual-provisioned`** (first bootstrap): verify both identities exist. Origin Auth super-admin is the primary login; internal super-admin is present for fallback and MUST NOT be removed or disabled merely because Origin Auth is healthy.
   - **Origin Auth login verification**: the human signs in through Origin Auth with admin capability verified; record a durable audit event (`iam.bootstrap.verified`). This confirms the normal-state path.
   - **Fallback verification**: confirm the internal super-admin path works when Origin Auth is unavailable (test/drill) and that it is activatable on the detected Origin Auth failure (not on an operator mode switch or manual mode declaration), with health probes staying green during degradation (doc 19 §8.5 item 4(b)). Post-use, rotate the sealed break-glass credential (§3).
   - **No healthy-state lockout; no Origin-Auth-only bootstrap.** A fresh deployment where the human has no working internal sign-in path, or a healthy deployment where the super-admin has no Origin Auth identity, is non-conformant under this rule.
   - **No auto-removal/auto-disable of the internal super-admin** on Origin Auth health or recovery. It remains the break-glass identity of §3.
   - Seeding and retaining the internal super-admin does NOT license a second identity authority (§1). Until Origin Auth is linked, doc 19 §9.5 item 1 (minimum-viable bootstrap / eventually-linked) governs; local authority may issue the product's *own machine* credentials for its *own domain*, never end-user identity tokens in place of the authority (doc 19 §8.5 item 4(e)).
9. **Proof at review time.** The MR implementing an administrative surface, an identity surface, or a new product's bootstrap MUST show: the bootstrap provider code, an integration test asserting (i) fresh store → exactly one internal super-admin exists after startup, (ii) restart → still exactly one, (iii) missing Mode-A credential source or unwritable Mode-B delivery channel → startup aborts, (iv) seeded credential is not a known/default value, (v) Mode B: the plaintext is delivered exactly once and is absent from logs and from the stored record (hash only), (vi) both identities exist after bootstrap: the Origin Auth super-admin is provisioned/linked and usable immediately for normal login, and the internal super-admin is present as fallback, (vii) internal fallback is usable when Origin Auth is unavailable — activated by the detected Origin Auth failure (a named degraded IAM state; no operator mode switch), with health probes staying green (doc 19 §8.5 item 4(b)) — and (viii) Origin Auth health/recovery does not auto-remove or auto-disable the internal super-admin. Evidence is pasted command/test output per `GIT-WORKFLOW-STANDARDS.md` §8.2.4 — no narrative claims.
10. **Deploy gate.** A deploy pipeline for a product with an administrative surface MUST fail closed before apply when the selected bootstrap mode's required configuration is absent from the environment: Mode A — the declared bootstrap-credential secret reference is missing; Mode B — the declared delivery target (one-time file path or secret-store path) is missing/unwritable. The check verifies presence and shape of declared keys only and never echoes a value, same shape as the doc 19 §8.5 item 6 IAM-config gate. This composes with GIT-WORKFLOW-STANDARDS §2.1.2 rule 7; it does not replace it.

---

## 5. Worked example — the Kortex defect class

`helios/kortex` has `KortexSystemUser` (`system_users`, `IsSystemAdmin`, `IsActive`, `LastLoginUtc`) and role policies keyed on `GlobalAdmin`, but no production bootstrap seeding of a super-admin identity — only E2E test scripts create admins. Findings that follow from this standard:

- A fresh Kortex deployment has **no administrative sign-in path** → violates §4 (defect; must be remediated with a `KortexAdminBootstrapProvider`).
- Sustainment-mode break-glass (§3) has no locally verifiable identity to serve it → doc 19 §8.5 item 4(c) is currently unsatisfiable for Kortex.
- Remediation is a backend-impl task (Daniel) reviewed by Maya + Grace, and the same audit MUST be run for every other product with an administrative surface (§7 audit sweep).

*(Kortex also boots its own JWT-based authentication machinery; whether that is a doc-19-conformant authorization surface or §1 drift is referred to Maya + Marcus for classification — this document records the question, not the verdict.)*

---

## 6. Prohibited patterns (zero tolerance)

Detected by reviewers using PROHIBITED-PATTERNS-style greps plus manual review:

- Shipped/default admin credentials (`admin/admin`, seeded `Password123!`, documented initial passwords) — instant reject, incident-grade if deployed.
- A second identity store for normal users (local password/MFA/OAuth mappings duplicating Origin Auth).
- Any boolean gating IAM integration (doc 19 §8.5 item 1).
- Auto-restoring IAM servicing, or auto-granting admin, because a dependency reappeared.
- Bootstrap that logs, echoes, or persists the initial credential in plain text.
- "Emergency" backdoor API keys, magic-header admin routes, or unauthenticated admin surfaces not classified as break-glass under §3.
- A break-glass surface that authenticates through the authority it exists to survive.
- Stub or deferred admin bootstrap — a placeholder/TODO bootstrap that seeds no administrator, or a "seed an admin manually later" instruction — is prohibited; an application with an administrative surface MUST ship the working first-boot seed per §4.

---

## 7. Enforcement and audit

- **Reviewer checklists**: `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §14.2 (IAM wiring) and this doc's items below. Security-review MRs MUST paste checklist results as evidence.
- **Maya (security)**: any MR touching authentication, authorization, identity storage, bootstrap seeding or break-glass MUST be reviewed by Maya; enforce §3, §4 items 3–8, §6.
- **Grace (code review)**: §4 item 9 proof bundle; no stub/simplified bootstrap ("TODO: seed admin later" is a §6 reject).
- **Ethan (deploy)**: §4 item 10 deploy-gate check in every deployable repo's pipeline (Mode A secret reference / Mode B delivery target; keys only, never values); runbook present and versioned per §3 item 6.
- **Marcus (architecture)**: classify any proposed deviation as §1 drift or a sanctioned exemption (only §3/§4 exemptions exist).
- **Platform audit**: every active product with an identity surface MUST be audited once against §1/§3/§4 (findings filed as BUG issues, remediation via the normal MR flow). First sweep is tracked on the source issue (#321).

### Security review checklist (IAM integration)

- [ ] Normal identities authenticate via Origin Auth only (RS256, revocation-checked) — no parallel credential store
- [ ] No IAM enable/cutover switch in any form (doc 19 §8.5 item 1)
- [ ] Fail-closed startup; keys named, values never echoed
- [ ] Fresh-deployment bootstrap seeds exactly one internal super-admin via `IBootstrapProvider` (idempotently) AND provisions/links the Origin Auth super-admin — both planes established before ready
- [ ] Bootstrap super-admin exists in BOTH planes: Origin Auth super-admin provisioned/linked and usable immediately for normal login (prepared launch), AND internal local super-admin seeded via `IBootstrapProvider` as fallback
- [ ] Internal fallback is usable during a real Origin Auth outage (the platform reports critical IAM degradation with green health probes and a named degraded state; no operator mode switch is required); it is not the primary first-launch login and is not auto-removed/disabled by Origin Auth health/recovery
- [ ] Bootstrap credential out-of-band or generated once (crypto RNG, hash-only storage, one-time delivery), no default, fails closed if unavailable, rotated on first use, metadata-only verified
- [ ] Break-glass identity locally verifiable, fallback-only (not used for normal login), network-restricted, audited, time-bounded, runbook in place
- [ ] Deploy gate refuses to apply without the selected bootstrap mode's configuration (Mode A secret reference / Mode B delivery target)
- [ ] Proof bundle evidence pasted: fresh seed, restart idempotency, fail-closed, non-default credential, Mode B one-time delivery (plaintext absent from logs and stored record; hash only), dual-identity bootstrap (Origin Auth super-admin usable immediately + internal fallback seeded), outage fallback activated by the detected Origin Auth failure (no operator mode switch; probes green), no auto-removal on Origin Auth recovery
- [ ] Bootstrap/super-admin integration tests present and passing (fresh / restart / fail-closed / non-default / Mode B one-time delivery / dual-identity Origin Auth + internal / outage fallback with green probes and no operator mode switch / no auto-removal on recovery)

---

## 8. Change history

| Date | Author | Change |
|---|---|---|
| 2026-12-18 | Emma (at owner direction) | Initial creation — doc 21, OELITE-ENG-IAM-001. Codifies Origin Auth as mandatory IAM authority (extends doc 19 §8.5 to application integration), break-glass identity shape (generalizes Apex BR-43/runbook pattern), and the anti-lockout bootstrap super-admin hard rule (motivated by the Kortex no-bootstrap finding). Issue #321. |
| 2026-12-18 | Emma | Review amendment (Grace HOLD at b8f27cd; Maya/Ethan hardening): Mode A/B credentialing — Mode B one-time copy retired after first read/rotation; §4 renumbered (proof bundle item 9, deploy gate item 10 covering Mode A secret reference and Mode B delivery target); added rate-limit/lockout rule (§4 item 7); §6 adds prohibited stub/deferred bootstrap; §7 checklist adds proof-bundle item (v) verification; SECURITY-PATTERNS, packs, roles and skill aligned to Mode A/B; runbook template gains credential-mode field. |
| 2026-12-18 | Emma | Bug fix (#323): corrected bootstrap to the **dual-identity** rule — §4 item 8 now requires the initial super-admin in BOTH planes: an Origin Auth super-admin as the primary normal-state login (usable immediately on prepared launch) AND an internal local super-admin seeded via `IBootstrapProvider` as fallback, retained and not auto-removed. An Origin Auth outage is a critical IAM failure the platform reports as such (named degraded state, probes green); the fallback is activated by that real detected failure, not by an operator mode switch or manual mode declaration. Neither plane alone is conformant; proof items (vi)-(viii) and §7 checklist updated. |
