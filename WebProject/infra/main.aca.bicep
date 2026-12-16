targetScope = 'subscription'

// One environment of WebProject: one deployment stack (stack-webprojectazureprefix-<environment>) that owns one
// resource group (rg-webprojectazureprefix-<environment>). Deploy it with infra/deploy.sh.
//
// pr.yml adds an API and a database for each open pull request to the staging resource group.

@description('The environment this deployment makes.')
@allowed(['staging', 'production'])
param environment string

@description('The Azure region to deploy resources into.')
param location string

@description('Azure region for the Static Web App. Must be one of the supported SWA regions (eastus2, westus2, centralus, westeurope, eastasia).')
param staticWebAppLocation string

@description('Display name of the Microsoft Entra group that administers Azure SQL. It must contain this environment\'s managed identity.')
param sqlAdminGroupName string

@description('Object ID of that Microsoft Entra group.')
param sqlAdminGroupObjectId string

@description('Start of the subject in this repository\'s GitHub OIDC tokens, such as repo:owner/name.')
param githubSubjectPrefix string

@description('Container image of the API. deploy.sh passes the image that runs now; a new app starts with a placeholder.')
param containerImage string

// ---------------------------------------------------------------------------
// Derived values
// ---------------------------------------------------------------------------

var prefix = 'webprojectazureprefix'
var isProduction = environment == 'production'
var uniqueSuffix = uniqueString(rg.id)

var tags = {
  project: 'WebProject'
  environment: environment
  managedBy: 'bicep'
}

// Only staging accepts pull requests: their workflow runs cannot sign in to production.
var mainSubject = { name: 'github-main', subject: '${githubSubjectPrefix}:ref:refs/heads/main' }
var prSubject = { name: 'github-prs', subject: '${githubSubjectPrefix}:pull_request' }

// ---------------------------------------------------------------------------
// Resource group
// ---------------------------------------------------------------------------

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${prefix}-${environment}'
  location: location
  tags: tags
}

// ---------------------------------------------------------------------------
// Resources
// ---------------------------------------------------------------------------

// The API runs as this identity, and the GitHub workflows sign in as it.
module identity 'modules/managed-identity.bicep' = {
  name: 'identity'
  scope: rg
  params: {
    name: 'id-${prefix}-${environment}'
    location: location
    tags: tags
    githubSubjects: isProduction ? [mainSubject] : [mainSubject, prSubject]
  }
}

module sqlServer 'modules/sql-server.bicep' = {
  name: 'sqlServer'
  scope: rg
  params: {
    name: 'sql-${prefix}-${environment}'
    location: location
    tags: tags
    adminGroupName: sqlAdminGroupName
    adminGroupObjectId: sqlAdminGroupObjectId
  }
}

module sqlDatabase 'modules/sql-database.bicep' = {
  name: 'sqlDatabase'
  scope: rg
  params: {
    serverName: sqlServer.outputs.serverName
    databaseName: 'sqldb-${prefix}-${environment}'
    location: location
    tags: tags
  }
}

module keyVault 'modules/keyvault.bicep' = {
  name: 'keyVault'
  scope: rg
  params: {
    // At most 24 characters: a 10-character prefix leaves 5 for the suffix.
    name: 'kv-${prefix}-${isProduction ? 'prod' : 'stg'}-${take(uniqueSuffix, 5)}'
    location: location
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage'
  scope: rg
  params: {
    name: 'st${prefix}${take(uniqueSuffix, 12)}'
    location: location
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module appConfiguration 'modules/app-configuration.bicep' = {
  name: 'appConfiguration'
  scope: rg
  params: {
    name: 'appconfig-${prefix}-${environment}-${take(uniqueSuffix, 8)}'
    location: location
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// One registry for each environment. deploy.yml copies the tested image from staging to production.
module acr 'modules/container-registry.bicep' = {
  name: 'containerRegistry'
  scope: rg
  params: {
    name: 'cr${prefix}${environment}'
    location: location
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module acaEnvironment 'modules/aca-environment.bicep' = {
  name: 'acaEnvironment'
  scope: rg
  params: {
    name: 'env-${prefix}-${environment}'
    location: location
    tags: tags
  }
}

module staticWebApp 'modules/static-web-app.bicep' = {
  name: 'staticWebApp'
  scope: rg
  params: {
    name: 'swa-${prefix}-${environment}'
    location: staticWebAppLocation
    tags: tags
  }
}

module api 'modules/aca-app.bicep' = {
  name: 'api'
  scope: rg
  params: {
    name: 'app-${prefix}-api-${environment}'
    location: location
    tags: tags
    environmentId: acaEnvironment.outputs.environmentId
    containerImage: containerImage
    managedIdentityId: identity.outputs.resourceId
    managedIdentityClientId: identity.outputs.clientId
    aspnetcoreEnvironment: isProduction ? 'Production' : 'Staging'
    appConfigurationEndpoint: appConfiguration.outputs.endpoint
    sqlConnectionString: sqlDatabase.outputs.connectionString
    acrLoginServer: acr.outputs.loginServer
    corsAllowedOrigins: 'https://${staticWebApp.outputs.defaultHostname}'
    // Staging scales to zero. Production keeps one replica, so users never wait for a cold start.
    minReplicas: isProduction ? 1 : 0
    // Multiple: deploy.yml starts a new production revision at 0% traffic, then shifts traffic to it.
    revisionMode: isProduction ? 'Multiple' : 'Single'
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

output resourceGroupName string = rg.name
output apiUrl string = 'https://${api.outputs.fqdn}'
output webUrl string = 'https://${staticWebApp.outputs.defaultHostname}'
output acrLoginServer string = acr.outputs.loginServer
output keyVaultName string = keyVault.outputs.name
output appConfigStoreName string = appConfiguration.outputs.name
output sqlServerFqdn string = sqlServer.outputs.serverFqdn
output managedIdentityClientId string = identity.outputs.clientId
