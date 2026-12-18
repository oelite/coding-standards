# Task Pack: Security

## Who Loads This
Maya (primary), Daniel (implementation reference), Grace (code review reference)

## Workflow Prerequisites (Before ANY Code)
> **Mandatory — non-negotiable.** These steps MUST be completed before any file edits, builds, or tests.

1. **Verify issue exists** in GitLab with acceptance criteria + owner assigned
2. **Safe sync** (does NOT checkout develop — avoids footgun):
   ```bash
   oelite-gitlab worktree-sync
   ```
3. **Create worktree** with YOUR role identity:
   ```bash
   oelite-gitlab worktree-create <role> feature/<branch> --issue <iid>
   ```
4. **Enter worktree**:
   ```bash
   cd .worktrees/<role>-<iid>/
   ```
5. **Verify .oe-scope** exists (compaction-resilient context anchor):
   ```bash
   test -f .oe-scope && cat .oe-scope
   ```
6. **ONLY NOW** may you write code. The pre-commit hook will block any commit made outside the worktree or on protected branches (develop/main/master).

⚠️ **Never** run `git checkout develop` to work — use `worktree-sync` for syncing. The `develop` branch is reserved for human developers and MR merges only.

## Standards to Read (via tools)
- `uranus/origin-auth/.ai/standards/security-standards.md`
- `coding-standards/2_general_web_coding_standards` (security sections)
- `coding-standards/1_dotNet_coding_standards/SECURITY-PATTERNS.md` — normative security pattern document (auth, crypto, secrets handling)
- `coding-standards/1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` — IAM integration & break-glass standard (OELITE-ENG-IAM-001) — load together with the `iam-integration-and-break-glass` skill
- Target repo `.ai/standards/security-standards.md` (deviation-only — skip unless repo is in AGENTS.md STANDARDS AUTHORITY §2)

## Mandatory Review Triggers
Review REQUIRED when ANY apply:
- Any change to authentication-related code or flows
- Any new/changed API endpoint touching security, authentication, or permissions
- Any change to create/update/delete (CRUD) record operations
- Password hashing, token signing/validation, key generation/rotation, encryption-service changes
- Dependency additions/updates with potential CVEs
- Any secrets-handling change
- Any change adding/changing identity storage, bootstrap seeding, break-glass surface, or admin bootstrap (doc 21)

## Security Requirements

### Authentication (Origin Auth)
- JWT: RS256 issuance, validation, introspection (RFC 7662), revocation (RFC 7009)
- Redis blacklist for revoked tokens
- JWK Set endpoint
- `TokenService.cs` — reference implementation
- **Mandatory IAM authority (doc 21 §1)**: Origin Auth is the sole IAM authority for normal identities — no parallel password/MFA/OAuth store; no IAM enable/cutover switch (doc 19 §8.5); sustainment mode is the only fallback
- **Bootstrap super-admin (doc 21 §4)**: every fresh deployment MUST establish BOTH: an Origin Auth super-admin (primary normal-state login, usable immediately on prepared launch) and an internal local super-admin seeded via `IBootstrapProvider` as fallback (retained; activated by the detected Origin Auth failure — a critical IAM degradation reported with green probes and a named degraded state, no operator mode switch). Credential is operator-supplied sealed (Mode A) or product-generated once with hash-only storage and one-time delivery (Mode B); no default; fail-closed if unavailable; rotated on first use
- **Break-glass (doc 21 §3)**: fallback-only (not used for normal login), locally verifiable, least-capability, network-restricted, audited, time-bounded; activated on detected Origin Auth failure; runbook from `docs/security/BREAK-GLASS-RUNBOOK-TEMPLATE.md`

### Authorization / Tenancy
- Server-side access control on every data operation
- Tenant isolation via `Region` + `IOwnedEntity`
- `IsPlatformAdmin()` / `IsTenantAdmin()` checks in controllers
- Frontend guards: `PlatformGuard`, `TenantAdminGuard`
- JWT `role` claims determine tier

### Cryptography
- Password hashing: **Argon2id** (OWASP params), constant-time compare
- Field encryption: AES-256 with 90-day rotation
- Key material at rest: AES-GCM
- RSA keys: 2048/4096, rotation support
- Secrets: K8s secrets / CI variables only — **never committed, never logged**
- **Secret review is metadata-only (#260)**: never `cat`/`echo`/`printenv` a secret value during review; verify by mode (`ls -la` → 0600), size, encoding validity, presence and source — never the value. Any accidental disclosure → redact, disclose, rotate (two-key).

### Gateway (Kortex)
- `[Authorize(Roles=…)]`
- Versioned routes
- Unified proxy & security gateway

## Verification Checklist
- [ ] Tenant isolation cannot be bypassed
- [ ] Tokens validate/expire/revoke correctly
- [ ] No secrets committed or logged
- [ ] Secret verification was metadata-only — no secret value printed in the review transcript (#260)
- [ ] Crypto parameters meet standard
- [ ] Container scan passes (Trivy in origin-auth)
- [ ] All auth/security code reviewed by Maya
- [ ] IAM integration conforms to doc 21: Origin Auth sole authority for normal identities; no parallel credential store; no IAM switch; dual-identity super-admin (Origin Auth primary + internal fallback) provisioned at bootstrap; internal fallback activated by the detected Origin Auth failure (not an operator mode switch), reachable with green health probes, and not auto-removed on Origin Auth recovery; break-glass locally verifiable, network-restricted, audited, time-bounded, runbook present
- [ ] Bootstrap evidence pasted: fresh seed, restart idempotency, fail-closed on missing Mode-A source/unwritable Mode-B target, non-default credential, Mode B one-time delivery (plaintext absent from logs and stored record), dual-identity verification, outage fallback activated on detected Origin Auth failure with green probes and no operator mode switch (doc 21 §4 item 9)
- [ ] **Tree-state evidence (#283, §7.2.2)**: any pasted security test/scan output MUST be accompanied by `git -C <review-checkout> rev-parse HEAD` (must equal the reviewed SHA) and `git -C <review-checkout> status --porcelain` (must be empty) — prefer an isolated checkout at the reviewed SHA, never the author's dirty worktree.

## Handoff Target
- Grace (code review) → Olivia (testing) → Ethan (deploy + scan) → Isabella (docs + biz validation)
