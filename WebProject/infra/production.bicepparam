using './main.bicep'

param environment = 'production'
param location = 'centralus'
param staticWebAppLocation = 'centralus'

// deploy.sh sets these. They are names and IDs, not secrets.
param sqlAdminGroupName = readEnvironmentVariable('SQL_ADMIN_GROUP_NAME')
param sqlAdminGroupObjectId = readEnvironmentVariable('SQL_ADMIN_GROUP_ID')
param githubSubjectPrefix = readEnvironmentVariable('GITHUB_SUBJECT_PREFIX')
param containerImage = readEnvironmentVariable('CONTAINER_IMAGE')
