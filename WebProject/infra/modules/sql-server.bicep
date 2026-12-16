@description('Name of the Azure SQL logical server.')
param name string

@description('Azure region.')
param location string

@description('Resource tags.')
param tags object

@description('Display name of the Microsoft Entra group that administers the server.')
param adminGroupName string

@description('Object ID of that Microsoft Entra group.')
param adminGroupObjectId string

resource server 'Microsoft.Sql/servers@2023-05-01-preview' = {
  name: name
  location: location
  tags: tags
  properties: {
    // Microsoft Entra only: no SQL logins or passwords. Members of the group are server admins; the apps' managed
    // identity is one of them.
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: true
      login: adminGroupName
      sid: adminGroupObjectId
      tenantId: tenant().tenantId
      principalType: 'Group'
    }
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
  }
}

// The inline block above sets up a new server. Azure does not apply its azureADOnlyAuthentication on later updates, so
// these two child resources set the admin and Entra-only sign-in on every deployment.
resource entraAdmin 'Microsoft.Sql/servers/administrators@2023-05-01-preview' = {
  parent: server
  name: 'ActiveDirectory'
  properties: {
    administratorType: 'ActiveDirectory'
    login: adminGroupName
    sid: adminGroupObjectId
    tenantId: tenant().tenantId
  }
}

resource entraOnly 'Microsoft.Sql/servers/azureADOnlyAuthentications@2023-05-01-preview' = {
  parent: server
  name: 'Default'
  properties: {
    azureADOnlyAuthentication: true
  }
  dependsOn: [entraAdmin]
}

// Allow Azure services (App Service, GitHub Actions) to connect
resource allowAzureServices 'Microsoft.Sql/servers/firewallRules@2023-05-01-preview' = {
  parent: server
  name: 'AllowAllAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
  // One server operation at a time: Azure SQL can refuse parallel ones (ConflictingServerOperation).
  dependsOn: [entraOnly]
}

output serverName string = server.name
output serverFqdn string = server.properties.fullyQualifiedDomainName
