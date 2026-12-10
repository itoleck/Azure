@description('Azure Migrate project name.')
@minLength(3)
@maxLength(24)
param name string

@description('Azure region for the Azure Migrate project, Recovery Services vault, and storage account.')
param location string

@description('Recovery Services vault name. Use 2-50 letters, numbers, or hyphens, starting with a letter.')
@minLength(2)
@maxLength(50)
param vaultName string = 'rsv-${name}'

@description('Optional storage account name for migration artifacts (3-24 lowercase letters or numbers). Leave empty to generate a unique name.')
@maxLength(24)
param storageAccountName string = ''

@allowed([
  'Public'
  'Private'
])
param connectivity string

@description('Existing subnet resource ID, required for Private connectivity.')
param privateEndpointSubnetId string

var subnetIdParts = split(privateEndpointSubnetId, '/')
var projectTags = {
  'Migrate Project': name
}
var effectiveStorageAccountName = empty(storageAccountName)
  ? toLower('${take(replace(name, '-', ''), 10)}mig${take(uniqueString(resourceGroup().id, name), 11)}')
  : toLower(storageAccountName)

// Built-in role definition IDs matching portal-provisioned Azure Migrate + Recovery Services Vault permissions.
var azureMigrateServiceReaderRoleId = 'ba480ccd-6499-4709-b581-8f38bb215c63'
var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var storageAccountContributorRoleId = '17d1049b-9a84-46fb-8f53-869881c3d3ab'
var storageFileDataSmbShareContributorRoleId = '0c867c2a-1d8c-454a-a3db-ab2ea1bdc8bb'

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-05-01' existing = if (connectivity == 'Private') {
  scope: resourceGroup(subnetIdParts[2], subnetIdParts[4])
  name: subnetIdParts[8]
}

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: effectiveStorageAccountName
  location: location
  tags: projectTags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowCrossTenantReplication: false
    allowSharedKeyAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: connectivity == 'Private' ? 'Disabled' : 'Enabled'
    networkAcls: {
      defaultAction: connectivity == 'Private' ? 'Deny' : 'Allow'
      bypass: 'AzureServices'
    }
  }
}

resource migrateProject 'Microsoft.Migrate/migrateProjects@2020-05-01' = {
  name: name
  location: location
  // Supported at runtime by the Azure Migrate RP even though omitted from the 2020-05-01 Bicep type schema.
  #disable-next-line BCP187
  tags: projectTags
  #disable-next-line BCP187
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    publicNetworkAccess: connectivity == 'Private' ? 'Disabled' : 'Enabled'
    utilityStorageAccountId: storageAccount.id
  }
}

resource recoveryServicesVault 'Microsoft.RecoveryServices/vaults@2025-02-01' = {
  name: vaultName
  location: location
  tags: projectTags
  identity: {
    type: 'SystemAssigned'
  }
  sku: {
    name: 'RS0'
    tier: 'Standard'
  }
  properties: {
    publicNetworkAccess: connectivity == 'Private' ? 'Disabled' : 'Enabled'
  }
}

// RBAC assignments for the Migrate project and Recovery Services vault managed identities.
resource migrateProjectServiceReaderRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, migrateProject.id, azureMigrateServiceReaderRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', azureMigrateServiceReaderRoleId)
    #disable-next-line BCP187
    principalId: migrateProject.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource migrateProjectStorageBlobContributorRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storageAccount
  name: guid(storageAccount.id, migrateProject.id, storageBlobDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    #disable-next-line BCP187
    principalId: migrateProject.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource vaultStorageBlobContributorRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storageAccount
  name: guid(storageAccount.id, recoveryServicesVault.id, storageBlobDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: recoveryServicesVault.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource vaultStorageAccountContributorRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storageAccount
  name: guid(storageAccount.id, recoveryServicesVault.id, storageAccountContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageAccountContributorRoleId)
    principalId: recoveryServicesVault.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource vaultStorageFileSmbContributorRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storageAccount
  name: guid(storageAccount.id, recoveryServicesVault.id, storageFileDataSmbShareContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageFileDataSmbShareContributorRoleId)
    principalId: recoveryServicesVault.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Solutions are serialized with dependsOn because Microsoft.Migrate/migrateProjects
// updates parent metadata with optimistic concurrency on each child solution write.
resource assessmentSolution 'Microsoft.Migrate/migrateProjects/solutions@2018-09-01-preview' = {
  parent: migrateProject
  name: 'Servers-Assessment-ServerAssessment'
  properties: {
    goal: 'Servers'
    purpose: 'Assessment'
    tool: 'ServerAssessment'
    status: 'Active'
    cleanupState: 'None'
  }
}

resource discoverySolution 'Microsoft.Migrate/migrateProjects/solutions@2018-09-01-preview' = {
  parent: migrateProject
  name: 'Servers-Discovery-ServerDiscovery'
  properties: {
    goal: 'Servers'
    purpose: 'Discovery'
    tool: 'ServerDiscovery'
    status: 'Inactive'
    cleanupState: 'None'
  }
  dependsOn: [
    assessmentSolution
  ]
}

resource serverMigrationSolution 'Microsoft.Migrate/migrateProjects/solutions@2018-09-01-preview' = {
  parent: migrateProject
  name: 'Servers-Migration-ServerMigration'
  properties: {
    goal: 'Servers'
    purpose: 'Migration'
    tool: 'ServerMigration'
    status: 'Active'
    cleanupState: 'None'
  }
  dependsOn: [
    discoverySolution
  ]
}

resource dataReplicationSolution 'Microsoft.Migrate/migrateProjects/solutions@2018-09-01-preview' = {
  parent: migrateProject
  name: 'Servers-Migration-ServerMigration_DataReplication'
  properties: {
    goal: 'Servers'
    purpose: 'Migration'
    tool: 'ServerMigration_DataReplication'
    status: 'Inactive'
    cleanupState: 'None'
  }
  dependsOn: [
    serverMigrationSolution
  ]
}

resource replicationSolution 'Microsoft.Migrate/migrateProjects/solutions@2018-09-01-preview' = {
  parent: migrateProject
  name: 'Servers-Migration-ServerMigration_Replication'
  properties: {
    goal: 'Servers'
    purpose: 'Migration'
    tool: 'ServerMigration_Replication'
    status: 'Inactive'
    cleanupState: 'None'
    details: {
      extendedDetails: {
        asrVaultId: recoveryServicesVault.id
      }
    }
  }
  dependsOn: [
    dataReplicationSolution
  ]
}

resource replicationVaultSetting 'Microsoft.RecoveryServices/vaults/replicationVaultSettings@2025-02-01' = {
  parent: recoveryServicesVault
  name: 'default'
  properties: {
    migrationSolutionId: replicationSolution.id
  }
}

module privateConnectivity 'migrate-private-endpoint.bicep' = if (connectivity == 'Private') {
  name: '${name}-network'
  params: {
    projectName: migrateProject.name
    projectId: migrateProject.id
    vaultName: recoveryServicesVault.name
    vaultId: recoveryServicesVault.id
    storageAccountName: storageAccount.name
    storageAccountId: storageAccount.id
    subnetId: privateEndpointSubnetId
    location: connectivity == 'Private' ? virtualNetwork!.location : location
    virtualNetworkId: connectivity == 'Private' ? virtualNetwork!.id : ''
  }
  dependsOn: [
    replicationVaultSetting
  ]
}

output migrateProjectId string = migrateProject.id
output recoveryServicesVaultId string = recoveryServicesVault.id
output storageAccountId string = storageAccount.id
@description('Private endpoint resource ID for the Azure Migrate project, or an empty string for Public connectivity.')
output privateEndpointId string = privateConnectivity.?outputs.privateEndpointId ?? ''
@description('Private endpoint resource ID for the Recovery Services vault, or an empty string for Public connectivity.')
output vaultPrivateEndpointId string = privateConnectivity.?outputs.vaultPrivateEndpointId ?? ''
@description('Private endpoint resource ID for the storage account, or an empty string for Public connectivity.')
output storagePrivateEndpointId string = privateConnectivity.?outputs.storagePrivateEndpointId ?? ''
