# Task Pack: Backend Implementation

## Who Loads This
Daniel (primary), Marcus (architecture review reference)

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
- `coding-standards/1_dotNet_coding_standards/` — files 02, 03, 04, 05, 06, 09, 12, 13, 14, 21 (IAM integration & break-glass)
- Target repo `.ai/standards/*.md` (deviation-only — most repos do NOT have `.ai/`; skip unless the repo is listed in `AGENTS.md` STANDARDS AUTHORITY §2)

## Implementation Flow (6-Step)
1. **UI Ops / API contract** — understand the operation needed
2. **API/Controller** — versioned route, `[TransformedResponse]`, clean DTO
3. **Entity** — `BaseEntity` + `[DbCollection("snake_case")]` + denormalized fields
4. **Service** — `IOEliteService` marker, auto-discovered, all business logic here
5. **Repository** — `DataRepository<T>` / `PlatformDbRepository`, data access only
6. **Config** — `BaseAppConfig` with correct `OeAppType` + `DbCentreFullClassName`

## Backend Patterns (from OElite Framework)
- **Entity**: `[DbCollection]` + `BaseEntity` + `[DenormalizedField]`
- **Repository**: inherit `PlatformDbRepository`/`DataRepository<T>`; constructor injection of DbCentre + `IAppConfig`
- **Service**: implement the right `I*Service` marker; rely on auto-discovery
- **Controller**: `[ApiController]`, versioned routes, `[TransformedResponse(typeof(T))]`, return DTOs
- **Startup**: `await OeApp.RunWebAppAsync<TAppConfig>(args, …)`
- **Data ops**: `IRestme` providers; background work via `DataSyncJob`/runners
- **Naming**: snake_case DB, PascalCase C#; `DbObjectId`; `EntityStatus`; `Region` for tenancy

## Testing Requirements
- **Unit tests**: Every service method with business logic — cover happy path, null/empty, invalid, boundary, error
- **Integration tests**: Every repository method + every controller action using `WebApplicationFactory<T>` against REAL Docker containers
- **Mark**: `[Trait("Category", "Integration")]` + `[Category("SkipCI")]`
- **Coverage**: ≥70% line coverage for all new code
- **Pre-commit gate**: `cd infrastructure/oelite-stack && ./oelite-stack.sh up && ./oelite-stack.sh health` → `dotnet test --filter "Category=Integration"` → ALL pass locally
- **No mocked persistence**: never mock `IRestme`, `DataRepository<T>`, `MongoDbCentre`, or any persistence-layer component

## Infrastructure Requirements
- **Use the shared local infrastructure** (`infrastructure/oelite-stack/`) — no per-repo compose files needed. See `1_dotNet_coding_standards/16-SHARED-LOCAL-INFRASTRUCTURE.md` for connection strings and setup.
- Port conflict check: `docker ps` + `lsof -i :<port>` before bringing up stack
- Remap ports in compose — NEVER kill existing containers
- Confirm all required containers healthy before tests

## Security Requirements (load security.md if auth/CRUD)
- Tenant isolation: `Region` + `IOwnedEntity` on every query
- Auth: JWT via origin-auth TokenService (RS256, Redis blacklist)
- Crypto: Argon2id (passwords), AES-GCM (field encryption), RSA 2048/4096 (keys)
- IAM integration (doc 21): Origin Auth sole authority for normal identities; no IAM switch (doc 19 §8.5); every fresh deployment provisions dual-identity super-admin — Origin Auth super-admin (primary, usable immediately) + internal local super-admin via `IBootstrapProvider` (fallback, retained); Mode A sealed credential or Mode B generated once with hash-only storage and one-time delivery; no default, fail-closed, rotated on first use; break-glass fallback activated by the detected Origin Auth failure (critical IAM degradation reported with green probes; no operator mode switch)
- Maya MUST review any auth/security/crypto change

## Performance Requirements (load performance.md if queries/denormalization)
- No N+1 — use denormalized fields for read paths
- Indexes via `[DbCollection]` options
- Cache strategy: grace-period + background refresh

## Code Review Gates (Grace + Felix Standards)
- No stub implementations (`NotImplementedException`, empty bodies, `// TODO`)
- No simplified implementations (happy-path-only)
- No temporary quick-fixes ("hack", "workaround", "temporary", "for now")
- No mock/fake data in production code
- Naming: snake_case DB, PascalCase C#

## Handoff Target
- Grace (code review) → Maya (if auth/CRUD) → Victor (if perf/data) [can be parallel] → Olivia (testing) → Ethan (deploy) → Isabella (docs + biz validation)

## Peer-Integration References
When implementing peer integration, profile configuration, or credential handling, load:
- `1_dotNet_coding_standards/17-LOCAL-DEV-PEER-INTEGRATION.md` — profile/registry mechanics, Keychain static path
- `1_dotNet_coding_standards/18-DYNAMIC-PEER-CREDENTIALS.md` — normative dynamic credential (token minting) spec
- `1_dotNet_coding_standards/CONFIGURATION-VALIDATION.md` — fail-fast profile-resolution validation spec + acceptance tests
- `1_dotNet_coding_standards/SECURITY-PATTERNS.md` — credential storage and minting security patterns

## Verification Checklist
- [ ] `dotnet build <project> --configuration Release` → 0 errors
- [ ] `./oelite-stack.sh health` → all services healthy
- [ ] `dotnet test --filter "Category=Integration"` → ALL pass
- [ ] `dotnet test --collect:"XPlat Code Coverage"` → ≥70% new code
- [ ] Service starts, health endpoint 200
- [ ] Zero mock/TODO/placeholder/hard-coded data
- [ ] No `as any`, `@ts-ignore`, `@ts-expect-error`
- [ ] Worktree created with correct role identity
- [ ] Next owner identified and triggered
