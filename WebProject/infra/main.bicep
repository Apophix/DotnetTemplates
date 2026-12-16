targetScope = 'subscription'

@description('The Azure region to deploy resources into.')
param location string

@description('Display name of the Microsoft Entra group that administers Azure SQL. It must contain the managed identity.')
param sqlAdminGroupName string

@description('Object ID of that Microsoft Entra group.')
param sqlAdminGroupObjectId string

@description('Start of the subject in this repository\'s GitHub OIDC tokens, such as repo:owner/name.')
param githubSubjectPrefix string

@description('Azure region for the Static Web App. Must be one of the supported SWA regions (eastus2, westus2, centralus, westeurope, eastasia).')
param staticWebAppLocation string = 'eastus2'

@description('App Service Plan SKU. Must support deployment slots (Standard or Premium).')
param appServicePlanSku object

// ---------------------------------------------------------------------------
// Derived values
// ---------------------------------------------------------------------------

var prefix = 'webprojectazureprefix'
var uniqueSuffix = uniqueString(rg.id)

var tags = {
  project: 'WebProject'
  environment: 'shared' // staging and production share one plan and one app; the parts of one environment override this
  managedBy: 'bicep'
}

// ---------------------------------------------------------------------------
// Resource group
// ---------------------------------------------------------------------------

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${prefix}'
  location: location
  tags: tags
}

// ---------------------------------------------------------------------------
// Shared resources
// ---------------------------------------------------------------------------

module identity 'modules/managed-identity.bicep' = {
  name: 'identity'
  scope: rg
  params: {
    name: 'id-${prefix}'
    location: location
    tags: tags
    githubSubjects: [
      { name: 'github-main', subject: '${githubSubjectPrefix}:ref:refs/heads/main' }
      { name: 'github-prs', subject: '${githubSubjectPrefix}:pull_request' }
    ]
  }
}

module sqlServer 'modules/sql-server.bicep' = {
  name: 'sqlServer'
  scope: rg
  params: {
    name: 'sql-${prefix}'
    location: location
    tags: tags
    adminGroupName: sqlAdminGroupName
    adminGroupObjectId: sqlAdminGroupObjectId
  }
}

module sqlDbProd 'modules/sql-database.bicep' = {
  name: 'sqlDbProd'
  scope: rg
  params: {
    serverName: sqlServer.outputs.serverName
    databaseName: 'sqldb-${prefix}-prod'
    location: location
    tags: union(tags, { environment: 'production' })
  }
}

module sqlDbStg 'modules/sql-database.bicep' = {
  name: 'sqlDbStg'
  scope: rg
  params: {
    serverName: sqlServer.outputs.serverName
    databaseName: 'sqldb-${prefix}-stg'
    location: location
    tags: union(tags, { environment: 'staging' })
  }
}

// Two Key Vaults, so staging and PR environments read other secrets than production.
// Names have at most 24 characters: a 10-character prefix leaves 5 for the suffix.
module kvProd 'modules/keyvault.bicep' = {
  name: 'kvProd'
  scope: rg
  params: {
    name: 'kv-${prefix}-prod-${take(uniqueSuffix, 5)}'
    location: location
    tags: union(tags, { environment: 'production' })
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module kvStg 'modules/keyvault.bicep' = {
  name: 'kvStg'
  scope: rg
  params: {
    name: 'kv-${prefix}-stg-${take(uniqueSuffix, 5)}'
    location: location
    tags: union(tags, { environment: 'staging' })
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
    name: 'appconfig-${prefix}-${take(uniqueSuffix, 8)}'
    location: location
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module appService 'modules/app-service.bicep' = {
  name: 'appService'
  scope: rg
  params: {
    planName: 'asp-${prefix}'
    apiAppName: 'app-${prefix}-api'
    location: location
    tags: tags
    planSku: appServicePlanSku
    managedIdentityId: identity.outputs.resourceId
    managedIdentityClientId: identity.outputs.clientId
    prodSqlConnectionString: sqlDbProd.outputs.connectionString
    stagingSqlConnectionString: sqlDbStg.outputs.connectionString
    appConfigurationEndpoint: appConfiguration.outputs.endpoint
    corsAllowedOrigins: 'https://${staticWebApp.outputs.defaultHostname}'
  }
}

module staticWebApp 'modules/static-web-app.bicep' = {
  name: 'staticWebApp'
  scope: rg
  params: {
    name: 'swa-${prefix}'
    location: staticWebAppLocation
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

output resourceGroupName string = rg.name
output apiUrl string = appService.outputs.apiUrl
output webUrl string = 'https://${staticWebApp.outputs.defaultHostname}'
output staticWebAppName string = staticWebApp.outputs.name
output prodKeyVaultName string = kvProd.outputs.name
output stagingKeyVaultName string = kvStg.outputs.name
output sqlServerFqdn string = sqlServer.outputs.serverFqdn
output managedIdentityClientId string = identity.outputs.clientId
