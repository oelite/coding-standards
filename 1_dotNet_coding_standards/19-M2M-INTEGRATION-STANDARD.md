# 19. Unified M2M Integration, Provisioning, Identity & Security Standard

**Document ID**: OELITE-ENG-M2M-001
**Status**: Active (since 2026-11-05)
**Version**: 1.6
**Owner**: Marcus (architecture), Maya (security), Daniel (backend implementation)
**Source issue**: coding-standards #112
**Related**: `SECURITY-PATTERNS.md`, `06-API-RESPONSE-PATTERNS.md`, `04-DATABASE-ENTITIES.md`, `14-TESTING-STANDARDS.md`, `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` (doc 20), `1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md` (doc 21), `agents/skills/cross-service-integration-pattern/SKILL.md` (XIP-1), `agents/skills/security-design/SKILL.md`
**Applies to**: All OElite platforms exposing services to machine consumers — Origin Auth, Apex Billing, Orion, Kortex, and all future products.

---

## 0. Sandbox/Live two-mode model — platform-general (cross-reference)

The Sandbox/Live two-mode account model is now a **platform-general** requirement for ALL applications offering Open/public APIs, not only M2M products. See `docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md` (v2.0.0-draft, generalized from `docs/specs/M2M-SANDBOX-LIVE-MODEL.md` 1.0.0-draft) and `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` (doc 20 — the engineering standard).

- **M2M products** (Origin Auth, Apex Billing, Orion, Kortex) implement the general model via doc 19 + the M2M instance spec (`M2M-SANDBOX-LIVE-MODEL.md`) + doc 20. Doc 19's ratified content (Golden Rules, identity/actor model, registration scenarios, API conventions, OAuth, tenancy, provisioning, audit, compliance) is unchanged; the two-mode model is additive on top of it.
- **All other Open/public API applications** adopt the general model directly per `OPEN-API-SANDBOX-LIVE-MODEL.md` + doc 20, including the Venus family wherever a public surface exists.
- No contradiction with doc 19's ratified content: the two-mode model is a separate lifecycle dimension (§3.3 / §9.2), not a change to any Golden Rule. Where this cross-reference and a provider's local interpretation conflict, the general spec + rulings 95677/95710 govern.

---

## 1. Purpose and Scope

This standard establishes the mandatory engineering requirements for Machine-to-Machine (M2M) functionality across the OElite ecosystem. Every OElite platform must be independently discoverable, authenticated, subscribed, provisioned, configured and managed programmatically — by developers, backend services, CI/CD pipelines, and AI agents — without requiring a customer to manually navigate the platform's administration portal.

M2M is a fundamental product capability, equivalent to the human-facing UI.

### 1.1 The ten Golden Rules (acceptance criteria for all OElite projects)

| # | Rule |
|---|------|
| 1 | **No portal dependency** — every automatable onboarding/subscription/provisioning operation is accessible programmatically |
| 2 | **No anonymous machine trust** — every machine identity has an owner, authentication mechanism and permission boundary |
| 3 | **No implicit agent authority** — an AI agent operates only within explicitly delegated authority and cannot expand its own permissions |
| 4 | **No central application dependency** — every product owns and operates its own M2M implementation; no separate shared provisioning app is required |
| 5 | **No inconsistent API conventions** — all products follow the common API, identity, subscription, provisioning, error and event standards in this document |
| 6 | **No trust based on upstream infrastructure alone** — every product enforces its own authentication, authorisation, tenant isolation, entitlement and compliance |
| 7 | **No uncontrolled provisioning** — registration, subscription and provisioning are protected by identity, risk, rate and quota controls |
| 8 | **No automatic financial or regulatory privilege** — subscription activation never automatically grants capabilities requiring separate legal/financial/compliance approval |
| 9 | **No untraceable machine operations** — all consequential machine operations are attributable to an identifiable actor and organisation |
| 10 | **No undocumented machine interfaces** — all M2M APIs have accurate machine-readable specs, structured errors and automated conformance tests |

### 1.2 Independent product ownership

Each product owns all 15 M2M responsibilities within its existing application architecture (no new deployable application):

1. M2M API endpoints; 2. Machine identity registration; 3. Authentication; 4. Authorisation; 5. Delegated access for human-authorised agents; 6. Registration/onboarding; 7. Subscription catalogue & pricing; 8. Subscription management; 9. Product resource provisioning; 10. Entitlement enforcement; 11. Product-specific compliance workflows; 12. Abuse prevention; 13. Credential lifecycle; 14. Audit logging; 15. Events & webhooks.

Products MAY reuse approved libraries, schemas, SDKs and conformance tests; they MUST NOT depend on a separate OElite provisioning application or runtime control plane for their basic M2M responsibilities. Integration with another OElite product (e.g. Apex Billing processing payments) is an explicit business integration, never an architectural prerequisite.

**Conformance manifest (normative).** Reuse of conformance tests is keyed to a versioned, machine-readable **conformance manifest** published by each M2M product alongside its OpenAPI document (§14): it declares the implemented suites, the contract versions each suite verifies, and pass-evidence references. The manifest is product-owned and product-generated — shared suite implementations under it are optional reuse, never a central test service (GR4).

### 1.3 Relationship to XIP-1 (Cross-Service Integration Pattern)

This standard and XIP-1 are complementary, not competing:

| Concern | Governed by |
|---|---|
| Product-level machine onboarding, subscriptions, entitlements, provisioning lifecycle, delegation | **This standard (doc 19)** |
| Pair-level provisioning between two OElite services (Provisioning Tokens, cross-reference ID store, webhook sync, reconciliation, drift handling) | **XIP-1** (`agents/skills/cross-service-integration-pattern/SKILL.md`) |

An XIP-1 Provisioning Token is an **approved bootstrap mechanism** for Scenario A registration (§4.2) — e.g. Apex Billing bootstraps its tenant in Origin Auth via the XIP-1 provision ring. XIP-1 semantics (idempotent replay, show-once secrets, never-delete reconciliation) apply unchanged inside any M2M implementation that uses it.

---

## 2. Identity and Actor Model

All M2M implementations MUST distinguish the customer, the machine, and the authority under which the machine operates.

| Actor | Description | Key rules |
|---|---|---|
| **Organisation** | Customer/ownership boundary (`org_…`) | Unique per product; owns subscriptions and resources |
| **Human principal** | Identifiable individual (`usr_…`) | Authentication ≠ business authority |
| **Machine principal** | Software identity (`mc_…`): service, CI/CD, scheduled job, AI agent | Distinct identity, owning org, status, auth method, scopes, credential metadata, last-used, rotation policy, revocation |
| **AI agent** | Machine actor, even in natural-language contexts (`agt_…` or a machine principal subtype) | System MUST identify both the principal whose authority is exercised AND the machine actor |

### 2.1 Identifier conventions

Opaque, non-sequential, prefixed identifiers MUST be used for all externally exposed M2M resources:

```
org_  organisation          dlg_  delegation grant
usr_  human principal       sub_  subscription
mc_   machine principal     prov_ provisioning request
agt_  agent principal       crd_  credential metadata
evt_  audit/webhook event   qte_  quote
```

Identifiers are opaque strings generated from non-guessable sources (e.g. ULID/GUID); they MUST NOT expose enumeration or internal DB structure. Internally, entities continue to inherit `BaseEntity` (DbObjectId `Id`) and carry the external identifier in a dedicated indexed field (see §8).

### 2.2 Delegation grant

A delegation grant (`dlg_…`) represents permission provided by an authorised principal to a machine identity. Required properties: grant ID, organisation, subject, actor, permitted products, actions (scopes), optional resource restrictions, environment restrictions, spending limit, expiration, approval rules, status (`active | suspended | revoked | expired`).

Hard rules:
- An agent cannot grant itself permissions, change its spending limit, extend its own expiry, remove mandatory human approvals, transfer its delegation, or use one organisation's grant against another.
- A delegation grant cannot be used to create, modify, or approve other delegation grants (no sub-delegation or lateral delegation); delegation management is reserved to human principals or explicitly privileged admin identities, and is always subject to separation of duties (§6).
- Delegation is revocable independently of the machine client's registration.
- Every consequential M2M action is attributable to (human principal where applicable, machine actor, delegation grant, organisation, product, operation, result) — never a bare `system`/`api`/`agent` attribution.

---

## 3. Registration and Onboarding

### 3.1 Registration scenarios

| Scenario | Flow |
|---|---|
| **A — Existing organisation** | Authenticate org principal → register/authorise machine client → assign scopes → apply org policies → issue credentials. XIP-1 Provisioning Tokens and bootstrap grants are approved trust mechanisms here. |
| **B — New organisation** | Programmatic initial registration → provisional org identity → verify contact/representative → terms → plan selection → approvals → resource creation → credentials. A hosted verification session MAY be used where human input is necessary. |
| **C — Existing workload identity** | Federated OIDC / cloud / CI workload identity. Trust policies MUST explicitly declare trusted issuers, audiences and subject claims; never accept arbitrary issuer URLs or client-supplied claims as proof of ownership. |
| **D — AI agent onboarding** | Agent operates via an existing machine identity + explicit delegation grant. Without one, the customer/administrator must establish identity+delegation through an approved bootstrap (e.g. Authorization Code + PKCE or Device Authorization Grant). |

Approved bootstrap mechanisms using an existing credential require an explicit registration-scoped grant (e.g. `client.register`); low-privilege or read-only credentials are **not** bootstrap mechanisms.

### 3.2 Bootstrap security (hard gate)

A registration endpoint MUST require a bootstrap trust mechanism: authenticated administrator session, single-use invitation/registration token, existing organisation-issued credential, trusted federated workload identity, device authorisation flow, signed time-limited registration grant, or enterprise provisioning integration (XIP-1).

**Anonymous enrollment is permitted; anonymous machine trust is not.** A publicly accessible endpoint MAY accept anonymous enrollment where the enrollment record is gated by a show-once enrollment secret (32-byte RNG, Argon2id at rest, enrollment-issued-at timestamp) as the bootstrap trust mechanism per doc 20 §4.1 and epic #1832 ruling 95677 (inverted trust order: `sandbox_active` reached immediately upon enrollment; email verification is an escalation signal plus bounded revoke-timer condition, never a gate on credential issuance). Anonymous issuance of a machine client or machine trust remains prohibited (invariant 2 unchanged). Enrollment follows the doc 20 §5 activation ceremony with a provider-defined checklist; failed or abandoned activation leaves the account fully Sandbox — never revoked (doc 20 invariant 4).

**Cross-reference**: See [doc 20 §4.1](docs/specs/M2M-SANDBOX-LIVE-MODEL.md#41-sandbox-lifecycle) for the Sandbox/Live two-mode lifecycle and Tier-0 provisioning rules.

### 3.3 Registration state model

`pending` · `verification_required` · `active` · `suspended` · `revoked` · `expired` · `rejected`

Identities in any state other than `active` receive no operational access.

### 3.4 Trusted-lane cross-product onboarding for represented third parties

The standard's provisioning lanes today are: the open third-party lane (doc 20 enrollment — an organisation acts for itself), the XIP-1 first-party pair lane (§1.3 — operator-minted Provisioning Token), and the **#1831 grant-based trusted lane** (verified partners skip open enrollment; its ratified ACs are unchanged — doc 20 §10.3, spec concurrence note 105156 Q2). This section extends those ratified trusted-lane semantics to the cross-product journey they do not yet cover normatively: **product A provisions product B's tenant/account on behalf of a third-party organisation that is registering with A** (e.g. Apex Billing provisions an Origin Auth tenant for a new merchant; Orion provisions an Apex merchant/billing account for a new workspace customer). This is not a new trust class and not a shared control plane: each product still owns and operates its own provisioning (GR4 intact), and the representing product is merely an authenticated bootstrap client under §3.2.

**Contract (GIVEN/WHEN/THEN).** GIVEN a previously unknown application presents an approved bootstrap trust mechanism (§3.2 — excluding the doc 20 open lane and the XIP-1 pair lane, which keep their ratified contracts), WHEN it requests new-organisation onboarding with minimal required data, THEN the provider MUST create or return **exactly one** provisional organisation and account, idempotently keyed on a provider-declared key pair (candidate shape: `(bootstrap-mechanism reference, application stable external identity)` — §4.4 defines the stable external identity), returning `org_…`, a `prov_…`/enrollment reference, `statusUrl`, and one scoped machine credential — with no portal navigation before the first sandbox-capable API call (GR1; doc 20 invariant 1 is the capability floor).

- **Mode on creation defaults to `sandbox`** (doc 20). A trusted-lane account MAY be born Live **only** where a ratified contract already declares verified status — the XIP-1 pair lanes and the #1831 verified-partner grant lane (doc 20 §10.3, note 105156 Q2). Born-Live for other trust mechanisms admitted by this section is **not** ratified here; it remains policy decision D-1 (`docs/assessments/M2M-SELF-PROVISIONING-ASSESSMENT.md` §8; risk R-3) and MUST NOT be enabled by configuration alone.
- The doc 20 §4.2/§7 anti-abuse controls apply to this lane (velocity caps, challenge posture, TTL clamp) with provider-configured thresholds; the challenge is non-disableable and the TTL clamp fails closed.
- **Downstream provisioning on behalf of the represented organisation** (product A creates product B artifacts — a tenant, billing account or merchant link): the representing product MUST use a **scoped, budget-capped, tenant-allowlisted downstream provisioning credential** derived from the represented organisation's consent trail — never a platform-admin credential (XIP-1 §5 least-privilege rule, carried into doc 19). Budget and tenant-allowlist values are commercial configuration (D-3); the mechanism is this rule. Downstream provisioning follows §9.5 dependency-resilience semantics: it is eventually-linked and MUST NOT block the representing product's primary lifecycle on the partner's availability (§9.5 cycle-cut rule).

### 3.4a Platform-represented onboarding (Apex connected accounts)

Landing the addendum ratified per Apex #1034 — drafted by Maya (security authority, note 154503) and ratified by Emma (delivery driver, note 154513); tracked as coding-standards #280. The text below is the ratified addendum, normative.

**§3.4a Platform-represented onboarding (Apex connected accounts).** A platform product (e.g. Nexus) MAY onboard provider tenants on behalf of represented third parties under this section's trusted-lane contract. The representing platform MUST be an authenticated bootstrap client (§3.2) holding a scoped, budget-capped, tenant-allowlisted downstream provisioning credential derived from the represented party's consent trail (§3.4 final bullet). Each represented party MUST receive its own organisation and at least one machine principal minted under that organisation; the platform MUST NOT exercise a represented party's authority through a delegation grant owned by the platform's own organisation, and delegation grants remain governed by §2.2 unchanged (human-gated management, universal sub-delegation denial). Every sub-merchant org and machine principal minted through this lane MUST carry server-set provenance (`created_by_platform` + bootstrap reference), never client-settable. Accounts on this lane are born `sandbox` (D-1 unchanged).

Until all four [build-gates: provenance field, consent record, scoped downstream credential, canon ratification] exist: **sandbox default, per-merchant Live promotion via the ratified activation ceremony.** This is a security blocker, not an Emma preference.

**Cross-reference — §2.2 unchanged.** Human-gated management, the universal sub-delegation denial and org-scoped grants in §2.2 are unchanged by this lane and are cited, not restated.

---

## 4. API Design and Endpoint Conventions

### 4.1 API-first, versioned, OElite-conformant

- All M2M capabilities are exposed through documented HTTP APIs under the platform's standard versioned routes (`api/v{version:apiVersion}/...` with `[ApiVersion]`, per doc 06 and `architecture-design` §5.6).
- M2M controllers are thin: parse → authorise → call the product's **existing application service** → return DTO. M2M controllers MUST NOT duplicate domain/business logic; the admin portal and the M2M API invoke the same services (§8.1).
- Do not implement M2M by simulating browser interactions or relying on private frontend endpoints.
- All actions annotated `[TransformedResponse]`; responses wrapped by `OEliteApiOutputFormatter` — never hand-built envelopes.

### 4.2 Common resource structure

Products SHOULD expose equivalent operations for: Catalogue, Plans, Quotes, Registrations, Organisations, Delegations, Provisioning, Subscriptions, Entitlements, Credentials, Compliance, Events, Audit. These are common concepts — not mandatory controller names. For cross-product integrations, public names MUST describe the product service, not its replaceable backing technology (§4.5).

Illustrative surface (adapt routes to the product's domain):

```
GET    /api/v1/m2m/catalog            GET  /api/v1/m2m/plans
POST   /api/v1/m2m/registrations      GET  /api/v1/m2m/registrations/{id}
POST   /api/v1/m2m/delegations        GET/DELETE /api/v1/m2m/delegations/{id}
POST   /api/v1/m2m/quotes             GET  /api/v1/m2m/quotes/{id}
POST   /api/v1/m2m/provisioning       GET  /api/v1/m2m/provisioning/{id}
GET    /api/v1/m2m/subscriptions      POST /api/v1/m2m/subscriptions/{id}/change-plan | /cancel
GET    /api/v1/m2m/entitlements
POST   /api/v1/m2m/credentials        POST /api/v1/m2m/credentials/{id}/rotate | /revoke
GET    /api/v1/m2m/events
```

### 4.3 HTTP semantics and errors

Standard status codes per `architecture-design` §5.2 (200/201/202/204/400/401/403/404/409/422/429/500/503). Never HTTP 200 with an error hidden in the body.

**Error format — OElite envelope is canonical.** The platform's `OEliteApiOutputFormatter` error structure with a stable machine-readable `code` is the mandatory format for OElite platforms:

```json
{
  "success": false,
  "error": {
    "code": "SPENDING_LIMIT_EXCEEDED",
    "message": "The requested subscription exceeds the delegated spending limit.",
    "details": [],
    "correlationId": "0HMD..."
  }
}
```

Stable M2M error-code registry (machine consumers switch on `code`, never on messages):

```
AUTHENTICATION_REQUIRED   INVALID_MACHINE_CREDENTIAL   CLIENT_SUSPENDED
TOKEN_EXPIRED             INVALID_AUDIENCE             INSUFFICIENT_SCOPE
DELEGATION_EXPIRED        DELEGATION_REVOKED           TENANT_ACCESS_DENIED
SUBSCRIPTION_NOT_ACTIVE   PLAN_NOT_AVAILABLE           ENTITLEMENT_EXCEEDED
SPENDING_LIMIT_EXCEEDED   QUOTE_EXPIRED                PROVISIONING_CONFLICT
PROVISIONING_IN_PROGRESS  PROVISIONING_FAILED          VERIFICATION_REQUIRED
COMPLIANCE_REVIEW_REQUIRED COMPLIANCE_REJECTED         PAYOUT_NOT_ELIGIBLE
RATE_LIMIT_EXCEEDED       RESOURCE_LIMIT_EXCEEDED      IDEMPOTENCY_KEY_CONFLICT
DEPENDENCY_UNAVAILABLE    MACHINE_CLIENT_NOT_ALLOWED   MACHINE_GRANT_INVALID
MACHINE_FORBIDDEN         MACHINE_SCOPE_UNCLASSIFIED   IAM_SERVICING_UNAVAILABLE
```

**`MACHINE_*` namespace — machine-principal binding, grant shape and authorisation (#268).** These four codes assert *application binding* and *grant shape*, which are distinct from scope insufficiency and credential validity. Before this amendment consumers had to overload `INSUFFICIENT_SCOPE` or `INVALID_MACHINE_CREDENTIAL` and lost that distinction. The namespace is registered as part of the stable registry; a consumer switching on `code` MUST be able to tell binding vs grant-shape vs scope failures without string-matching messages.

| Code | Meaning | Returned when | Retryable |
|---|---|---|---|
| `MACHINE_CLIENT_NOT_ALLOWED` | The machine client is not in the product's machine-client allow-list. | An authenticated machine presents a valid credential whose client is not authorised for this product/surface. | No — requires an allow-list/provisioning change, not a retry. |
| `MACHINE_GRANT_INVALID` | A non-machine grant type was presented on a machine-only surface (or vice versa). | Grant shape does not match the endpoint contract (e.g. an authorization-code grant on a client-credentials-only surface). | No — the caller must use the correct grant. |
| `MACHINE_FORBIDDEN` | The machine principal is authenticated but denied this operation. | Authorisation fails for a reason other than scope sufficiency (surface/tenant/action binding). | No — the denial is deterministic for this principal/action. |
| `MACHINE_SCOPE_UNCLASSIFIED` | The requested action has no scope classification. | Startup or authorisation-time validation finds an action absent from the scope classification map (a deployment/configuration defect). | No — it signals a product misconfiguration to be fixed, not a transient condition. |

Relationship to existing codes: `INSUFFICIENT_SCOPE` remains the answer for a *known* scope that the grant does not include; `INVALID_MACHINE_CREDENTIAL` remains the answer for an unusable credential (expired, revoked, malformed, wrong audience). The `MACHINE_*` codes cover the remaining binding/grant-shape/classification failures so those two codes are not overloaded.

The registry is versioned: the stable code list above is the contract registry; adding or renaming a code is a **contract version change** declared in each product's §1.2 conformance manifest (its error-registry version, §14), and a consumer that receives a code outside the version it implements MUST fail closed rather than fall through to a default branch.

`DEPENDENCY_UNAVAILABLE` is fail-closed (§9.5): it asserts that a cross-product dependency's state is **unknown** and therefore refuses a safety-critical operation. It MUST NOT be used to mask validation, authorisation or compliance failures, and MUST be accompanied by `Retry-After`.

**`IAM_SERVICING_UNAVAILABLE` — local IAM servicing lane intentionally unavailable (§8.5 item 4(d)).** Returned with HTTP `503` and `Retry-After` for every request that needs IAM servicing while the local lane is intentionally unavailable (sustainment mode or reactivation pending), accompanied by an audit event and a named reason. It is distinct from `DEPENDENCY_UNAVAILABLE`, which asserts that a cross-product peer's state is **unknown** (§9.5); machine consumers switch on `code` and MUST NOT conflate the two.

RFC 9457 Problem Details MAY be used only for externally published partner APIs where the OElite envelope is contractually unsuitable — requires an ADR and MUST NOT replace the envelope on internal OElite surfaces.

When human intervention is required, the error MUST identify the action explicitly (`verify_identity`, `approve_delegation`, `approve_subscription`, `accept_terms`, `complete_kyb`, …) with a secure action URL and expiry. Never expose internal risk thresholds or investigation details.

### 4.4 Request correlation and idempotency

Every request carries/generates Request ID, Correlation ID, Trace ID (distributed tracing), and an `Idempotency-Key` for consequential mutating operations. Keys are scoped to the authenticated client; same key + equivalent payload replays the original result; same key + different payload → `409 IDEMPOTENCY_KEY_CONFLICT` + audit alarm (Stripe-style semantics, aligned with XIP-1 §2). Records have a defined retention period.

**Idempotent replay MUST NOT re-deliver secret material**: the replay cache stores credential-creation/rotation responses with the secret stripped (credential reference only). A replayed credential-creation request returns the existing `crd_…` metadata with no secret; the client must rotate to obtain a new secret.

**Provisioning resumability, stable external identity and client persistence (extension).** Provider-side, every provisioning/enrollment/credential operation MUST be resumable for its defined retention window: repeating the call with the same stable external identity + idempotency key returns the original resource/operation — including its terminal state — never a duplicate organisation/account/subscription, and never secret re-disclosure (rule above). The **stable external identity off the XIP-1 pair lane** is the application-level, provider-recognised identifier the integrating application defines and durably persists for its installation/tenant; the provider MUST NOT require it to change across retries, timeouts or process restarts. XIP-1's `(external_id, clientInstanceId)` keying remains the pair-lane contract (XIP-1 §2).

Client-side, each product's M2M integration documentation MUST publish a **"persist before proceeding" checklist** that integrating applications MUST satisfy: provider base URL + API version; provider-assigned stable references (enrollment/`prov_…` IDs); show-once secrets at issuance time, or the documented recovery-path reference; the application's own stable external identity; idempotency keys; credential metadata (`crd_…`). Secret material is never persisted to logs or telemetry (§10.1).

**Machine-credential total-loss recovery.** GIVEN an application that retains its enrollment reference (or, on the pair lane, its Provisioning Token channel) but has lost all machine credentials, WHEN it completes the provider's recovery flow (enrollment-secret-authenticated, or XIP-1 rotate for pairs — both require valid authentication, §5.3), THEN the provider issues a replacement scoped credential with show-once delivery, revokes the lost credential set with token-propagation (§8.4), and audits the recovery event. Recovery failures use constant responses — no enumeration oracle, mirroring `ENROLLMENT_SECRET_INVALID` semantics (doc 20 §6.4). If the enrollment secret itself is lost, doc 20 §5.1 secret-replacement is the recovery path — unchanged.

### 4.5 Technology-abstraction naming for cross-product services (platform-general)

**Rule (normative, platform-general).** When an OElite product integrates another OElite product's services, every consumer-facing name — API routes, SDK packages/types, configuration keys, environment variables, Kubernetes secrets/configmaps, dashboard labels, and documentation — MUST be named for the **provider product's own service**, never for the replaceable backing technology (e.g. ClickHouse, Kafka, RabbitMQ, OpenSearch, MongoDB). The provider MAY name its backing stack in internal-orientation documents only; that mapping MUST NOT appear in any consumer-facing API, config, env or SDK surface.

This preserves stable contracts across backing-stack swaps: consumers configure and compile against the product service name, and a provider-side swap changes only the provider's internal mapping table — never consumer code or configuration.

**Canonical service names.** The consuming platform uses the provider's own product service names. For Orion, the canonical names (origin-auth contract §8.7, coding-standards #147) are:

| Canonical service name | Responsibility |
|---|---|
| **Orion Analytics** | analytics query/store |
| **Orion Streams** | event streaming (publish/subscribe/replay) |
| **Orion Queues** | queueing |
| **Orion Logging** | log ingestion/transport |
| **Orion Monitoring** | metrics/tracing/health observability |

**SDK convention.** SDK packages follow `<Provider>.Sdk.<Service>` — for Orion: `Orion.Sdk.Analytics`, `Orion.Sdk.Streams`, `Orion.Sdk.Logging`, `Orion.Sdk.Queues`, `Orion.Sdk.Monitoring`, plus a shared `Orion.Sdk.Core` (auth, envelope, retry, error codes). No type, namespace, package, configuration key or environment variable MAY embed a backing-technology name.

**Config / env pattern.**

| Surface | Pattern | Example (Orion Monitoring) |
|---|---|---|
| Consumer config keys (double-underscore) | `Orion__<Service>__*` | `Orion__Monitoring__Endpoint` |
| Environment variables (single underscore) | `ORION_<SERVICE>_*` | `ORION_MONITORING_API_KEY` |
| Kubernetes secrets / configmaps | `orion-<service>-*` | `orion-monitoring-credentials` |

**Permitted exceptions (open standards only).** A published open wire standard MAY appear in configuration (e.g. OTLP for telemetry export); the *receiving backend* (the underlying technology name) may not — the key names the Orion service, the value carries the wire protocol.

**Non-conformance example (prohibited):**

```text
WRONG: ClickHouse__Analytics__ConnectionString
WRONG: ORION_KAFKA_BROKER
WRONG: Orion.Sdk.Kafka
RIGHT: Orion__Analytics__Endpoint, ORION_STREAMS_API_KEY, Orion.Sdk.Streams
```

The internal-orientation mapping of Orion services to the current backing stack lives in the origin-auth contract §8.7 (MR !1368) and is deliberately excluded from consumer-facing surfaces by this rule.

---

## 5. Authentication and OAuth Security

### 5.1 Framework

OAuth 2.0 with **RFC 9700** (Security BCP) as the baseline. Origin Auth (`uranus/origin-auth`) is the ecosystem's IAM/token authority (JWT RS256 issuance/validation/revocation per `principles.md` §Security); each product still validates tokens and enforces its own authorisation on every request. **Application-level IAM integration — Origin Auth as the mandatory IAM authority for all normal identities, the dual-identity initial super-admin (Origin Auth primary + internal fallback seeded via `IBootstrapProvider`), and the mandatory first-boot bootstrap — is governed by doc 21 (`1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md`, OELITE-ENG-IAM-001).** This section defines the M2M intersection only.

Supported methods (choose per deployment/risk model): **Private Key JWT** (RFC 7523), **mTLS** (RFC 8705), **DPoP** (RFC 9449), **federated workload identity**, **Client Credentials** for autonomous M2M. Client Credentials alone MUST NOT be used to imply a human's delegated authority — use Token Exchange (RFC 8693) so the final token accurately represents organisation/principal, machine actor, target product, permitted actions and delegation. The ≤1h XIP-1 Provisioning Token TTL governs bootstrap tokens only; all M2M API access tokens remain ≤900 s (§5.2).

Prohibited: ROPC grant, Implicit grant, permanent shared secrets in code, hardcoded production credentials, credentials in repositories, unrestricted API keys, credentials in URLs, agents collecting user passwords for onward submission, cross-product token acceptance without an explicit trust relationship.

### 5.2 Tokens, audiences, scopes

- Access tokens: short-lived (~5–15 min; Origin Auth dynamic peer credential contract is ≤ 900 s — see doc 18), audience-restricted to the issuing product's API, scope-restricted, validated for issuer/signature/expiry/nbf/binding/revocation.
- A token for one product is never accepted by another; cross-product access is explicitly authorised.
- Delegated tokens MUST carry the delegation grant ID and an `act` claim identifying the machine actor; the target product validates both the delegated subject and the actor chain.
- Scopes are specific (`organisation.read`, `subscription.create`, `provisioning.create`, `credential.rotate`, `workspace.execute`, `merchant.apply`, `payout.request`, …). Broad scopes (`admin`, `full_access`) are prohibited.

### 5.3 Credential lifecycle

Every product MUST implement: creation, rotation, revocation, expiration, suspension, last-used tracking, auth-failure tracking, secure public-key registration, emergency invalidation. Secrets are returned **once** via the creation/rotation response (XIP-1 show-once semantics) and never retrievable via read endpoints.

---

## 6. Authorisation and Tenant Isolation

- Authentication ≠ authorisation. Every operation independently evaluates identity, organisation ownership, client identity, delegation, scopes, roles, resource permissions, entitlements, compliance state and environment restrictions.
- **Tenant isolation is enforced at the data layer**: every repository query filters by tenant (`Region` / `IOwnedEntity` per `architecture-design` §10.2); a caller knowing a valid resource ID gains nothing. Resource/organisation IDs submitted by clients are always validated against the authenticated identity's ownership relationships. Cross-tenant leaks are P-zero incidents.
- Privileged operations (admin identities, IdP changes, elevated grants, payout destinations, compliance records, org-wide revocations, security policy, delegation authority) require additional verification/approval and SHOULD support separation of duties — an agent must not both initiate and independently approve a sensitive action.

---

## 7. Discovery, Plans and Commercial Authority

- Products SHOULD expose a machine-readable capability catalogue (product ID, API base URLs, version, auth methods, environments, plans, capabilities, provisioning/approval requirements, docs links). Public discovery exposes only public information.
- Plans are structured, machine-readable, versioned (`planId`, `planVersion`, `billingInterval`, price in **integer minor currency units** — never floating point — `capabilities`, `quotas`).
- The product is the authoritative source of pricing; consumers cannot submit arbitrary amounts. Subscription requests reference an immutable quote (product, plan+version, pricing version, currency, interval, taxes, discounts, trial, terms version, expiry).
- Machines need explicit delegated authority to commit an organisation to a subscription: spending limits, permitted products/tiers/intervals, trial eligibility, approval requirements and contractual acceptance are enforced server-side. An agent may request a tier upgrade but never auto-executes a commitment beyond its delegation.

---

## 8. OElite Implementation Mapping (normative for .NET platforms)

M2M capabilities are implemented **inside the product's existing OElite architecture** — no new deployable application, no new hosting model.

### 8.1 Layering (per `architecture-design` §2)

```
Api layer          M2M controllers (thin): parse → authz context → service → DTO
                   [ApiVersion] + [TransformedResponse]; OEliteApiOutputFormatter wrapping
Services layer     M2M application services (IOEliteService/IScopedService markers, auto-DI):
                   RegistrationService, DelegationService, ProvisioningService,
                   EntitlementService, CredentialService — orchestrating the product's
                   EXISTING domain services; business decisions live here
Data layer         DataRepository<TDbCentre>: data access only (4 CRUD methods)
Entities           BaseEntity subclasses with [DbCollection("snake_case")] +
                   external identifier fields (org_ / mc_ / dlg_ / …) per §2.1
```

Admin portal and M2M API MUST invoke the same application services — no parallel business-rule implementations.

### 8.2 Common logical entities (per product; snake_case collections, doc 09 naming)

| Entity | Collection (example) | Notes |
|---|---|---|
| M2mOrganisation | `m2m_organisations` | `BaseEntity` + `ExternalId` (`org_…`) + `Region` |
| MachinePrincipal | `m2m_machine_principals` | owning org ref, auth method, scopes, status, last-used, rotation policy |
| DelegationGrant | `m2m_delegation_grants` | subject/actor refs, products, scopes, spending limit, expiry, status |
| ProductPlan / Quote | product domain | immutable versioned pricing (minor units) |
| ProvisioningRequest | `m2m_provisioning_requests` | state machine (§9), idempotency key, statusUrl |
| Subscription / Entitlement | product domain | capabilities + quotas; server-side enforcement |
| CredentialMetadata | `m2m_credential_metadata` | status/rotation/last-used only — **secret material is never stored retrievable**; use the platform SecretsService / one-time delivery |
| M2mAuditEvent | `m2m_audit_events` | append-only collection (§10) |
| WebhookSubscription | `m2m_webhook_subscriptions` | signed endpoint config |

Use `[DenormalizedField]` for display-only copies (e.g. org name on a subscription); never denormalise compliance evidence or credentials. TTL-index time-bounded data (idempotency records, quote expiry).

### 8.3 Configuration, hosting and data access

- `BaseAppConfig` + configs-only pattern; M2M settings (token lifetimes, rate limits, bootstrap policies) are environment config, never code.
- Startup via `OeApp.RunWebAppAsync<TAppConfig>`; services auto-discovered — no manual DI.
- All data/queue/cache access via `IRestme`; background provisioning work via durable jobs (mercury Backplane / Restme queues) — never fire-and-forget for compensating workflows.
- Edge protection may integrate Kortex (gateway, WAF, rate limiting) but never replaces product-level authz (Golden Rule 6).

### 8.4 Internal consistency (propagation of revocations and entitlement changes)

Revocations, suspensions and entitlement changes propagate to all validating components: token validation, entitlement caches (`IRestmeCache` with TTL + invalidation on write), credential revocation, subscription suspension. A revoked financial or privileged capability MUST NOT remain usable via stale cached authorisation data.

### 8.5 Mandatory IAM integration is never an enable/disable switch (sustainment mode is the only fallback)

**Normative (coding-standards #320).** A product's use of Origin Auth as its IAM authority, token-validation authority or provisioning channel is a **structural dependency** in the same class as its database or message broker. It is not a feature, and it MUST NOT be governed by a boolean in a promoted environment.

1. **No switch, in any form.** In UAT or Production no boolean may govern the integration: no `…Enabled` options property, no `*_ENABLED` environment variable, no cutover toggle, and no equivalent config-driven gate. A default of `false` is not a neutral default for a mandatory dependency; it is the defect itself. Local-development convenience is not an exception (item 3 governs the sole exemption).
2. **Fail-closed startup, keys only.** When the integration configuration is missing, incomplete or unparseable, startup MUST abort in every environment, naming the missing configuration **keys** only — never values, never secrets, never a connection string. No silent default, no default-`false` option, no deferred first-use failure, and no partial start with the integration path dormant. The same guard applies to the peer-provisioning and token-validation halves, not only to outbound provisioning.
3. **The Development exemption is host-environment-enforced.** The sole exemption is the `Development` environment, for hermetic local work. It MUST be structurally enforced by a **host-environment guard in code** (the environment the hosting layer resolves, e.g. `IHostEnvironment.IsDevelopment()`), and MUST NOT be granted by a configuration value, an options default, an environment variable or a launch-profile flag. A configuration-driven "development mode" is prohibited: configuration may never grant the exemption, so a deployment cannot inherit it by copying a developer settings file. The guard's branch is the only place the integration path may be skipped, and tests must prove it (item 7).
4. **The only permitted fallback shape is sustainment mode.** When IAM servicing is unavailable, the ONLY sanctioned fallback is **sustainment mode** — keeping the platform minimally operational while the IAM authority is restored. It MUST have ALL of the following properties:
   - **(a) Process up.** The service starts and stays running; no crash loop as a fallback strategy.
   - **(b) Health probes green, degradation separately visible.** Liveness and readiness probes report green, and the degraded IAM state is exposed on a distinct machine-readable status surface with a named reason code. Degradation MUST NOT be signalled by failing the health probe: a red probe gets the pod killed and restarted, which destroys the evidence, the break-glass surface and the operator's ability to intervene.
   - **(c) Break-glass administrative surface reachable.** A human-only, audited administrative surface remains available to inspect state and restore the integration. Its identity shape, activation/expiry/audit rules and the mandatory first-boot super-admin seeding are normative in doc 21 (`1_dotNet_coding_standards/21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md`, §3–§4); a fresh deployment without a seeded initial super-admin is locked out by construction and is non-conformant under doc 21 §4.
   - **(d) All IAM servicing rejected with a named, audited reason.** Every request that needs IAM servicing is refused with a registered reason code (`DEPENDENCY_UNAVAILABLE` where the peer's state is unknown, §4.3/§9.5; a distinct registered code where local IAM servicing is unavailable) and an audit event. Never a silent `500`, never an assumed allow, never a cached authorisation decision (§8.4).
   - **(e) No local-authority issuance of end-user tokens.** Sustainment is not a second IAM. The product MUST NOT mint end-user tokens from local authority, and MUST NOT accept tokens it cannot validate against the authority. It sustains the platform for minimum operation; it does not "support IAM features" itself.
   - **(f) Explicit, time-bounded, audited reactivation.** Leaving sustainment is an operator-visible action with a recorded reason, an expiry and an audit event. The platform MUST NOT silently self-restore IAM servicing because a dependency reappeared (no auto-flip of authority), and MUST NOT stay in sustainment indefinitely without escalation: the degraded-window cap and `action_required`-style escalation of §9.5 item 3(d) apply.
5. **No "disabled until promoted" steady state.** An in-tree comment, documentation line, CI-readiness note or issue statement that presents the IAM integration being switched off (or a promoted environment configured with it off) as a legitimate steady state is a **non-conformance**. Reaching an environment with the integration disabled is a defect against this standard, not a configuration choice, and MUST be remediated rather than documented as intended.
6. **Deploy gate fails closed before apply.** The deploy pipeline MUST refuse to apply a release to UAT or Production when the declared IAM integration configuration is absent or incomplete, before any workload is changed. The gate verifies presence and shape of the declared keys only and never echoes a value. Normative deploy-gate text: `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §2.1.2 rule 7 and `5_git_workflow_standards/DEPLOYMENT-OBSERVABILITY-STANDARD.md` §3.1a.
7. **Review gate for IAM wiring.** Every MR touching IAM integration wiring carries the four-item checklist (no switch; startup-guard coverage; mutation test; value-free evidence) defined in `5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md` §14.2. The **mutation test** proves load-bearing absence of the switch: with the boolean or skip branch removed (or mutated to its permissive value), no control flow remains that can disable the integration path, and with the configuration key absent the process aborts naming keys. A test that merely asserts a default of `true` does not satisfy this.
8. **Worked examples.** The defect class and its remediation shape are demonstrated by `oelite/uranus/origin-auth#2241` (`PEER_PROVISIONING_ENABLED` → `oelite:provisioning:Enabled`, Production `false` while UAT was `true`), `oelite/jupiter/apex#1210` (`ORIGIN_AUTH_PROVISIONING_ENABLED` → `OriginAuthProvisioningClientOptions.Enabled`, default `false`, absent in every environment) and `oelite/uranus/orion#536` (`OriginAuth:CutoverToggle` → `OriginAuthCutoverOptions.CutoverEnabled`, default `false`, absent in every environment). They are examples of what this clause forbids and of how a remediation looks when it lands — not a licence to introduce a new switch under a different name.
9. **Relationship to existing rules.** GR6 is unchanged: Origin Auth is the IAM authority, and each product still enforces its own authorisation on every request (§6). §9.5 remains the runtime peer-unavailability contract; sustainment mode is the deployment/config-absence shape and composes with it. §8.3 (configs-only) is unchanged: the keys are named and required, never defaulted to `false`. **§9.5 item 1 is not disturbed by item 4(e).** Minimum-viable bootstrap issues the product's *own machine credentials* for its *own domain resources* and treats the IAM tenant as an eventually-linked cross-product artifact; item 4(e) forbids issuing *end-user identity tokens* from local authority in place of the IAM authority (the Orion `CutoverToggle` pattern). Where a bootstrap step genuinely needs IAM servicing and the authority is absent, sustainment mode applies rather than a local-authority substitute. This clause registers no new `BR-` rule id; the closest registered precedent for its fail-fast posture is **BR-DEV-006** (`0_project_planning_standards/BUSINESS-RULEBOOK.md` § 8.1) and any rulebook-level registration is a requirements-authority amendment (`6_documentation_standards/REQUIREMENTS-AUTHORITY.md`), not an engineering edit.

---

## 9. Provisioning Lifecycle

### 9.1 Workflow

`DISCOVERY → MACHINE AUTHENTICATION → ORGANISATION VALIDATION → AUTHORITY/DELEGATION VALIDATION → PRODUCT & PLAN SELECTION → QUOTE → SPENDING/TERMS APPROVAL → COMPLIANCE & RISK CHECKS → PROVISIONING REQUEST → RESOURCE CREATION → ENTITLEMENT CONFIGURATION → CREDENTIAL DELIVERY → ACTIVE`

Products may omit irrelevant stages but MUST NOT bypass a mandatory security, commercial or compliance condition. Submission (HTTP 202 with `prov_…` requestId + `statusUrl`) ≠ completion.

### 9.2 State model

`pending → validating → action_required → approved → provisioning → active` (terminal: `failed | rejected | cancelled | expired`). Maintain **separate** lifecycle dimensions for machine client, delegation, provisioning request, subscription, product resource, compliance case, capability and financial eligibility — never one status field.

**Human action-required completion** is likewise tracked as its own named dimension: it already behaves like one via the `action_required` state plus checklist items (doc 20 §2.4/§5), and MUST NOT be folded into another status field. Whenever a provisioning status or error payload reports `action_required` — or names a required action per §4.3 — the payload MUST include, machine-readably: the action type, the requirement ID(s), the secure expiring action reference (§4.3 rule), and the **currently allowed capability set** (`allowed_capabilities`: the capabilities the principal may still use, capability-level per §11.1), so a client can compute what remains available without probing. No-silent-failure and no-premature-regulated-privilege remain governed by GR8/§11.1 as ratified — cited, not restated.

### 9.3 Failure and compensation

Provisioning spans multiple services/providers; handle partial failure with durable orchestration (mercury Backplane), bounded retries and compensating operations (XIP-1 §4 never-delete semantics: re-sync attaches missing links or fails cleanly for admin review — never deletes the partner resource on missing correlation). A reconciliation job identifies and corrects inconsistent states; drift is recorded, never silent.

### 9.4 Entitlements and quotas

Subscription → concrete capabilities + quotas, enforced **server-side on every request** (not frontend visibility, client flags, CLI rules, agent instructions or cached data). High-concurrency products use atomic/concurrency-safe quota reservation. Downgrades: calculate impact, identify over-limit resources, notify, apply grace/restricted policy, prevent new over-limit usage, preserve data.

### 9.5 Cross-product dependency resilience

Governs how an M2M product operates when another OElite product it integrates with is unreachable, degraded or returns unknown state. Every element composes existing ratified rules — GR4, §9.3, §8.4, XIP-1 §3–§4 — into one normative assembly; originating analysis: `docs/assessments/M2M-SELF-PROVISIONING-ASSESSMENT.md` (OELITE-ARCH-ASSESS-121, coding-standards #121) §4 AC-4 / §6.

1. **Minimum viable bootstrap (extends GR4).** Each M2M product MUST be able to complete a brand-new organisation's bootstrap to sandbox-operational using only local authority — its own organisation/account/credential issuance plus its own domain resources — with zero cross-product calls. Cross-product artifacts (an Origin Auth tenant, an Apex billing account, a merchant link) are **eventually-linked**: created/linked asynchronously via the XIP-1 lane with durable retry (§9.3), and the journey MUST NOT block on them for sandbox capability (GR1; doc 20 invariant 1).
2. **Cycle-cut rule.** For every M2M pair, each data domain has exactly one authoritative owner per the pair's XIP-1 §3 source-of-truth matrix (mandatory before implementation). Where both products need a peer artifact, the consumer stores the peer's external ID (XIP-1 cross-reference store) and MUST NOT block its own primary lifecycle on the peer's availability. Reference ownership for Origin Auth ↔ Apex: identity/tenant/credential → Origin Auth; subscription/merchant/payment/payout → Apex; each degrades independently.
3. **Bounded degraded mode.** A product operating without a reachable partner MUST (a) emit a durable degraded-state event (`m2m.dependency.degraded`, with reason code and correlation ID — §10.1), (b) operate only within local-authority scope — new regulated/financial capabilities remain gated (GR8; the four Apex decisions are not relaxed under degradation), (c) queue all partner mutations durably with bounded retries (§9.3), and (d) cap the degraded window by provider configuration (configs-only pattern, §8.3); exceeding the cap escalates to an admin-visible `action_required`-style state (§9.2) — never silent divergence. When the unreachable partner is the product's **IAM authority**, this runtime contract composes with the deployment-shape rule in §8.5: the result is sustainment mode (process up, health green, break-glass reachable, IAM servicing refused with a named audited reason, no local-authority end-user token issuance), never a config switch that turns IAM integration off.
4. **Circuit breakers — fail closed on unknown state.** Cross-product runtime calls (entitlement/verification lookups, payment-instrument validation, webhook fan-out) use bounded circuit breakers. When a dependency's state is unknown, operations that could create payment/transaction integrity loss — charging, payout, entitlement escalation, merchant activation — MUST be refused with `DEPENDENCY_UNAVAILABLE` + `Retry-After` (registered §4.3), never decided from cached or assumed peer state. Read-only/low-risk operations MAY proceed within the degraded cap.
5. **Durable retry + reconciliation.** XIP-1 §4 is normative for every M2M pair lane: webhook-first with polling fallback, background reconciliation, drift recorded to audit (`cross_service_drift`), never-delete compensation (re-sync attaches missing links or fails cleanly for admin review — §9.3).
6. **Payment/transaction safety.** No payment, payout or financial-record mutation MAY be committed on cached or assumed cross-product state — this extends the §8.4 stale-cache rule across product boundaries. A dependency outage MUST NOT cause payment/transaction integrity loss.

---

## 10. Audit, Webhooks, Observability

### 10.1 Audit events

Every significant M2M operation emits an auditable event: `m2m.client.registered|suspended|revoked`, `m2m.delegation.created|revoked`, `m2m.provisioning.requested|approved|failed|completed`, `m2m.subscription.*`, `m2m.credential.created|rotated|revoked`, `m2m.compliance.*`, `m2m.security.risk_detected|access_denied`.

Minimum attributes: event ID, timestamp, product, organisation, resource, human principal (where relevant), machine actor, delegation ID, action, result, reason code, correlation ID, request ID, policy version. Stored append-only (tamper-evident); privileged users and machines cannot silently alter or erase material events. **Never log** tokens, refresh tokens, private keys, API secrets, passwords, full bank credentials or unredacted verification evidence (structured logs + redaction).

### 10.2 Webhooks

Signed (HMAC-SHA256 or asymmetric), timestamped, unique `evt_…` ID, replay detection, secret rotation, minimal payload. Timestamps outside a ±5-minute acceptance window MUST be rejected. Verify signatures with constant-time comparison. Webhook signing secrets are stored via the platform SecretsService (never in config or database plaintext); rotation takes effect for newly signed events, with any overlap window explicitly bounded. Common envelope: `eventId`, `eventType`, `eventVersion`, `productId`, `organisationId`, `resourceId`, `occurredAt`, `correlationId`, `data`. At-least-once delivery — consumers are idempotent. SSRF protection: validate destination schemes/addresses; block loopback/private/link-local unless explicitly authorised; revalidate on resolution and delivery (DNS rebinding).

### 10.3 Monitoring

Expose metrics for: registration rate, auth success/failure, authorisation denials, provisioning success/failure/latency, pending requests, credential revocations, subscription changes, entitlement rejections, rate-limit triggers, risk-based blocks, webhook delivery failures.

---

## 11. Compliance and Abuse Prevention

### 11.1 Compliance

Compliance is product-specific and jurisdiction-dependent — there is no universal KYB. Each product declares which capabilities require verification/approval/licence/contract. States: `not_required · not_started · pending · information_required · verification_in_progress · manual_review · approved · restricted · rejected · expired`. Compliance decisions restrict the relevant **capabilities**, not necessarily the whole product (e.g. Apex Billing: active software subscription ≠ merchant approval ≠ payment-processing eligibility ≠ payout eligibility — four separate decisions). Machines may submit evidence; they never fabricate results, bypass providers, or approve regulated activities. Evidence is encrypted, access-restricted, malware-scanned, retention-managed; agents receive status/references, not raw evidence.

### 11.2 Security threat model & layered controls

Every M2M product assesses at minimum: unauthorised registration, account farms, credential theft, token replay, org impersonation, cross-tenant access, privilege escalation, delegation abuse, subscription manipulation, free-tier abuse, API scraping, provisioning floods, financial fraud, webhook spoofing, DoS, sensitive-data disclosure, abuse of trusted integrations.

Controls at three layers — API (authn/authz/validation/size/rate limits), application (business rules, registration risk assessment, quotas, abuse detection), infrastructure (Kortex WAF/DDoS/bot detection) — with neither layer assuming the other is complete. Registration endpoints get dedicated protection (velocity, reputation, org verification, creation patterns — not IP alone, since legitimate agents/CI share cloud IPs). Adaptive verification: low risk → routine automation; medium → extra verification/tighter provisional quotas; high → suspend/restrict/review, without leaking detection logic in public errors. Separate rate limits per operation class (discovery, quotes, registration, org/client creation, rotation, provisioning, evidence submission, subscription changes, financial ops); HTTP 429 + `Retry-After`.

**Aggregate (fleet-level) controls — two-mode platforms.** For platforms implementing the Sandbox/Live two-mode model (doc 20), per-account ceilings and per-source velocity caps do not bound the aggregate sandbox fleet created by an open agent funnel. Such platforms MUST additionally implement doc 20 §7.4: mandatory fleet-level admission budgets (fail-closed config), shaped constant-response saturation that never degrades Live principals, and SHOULD isolate sandbox workloads on a lower resource class. Zero-activity enrollments may expire on the doc 20 §4.2 shortened TTL (never lengthening the ratified clamp).

### 11.3 Agent-protocol safety

MCP servers or other agent adapters are optional interfaces that MUST enforce the same authentication, authorisation, delegation, subscription and compliance rules and produce auditable actions — never a privileged bypass. System prompts / agent instructions / natural-language policies are never the primary enforcement mechanism; the API independently validates every action.

---

## 12. AI Agent Compatibility

- Every product publishes a version-controlled OpenAPI document (3.x), updated alongside implementation, consistent with deployed behaviour; plus JSON schemas, catalogue, plan definitions, auth instructions, structured errors, lifecycle docs, examples and webhook documentation.
- Canonical agent journey: discover → plans → authenticate → validate delegation → identify org → select subscription → quote → approval → provision → monitor async status → complete verification actions → confirm resource status → obtain scoped credentials → configure → verify. An agent MUST NOT report completion merely because the API accepted the request — it verifies resulting resource status.
- CLI/SDK support SHOULD exist with consistent terminology across the ecosystem; CLIs support interactive and unattended use.

---

## 13. Product-Specific Guidance

| Product | M2M emphasis |
|---|---|
| **Origin Auth** | Machine client registration, OAuth client auth, service accounts, public-key registration, token issuance/validation, scopes/roles, delegation, org access policies, IAM tenant & application provisioning, credential rotation/revocation, security audit. Must support bootstrapping a brand-new tenant (onboarding cannot require already having a tenant on the very platform being provisioned). Reference implementation status: XIP-1 Provisioning API v1 (origin-auth #1693). |
| **Apex Billing** | Billing-account provisioning, plan/quote, payment setup, merchant application, KYB, beneficial-ownership/identity verification, sanctions screening where required, settlement-account registration & bank ownership verification, payout eligibility, financial audit. Software subscription, merchant approval, payment-processing eligibility and payout eligibility remain **separate** decisions. |
| **Orion** | Workspace/project/environment provisioning, workflow namespaces, worker identities with their own scoped identities (workers never auto-inherit org/project permissions), execution permissions, monitoring/logging/metrics/tracing config, quotas, credential rotation, environment isolation. Consumers integrate with Orion services **by product service name, never by backing technology** — analytics, streams, queues, logging, monitoring per §4.5 (canonical names: Orion Analytics, Orion Streams, Orion Queues, Orion Logging, Orion Monitoring). |
| **Kortex** | Proxy/edge config, traffic policy, WAF, rate limiting, bot mitigation, DDoS, infrastructure provisioning — same authn/delegation/audit/API-security principles; not responsible for other products' commercial subscription or domain compliance. |

---

## 14. Testing and Conformance (extends doc 14)

Every M2M product MUST have automated tests (unit under hermetic rules; integration against the shared oelite-stack, `[Trait("Category","Integration")]`) covering:

| Suite | Minimum verification |
|---|---|
| Authentication | invalid/expired/wrong-audience tokens, revoked clients, bad signatures, untrusted issuers, scope enforcement |
| Delegation | agent cannot exceed/expiry/revoke/self-grant/cross-org; actor attribution; spending limits |
| Tenant isolation | org A cannot reach org B; resource ID alone grants nothing; nested + list/search leakage checks |
| Provisioning | idempotent replay no-duplication, invalid transitions rejected, partial-failure recovery, expired quotes, async resumability, final state accuracy |
| Compliance (where relevant) | restricted capabilities gated, evidence access-controlled, approvals attributable |
| Abuse | registration limits, quota bypass under concurrency, suspension blocks provisioning, correct 429 behaviour |
| API conformance | response envelopes, error-code registry, versioning, idempotency, event envelope, webhook signatures, OpenAPI validity |
| Cross-product dependency failure (§9.5) | partner outage during bootstrap → local minimum-viable bootstrap still completes; `m2m.dependency.degraded` events emitted; degraded-window cap enforced with escalation, never silent divergence; circuit breaker fails closed for payment/payout/entitlement-escalation/merchant-activation on unknown dependency state (`DEPENDENCY_UNAVAILABLE` + `Retry-After`), read-only continues within the cap; queued partner mutations replay with exactly-once effect after recovery (XIP-1 keyed); reconciliation produces drift records — never silent gaps or partner-resource deletion (XIP-1 §4); mode/credential revocation propagation verified during outage (§8.4; doc 20 §3.3 test 4 semantics do not depend on the partner) |
| Mandatory IAM integration (§8.5) | with the IAM integration configuration absent or incomplete, startup aborts naming keys only (no value echoed) in every environment except a host-environment-guarded `Development`; no boolean short-circuits the integration path (mutation test per §8.5 item 7); sustainment mode keeps the process up with green health probes, a reachable break-glass surface, a named audited refusal for every IAM servicing request and no local-authority issuance of end-user tokens; reactivation is explicit, time-bounded, audited, and never an automatic flip on dependency recovery |

**Conformance manifest (normative, per §1.2).** Each M2M product publishes a versioned, machine-readable conformance manifest (JSON) alongside its OpenAPI document, declaring: the implemented suites (suites 1–8 above, plus the doc 20 §8 additions where the two-mode model is implemented), the contract versions each suite verifies (OpenAPI document version, error-registry version, event-schema version, checklist-kind registry version), and pass-evidence references. A suite declared in the manifest whose verified contract version is not the published one fails conformance review (fail-closed). Products MAY reuse a shared suite implementation keyed to the manifest (§1.2); the manifest itself is product-owned — no central test service (GR4).

---

## 15. Release Acceptance (Definition of Done for M2M)

A product is M2M-compliant only when **all** of the following hold:

- **Functional**: programmatic discovery, plan retrieval, secure machine registration, org authorisation, delegated agent operation, subscription selection with commercial authority enforcement, portal-free provisioning with trackable status, programmatic subscription management, server-side entitlement enforcement, credential rotation/revocation.
- **Security**: approved auth standards, audience + scope enforcement, delegation limits, cross-tenant prevention, approval gates on privileged operations, no secret exposure, registration-abuse and rate controls, audit events.
- **Operational**: recoverable async operations, idempotency, tested failure/retry, authenticated webhooks, monitoring, OpenAPI matching implementation, conformance tests passing. The mandatory Origin Auth IAM integration is a structural dependency with no enablement switch (§8.5): startup fails closed naming keys only, sustainment mode is the only fallback, and the Development exemption is host-environment-enforced.
- **Compliance**: product-specific requirements documented, gated capabilities explicit, auditable decisions, protected evidence, regulatory review where applicable.

## 16. Implementation Priority

1. **Foundational**: API conventions, machine identity, secure registration, OAuth, scopes, tenant isolation, credential lifecycle, audit.
2. **Commercial & provisioning**: discovery, catalogue, quotes, delegated spending limits, subscriptions, provisioning APIs, idempotency, async lifecycle, entitlement enforcement.
3. **Advanced security**: workload federation, token exchange, mTLS/DPoP, adaptive registration controls, abuse detection, automated revocation, security monitoring.
4. **Compliance**: product verification workflows, financial/regulatory gates, evidence handling.
5. **Agent-native DX**: OpenAPI contract, SDKs/CLI, agent examples, optional MCP, conformance testing.

New products plan all applicable priorities at architecture design even when implementation is phased.

---

## 17. References

- RFC 9700 (OAuth Security BCP), RFC 6749, RFC 8693 (Token Exchange), RFC 7523 (Private Key JWT), RFC 8705 (mTLS), RFC 9449 (DPoP), RFC 8628 (Device Grant), RFC 8414 (AS Metadata)
- OpenAPI Specification · RFC 9110 (HTTP Semantics) · OWASP API Security Top 10
- OElite internal: `SECURITY-PATTERNS.md`, `06-API-RESPONSE-PATTERNS.md`, `04-DATABASE-ENTITIES.md`, `14-TESTING-STANDARDS.md`, `18-DYNAMIC-PEER-CREDENTIALS.md`, `agents/skills/cross-service-integration-pattern/SKILL.md`, `agents/skills/security-design/SKILL.md`, `agents/core/principles.md`
- Origin Auth ↔ Orion observability migration contract §8.7 (MR !1368) — internal-orientation mapping of Orion services to the current backing stack (never leaked into consumer surfaces); technology-abstraction naming directive source (coding-standards #147)
- Regulatory: UK GDPR, Money Laundering Regulations 2017, FCA Handbook. **Technical conformance to this standard does not establish legal or regulatory compliance.**

---

## Change History

| Date | Author | Change |
|---|---|---|
| 2026-11-05 | Marcus | Initial standard from coding-standards issue #112: refined the draft golden standard — resolved RFC 9457 vs OElite response-envelope conflict (§4.3), defined boundary with XIP-1 (§1.3), added normative OElite implementation mapping (§8), identifier conventions (§2.1), OElite testing/acceptance alignment (§14–15). |
| 2026-11-13 | Isabella | Added §0 cross-reference (coding-standards #143): the Sandbox/Live two-mode model is now platform-general for ALL Open/public API applications (`docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md`); M2M remains the reference implementation via the M2M instance spec + doc 20. Additive only — no ratified content changed. |
| 2026-11-24 | Isabella | Added §4.5 platform-general technology-abstraction naming rule, Orion SDK/config/env conventions, and §13 Orion product-name guidance (coding-standards #147); references origin-auth contract §8.7 (MR !1368). |
| 2026-11-24 | Marcus | C-1 amendment from coding-standards #121 (originating analysis: `docs/assessments/M2M-SELF-PROVISIONING-ASSESSMENT.md`): new §3.4 trusted-lane cross-product onboarding for represented third parties — reconciled with the ratified #1831 grant-based trusted lane per doc 20 §10.3 (Grace review reconciliation F-1: extends, does not replace, existing lane semantics; born-Live for the new lane remains decision D-1, default sandbox per F-2); new §9.5 cross-product dependency resilience (minimum viable bootstrap, cycle-cut rule, bounded degraded mode, fail-closed circuit breakers, durable retry + reconciliation); §4.4 extension (resumability, stable external identity off the pair lane, client persistence checklist, machine-credential total-loss recovery); §9.2 extension (action_required payloads disclose `allowed_capabilities`); §14 suite 8 (cross-product dependency failure) and normative versioned conformance manifest (§1.2); `DEPENDENCY_UNAVAILABLE` registered in §4.3. Additive only — Golden Rules, idempotency, lifecycle separation, four-decision model and sandbox posture cited verbatim, not restated. Marcus + Maya + Grace review per the C-1 plan. |
| 2026-12-16 | Marcus | Coding-standards #318: §11.2 long-run abuse posture extended with the aggregate/fleet-level control cross-reference — two-mode platforms MUST additionally implement doc 20 §7.4 (mandatory fleet admission budgets, shaped constant-response saturation never degrading Live, sandbox capacity isolation SHOULD) and may use doc 20 §4.2 zero-activity shortened TTL (never lengthening). Additive only; no Golden Rule or ratified control weakened. |
| 2026-12-17 | Marcus | Coding-standards #320 (owner direction, 2026-12-17): added §8.5 — mandatory Origin Auth IAM integration is a structural dependency, never governed by an enable/disable boolean in UAT or Production; missing/incomplete integration configuration aborts startup naming keys only; the `Development` exemption is host-environment-enforced, never config-driven; sustainment mode (process up, health probes green, break-glass admin surface reachable, all IAM servicing rejected with a named audited reason, no local-authority end-user token issuance, explicit time-bounded audited reactivation) is the only permitted fallback; "disabled until promoted" is a non-conformance; deploy gate (§2.1.2 rule 7) and reviewer checklist (§14.2) cross-referenced; worked examples origin-auth#2241, apex#1210, orion#536. Additive only — GR6 and §9.5 unchanged; no new `BR-` rule id registered (no placeholder ids). |
| 2026-12-18 | Emma | Coding-standards #321: cross-referenced doc 21 (`21-IAM-INTEGRATION-AND-BREAK-GLASS-STANDARD.md`, OELITE-ENG-IAM-001) in §5.1 and §8.5 item 4(c) — application-level IAM integration (Origin Auth sole authority, dual-identity super-admin, mandatory first-boot bootstrap) governed by doc 21. Additive only; §8.5 text unchanged. |
| 2026-12-18 | Emma | Coding-standards #323: §5.1 cross-reference wording aligned to the dual-identity super-admin (Origin Auth primary + internal fallback). |
| 2026-12-25 | Marcus | Coding-standards #330: registered `IAM_SERVICING_UNAVAILABLE` in the §4.3 stable M2M error-code registry — the distinct local-IAM-unavailable code required by §8.5 item 4(d) (sustainment mode / reactivation pending; HTTP `503` + `Retry-After`; distinct from `DEPENDENCY_UNAVAILABLE`, which asserts the cross-product peer's state is unknown); clarified that the registered code list is the contract registry declared in each product's §1.2/§14 conformance manifest. Additive only; contract version bump 1.5 → 1.6 per §4.3/§1.2. |
