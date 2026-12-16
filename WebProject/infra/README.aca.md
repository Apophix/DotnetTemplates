# WebProject Infrastructure

Azure infrastructure for WebProject, defined in Bicep. Each environment is one deployment stack at subscription scope, which owns one resource group.

## Architecture overview

```
Subscription
├── stack-webprojectazureprefix-staging      → rg-webprojectazureprefix-staging
└── stack-webprojectazureprefix-production   → rg-webprojectazureprefix-production

rg-webprojectazureprefix-<environment>
├── id-webprojectazureprefix-<environment>                  Managed identity: the API runs as it, GitHub Actions signs in as it
├── sql-webprojectazureprefix-<environment>                 SQL logical server (Microsoft Entra sign-in only)
│   └── sqldb-webprojectazureprefix-<environment>           Database
├── kv-webprojectazureprefix-<stg|prod>-<suffix>            Key Vault
├── stwebprojectazureprefix<suffix>                         Storage account
├── appconfig-webprojectazureprefix-<environment>-<suffix>  App Configuration
├── crwebprojectazureprefix<environment>                    Container Registry (Basic)
├── env-webprojectazureprefix-<environment>                 Container Apps environment
│   └── app-webprojectazureprefix-api-<environment>         Container App
└── swa-webprojectazureprefix-<environment>                 Static Web App (React SPA)
```

Every resource has the tags `project`, `environment` and `managedBy`.

The environments share nothing. Each has its own identity, which has no access to the other environment. Pull requests can sign in to staging only. A release copies the tested image from the staging registry to the production registry.

Staging scales to zero. Production keeps one API replica, so users never wait for a cold start.

## Deployment flow

```mermaid
flowchart TD
    PR[Pull Request opened/updated]
    MAIN[Merge to main]

    subgraph pr_workflow[pr.yml]
        B1[Build + test]
        P1[Build & push Docker image to staging ACR]
        P2[Create PR database]
        P4[Migrate PR database]
        P5[Create/update PR Container App]
        P6[Build frontend with PR API URL]
        P7[Deploy frontend → SWA preview]
        P8[Post preview URLs to PR]
        B1 --> P1 --> P2 --> P4 --> P5 --> P6 --> P7 --> P8
    end

    subgraph deploy_workflow[deploy.yml]
        B2[Build + test]
        D0[Build & push Docker image to staging ACR]
        DS[Migrate + seed staging database]
        D1[Deploy image → staging Container App]
        D2[Deploy frontend → staging SWA]
        D3[Smoke test staging — 30 attempts]
        DM[Migrate production database]
        DC[Copy image → production ACR]
        D4[Blue-green revision traffic shift]
        D5[Deploy frontend → production SWA]
        B2 --> D0 --> DS --> D1 --> D2 --> D3 --> DM --> DC --> D4 --> D5
    end

    subgraph teardown[pr.yml — on PR close]
        T1[Delete PR AppConfig entries]
        T2[Delete PR Container App]
        T3[Delete SWA PR preview]
        T4[Delete PR database]
        T1 & T2 & T3 & T4
    end

    PR --> pr_workflow
    MAIN --> deploy_workflow
    PR -->|closed| teardown
```

## Production deployment — blue-green revision traffic shift

Unlike a slot swap, ACA uses revision traffic weights. The pipeline:
1. Pins 100% traffic to the revision that serves it now
2. Creates a new revision (new image, `--revision-suffix <sha>-<run attempt>`) at 0% traffic
3. Waits for the new revision to reach `Running` state
4. Shifts 100% traffic to the new revision
5. Verifies production `/health`
6. Deactivates old revisions

This avoids any moment where both old and new code share traffic during the shift.

## File layout

```
infra/
  bicepconfig.json            Linter rules
  main.bicep                  One environment — subscription scope
  staging.bicepparam          Parameter values for staging
  production.bicepparam       Parameter values for production
  deploy.sh                   Sets up, previews and deploys one environment
  deploy.ps1                  Runs deploy.sh on Windows
  modules/
    managed-identity.bicep    Identity, its GitHub sign-in (OIDC) and its Contributor role
    sql-server.bicep
    sql-database.bicep        Also used by pr.yml for each PR database
    keyvault.bicep
    storage.bicep
    app-configuration.bicep
    container-registry.bicep
    aca-environment.bicep     ACA Managed Environment + Log Analytics
    aca-app.bicep             Container App with ingress and health probes
    static-web-app.bicep      React SPA (Free tier, PR previews built-in)

config/
  appconfig.yaml              All app settings as code; apps.api.* is synced to App Configuration (see README "Configuration as code")
  featureflags.yaml           Feature flag definitions (bootstrap-only)
  sync-appconfig.sh           Syncs YAML config to the App Configuration store of one environment
```

## Environments

| Environment | API | Frontend | SQL database | Key Vault and App Configuration |
|---|---|---|---|---|
| Production | `app-webprojectazureprefix-api-production` | `swa-webprojectazureprefix-production` | `sqldb-webprojectazureprefix-production` | Production |
| Staging | `app-webprojectazureprefix-api-staging` | `swa-webprojectazureprefix-staging` | `sqldb-webprojectazureprefix-staging` | Staging |
| Pull request N | `app-webprojectazureprefix-api-prN` | `swa-webprojectazureprefix-staging`, preview `prN` | `sqldb-webprojectazureprefix-prN` | Staging |

`pr.yml` makes an environment for each open pull request in the staging resource group, and deletes it when the pull request closes. It does not run for forks. The Free Static Web App allows 3 preview environments, so at most 3 pull requests can have a web preview at once.

## Authentication — managed identity

Each environment has one managed identity, `id-webprojectazureprefix-<environment>`. Its roles, all in its own resource group:

| Scope | Role granted |
|---|---|
| The resource group | Contributor (for the workflows) |
| The SQL server | Admin, through the Entra group `sql-admins-webprojectazureprefix-<environment>` |
| The Key Vault | Key Vault Secrets User |
| The App Configuration store | App Configuration Data Reader |
| The Container Registry | AcrPush + AcrPull |
| The storage account | Storage Blob Data Contributor |

## Deploying

A person runs `infra/deploy.sh`. No workflow deploys the infrastructure.

You need the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) with Bicep (`az bicep install`) and the [GitHub CLI](https://cli.github.com), logged in to both (`az login`, `gh auth login`). You must be an **Owner** of the subscription, because the stack assigns roles, and be allowed to create Entra groups. Push the project to GitHub first: the script asks GitHub for the repository's sign-in subject.

The script deploys to the subscription ID at its top, never to the active `az` subscription. Set it with the `--AzureSubscriptionId` option when you create the project from the template, or edit the script. Each environment has its own line there, so production can use another subscription.

### First deployment

```bash
bash infra/deploy.sh staging --setup     # once: resource providers and the SQL admin group; nothing billable
bash infra/deploy.sh staging --preview   # show the changes, deploy nothing
bash infra/deploy.sh staging             # preview, ask, deploy

# then the same for production
```

On Windows, run `./infra/deploy.ps1` with the same options. It starts the script in Git Bash.

After the deployment, the script adds the managed identity to the SQL admin group and sets the GitHub variables below. Then push to `main` to release the app. `deploy.yml` needs both environments.

After that first release, run `deploy.sh` once more for each environment. The app starts with a placeholder image that has no health endpoints, so Bicep adds the `/health` and `/alive` probes only now.


### Later changes

Change the Bicep files, run `--preview`, then deploy. Do not change a managed resource in the portal. The script passes in the image that the API runs now, so a deployment does not reset the app.

> **Warning:** The stack uses `deleteAll`. A resource that you remove or rename in Bicep is deleted in Azure, with its data. Read the preview first. To keep the resource, add `--detach` to the preview and to the deployment. A detached resource still costs money.

The pull request databases and APIs are not in the stack. `pr.yml` makes and deletes them.

### Azure SQL sign-in

The SQL server has no SQL logins and no passwords: it accepts Microsoft Entra sign-in only. The members of the Entra group `sql-admins-webprojectazureprefix-<environment>` are its admins. The connection strings say `Authentication=Active Directory Default`, so they are not secrets. The API signs in as its managed identity (through `AZURE_CLIENT_ID`). The workflows run the migrations after `azure/login`, which signs in as the same identity.

To give a person access, add them to the group. They then use any SQL tool with Microsoft Entra sign-in. The server firewall lets in Azure services only, so a person also needs a firewall rule for their IP address.

### Key Vault secrets

The vaults start empty. They hold the secrets that `keyVaultSecret` entries in `config/appconfig.yaml` name. Owner alone gives no access to secrets: to write them, give yourself the role Key Vault Secrets Officer on the vault.

## CI/CD — GitHub Actions

### Sign-in — federated identity (OIDC)

GitHub Actions signs in to Azure with **federated credentials** on the managed identities. No client secret is stored anywhere. Bicep makes the credentials and gives each identity **Contributor** on its resource group.

`deploy.sh` sets these repository variables. They are IDs, not secrets:

| Variable | Value |
|---|---|
| `AZURE_CLIENT_ID_STAGING`, `AZURE_CLIENT_ID_PRODUCTION` | Client ID of the managed identity |
| `AZURE_TENANT_ID_STAGING`, `AZURE_TENANT_ID_PRODUCTION` | Azure tenant ID |
| `AZURE_SUBSCRIPTION_ID_STAGING`, `AZURE_SUBSCRIPTION_ID_PRODUCTION` | Azure subscription ID |
