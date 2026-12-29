[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Import-PodeModulesInternal Quiet Mode' {
        BeforeAll {
            $script:TmpModDir = Join-Path ([System.IO.Path]::GetTempPath()) "pode-quiet-test-$([guid]::NewGuid().ToString('N'))"
            $null = New-Item -ItemType Directory -Path $script:TmpModDir -Force

            $script:NoisyPath = Join-Path $script:TmpModDir 'PodeTestNoisy.psm1'
            Set-Content -Path $script:NoisyPath -Value @'
Write-Information 'Noisy info line' -InformationAction Continue
Write-Warning 'Noisy warning line'
function Get-PodeTestNoisy { 'ok' }
'@

            $script:BrokenPath = Join-Path $script:TmpModDir 'PodeTestBroken.psm1'
            Set-Content -Path $script:BrokenPath -Value @'
throw 'Broken module failed to load'
'@
        }

        AfterAll {
            Remove-Module -Name 'PodeTestNoisy', 'PodeTestBroken' -Force -ErrorAction Ignore
            Remove-Item -Path $script:TmpModDir -Recurse -Force -ErrorAction Ignore
        }

        AfterEach {
            Remove-Module -Name 'PodeTestNoisy', 'PodeTestBroken' -Force -ErrorAction Ignore
        }

        It 'Defaults Quiet to false in Initialize-PodeAutoImportConfiguration and Read-PodeAutoImportConfiguration' {
            (Initialize-PodeAutoImportConfiguration).Modules.Quiet | Should-BeFalse
            (Read-PodeAutoImportConfiguration -Configuration @{ AutoImport = @{ Modules = @{ Quiet = $true } } }).Modules.Quiet | Should-BeTrue
        }

        It 'Suppresses Information and Warning output when AutoImport.Modules.Quiet is true' {
            $PodeContext = @{
                Server = @{
                    Modules    = [ordered]@{ PodeTestNoisy = $script:NoisyPath }
                    AutoImport = @{ Modules = @{ Quiet = $true; QuietList = @() } }
                }
            }

            $streams = @(Import-PodeModulesInternal 3>&1 6>&1)
            $streams.Count | Should-Be 0
            (Get-Command Get-PodeTestNoisy -ErrorAction Ignore) | Should-NotBeNull
        }

        It 'Suppresses output for a module listed in QuietList (per-module -Quiet)' {
            $PodeContext = @{
                Server = @{
                    Modules    = [ordered]@{ PodeTestNoisy = $script:NoisyPath }
                    AutoImport = @{ Modules = @{ Quiet = $false; QuietList = @('PodeTestNoisy') } }
                }
            }

            $streams = @(Import-PodeModulesInternal 3>&1 6>&1)
            $streams.Count | Should-Be 0
        }

        It 'Emits Information and Warning output when Quiet is false' {
            $PodeContext = @{
                Server = @{
                    Modules    = [ordered]@{ PodeTestNoisy = $script:NoisyPath }
                    AutoImport = @{ Modules = @{ Quiet = $false; QuietList = @() } }
                }
            }

            $streams = @(Import-PodeModulesInternal 3>&1 6>&1)
            ($streams | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should-BeGreaterThan 0
            ($streams | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should-BeGreaterThan 0
        }

        It 'Still throws terminating import errors when Quiet is true' {
            $PodeContext = @{
                Server = @{
                    Modules    = [ordered]@{ PodeTestBroken = $script:BrokenPath }
                    AutoImport = @{ Modules = @{ Quiet = $true; QuietList = @() } }
                }
            }

            { Import-PodeModulesInternal } | Should-Throw -ExceptionMessage '*Broken module failed to load*'
        }

        It 'Handles multi-module PassThru arrays and pre-Start-PodeServer Import-PodeModule -Quiet' {
            Mock Import-Module {
                return @(
                    [pscustomobject]@{ Name = 'ModAlpha' },
                    [pscustomobject]@{ Name = 'ModBeta' }
                )
            }

            # Inside Start-PodeServer ($PodeContext present)
            $PodeContext = @{
                Server = @{
                    Root       = $script:TmpModDir
                    AutoImport = @{ Modules = @{ Quiet = $false; QuietList = @() } }
                }
            }

            Import-PodeModule -Path $script:NoisyPath -Quiet
            $PodeContext.Server.AutoImport.Modules.QuietList | Should-ContainCollection 'ModAlpha'
            $PodeContext.Server.AutoImport.Modules.QuietList | Should-ContainCollection 'ModBeta'
            $PodeContext.Server.AutoImport.Modules.QuietList | Should-NotContainCollection 'ModAlpha ModBeta'

            # Before Start-PodeServer ($PodeContext is $null)
            $script:PendingQuietModules = @()
            $PodeContext = $null
            Import-PodeModule -Path $script:NoisyPath -Quiet
            $script:PendingQuietModules | Should-ContainCollection 'ModAlpha'
            $script:PendingQuietModules | Should-ContainCollection 'ModBeta'
            $script:PendingQuietModules = @()
        }
    }
}
