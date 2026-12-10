# Detailed Azure Site Recovery (ASR) Appliance Info

**Note:** ASR Appliance requires 16GB RAM and 8 non-HyperThreaded cores, so 16 vCores if using on Hyper-V.

ASR Appliance Processes and Services

[tutorial-migrate-physical-virtual-machines](https://docs.azure.cn/en-us/migrate/tutorial-migrate-physical-virtual-machines?view=migrate)

[Site Recovery REST API](https://learn.microsoft.com/en-us/rest/api/site-recovery/?view=rest-site-recovery-2025-08-01)

![ASR Appliance](/Migration/ASRAppliance.png)

|**Azure Service Name**|**Local Path on Appliance**|**Local Service on Appliance**|
|----------------------|---------------------------|------------------------------|
|Process Server|C:\Program Files\Microsoft Azure Site Recovery Process Server\home\svsystems\bin\ProcessServer.exe|Cxprocessserver - InMage CX Process Server|
|Replication service|C:\Program Files\Microsoft On-Premise to Azure Replication agent\RcmReplicationAgent.exe|Rcmreplicationagent - Microsoft On-Premise to Azure Replication agent|
|Recovery services agent|C:\Program Files\Microsoft Azure Recovery Services Agent\bin\CBEngine.exe|Obengine - Microsoft Azure Recovery Services Agent|
|Site Recovery provider|C:\Program Files\Microsoft Azure Site Recovery Provider\DraService.exe|Dra - Microsoft Azure Site Recovery Service|
|Re-protection server|C:\Program Files\Microsoft Azure to On-Premise Reprotect agent\RcmReprotectAgent.exe|Rcmreprotectagent - Microsoft Azure to On-Premise Reprotect agent|

## Azure Migrate project deployment

[MaC\bicep\migrate.bicep](MaC/bicep/migrate.bicep) creates a resource group, a
StorageV2 storage account for migration artifacts, an Azure Migrate project
(`utilityStorageAccountId` linked to the storage account, `SystemAssigned`
identity), a Recovery Services vault (`Microsoft.RecoveryServices/vaults`,
`RS0`/`Standard`, `SystemAssigned` identity), all five standard server
solutions (`Servers-Assessment-ServerAssessment`,
`Servers-Discovery-ServerDiscovery`, `Servers-Migration-ServerMigration`,
`Servers-Migration-ServerMigration_DataReplication`, and
`Servers-Migration-ServerMigration_Replication` pointing `asrVaultId` to the
Recovery Services vault), `replicationVaultSettings/default` pointing back to
`Servers-Migration-ServerMigration_Replication`, and RBAC assignments for both
managed identities (including `Storage Blob Data Contributor`, `Storage Account
Contributor`, and `Storage File Data SMB Share Contributor` for the Recovery
Services vault on the storage account, plus `Azure Migrate Service Reader` and
`Storage Blob Data Contributor` for the Migrate project). The vault defaults to
`rsv-<name>` (customizable via `-VaultName` / `vaultName`) and the storage
account name is generated automatically unless `-StorageAccountName` /
`storageAccountName` is provided. Run [MaC\bicep\deploy.ps1](MaC/bicep/deploy.ps1)
with Azure PowerShell (`Az.Accounts`, `Az.Resources`) and the Bicep CLI
installed and available on `PATH`; after the deployment succeeds, the script
calls `registerTool` for `ServerMigration_Replication` so the linked Recovery
Services vault appears under the Migrate project in the Azure portal. Sign in
with `Connect-AzAccount` and select the target subscription with `Set-AzContext`
before deploying.

Use an identity with Azure Migrate Owner or higher permissions and permission to
deploy at subscription scope, create the resource group, and create RBAC role
assignments. Choose a region
[supported by Azure Migrate](https://learn.microsoft.com/azure/migrate/supported-geographies).
If reusing a resource group, specify its existing location.

From the repository root, deploy a project with public connectivity:

```powershell
.\Migration\MaC\bicep\deploy.ps1 `
    -Name 'migrate-demo' `
    -ResourceGroupName 'migrate-rg' `
    -Location 'westus2' `
    -Connectivity Public
```

For private connectivity, supply an existing subnet resource ID:

```powershell
.\Migration\MaC\bicep\deploy.ps1 `
    -Name 'migrate-private' `
    -ResourceGroupName 'migrate-private-rg' `
    -Location 'westus2' `
    -Connectivity Private `
    -PrivateEndpointSubnetId '/subscriptions/<subscription-id>/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/migrate-vnet/subnets/private-endpoints'
```

Private mode disables public network access on the Azure Migrate project,
Recovery Services vault, and migration artifacts storage account, and creates
private endpoints in the virtual network's region (`Default` for the Migrate
project, `AzureSiteRecovery` for the Recovery Services vault, and `blob` for
the storage account), along with the
`privatelink.prod.migration.windowsazure.com`,
`privatelink.siterecovery.windowsazure.com`, and
`privatelink.blob.core.windows.net` private DNS zones, virtual network links,
and private DNS zone groups. The subnet must have available IP addresses (Azure
Site Recovery private endpoints allocate 5 private IPs initially, plus 2 more
when replication is enabled), and the deploying identity needs permission to
read the virtual network, join the subnet, and link the private DNS zones to
the virtual network. The network may be in a different resource group or
subscription.

The appliance needs connectivity to this network through peering, VPN, or
ExpressRoute. Configure DNS forwarding for on-premises/custom DNS as needed.
This template provisions the project, connected Recovery Services vault,
migration artifacts storage account, RBAC permissions, and their connectivity;
register the on-premises replication appliance separately through Azure
Migrate. Plan connectivity when creating the project; Azure Migrate does not
support converting an existing public project to private endpoint connectivity.

The deployment returns `migrateProjectId`, `recoveryServicesVaultId`,
`storageAccountId`, `privateEndpointId`, `vaultPrivateEndpointId`, and
`storagePrivateEndpointId`; the private endpoint outputs are empty for public
deployments.

Run the deployment script's isolated regression tests with the Windows
PowerShell 5.1 bundled Pester 3.4 runner. These tests mock Azure deployment calls
and do not provision resources:

```powershell
powershell.exe -NoProfile -Command "Import-Module Pester -RequiredVersion 3.4.0; Invoke-Pester -Script '.\Migration\MaC\bicep\tests\deploy.Tests.ps1'"
```
