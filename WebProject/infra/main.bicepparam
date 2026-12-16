using './main.bicep'

param location = 'centralus'
param staticWebAppLocation = 'centralus'

// The cheapest Linux plan with deployment slots. It allows 20 slots, so many pull requests can be open at once.
// S1 cost more in Central US in December 2026, and allows 5. Scale up to P1v3 when the app needs more.
param appServicePlanSku = { name: 'P0v3', tier: 'PremiumV3', capacity: 1 }

// deploy.sh sets these. They are names and IDs, not secrets.
param sqlAdminGroupName = readEnvironmentVariable('SQL_ADMIN_GROUP_NAME')
param sqlAdminGroupObjectId = readEnvironmentVariable('SQL_ADMIN_GROUP_ID')
param githubSubjectPrefix = readEnvironmentVariable('GITHUB_SUBJECT_PREFIX')
