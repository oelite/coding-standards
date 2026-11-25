# BR-44 E12 M2M Credential Lifecycle Amendment Package

> **Repository**: coding-standards
> **Last Updated**: 2026-11-26
> **Maintained by**: Isabella (Business Analysis & Documentation)
> **Status**: Draft — submitted for authority-owner approval
> **Version**: 1.0.0

---

## Overview

This package is the REQUIREMENTS-AUTHORITY submission for the Apex M2M credential-lifecycle factual amendment approved by Emma as E12 (Apex issue #921 note 127887), with the E8 follow-on direction recorded in Emma note 128198. It records the proposed factual amendments to the oelite/jupiter/apex business rulebook (docs/business/rules/BR-44-m2m-provisioning.md) exactly as rendered in the reviewed Apex contract at head 07a667040b827851df7ac21d586e79166ea8863d (feature/921-isabella-ratification, review draft MR !648), section 3 of ADR-m2m-openapi-ratification-921.

The package is a change request, not the canonical rulebook. Per REQUIREMENTS-AUTHORITY.md, the canonical BR-44 edits land in oelite/jupiter/apex only after Emma's post-submission approval as accountable product owner, with Marcus and Maya reviewing technical and security consequences. This package contains no implementation-status or delivery tracking.

## Table of Contents

1. Decision provenance and source of authority
2. Affected rule identifiers
3. Proposed factual amendment text
4. Rationale
5. Affected journeys and tests
6. Backward-compatibility and migration impact
7. Approval and follow-through
8. Change History

## 1. Decision provenance and source of authority

| Source | Reference | What it settles |
|---|---|---|
| Emma product decisions E1-E12 | Apex issue #921 note 127887 | Product/requirements decisions adopted for the amendment |
| Emma E8 direction | Apex issue #921 note 128198 | Initial-delivery channel direction: out-of-band stands for 1.0.0; the named channel is the first post-1.0.0 revision |
| Marcus architecture disposition | Apex MR !648 note 127951 | M1 register scope, operation typing for revoke and emergency-revoke, tuple amendments, E2 contract-first marking |
| Maya security dispositions | Apex MR !648 notes 128202 and 128310 | #361 tuple concurrence; SHA-scoped security disposition of the rendered text |
| Isabella application | Apex MR !648 notes 128304 and 128507 | Application of E1-E12 and the G1 marking to the rendered contract |
| Rendered contract | head 07a667040b827851df7ac21d586e79166ea8863d, ADR-m2m-openapi-ratification-921 section 3; OpenAPI revoke description | Exact amendment wording and event registry |

The amendment is conditional on N1 (E1 machine-callable revocation surface outcome) and N2 (BR-22-004 citation with a per-class qualifier); both are incorporated in the rendered text. Marcus confirmed the operation typing and route (a distinct typed revoke operation with scope provision:credentials:revoke, and a separately gated emergency-revoke operation with scope provision:credentials:emergency-revoke), so the amendment may cite the E1 surface.

## 2. Affected rule identifiers

| Rule | Change class | Effect |
|---|---|---|
| BR-44-011 | Coverage and semantics clarification | Enumerates governed credential classes and the fixed seven-day planned rotation; adds the emergency-invalidation policy and the E2/N3 multi-rotation rule |
| BR-44-016 | Enumeration extension | Adds the seven provisioning.credential.* events as the single credential-event registry |
| BR-44-061 | Coverage alignment (no text change) | Item 1 continues to point key rotation to BR-44-011; the coverage enumeration in BR-44-011 governs |
| BR-44-010 | Unchanged | The 24-hour replay boundary (E11) is recorded as factual contract/configuration, not a rule change |
| BR-22-004 | Cited, not amended | Per-class already-issued token windows are cited with a per-class qualifier |

## 3. Proposed factual amendment text

### 3.1 BR-44-011 and BR-44-061 coverage, mirrored in ADR D3

Verbatim proposed text:

> Planned rotation of an Apex OFFER-issued standing provisioning key or an Apex merchant-inventory API key retains the predecessor for a fixed seven days, then expires it. Existing authorization gates continue to apply. Rotation requires independently authenticated scoped authority and must never use the key being rotated as that authority. New secret material is disclosed only at issuance and never on replay. CONSUME Origin Auth client credentials and ephemeral Provisioning Tokens follow their issuer contracts under BR-43 and BR-44-001/003/030. The Provisioning Token replay trigger applies only to that token family. External workload registrations follow their separately approved binding contract. A second planned rotation while a predecessor overlap window is open is rejected until that window closes; the predecessor is never silently lost, and only the current generation may authorize a lifecycle mutation (E2/N3).

### 3.2 BR-44-011 emergency invalidation, BR-44-016/BR-12 audit, and ADR D3

Verbatim proposed text:

> For suspected or confirmed compromise or abuse, an independently authenticated and tenant-authorized responder must be able to revoke the affected credential lineage. Routine retirement remains a separate lifecycle action. Emergency revoke immediately denies affected current and predecessor generations at the authoritative enforcement point and terminates any overlap. A single-lineage revocation by an authorized tenant admin requires step-up authentication only; tenant-wide (all credentials of one tenant) and cross-tenant actions require step-up authentication plus independent approval (E3). Standing emergency authorities are the human tenant admin and the platform responder role; break-glass is available only when neither is reachable, and a delegated machine principal only with an explicit, separately scoped emergency-revoke grant and independent approval, never for the credential being revoked (E4). Break-glass maximum duration is one hour (fifteen minutes for interactive sessions), dual control is required for any broad or tenant-wide use, single-actor activation is permitted for single-credential break-glass with mandatory independent review within twenty-four hours, expiry is automatic, and a distinct break_glass_activated event is emitted (E5). The affected credential cannot authorize its own revocation or authorize an exception. Deny already-issued authorization per class through its enforcing owner: Apex-issued keys are denied at repository lookup (both generations); Origin Auth-issued provisioning/enrollment tokens are denied at the Apex JTI blacklist and at the issuer; Obelisk workload credentials are denied by Obelisk with Apex enforcing the binding. Apex-issued portal session tokens are lifetime-bounded with no deny-list enforcement point evidenced at baseline, so the residual acceptance window is stated per class and is never read as a universal immediate-denial guarantee: at most 24 hours for portal session tokens (30-minute idle timeout) and at most 7 days for non-portal apex_cpt_ tokens (BR-22-004). If enforcement state is unknown, fail closed immediately for all Apex key classes; there is no general timed Apex rejection bound (E10), and the five-minute rejection bound applies to the #361 class only, never as a general Apex SLA. Append redacted revocation, propagation-acknowledged, propagation-overdue, propagation-blocked, revocation-denied, step-up-failure and break-glass-activation events using the single registry provisioning.credential.revoked, provisioning.credential.revocation_acknowledged, provisioning.credential.revocation_overdue, provisioning.credential.revocation_blocked, provisioning.credential.revocation_denied, provisioning.credential.revocation_step_up_failed and provisioning.credential.break_glass_activated (E9), extended into the BR-44-016 enumeration through this amendment. Each record carries actor, tenant, credential reference, environment, authentication method, timestamp, correlation, bounded reason, outcome and the enforcing component identity/version (plus party identity for #361). Record a digest only where evidence correlation requires one. Exclude secrets, tokens and raw payloads.

### 3.3 BR-44-016 extension — single credential-event registry

BR-44-016 enumerates provision, replay, conflict, rotate, reconcile, drift-detect, suspend, decommission, delete and KYB state change. This amendment extends that enumeration with the seven credential events, as the single registry:

| Event name | Recorded basis |
|---|---|
| provisioning.credential.revoked | E9, with E1-E6 |
| provisioning.credential.revocation_acknowledged | E9, with E6 |
| provisioning.credential.revocation_overdue | E9, with E6 |
| provisioning.credential.revocation_blocked | E9, with E6 |
| provisioning.credential.revocation_denied | E9, with E3 |
| provisioning.credential.revocation_step_up_failed | E9, with E3 |
| provisioning.credential.break_glass_activated | E9, with E5 |

Redaction remains digest-only where evidence correlation requires a digest (BR-44-041 pattern); secrets, tokens and raw payloads are excluded. All provisioning events remain audit-logged per the BR-12 family with actor identity, tenant identifiers, payload digest and outcome (existing BR-44-016 requirement).

### 3.4 Machine-revoke scope family

Recorded from the rendered contract and the E1/E3/E4/E5/E6 constraints:

| Scope | Operation class | Constraints as recorded |
|---|---|---|
| provision:credentials:revoke | Standard tenant-authorized single-lineage revoke | Step-up authentication only for a single-lineage revoke; tenant-wide and cross-tenant actions require step-up plus independent approval (E3); the credential being revoked can never authorize its own revocation (BR-44-011); already-issued authorization is denied per class through its enforcing owner, with the N2 per-class residual qualifier |
| provision:credentials:emergency-revoke | Separately gated emergency/broad capability | Distinct typed operation, offered only when broad actions are offered; standing authorities are the human tenant admin and the platform responder role, break-glass only when neither is reachable, a delegated machine principal only with an explicit separately scoped grant and independent approval and never for the credential being revoked (E4); break-glass maximum one hour (fifteen minutes for interactive sessions), dual control for any broad or tenant-wide use, single-actor activation with independent review within twenty-four hours, automatic expiry, and a distinct break_glass_activated event (E5) |
| provision:credentials:register | Contract-first catalog entry for external workload binding registration (M1) | Least-privilege, operation-specific, enforced in addition to the bootstrap trust mechanism; strict authority separation from rotate and revoke (register creates bindings, revoke revokes, emergency-revoke separately gated); subject to the delegation ceiling, so a delegated bootstrap principal must carry register in its grant |

Retention and review cadence for the events these scopes raise: revocation, propagation-acknowledged, propagation-overdue, propagation-blocked, revocation-denied, step-up-failure and break-glass events are retained seven years in write-once records, aligning with BR-02-257 (deletion only at the seven-year mark); break-glass use is reviewed monthly, cross-party propagation is audited quarterly, and any missed bound triggers an immediate post-incident review (E6).

### 3.5 E10 fail-closed and E11 replay-retention record

BR-44-010 is unchanged. The 24-hour create-idempotency replay retention boundary is recorded as factual contract/configuration with explicit client guidance; replay retention never outlives revocation-tombstone credibility, so a replay can never resurrect a revoked or expired credential or binding. Extension remains available only through a future feasibility proposal.

E10: all Apex key classes fail closed immediately on unknown enforcement state; there is no general timed Apex rejection bound, and the five-minute rejection bound is #361-only and never a general Apex SLA.

## 4. Rationale

From the ratified decision record:

- BR-44-061 item 1 requires the portal to create, list, revoke, and rotate API keys; BR-44-011 states revocation is immediate and synchronous and cascades to dependent sessions and keys; doc 19 section 5.3 makes emergency invalidation a mandatory per-product capability and section 6 requires extra verification for org-wide revocation; BR-02-257 makes API key revocation an immutable audited event.
- A single event registry prevents implementer and consumer divergence and keeps audit queries and alarms consistent across services.
- Multi-rotation rejection keeps live generations bounded to the ratified seven-day constant and preserves the no-silent-loss invariant.
- Break-glass and step-up thresholds bound elevated access while preserving emergency latency for the common compromise case.
- Fail-closed immediate denial is the safe default and consistent with BR-27-042's immediate rejection of revoked keys; an unmeasured promise would be a false SLA.
- The 24-hour replay boundary is ratified factually with explicit client guidance (E11); it is a factual contract/configuration value, not a rule change.

## 5. Affected journeys and tests

Affected journeys (per the ratified E12 disposition): provisioned tenant and portal rotation; compromise recovery; partner billing continuity. Changing predecessor validity changes merchant cutover expectations and requires migration guidance.

Affected conformance areas, to be asserted against the approved rule text rather than against implementation state:

- planned-rotation predecessor validity and expiry
- multi-rotation rejection during an open window, with successor-only lifecycle authority
- emergency revocation of current and predecessor generations, with overlap termination
- the step-up and independent-approval threshold for tenant-wide and cross-tenant actions
- break-glass duration, dual control and review timing
- the seven credential events and digest-only redaction
- seven-year retention and the review cadence
- fail-closed behavior on unknown enforcement state
- the 24-hour replay boundary and the tombstone invariant
- the per-class already-issued token windows (BR-22-004)

## 6. Backward-compatibility and migration impact

- BR-44-011 coverage is enumerated explicitly, removing the prior ambiguity about which credential classes the fixed seven-day planned window governs.
- Merchant-inventory predecessor validity and cutover expectations change, so migration guidance is required before the merchant surface is treated as conformant.
- The new event names extend the BR-44-016 enumeration; consumers that match on the existing enumeration must accept the seven added names.
- BR-44-010 replay semantics are unchanged; the 24-hour boundary is recorded as factual.
- BR-22-004 is unchanged; its per-class windows are cited with a per-class qualifier so that no universal immediate-denial guarantee is implied.

## 7. Approval and follow-through

- Authority-owner approval: Emma, as accountable product owner, after submission (E12); Marcus and Maya review technical and security consequences.
- Canonical edits: after approval, BR-44-011, BR-44-016 and any aligned BR-44-061 reference text are amended in oelite/jupiter/apex, and derived ADR text (ADR-m2m-openapi-ratification-921 section 3, ADR-m2m-provisioning D3) is reconciled in the same coordinated change.
- The Apex rulebook Change History records the decision reference, affected IDs, factual summary, date, approver and document version.
- BR-44-010 remains unchanged; the 24-hour replay boundary is recorded as factual contract/configuration (E11).

## 8. Change History

| Date | Version | Decision | Factual change and affected IDs | Approved by |
|---|---|---|---|---|
| 2026-11-26 | 1.0.0 | Apex issue #921 note 127887 (E12); note 128198 (E8); MR !648 notes 127951, 128202, 128310; rendered head 07a667040b827851df7ac21d586e79166ea8863d | Coverage enumeration and E2/N3 multi-rotation (BR-44-011/061); emergency invalidation and E3-E6/E10/N2 (BR-44-011/016); seven provisioning.credential.* events (BR-44-016); machine-revoke scope family; E11 factual replay boundary (BR-44-010 unchanged) | Pending — Emma (authority owner) post-submission approval |
