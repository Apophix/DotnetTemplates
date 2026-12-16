# WebProject Solution Template

A full-stack solution template built for rapid development with a clean modular backend and a React SPA frontend.

---

## Solution Structure

```
/Common/                        Shared libraries used across all modules
  Common.Library.Api            API defaults, global exception handler, FastEndpoints helpers, OpenAPI extensions
  Common.Library.DevSeeder      Seeder interface for Development/Staging data (run by the MigrationService)
  Common.Library.Logging        Serilog configuration (console + Seq)

/Modules/{ModuleName}/          One folder per bounded context
  {Module}.Domain               Entities and domain logic
  {Module}.Application          FastEndpoints, application services
  {Module}.Infrastructure       EF Core DbContext, entity configurations, migrations
  {Module}.Public               DTOs shared with other modules (only cross-module reference allowed)
  {Module}.Tests                Unit + integration tests

/Tests/
  FitnessTests                  Architecture rule enforcement (see below)

WebProject.Api                  API entry point — thin Program.cs
WebProject.AppHost              Aspire orchestration (database, Seq, frontend, API)
WebProject.MigrationService     EF Core design-time host for running migrations
WebProject.ServiceDefaults      Aspire shared service defaults (OpenTelemetry, health checks)
WebProject.Web                  React SPA frontend
```

---

## Backend

- **.NET 11** Web API (target framework set once in `Directory.Build.props`; SDK pinned in `global.json`)
- **Aspire** orchestration with persistent containers (no re-pull on restart)
- **FastEndpoints** for endpoint definition
- **OpenAPI 3.0** with [apx.rest](https://github.com/Apophix/apx.rest) client generation
- **EF Core** with **SQL Server** (matches Azure SQL in the deployed environments)
- **Serilog** structured logging — console + Seq sink (auto-wired when Seq connection string present)
- **Global exception handler** — maps common exception types to HTTP status codes
- **Centralized package management** via `Directory.Packages.props`

### Running the API

```bash
dotnet run --project WebProject.AppHost
```

Aspire will start SQL Server and Seq as persistent Docker containers on first run (requires Docker). Subsequent runs reuse the existing containers.

Aspire runs `WebProject.MigrationService` first. The API starts after the migrations complete.

> **Seq** is skipped if port `5341` is already in use (i.e. a local Seq instance is running), or if you set `SkipSeq` to `true` in the AppHost user secrets (or the `ASPIRE_SKIP_SEQ` environment variable).

### Configuration as code

`config/appconfig.yaml` holds every non-secret setting of every app, per environment. `config/featureflags.yaml` holds the feature flags. `config/gen-config.cs` builds these files from the YAML on every build:

| App | Built files |
|---|---|
| `WebProject.Api` | `appsettings.json`, `appsettings.<Environment>.json` (with the feature flags) |
| `WebProject.MigrationService` | `appsettings.json`, `appsettings.<Environment>.json` |
| `WebProject.Web` | `.env`, `.env.<mode>` (`VITE_*` names only) |

- The .NET builds run the generator (`Directory.Build.targets`, for projects with `<GenerateConfig>true</GenerateConfig>`). The web app runs it in `predev` and `prebuild`.
- Git ignores the built files. Change the YAML, never the built files.
- Never put secrets in the YAML. Locally, use user secrets. When deployed, use environment variables or (with the Azure infrastructure) Key Vault references, which the built files leave out.
- To run the generator by hand: `dotnet run --file config/gen-config.cs`.

### Connection string

The connection string name is `appdb` everywhere:

- Locally, Aspire creates the `appdb` database and injects `ConnectionStrings__appdb`.
- In Azure, Bicep and the workflows set `ConnectionStrings__appdb`. It holds no password: the app signs in to Azure SQL with its managed identity. Each module that uses `UseSqlServer` needs the `Microsoft.Data.SqlClient.Extensions.Azure` package for this, as `Sample.Infrastructure` does.

If you change the name, change it in `AppHost.cs`, `Sample.Infrastructure/Extensions.cs` (`ConnectionStringName`), `infra/`, and `.github/workflows/`.

### Adding a Module

1. Create `{Module}.Domain`, `{Module}.Application`, `{Module}.Infrastructure`, `{Module}.Public`, `{Module}.Tests` projects under `/Modules/{Module}/`
2. Add them to `WebProject.slnx` under a `/Modules/{Module}/` folder
3. Add an `Add{Module}Infrastructure()` extension in Infrastructure and an `Add{Module}Application()` extension in Application
4. Register in `WebProject.Api/Program.cs`: `builder.Services.Add{Module}Application();`
5. Register in `WebProject.MigrationService/Program.cs`: `builder.Services.Add{Module}Infrastructure();` (otherwise its migrations do not run)

### EF Core Migrations

```bash
dotnet ef migrations add <MigrationName> \
  --project {Module}.Infrastructure \
  --startup-project WebProject.MigrationService \
  --context {Module}DbContext \
  --output-dir Persistence/Migrations
```

Design-time builds need a connection string value (EF does not connect for `migrations add`):

```bash
ConnectionStrings__appdb="Server=localhost;Database=design_time" dotnet ef migrations add ...
```

### Authentication and seeding

The template does not choose an identity provider. That is a per-app decision. Until you add one, only local development has a signed-in user.

**Local development: dev bypass.** `DevAuthMiddleware` signs every request in as a persona from `config/appconfig.yaml` (`apps.api.development`, `Authentication:DevBypass`). Send the `X-Dev-Persona: admin` header to switch persona. The middleware is registered only in the `Development` environment, and it also checks the environment itself. Do not try to enable it in staging or production.

**Staging and production: real identity provider.** Recommended setup:

1. Add a real scheme in `AddApiDefaults` (for example `AddAuthentication().AddJwtBearer(...)` for Entra External ID or any OIDC issuer). Read the authority and audience from configuration.
2. Create dedicated test accounts in the identity provider for staging (for example one user and one admin). Store their passwords in Key Vault or your password manager, never in the repo.
3. If the app keeps its own user or profile rows, seed rows for those test accounts. Key each row on the stable subject id from the token (`sub` / object id), not on the email address.
4. Production gets no test accounts.

**Seeding strategies.** Use the one that fits the data:

| Data | Where it lives | How to seed it |
|------|----------------|----------------|
| Reference data that every environment needs, Production included (lookup values, default roles) | The module's DbContext | EF Core `HasData` in the entity configuration, so it is part of a migration. For data that `HasData` cannot express, configure **both** `UseSeeding` and `UseAsyncSeeding` on the DbContext options with the same logic. The MigrationService calls `MigrateAsync`, which runs only the async one. |
| Sample data and test accounts for Development, PR, and staging environments | A class in the module's Infrastructure project that implements `IDevDataSeeder` (`Common.Library.DevSeeder`) | Register it in the module's `Add{Module}Infrastructure()`: `services.AddScoped<IDevDataSeeder, MySeeder>()`. After the migrations, `WebProject.MigrationService` runs every registered seeder in the `Development` and `Staging` environments only. It skips seeders in every other environment. |
| Environment-specific values for seeders (test account subject ids, emails) | Configuration that the **MigrationService** reads | Non-secret values: `config/appconfig.yaml`, `apps.migrate.<environment>` (for example `development`, `staging`). Secret values: read them from Key Vault in the workflow's "Run migrations" step and pass them as environment variables (for example `TestAccounts__AdminSub=...`), next to the connection string. The MigrationService does not load Azure App Configuration, so values stored only there do not reach the seeders. |

Write seeders so that they can run many times: check if a row exists before you insert it (upsert). The MigrationService runs on every local start and on every deployment.

The MigrationService reads its environment from `DOTNET_ENVIRONMENT` (it is a generic host, not a web host). Where it runs:

- Locally under Aspire: `Development`. Migrations and seeders run.
- PR environments (`pr.yml` / `pr.aca.yml`): `Staging`, against the per-PR database. Migrations and seeders run.
- Deploy workflow (`deploy.yml` / `deploy.aca.yml`), job `migrate-staging`: `Staging`, against the shared staging database, before the new code is deployed to staging. Migrations and seeders run.
- Deploy workflow, job `migrate-prod`: `Production`, after the staging smoke test passes. Migrations run, seeders do not.

`/health` includes a database check for each module (readiness), so the staging smoke test, the slot-swap check, and the Container Apps readiness probe fail when the API cannot reach its database. `/alive` (liveness) does not check the database.

---

## Architecture Rules

`FitnessTests` enforces the rule that **module projects may only reference other modules via their `.Public` project** — never `.Domain`, `.Application`, or `.Infrastructure` directly.

The test runs on every build/CI and fails with a list of violations if the rule is broken.

---

## Frontend

- **TanStack Start** in SPA mode (no SSR / server functions)
- **TanStack Router** for file-based routing
- **TanStack Query** for all data fetching
- **[apx.rest](https://github.com/Apophix/apx.rest)** auto-generated API client

### Regenerating the API client

With the API running:

```bash
cd WebProject.Web
npx apx-gen
```

---

## Testing

Module test projects (`{Module}.Tests`) combine unit and integration tests:

- **[xUnit v3](https://xunit.net/)** on Microsoft.Testing.Platform (opted in via `global.json`)
- **[Shouldly](https://github.com/shouldly/shouldly)** for fluent assertions
- **[Verify](https://github.com/VerifyTests/Verify)** for snapshot assertions
- **[Testcontainers](https://dotnet.testcontainers.org/)** for real SQL Server integration tests (requires Docker)

```bash
# Unit tests only (no Docker required)
dotnet test --project {Module}.Tests --filter-not-namespace "*.Integration" --ignore-exit-code 8

# All tests in the solution
dotnet test --solution WebProject.slnx
```

> Put integration tests (tests that need Docker) in a `*.Integration` namespace. CI runs everything else.
> `--ignore-exit-code 8` stops a filtered run from failing when a test project has only integration tests (exit code 8 means "zero tests ran").

> Verify is pinned to 32.0.1 in `Directory.Packages.props`. Verify 33+ adds a maintenance-fee build check.

---

## Installation

```bash
git clone <repo>
cd WebProject
dotnet new install .
```
