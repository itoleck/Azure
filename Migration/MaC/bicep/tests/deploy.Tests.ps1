#Requires -Modules Az.Accounts, Az.Resources, Pester

Describe 'Azure Migrate deployment' {
    # Avoid Azure's dynamic Bicep parameter discovery when mocking the alias target.
    function New-AzDeployment {
        [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The static signature is used by Pester mocks.')]
        [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'This test stub never changes Azure resources.')]
        [CmdletBinding()]
        param(
            [string] $Name,
            [string] $TemplateFile,
            [string] $Location,
            [hashtable] $TemplateParameterObject
        )

        throw 'Azure deployments must be mocked in these tests.'
    }

    BeforeEach {
        $script:deployScript = Join-Path $PSScriptRoot '..\deploy.ps1'
        $script:parameters = @{
            Name = 'migrate-test'
            ResourceGroupName = 'migrate-test-rg'
            Location = 'centralus'
        }
        $script:subnetId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/migrate-vnet/subnets/private-endpoints'

        Mock New-AzDeployment {
            [pscustomobject]@{
                DeploymentName = $Name
                TemplateFile = $TemplateFile
                Location = $Location
                Parameters = $TemplateParameterObject
                Outputs = @{
                    migrateProjectId = @{
                        Value = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/$($TemplateParameterObject.resourceGroupName)/providers/Microsoft.Migrate/migrateProjects/$($TemplateParameterObject.name)"
                    }
                }
            }
        }

        Mock Invoke-AzRestMethod {
            [pscustomobject]@{
                StatusCode = 200
                Content = '{"isRegistered":true}'
            }
        }
    }

    It 'passes the project settings, defaults to public connectivity, and registers ServerMigration_Replication' {
        $result = & $script:deployScript @script:parameters

        $result.DeploymentName | Should Be 'migrate-test-deployment'
        $result.Location | Should Be 'centralus'
        $result.Parameters.name | Should Be 'migrate-test'
        $result.Parameters.resourceGroupName | Should Be 'migrate-test-rg'
        $result.Parameters.location | Should Be 'centralus'
        $result.Parameters.vaultName | Should Be 'rsv-migrate-test'
        $result.Parameters.storageAccountName | Should Be ''
        $result.Parameters.connectivity | Should Be 'Public'
        $result.Parameters.privateEndpointSubnetId | Should Be ''
        Assert-MockCalled New-AzDeployment -Times 1 -Exactly -Scope It
        Assert-MockCalled Invoke-AzRestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Method -eq 'POST' -and
            $Path -eq '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/migrate-test-rg/providers/Microsoft.Migrate/migrateProjects/migrate-test/registerTool?api-version=2020-05-01' -and
            $Payload -eq '{"tool":"ServerMigration_Replication"}'
        }
    }

    It 'falls back to current Azure context subscription when migrateProjectId output is absent' {
        Mock New-AzDeployment {
            [pscustomobject]@{
                DeploymentName = $Name
                TemplateFile = $TemplateFile
                Location = $Location
                Parameters = $TemplateParameterObject
            }
        }
        Mock Get-AzContext {
            [pscustomobject]@{
                Subscription = [pscustomobject]@{
                    Id = '11111111-1111-1111-1111-111111111111'
                }
            }
        }

        $null = & $script:deployScript @script:parameters

        Assert-MockCalled Invoke-AzRestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Method -eq 'POST' -and
            $Path -eq '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/migrate-test-rg/providers/Microsoft.Migrate/migrateProjects/migrate-test/registerTool?api-version=2020-05-01' -and
            $Payload -eq '{"tool":"ServerMigration_Replication"}'
        }
    }

    It 'throws when registerTool returns a non-success status code' {
        Mock Invoke-AzRestMethod {
            [pscustomobject]@{
                StatusCode = 400
                Content = '{"error":{"code":"BadRequest","message":"Invalid tool"}}'
            }
        }

        { & $script:deployScript @script:parameters } | Should Throw 'Failed to register ServerMigration_Replication tool'
    }

    It 'throws when registerTool returns isRegistered=false' {
        Mock Invoke-AzRestMethod {
            [pscustomobject]@{
                StatusCode = 200
                Content = '{"isRegistered":false}'
            }
        }

        { & $script:deployScript @script:parameters } | Should Throw 'isRegistered=false'
    }

    It 'reports registerTool confirmation and verbose diagnostics without polluting deployment output' {
        $infoMessages = @()
        $verboseMessages = @()

        $result = & $script:deployScript @script:parameters -Verbose -InformationVariable infoMessages 4>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.VerboseRecord]) {
                $verboseMessages += $_.Message
            }
            else {
                $_
            }
        }

        $result.DeploymentName | Should Be 'migrate-test-deployment'
        (($infoMessages | ForEach-Object { $_.MessageData }) -join "`n") | Should Match "Registered 'ServerMigration_Replication' tool on Azure Migrate project 'migrate-test' \(HTTP 200, isRegistered=True\)"
        ($verboseMessages -join "`n") | Should Match 'POST /subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/migrate-test-rg/providers/Microsoft\.Migrate/migrateProjects/migrate-test/registerTool\?api-version=2020-05-01'
        ($verboseMessages -join "`n") | Should Match 'registerTool \(ServerMigration_Replication\) response status: HTTP 200'
    }

    It 'passes custom Recovery Services vault and storage account names when specified' {
        $result = & $script:deployScript @script:parameters -VaultName 'custom-migrate-rsv' -StorageAccountName 'custommigsa01'

        $result.Parameters.vaultName | Should Be 'custom-migrate-rsv'
        $result.Parameters.storageAccountName | Should Be 'custommigsa01'
        Assert-MockCalled New-AzDeployment -Times 1 -Exactly -Scope It
    }

    It 'rejects vault names outside the Recovery Services vault naming constraints' {
        foreach ($invalidVaultName in @('a', '1vault', '-vault', ('a' * 51), 'invalid_vault')) {
            { & $script:deployScript @script:parameters -VaultName $invalidVaultName -ErrorAction Stop } | Should Throw
        }
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'rejects storage account names outside the storage account naming constraints' {
        foreach ($invalidStorageName in @('ab', ('a' * 25), 'invalid-sa', 'UPPERCASE')) {
            { & $script:deployScript @script:parameters -StorageAccountName $invalidStorageName -ErrorAction Stop } | Should Throw
        }
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'passes the subnet and normalizes private connectivity casing' {
        $result = & $script:deployScript @script:parameters -Connectivity private -PrivateEndpointSubnetId $script:subnetId

        $result.Parameters.connectivity | Should Be 'Private'
        $result.Parameters.privateEndpointSubnetId | Should Be $script:subnetId
    }

    It 'resolves the template independently of the working directory' {
        Push-Location $TestDrive
        try {
            $result = & $script:deployScript @script:parameters
            $expectedPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\migrate.bicep'))
            $result.TemplateFile | Should Be $expectedPath
            Test-Path -LiteralPath $result.TemplateFile | Should Be $true
        }
        finally {
            Pop-Location
        }
    }

    It 'rejects private connectivity without a subnet before deployment' {
        { & $script:deployScript @script:parameters -Connectivity Private } |
            Should Throw 'PrivateEndpointSubnetId is required'
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'rejects a subnet for public connectivity before deployment' {
        { & $script:deployScript @script:parameters -PrivateEndpointSubnetId $script:subnetId } |
            Should Throw 'PrivateEndpointSubnetId can only be specified'
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'rejects invalid connectivity values' {
        { & $script:deployScript @script:parameters -Connectivity Invalid -ErrorAction Stop } | Should Throw
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'rejects malformed subnet IDs' {
        { & $script:deployScript @script:parameters -Connectivity Private -PrivateEndpointSubnetId 'not-a-subnet' -ErrorAction Stop } |
            Should Throw
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'rejects project names outside the resource naming constraints' {
        foreach ($invalidName in @('ab', ('a' * 25), 'invalid_name')) {
            $script:parameters.Name = $invalidName
            { & $script:deployScript @script:parameters -ErrorAction Stop } | Should Throw
        }
        Assert-MockCalled New-AzDeployment -Times 0 -Exactly -Scope It
    }

    It 'propagates deployment failures' {
        Mock New-AzDeployment { throw 'Deployment failed' }

        { & $script:deployScript @script:parameters } | Should Throw 'Deployment failed'
        Assert-MockCalled Invoke-AzRestMethod -Times 0 -Exactly -Scope It
    }
}
