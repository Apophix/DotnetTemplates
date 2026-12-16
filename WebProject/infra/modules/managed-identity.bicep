@description('Name of the user-assigned managed identity.')
param name string

@description('Azure region.')
param location string

@description('Resource tags.')
param tags object

@description('GitHub Actions OIDC subjects that may sign in as this identity: credential name and subject.')
param githubSubjects { name: string, subject: string }[]

// Built-in role: Contributor
var contributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b24988ac-6180-42a0-ab88-20f7382dd24c')

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: name
  location: location
  tags: tags
}

// GitHub Actions signs in with OIDC, so CI stores no password.
@batchSize(1) // Azure refuses parallel writes of federated credentials on one identity.
resource githubCredentials 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = [
  for item in githubSubjects: {
    parent: identity
    name: item.name
    properties: {
      issuer: 'https://token.actions.githubusercontent.com'
      subject: item.subject
      audiences: ['api://AzureADTokenExchange']
    }
  }
]

// The workflows release the app, and make and delete the pull request environments. This resource group only.
resource contributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, identity.id, contributorRoleId)
  properties: {
    roleDefinitionId: contributorRoleId
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

output principalId string = identity.properties.principalId
output clientId string = identity.properties.clientId
output resourceId string = identity.id
