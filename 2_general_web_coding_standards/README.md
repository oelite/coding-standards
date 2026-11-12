# OElite Platform - Coding Standards & Developer Training

Welcome to the OElite Platform Developer Training Center. This comprehensive collection of coding standards and best practices ensures consistency, maintainability, and enterprise-grade quality across all OElite applications.

## 📚 Training Modules

### **Core Architecture Standards**
1. **[Project Architecture & Layered Design](../1_dotNet_coding_standards/01-PROJECT-ARCHITECTURE.md)**
   - N-tier architecture principles
   - Project structure and organization
   - Separation of concerns
   - Domain-driven design principles

2. **[Dependency Injection & Service Patterns](../1_dotNet_coding_standards/02-DEPENDENCY-INJECTION.md)**
   - IOEliteService interface standards
   - DataRepository and IDataRepository patterns
   - DbCentre inheritance and usage
   - Service registration and lifecycle management

3. **[Database Entities & Attributes](../1_dotNet_coding_standards/03-DATABASE-ENTITIES.md)**
   - DbCollection, DbField, DenormalizedField patterns
   - DenormalizedCollection usage
   - BaseEntity inheritance
   - MongoDB integration standards

4. **[DbCentre Patterns & Context Organization](04-DBCENTRE-PATTERNS.md)**
   - Partial class usage for domain organization
   - DbCentreContext.cs file structure
   - Query organization and naming
   - Performance optimization patterns

### **API & Response Management**
5. **[API Design & Response Patterns](05-API-RESPONSE-PATTERNS.md)**
   - OEliteApiOutputFormatter usage
   - ModelTransformation patterns
   - Domain folder organization (Requests, Responses, Reports)
   - Swagger configuration and documentation

6. **[Configuration Management](06-CONFIGURATION-MANAGEMENT.md)**
   - Configs-only architecture
   - AppConfig and BaseAppConfig inheritance
   - OElitePathResolver integration
   - Environment-specific configuration patterns
   - Kortex proxy-based architecture standards

### **Development Standards**
7. **[Naming Conventions & File Organization](07-NAMING-CONVENTIONS.md)**
   - File naming standards
   - Namespace organization
   - Class and interface naming
   - Method and property conventions

8. **[Error Handling & Logging](08-ERROR-HANDLING.md)**
    - Exception handling patterns
    - Structured logging standards
    - Debugging and troubleshooting

9. **[Validation & Security](09-VALIDATION-SECURITY.md)**
   - FluentValidation patterns
   - Authentication and authorization
   - Input validation and sanitization
   - Security best practices

10. **[Testing Standards](10-TESTING-STANDARDS.md)**
    - Unit testing patterns
    - Integration testing approaches
    - Test organization and naming
    - Mocking and test data management

### **Public-API Platform Standards**
11. **[Sandbox/Live Two-Mode Standard](../1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md)**
    - **MANDATORY for ALL Open/public API applications** (platform-general, not M2M-only)
    - Zero-human-step sandbox enrollment + human portal activation ceremony
    - Data-layer mode ceilings; additive transitions; never-delete retention
    - Five bypass tests as DoD; `slm-exemption` process for internal-only surfaces

## 🎯 Quick Start Guide

### For New Developers
1. Start with **[Project Architecture](../1_dotNet_coding_standards/01-PROJECT-ARCHITECTURE.md)** to understand the overall structure
2. Read **[Dependency Injection](../1_dotNet_coding_standards/02-DEPENDENCY-INJECTION.md)** for service patterns
3. Study **[Database Entities](../1_dotNet_coding_standards/03-DATABASE-ENTITIES.md)** for data modeling
4. Review **[API Patterns](05-API-RESPONSE-PATTERNS.md)** for controller development
5. Follow **[Configuration Management](06-CONFIGURATION-MANAGEMENT.md)** for app setup
6. Building an Open/public API surface? Read the **[Sandbox/Live Two-Mode Standard](../1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md)** FIRST — see the mandatory section below

### For Experienced Developers
- Focus on OElite-specific patterns in modules 2-6
- Review naming conventions and standards in modules 7-10
- Use the documents as reference during development

## 🎨 Design System (Canonical Pointer)

Visual and interaction design for **all** OElite frontends — fonts, color tokens, spacing, component behavior, user journeys, dashboards — is governed by the canonical skill `agents/skills/design-system/SKILL.md` (issue #70, owner Jonathan). This training README is backend/backend-adjacent; any per-doc styling value is superseded by that skill. Load `load_skills: ["design-system"]` for any UI work.

---

## 🌐 Open/Public API Applications — Sandbox/Live Two-Mode Architecture (MANDATORY)

**Every OElite application that offers an Open API or public API MUST implement the Sandbox/Live two-mode architecture**, per the general product spec [`docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md`](../docs/specs/OPEN-API-SANDBOX-LIVE-MODEL.md) and the engineering standard [`1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md`](../1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md) (doc 20). This is a platform-general requirement — not limited to M2M products (stakeholder directive 2026-11-13, coding-standards #143). M2M products (Origin Auth, Apex, Orion, Kortex) implement the same model via doc 19 + `docs/specs/M2M-SANDBOX-LIVE-MODEL.md`.

Key invariants (non-negotiable for any public consumption surface):

- **Zero-human-step sandbox**: one open, challenge-gated, idempotent enrollment call → account + credentials, immediately operational in Sandbox mode. No email/verification gate before first sandbox API call.
- **Human portal activation ceremony for Live**: Sandbox → Live requires a two-factor human ceremony (onboarding secret + email magic link) plus the provider's config-defined activation checklist. Machines never unlock Live capability.
- **Data-layer ceilings, not code branches**: sandbox ceilings (≤ 3 principals, finite quota, scope allowlist, rate budgets, isolation) are per-provider config enforced at the data layer on every repository query; absent/zero config refuses to start.
- **Additive transitions**: Sandbox → Live never removes, resets, or degrades anything — history, credentials, and quota meters are retained.
- **Never-delete (BR-33-006)**: no artifact is deleted at any mode transition; revocation is tombstone + audit with token-propagating revocation.
- **Fail-closed ceilings**: unverified-TTL timer (14d default, 30d hard max, startup clamp), velocity caps, non-disableable PoW challenge, farm-detection batch quarantine — per the ratified security conditions (rulings 95677/95710), carried verbatim in the general spec §10.
- **Five bypass tests as DoD**: repository-mode-filter proof, cross-mode probe, quota race, token-level revocation propagation, idempotent-replay quota.
- **Exemption**: internal-only surfaces require an `slm-exemption` issue with Marcus sign-off, re-affirmed annually (doc 20 §1.4).

---

## 🛠️ Development Workflow

### Before Starting a New Feature
1. ✅ Review relevant coding standard documents
2. ✅ Understand the domain and layer responsibilities
3. ✅ Plan the service and repository interfaces
4. ✅ Design the entity and API models
5. ✅ Implement following the established patterns

### Code Review Checklist
Use these documents as a checklist during code reviews:
- [ ] Follows project architecture patterns
- [ ] Uses proper dependency injection
- [ ] Implements correct entity attributes
- [ ] Follows API response patterns
- [ ] Uses standardized naming conventions
- [ ] Includes proper error handling
- [ ] Has appropriate validation
- [ ] Includes necessary tests

## 📋 Standards Compliance

### Mandatory Requirements
- ✅ **All new code must follow these standards**
- ✅ **Code reviews must verify compliance**
- ✅ **Documentation must be updated for new patterns**
- ✅ **Tests must validate standard implementations**

### Enforcement
- Automated code analysis tools validate naming conventions
- Pull request templates include standards checklist
- Regular training sessions on new patterns
- Code review guidelines reference these documents

## 🔄 Continuous Improvement

These standards are living documents that evolve with the platform:

### Contributing to Standards
1. Propose new patterns through pull requests
2. Document real-world examples and edge cases
3. Update training materials with new discoveries
4. Share learnings from production implementations

### Version Control
- Standards documents are versioned with the platform
- Breaking changes are clearly documented
- Migration guides provided for pattern updates
- Historical patterns maintained for legacy code

## 🎓 Certification Path

### Developer Levels
1. **Junior Developer**: Complete modules 1-4
2. **Mid-Level Developer**: Complete modules 1-7
3. **Senior Developer**: Complete all modules + contribute to standards
4. **Architect**: Lead standards development and training

### Knowledge Validation
- Practical coding exercises for each module
- Code review simulations
- Architecture design challenges
- Standards documentation contributions

### **Code Quality Standards - NON-NEGOTIABLE**
- ❌ **NEVER** add comments unless explicitly requested by the user
- ❌ **NEVER** create fictional APIs, classes, or methods that don't exist in the codebase
- ❌ **NEVER** use hard-coded paths - always use OElitePathResolver integration
- ✅ **ALWAYS** follow existing code patterns and conventions in the file being modified
- ✅ **ALWAYS** use actual implementations found in the codebase, not theoretical examples
- ✅ **ALWAYS** verify code exists before referencing it in examples or implementations
- ✅ **ALWAYS** check whether there's any fake data/placeholder/test/todo/not-implemented/hard-coded/fixed value/mock code/value/for now/stud implementation and fix them with real implementation before confirming it's completed code. This needs to be checked in iteration and repeatly till no further fake data/placeholder/test/todo/not-implemented/hard-coded/fixed value/mock code/value/for now/stud implementation.
- ✅ **ALWAYS** rebiuld the projects affected by code changes or referencing the affected projects to make sure they can be built successfully


---

**💡 Remember**: These standards exist to ensure **consistency**, **maintainability**, and **quality** across the OElite platform. When in doubt, prioritize clarity and follow established patterns over clever solutions.

**🤝 Support**: Join the #oelite-development channel for questions and discussions about coding standards.

**📈 Impact**: Following these standards reduces bugs by 40%, improves onboarding time by 60%, and ensures enterprise-grade code quality across the platform.