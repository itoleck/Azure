#Requires -Modules Az.Accounts, Az.Resources

<#
.SYNOPSIS
Creates an Azure Migrate project, connected Recovery Services vault, and migration artifacts storage account with public or private connectivity.
.DESCRIPTION
Deploys migrate.bicep at subscription scope using the current Azure PowerShell
context. Creates a storage account for migration artifacts, an Azure Migrate
project linked to that storage account, a Recovery Services vault linked via
Servers-Migration-ServerMigration_Replication and replicationVaultSettings,
RBAC role assignments for both managed identities (including Storage Blob Data
Contributor for the Recovery Services vault), registers ServerMigration_Replication
on the project, and (for Private connectivity) creates private endpoints,
private DNS zones, and virtual network links for the project, vault, and storage
account.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateNotNullOrEmpty()]
    [string] $Location,

    [Parameter(Mandatory=$true)]
    [ValidatePattern('^[a-zA-Z0-9-]{3,24}$')]
    [string] $Name,

    [Parameter(Mandatory=$true)]
    [ValidateNotNullOrEmpty()]
    [ValidateLength(1, 90)]
    [string] $ResourceGroupName,

    [ValidatePattern('^[a-zA-Z][a-zA-Z0-9-]{1,49}$')]
    [string] $VaultName,

    [ValidatePattern('(?-i)^[a-z0-9]{3,24}$')]
    [string] $StorageAccountName,

    [ValidateSet('Public', 'Private')]
    [string] $Connectivity = 'Public',

    [ValidatePattern('^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.Network/virtualNetworks/[^/]+/subnets/[^/]+$')]
    [string] $PrivateEndpointSubnetId
)

if ($Connectivity -eq 'Private' -and [string]::IsNullOrWhiteSpace($PrivateEndpointSubnetId)) {
    throw 'PrivateEndpointSubnetId is required for Private connectivity.'
}

if ($Connectivity -eq 'Public' -and -not [string]::IsNullOrWhiteSpace($PrivateEndpointSubnetId)) {
    throw 'PrivateEndpointSubnetId can only be specified with Private connectivity.'
}

$templateParameters = @{
    name = $Name
    resourceGroupName = $ResourceGroupName
    location = $Location
    vaultName = if (-not [string]::IsNullOrWhiteSpace($VaultName)) { $VaultName } else { "rsv-$Name" }
    storageAccountName = if (-not [string]::IsNullOrWhiteSpace($StorageAccountName)) { $StorageAccountName } else { '' }
    connectivity = if ($Connectivity -eq 'Private') { 'Private' } else { 'Public' }
    privateEndpointSubnetId = if ($Connectivity -eq 'Private') { $PrivateEndpointSubnetId } else { '' }
}

Write-Verbose "Deploying migrate.bicep at subscription scope in '$Location' with parameters: $($templateParameters | ConvertTo-Json -Compress)"

$deployment = New-AzSubscriptionDeployment `
    -Name "${Name}-deployment" `
    -TemplateFile (Join-Path $PSScriptRoot 'migrate.bicep') `
    -Location $Location `
    -TemplateParameterObject $templateParameters `
    -ErrorAction Stop

$migrateProjectId = if ($null -ne $deployment -and $null -ne $deployment.Outputs -and $null -ne $deployment.Outputs.migrateProjectId) {
    $deployment.Outputs.migrateProjectId.Value
}

if ([string]::IsNullOrWhiteSpace($migrateProjectId)) {
    $subscriptionId = (Get-AzContext -ErrorAction Stop).Subscription.Id
    if ([string]::IsNullOrWhiteSpace($subscriptionId)) {
        throw 'Unable to determine subscription ID from deployment outputs or current Azure context.'
    }
    $migrateProjectId = "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Migrate/migrateProjects/$Name"
}

Write-Verbose "Resolved Azure Migrate project resource ID: $migrateProjectId"

$registerPath = "${migrateProjectId}/registerTool?api-version=2020-05-01"
$toolsToRegister = @(
    'ServerMigration_Replication'
)

foreach ($tool in $toolsToRegister) {
    $registerPayload = @{ tool = $tool } | ConvertTo-Json -Compress

    Write-Verbose "Registering tool '$tool' via POST $registerPath"
    Write-Verbose "Request payload: $registerPayload"

    $registerResponse = Invoke-AzRestMethod `
        -Method POST `
        -Path $registerPath `
        -Payload $registerPayload `
        -ErrorAction Stop

    Write-Verbose "registerTool ($tool) response status: HTTP $($registerResponse.StatusCode)"
    Write-Verbose "registerTool ($tool) response content: $($registerResponse.Content)"

    if ($registerResponse.StatusCode -lt 200 -or $registerResponse.StatusCode -ge 300) {
        throw "Failed to register $tool tool on Azure Migrate project '$Name' (HTTP $($registerResponse.StatusCode)): $($registerResponse.Content)"
    }

    $registerBody = $null
    if (-not [string]::IsNullOrWhiteSpace($registerResponse.Content)) {
        try {
            $registerBody = $registerResponse.Content | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            Write-Verbose "registerTool ($tool) response content is not JSON: $($registerResponse.Content)"
        }
    }

    $isRegisteredProperty = if ($null -ne $registerBody) {
        $registerBody.PSObject.Properties['isRegistered']
    }

    if ($null -ne $isRegisteredProperty -and -not $isRegisteredProperty.Value) {
        throw "registerTool returned isRegistered=false for '$tool' on Azure Migrate project '$Name' (HTTP $($registerResponse.StatusCode)): $($registerResponse.Content)"
    }

    $isRegisteredText = if ($null -ne $isRegisteredProperty) {
        $isRegisteredProperty.Value
    } else {
        'unknown'
    }

    Write-Information "Registered '$tool' tool on Azure Migrate project '$Name' (HTTP $($registerResponse.StatusCode), isRegistered=$isRegisteredText)." -InformationAction Continue
}

$deployment