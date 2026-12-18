# IAM Integration & Break-Glass Standard (OELITE-ENG-IAM-001)

## Purpose
Normative application-level IAM standard: Origin Auth is the mandatory IAM authority for every OElite application (normal healthy state); the initial super-admin is provisioned in BOTH planes — an Origin Auth super-admin (primary login) and an internal local super-admin seeded via `IBootstrapProvider` as the fallback for Origin Auth outages; every fresh deployment MUST establish both before reporting ready so no platform can launch locked out and no outage locks out operators.

## When to Load
- Default loaders: Maya, Marcus, Daniel, Ethan
- On-demand triggers: `IAM`, `Origin Auth integration`, `Origin Auth outage`, `break-glass`, `emergency admin`, `internal super-admin`, `bootstrap admin`, `bootstrap super-admin`, `super-admin seeding`, `initial admin credential`, `sustainment mode`, `first-run bootstrap`, `login lockout`, `identity authority`, `JWT validation`, `JWKS`
- Load together with: `security-design` (auth/crypto review), `m2m-product-standard` (doc 19 integration), `cross-service-integration-pattern` (XIP-1 provisioning)

## Canonical Standard
`coding-standards/1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` (OELITE-ENG-IAM-001). This skill summarizes the non-negotiables; the document is authoritative and owns the detail.

## Standards & Rules

### 1. Origin Auth is the mandatory IAM authority
- All normal human identities (accounts, passwords, MFA, OAuth/social links, login, token issuance/validation/revocation) live in `uranus/origin-auth` exclusively. No application-local password store, MFA enrollment or OAuth mapping for normal identities.
- Machine identities follow doc 19 (client-credentials, service accounts, delegated scopes, XIP-1 provisioning).
- Each product still enforces its **own authorization** on every request at the data layer (doc 19 Golden Rule 6) — authentication only is delegated.
- The integration is a **structural dependency** in the class of the database: no enable/cutover boolean anywhere; fail-closed startup naming missing keys only; `Development` exemption only via host-environment guard in code (doc 19 §8.5).
- **Sustainment mode** is the only fallback (doc 19 §8.5 item 4): process up, health green with separate degraded status, break-glass reachable, IAM servicing refused with a named audited reason, no local-authority end-user token issuance, explicit time-bounded operator reactivation.

### 2. Break-glass internal super-admin
- Verifiable **locally** (Argon2id via `PasswordHashingService`) — never through the authority it survives.
- **Fallback-only in normal operation** (not used for everyday login; never minted by normal token flows); reachable on the detected Origin Auth failure (critical IAM degradation reported with green probes and a named degraded state; no operator mode switch).
- **Explicit, audited, time-bounded break-glass session** with recorded reason, bounded expiry, audit events on activation and shutdown; deactivation never auto-restores IAM servicing.
- **Least capability** — inspect state, repair configuration, re-run bootstrap; not full product operation.
- **Network-restricted** management-plane endpoint; every session/action audited with actor, time, IP, correlation.
- **Runbook mandatory** — derive from `docs/security/BREAK-GLASS-RUNBOOK-TEMPLATE.md`.

### 3. Bootstrap super-admin hard rule (anti-lockout)
An application with an administrative surface MUST, on first bootstrap of **every** fresh environment before reporting ready, establish the **dual-identity initial super-admin**: an Origin Auth super-admin (primary normal-state login, provisioned/linked idempotently and usable immediately) AND an internal local super-admin seeded via `IBootstrapProvider` (fallback; exactly one internal identity per product instance). A fresh deployment missing either is locked out by construction — a blocker defect, not a configuration choice. This is the Kortex finding (`system_users` exists, no production seeding — only E2E scripts).

Required properties:
1. Runs as an `IBootstrapProvider` (framework boot seam — auto-discovered by `OeWebApp`/`OeHybridApp`/`OeConsoleApp`).
2. **Idempotent** — restart-safe / re-deploy-safe; never duplicates or destroys the identity.
3. Credential **out-of-band or product-generated once** from a sealed source (env-injected file / K8s Secret / Vault) or a one-time `0600` file / Vault path. **No default**, no documented password — zero tolerance. Generated mode: `RandomNumberGenerator`, hash stored (Argon2id), plaintext delivered exactly once, never logged.
4. **Fail-closed** when the bootstrap cannot complete — Mode A missing/empty/malformed credential source, Mode B unwritable delivery channel (file or secret store), or neither mode configured — abort naming keys only.
5. **Never logged**; metadata-only verification in review (mode 0600, size, encoding) — never the value.
6. **Single-use** — rotated/retired on first sign-in.
7. **Dual-identity super-admin — Origin Auth primary + internal fallback, both provisioned at first bootstrap.** First launch is a prepared launch: the Origin Auth super-admin MUST be created/linked and usable immediately for normal login; the internal super-admin MUST be seeded via `IBootstrapProvider` (Argon2id, Mode A/B) and retained as the independent fallback. An Origin Auth outage is a critical IAM failure the platform reports as such (named degraded state, health probes green per doc 19 §8.5 item 4(b)); the fallback is activated by that real detected failure, not by an operator mode switch or a manual mode declaration. Origin Auth health/recovery must not auto-remove/disable the internal super-admin. Never issue end-user tokens from local authority (doc 19 §8.5 item 4(e)).
8. **Proof at review**: integration tests for fresh seed, restart idempotency, fail-closed, non-default credential, Mode B one-time delivery (plaintext absent from logs and stored record; hash only), dual-identity bootstrap (Origin Auth super-admin provisioned/linked and immediately usable for normal login + internal super-admin seeded as fallback), origin-auth admin login verified/audited (`iam.bootstrap.verified`), outage fallback activated by the detected Origin Auth failure (a named degraded IAM state; no operator mode switch; health probes stay green per doc 19 §8.5 item 4(b)), and no auto-removal/disable on Origin Auth recovery; evidence pasted.
9. **Deploy gate**: pipeline fails closed before apply when the selected mode's configuration is absent — Mode A secret reference, or Mode B delivery target (file path / secret-store path). Composes with GIT-WORKFLOW-STANDARDS §2.1.2 rule 7.
10. **Rate limiting & lockout**: enforced on the bootstrap/break-glass authentication surface with alert on threshold breach.

### 4. Prohibited
- Shipped/default admin credentials; second identity store; any IAM enable/disable switch; auto-restore IAM or auto-grant admin on dependency recovery; logging/echoing bootstrap credentials; magic-header or unauthenticated admin routes not classified as break-glass; a break-glass surface that authenticates only through Origin Auth.

## Verification
- [ ] Normal identities authenticate via Origin Auth only (RS256, `jti` revocation, introspection) — no parallel credential store
- [ ] No IAM enable/cutover switch in any form (doc 19 §8.5)
- [ ] Startup fails closed with keys only on missing IAM config
- [ ] Fresh boot seeds exactly one internal super-admin via `IBootstrapProvider`; restart leaves exactly one
- [ ] Dual-identity super-admin: Origin Auth super-admin provisioned/linked and usable immediately for normal login; internal super-admin seeded and retained as fallback, activated by the detected Origin Auth failure (critical IAM degradation reported with green probes and a named degraded state; no operator mode switch); not auto-removed on Origin Auth recovery
- [ ] Bootstrap credential out-of-band or generated once (crypto RNG, hash-only storage, one-time delivery), no default, fails closed if unavailable, rotated on first use, metadata-only verified
- [ ] Break-glass: locally verified, fallback-only (not used for normal login), network-restricted, audited, time-bounded, runbook present
- [ ] Deploy gate refuses to apply without the selected mode's configuration (Mode A secret reference / Mode B delivery target)
- [ ] Bootstrap integration tests (fresh / restart / fail-closed / non-default / Mode B one-time delivery, no plaintext in logs or store / dual identity Origin Auth + internal / outage fallback activated by detected Origin Auth failure with green probes and no operator mode switch) present and passing — evidence pasted
- [ ] Maya security review + Grace code review recorded on the MR

## References
- `coding-standards/1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` — authoritative standard
- `coding-standards/1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` §5.1, §8.5, §9.5
- `coding-standards/1_dotNet_coding_standards/SECURITY-PATTERNS.md` — credentials, secrets, rotation
- `coding-standards/5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §14.2 — IAM wiring reviewer checklist
- `coding-standards/docs/security/BREAK-GLASS-RUNBOOK-TEMPLATE.md` — product runbook template
- Source issue: coding-standards #321
