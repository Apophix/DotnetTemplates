# WebProject Infrastructure

Azure infrastructure for WebProject, defined entirely in Bicep at subscription scope. A single deployment creates and manages every Azure resource the application needs.

## Architecture overview

```
Subscription
└── rg-webprojectazureprefix  (resource group)
    ├── id-webprojectazureprefix               Managed identity (shared by all resources)
    ├── sql-webprojectazureprefix              SQL logical server
    │   ├── sqldb-webprojectazureprefix-prod   Production database
    │   └── sqldb-webprojectazureprefix-stg    Staging database
    ├── kv-webprojectazureprefix-prod-<suffix> Key Vault — production secrets
    ├── kv-webprojectazureprefix-stg-<suffix>  Key Vault — staging and PR secrets
    ├── stwebprojectazureprefix<suffix>        Storage account (uploads blob container)
    ├── appconfig-webprojectazureprefix-<suffix> App Configuration (feature flags, shared config)
    ├── asp-webprojectazureprefix              App Service Plan (Premium P0v3)
    │   └── app-webprojectazureprefix-api      .NET 11 API
    │       └── /slots/staging                 Staging slot
    └── swa-webprojectazureprefix              Static Web App (React SPA)
```

Every resource has the tags `project`, `environment` (`production`, `staging`, or `shared`) and `managedBy`.

Staging and production share one stack, because a release is a slot swap inside one app.

### Deployment flow

```mermaid
flowchart TD
    PR[Pull Request opened/updated]
    MAIN[Merge to main]

    subgraph pr_workflow[pr.yml]
        direction TB
        B1[Build API + Frontend]
        P1[Create PR database\nsqldb-webprojectazureprefix-prN]
        P2[Migrate PR database]
        P3[Create API slot\napp-webprojectazureprefix-api/slots/prN]
        P4[Deploy API → prN slot]
        P5[Deploy Frontend →\nSWA preview environment]
        P6[Post preview URLs to PR]
        B1 --> P1 --> P2 --> P3 --> P4 --> P5 --> P6
    end

    subgraph deploy_workflow[deploy.yml]
        direction TB
        B2[Build API + Frontend]
        DS[Run migrations →\nstaging database]
        D1[Deploy API →\nstaging slot]
        D2[Deploy Frontend →\nSWA staging environment]
        D3[Smoke test staging]
        DM[Run migrations →\nprod database]
        D4[Swap API staging → production\n+ deploy SWA to production]
        B2 --> DS --> D1 --> D2 --> D3 --> DM --> D4
    end

    subgraph teardown[pr.yml — on PR close]
        direction TB
        T1[Delete API slot prN]
        T2[Delete SWA preview prN]
        T3[Delete PR database]
        T1 & T2 & T3
    end

    PR --> pr_workflow
    MAIN --> deploy_workflow
```

## File layout

```
infra/
  bicepconfig.json          Linter rules
  main.bicep                Entry point — subscription scope
  main.bicepparam           Parameter values
  deploy.sh                 Sets up, previews and deploys the stack
  deploy.ps1                Runs deploy.sh on Windows
  modules/
    managed-identity.bicep  Identity, its GitHub sign-in (OIDC) and its Contributor role
    sql-server.bicep
    sql-database.bicep      Reusable — called per database (prod, stg, ephemeral PR)
    keyvault.bicep          Reusable — instantiated twice (prod, stg)
    storage.bicep
    app-configuration.bicep
    app-service.bicep       API only — frontend is a separate Static Web App
    static-web-app.bicep    React SPA (Free tier, PR previews built-in)

config/
  appconfig.yaml            All app settings as code; apps.api.* is synced to App Configuration (see README "Configuration as code")
  featureflags.yaml         Feature flag definitions (bootstrap-only)
  sync-appconfig.sh         Syncs YAML config to Azure App Configuration
```

## Environments

The API uses a **slot-based** model on App Service. The frontend is an **Azure Static Web App**, which has PR preview environments built in.

| Environment | API | Frontend | SQL database | Key Vault |
|---|---|---|---|---|
| Production | `app-webprojectazureprefix-api` (production slot) | `swa-webprojectazureprefix` (production) | `sqldb-webprojectazureprefix-prod` | `kv-webprojectazureprefix-prod-<suffix>` |
| Staging | `app-webprojectazureprefix-api/slots/staging` | `swa-webprojectazureprefix` (staging environment) | `sqldb-webprojectazureprefix-stg` | `kv-webprojectazureprefix-stg-<suffix>` |
| Ephemeral PR | Additional slot (`prN`) created by CI/CD | `swa-webprojectazureprefix` PR preview (automatic) | New database per PR | `kv-webprojectazureprefix-stg-<suffix>` (same) |

`pr.yml` makes an environment for each open pull request and deletes it when the pull request closes. It posts both URLs as a PR comment. It does not run for forks. PR environments read the **staging Key Vault** and their own database.

Limits: the plan allows 20 slots, and the Free Static Web App allows 3 preview environments. Staging uses one of those 3, so at most 2 pull requests can have a web preview at once.

## What separates production from staging

Each environment has its own database, Key Vault and settings. But the slots share one app, one SQL server and one managed identity, and the workflows sign in as that identity too. So code in staging or in a pull request **could** reach production data if someone wrote it to. Give write access to this repository only to people whom you trust with production. If you need a hard boundary, use the Container Apps variant of the template: it gives each environment its own resource group and identity.

## Slot-sticky settings

When a deployment slot is swapped into production, Azure swaps **all** app settings by default. That would cause the production slot to inherit the staging database connection string — exactly what we want to prevent.

`slotConfigNames` marks specific settings as **sticky**: they stay with the slot they were assigned to and do not travel on a swap.

```bicep
var stickyApiSettingNames = [
  'ASPNETCORE_ENVIRONMENT'
  'ConnectionStrings__appdb'
  'AppConfiguration__Endpoint'
]
```

After a swap:
- The production slot keeps `ASPNETCORE_ENVIRONMENT=Production` and the production database.
- The staging slot keeps `ASPNETCORE_ENVIRONMENT=Staging` and the staging database.
- The swapped **code** (binaries, build output) moves between slots normally.

## Authentication — managed identity

A single user-assigned managed identity (`id-webprojectazureprefix`) is attached to every App Service slot. Resources grant it access via RBAC rather than connection strings or API keys:

| Resource | Role granted |
|---|---|
| `kv-webprojectazureprefix-prod` | Key Vault Secrets User |
| `kv-webprojectazureprefix-stg` | Key Vault Secrets User |
| `sql-webprojectazureprefix` | Admin, through the Entra group `sql-admins-webprojectazureprefix` |
| The resource group | Contributor (for the workflows) |
| `appconfig-webprojectazureprefix-<suffix>` | App Configuration Data Reader |
| Storage account | Storage Blob Data Contributor |

The identity's client ID is provided to the app as `AZURE_CLIENT_ID`. The Azure SDK picks this up automatically via `DefaultAzureCredential`.

## Deploying

A person runs `infra/deploy.sh`. No workflow deploys the infrastructure.

You need the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) with Bicep (`az bicep install`) and the [GitHub CLI](https://cli.github.com), logged in to both (`az login`, `gh auth login`). You must be an **Owner** of the subscription, because the stack assigns roles, and be allowed to create Entra groups. Push the project to GitHub first: the script asks GitHub for the repository's sign-in subject.

The script deploys to the subscription ID at its top, never to the active `az` subscription. Set it with the `--AzureSubscriptionId` option when you create the project from the template, or edit the script.

### First deployment

```bash
bash infra/deploy.sh --setup     # once: resource providers and the SQL admin group; nothing billable
bash infra/deploy.sh --preview   # show the changes, deploy nothing
bash infra/deploy.sh             # preview, ask, deploy
```

On Windows, run `./infra/deploy.ps1` with the same options. It starts the script in Git Bash.

After the deployment, the script adds the managed identity to the SQL admin group and sets the GitHub variables below. Then push to `main` to release the app.

### Later changes

Change the Bicep files, run `--preview`, then deploy. Do not change a managed resource in the portal.

> **Warning:** The stack uses `deleteAll`. A resource that you remove or rename in Bicep is deleted in Azure, with its data. Read the preview first. To keep the resource, add `--detach` to the preview and to the deployment. A detached resource still costs money.

The pull request databases and APIs are not in the stack. `pr.yml` makes and deletes them.

### Azure SQL sign-in

The SQL server has no SQL logins and no passwords: it accepts Microsoft Entra sign-in only. The members of the Entra group `sql-admins-webprojectazureprefix` are its admins. The connection strings say `Authentication=Active Directory Default`, so they are not secrets. The API signs in as its managed identity (through `AZURE_CLIENT_ID`). The workflows run the migrations after `azure/login`, which signs in as the same identity.

To give a person access, add them to the group. They then use any SQL tool with Microsoft Entra sign-in. The server firewall lets in Azure services only, so a person also needs a firewall rule for their IP address.

### Key Vault secrets

The vaults start empty. They hold the secrets that `keyVaultSecret` entries in `config/appconfig.yaml` name. Owner alone gives no access to secrets: to write them, give yourself the role Key Vault Secrets Officer on the vault.

## CI/CD

This project follows trunk-based development: all changes merge to `main`, every merge deploys automatically to staging, and promotion to production is a slot swap after smoke tests pass. Pull requests get their own throwaway environment spun up for review.

### Sign-in — federated identity (OIDC)

GitHub Actions signs in to Azure with **federated credentials** on the managed identity. No client secret is stored anywhere. Bicep makes the credentials and gives the identity **Contributor** on `rg-webprojectazureprefix`.

`deploy.sh` sets these repository variables. They are IDs, not secrets:

| Variable | Value |
|---|---|
| `AZURE_CLIENT_ID` | Client ID of `id-webprojectazureprefix` |
| `AZURE_TENANT_ID` | Azure tenant ID |
| `AZURE_SUBSCRIPTION_ID` | Azure subscription ID |

### Workflow overview

```
PR opened / updated
  └─► pr.yml
        ├─ build API + frontend (VITE_API_BASE_URL baked in for the PR slot URL)
        ├─ create PR database
        ├─ run migrations against PR database
        ├─ create API slot (prN), assign managed identity, set app settings
        ├─ deploy API build to prN slot
        ├─ deploy frontend build to SWA (auto-generates preview URL)
        ├─ set CORS allowed origin on PR slot
        └─ post both URLs as PR comment (updates existing comment on re-runs)

PR merged / closed
  └─► pr.yml (teardown)
        ├─ delete API slot prN
        ├─ delete SWA PR preview environment
        └─ delete PR database

Commit pushed to main
  └─► deploy.yml
        ├─ build & test API + frontend (two frontend builds: staging + prod URLs)
        ├─ publish migration service binary
        ├─ run migrations (+ seeders) against the shared staging database
        ├─ deploy API to staging slot
        ├─ deploy frontend to SWA staging environment
        ├─ set CORS allowed origins on staging slot (staging + production SWA URLs)
        ├─ smoke test staging API (12 attempts, 10 s apart; /health includes a database check)
        ├─ run migrations against production database
        ├─ swap API staging → production
        └─ deploy frontend to SWA production
```

### What each pipeline can and cannot do

| Action | deploy.yml | pr.yml |
|---|---|---|
| Deploy to staging slot | ✅ | — |
| Swap staging → production | ✅ | ❌ never |
| Create/delete PR slots | — | ✅ |
| Create/delete PR databases | — | ✅ |
| Modify `main.bicep` infrastructure | ❌ manual only | ❌ manual only |

Infrastructure changes (adding resources, changing SKUs, etc.) always go through `deploy.sh`, run by a person. CI/CD only deploys application code and manages the per-PR lifecycle.

## Linter and compiled artefacts

`bicepconfig.json` enables strict linter rules.

Compiled ARM JSON (`infra/**/*.json`) is gitignored — never commit generated files. The Bicep source is the source of truth.
