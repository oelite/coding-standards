# Break-Glass Runbook Template

> **Template — copy into `<product>/docs/operations/break-glass-runbook.md` and fill every placeholder.**
> Normative standard: `coding-standards/1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` (OELITE-ENG-IAM-001).
> Owner: product team; reviewed by Maya (security), Ethan (deployment), Marcus (architecture) before first release.

## 0. Document control

| Field | Value |
|---|---|
| Product / service | `<name>` |
| Repo | `<oelite/group/repo>` |
| **Bootstrap credential mode** | `Mode A (operator-supplied sealed secret)` / `Mode B (product-generated one-time credential)` — **required by doc 21 §4 item 3** |
| Mode A secret source / Mode B delivery target | `<K8s Secret name / Vault path / one-time 0600 file path>` |
| One-time plaintext disposition | `<deleted on first successful read / removed from secret store on first read or rotation>` (Mode B) |
| Credential rotation policy | `rotated/retired on first sign-in; rotated on suspected exposure; reviewed on incident` |
| Bootstrap lifecycle state | `<dual-provisioned / Origin Auth login verified / internal fallback activated on detected Origin Auth failure>` — required by doc 21 §4 item 8 |
| Origin Auth super-admin (primary) | `<Origin Auth identity/tenant ref + verified admin login timestamp; audit event iam.bootstrap.verified>` |
| Break-glass surface | `<route / hostname / port>` |
| Identity store | `<collection/table for break-glass principal>` |
| Bootstrap provider | `<class name + file path of IBootstrapProvider>` |
| Last drill date | `<YYYY-MM-DD>` |
| Next drill due | `<YYYY-MM-DD + 90 days>` |
| Approvers | `<security reviewer, ops owner>` |

## 1. Preconditions (what must be in place BEFORE an incident)

- [ ] Internal fallback principal provisioned by `<BootstrapProvider class>` on first boot; local credential hash present; Origin Auth super-admin provisioned/linked and usable for normal login.
- [ ] Dual-identity state recorded: Origin Auth super-admin = primary normal-state login; internal super-admin = fallback activated by the detected Origin Auth failure (named degraded IAM state; health probes stay green; no operator mode switch; retained on Origin Auth recovery) (doc 21 §4 item 8).
- [ ] Credential configured per the declared §0 mode — **Mode A**: issued out-of-band from `<secret source: K8s Secret name / Vault path / sealed envelope>`; **Mode B**: product-generated once with crypto RNG and delivered to `<one-time 0600 file / Vault path>` — **no default value exists**
- [ ] Mode B one-time plaintext disposition: deleted on first successful read / removed from secret store on first read or rotation (per §0).
- [ ] Second factor / dual-control material stored separately from the credential.
- [ ] Network path: break-glass surface reachable only from `<management CIDR / bastion / VPN>` — not the public internet.
- [ ] Alerting wired for activation, deactivation, failed attempts, and action events (doc 21 §3 item 5).
- [ ] Audit sink configured and verified with a test event.

## 2. Detection and declaration

1. Confirm the Origin Auth outage (`<health signal / alert / dashboard link>`); do **not** treat a single 5xx as an outage.
2. Verify normal logins are failing closed and sustainment mode is active (§ status endpoint: `<URL or kubectl command>`).
3. Open a GitLab issue `<project>#<iid>` or incident record: **Reason** (free text), **Ticket**, **Operator(s)**, **Activation expiry (UTC)**.
4. For broad capability actions, obtain dual control — two authorized operators recorded in the audit event.

## 3. Activation (audited, time-bounded)

```bash
# 1. Retrieve the sealed credential through the sanctioned path (never shell history, never printed):
#    <exact command or UI path>
# 2. Verify metadata only (mode 0600, size/encoding) — never cat the value.
ls -l "<credential file>"
# 3. Connect through the approved path:
<bastion / VPN command>
# 4. Authenticate at the break-glass surface (credential + step-up/dual control + reason + ticket):
<exact curl/CLI invocation>
# Expected response: short-lived break-glass token, scope = <allowlisted capabilities>, TTL = <N> min
```

- Activation is recorded with actor, source IP, reason, ticket and expiry.
- If authentication fails repeatedly, stop and investigate lockout/alert events — never retry blindly.

## 4. Permitted actions (capability allowlist)

| Capability | Endpoint / command | Allowed when |
|---|---|---|
| Inspect degraded state | `<...>` | always during incident |
| Repair IAM/OAuth configuration | `<...>` | when misconfiguration confirmed |
| Re-run bootstrap / repair config collections | `<...>` | when store repair needed |
| Enter/exit maintenance mode | `<...>` | to protect platform while recovering |
| Read-only data inspection | `<...>` | scope-limited |

**Out of scope — declined by this surface:** creating/editing normal users or roles, MFA/password reset for normal users, billing/payment actions, bulk data export/deletion, altering audit or break-glass configuration, issuing long-lived tokens.

## 5. Exit and recovery

1. Deactivate the session (`<logout/revoke command>`); confirm session revocation.
2. Shutdown event recorded; expiry verified (`<check>`).
3. Confirm Origin Auth recovered; verify a normal login works; confirm normal IAM is authoritative again (no auto-flip — explicit reactivation per doc 19 §8.5 item 4(f)).
4. Rotate the break-glass credential if any exposure is suspected (`<rotation command>`); mark the next rotation due date.
5. Post-incident review within 24h: attach the audit trail, confirm all actions were allowlisted, file follow-ups.

## 6. Evidence checklist

- [ ] Activation audit event (id, actor, timestamp, reason, ticket)
- [ ] Action audit events for every call made
- [ ] Deactivation/expiry confirmation
- [ ] Origin Auth recovery verification output
- [ ] Credential rotation record (if applicable)
- [ ] Post-incident review link

## 7. Drill record

| Date | Operator | Scenario exercised | Outcome | Follow-ups |
|---|---|---|---|---|
| `<YYYY-MM-DD>` | `<name>` | `<e.g. Origin Auth unreachable on fresh deploy>` | `<pass/fail>` | `<issue links>` |
