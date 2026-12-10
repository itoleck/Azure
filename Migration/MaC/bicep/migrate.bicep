targetScope = 'subscription'

@description('Azure Migrate project name. Use 3-24 letters, numbers, or hyphens.')
@minLength(3)
@maxLength(24)
param name string

@description('Resource group to create or use for the Azure Migrate project.')
@minLength(1)
@maxLength(90)
param resourceGroupName string

@description('Azure region for the resource group, Azure Migrate project, Recovery Services vault, and storage account.')
@minLength(1)
param location string

@description('Recovery Services vault name. Defaults to rsv-<name>. Use 2-50 letters, numbers, or hyphens, starting with a letter.')
@minLength(2)
@maxLength(50)
param vaultName string = 'rsv-${name}'

@description('Optional storage account name for migration artifacts (3-24 lowercase letters or numbers). Leave empty to generate a unique name.')
@maxLength(24)
param storageAccountName string = ''

@description('Public enables public network access on the project, vault, and storage account. Private disables it and creates private endpoints and DNS resources.')
@allowed([
  'Public'
  'Private'
])
param connectivity string = 'Public'

@description('Existing subnet resource ID. Required for Private connectivity. The subnet must have available private IP addresses.')
param privateEndpointSubnetId string = ''

resource projectResourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
}

module project 'migrate-project.bicep' = {
  name: '${name}-project'
  scope: projectResourceGroup
  params: {
    name: name
    location: location
    vaultName: vaultName
    storageAccountName: storageAccountName
    connectivity: connectivity
    privateEndpointSubnetId: privateEndpointSubnetId
  }
}

output migrateProjectId string = project.outputs.migrateProjectId
output recoveryServicesVaultId string = project.outputs.recoveryServicesVaultId
output storageAccountId string = project.outputs.storageAccountId
output privateEndpointId string = project.outputs.privateEndpointId
output vaultPrivateEndpointId string = project.outputs.vaultPrivateEndpointId
output storagePrivateEndpointId string = project.outputs.storagePrivateEndpointId