[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

BeforeDiscovery {
    # List of directories to exclude
    $excludeDirs = @('scripts', 'views', 'static', 'public', 'assets', 'timers', 'modules',
        'Authentication', 'certs', 'logs', 'relative', 'routes', 'issues', 'auth')

    # Convert exclusion list into single regex pattern for directory matching
    $dirSeparator = [IO.Path]::DirectorySeparatorChar
    $excludeDirs = "\$($dirSeparator)($($excludeDirs -join '|'))\$($dirSeparator)"

    # get the example scripts
    $ps1Files = @(Get-ChildItem -Path './examples' -Filter *.ps1 -Recurse -File -Force |
            Where-Object {
                $_.FullName -inotmatch $excludeDirs
            }).FullName
}

BeforeAll {
    $src = './src'

    # public functions
    $sysFuncs = Get-ChildItem Function:
    $sysAliases = Get-ChildItem Alias:

    Get-ChildItem "$($src)/Public/*.ps1" | ForEach-Object { . $_ }
    $publicFuncs = Get-ChildItem Function: | Where-Object { $sysFuncs -inotcontains $_ }
    $publicAliases = Get-ChildItem Alias: | Where-Object { $sysAliases -inotcontains $_ }

    # private functions
    $sysFuncs = Get-ChildItem Function:
    $sysAliases = Get-ChildItem Alias:

    Get-ChildItem "$($src)/Private/*.ps1" | ForEach-Object { . $_ }
    $privateFuncs = Get-ChildItem Function: | Where-Object { $sysFuncs -inotcontains $_ }
    $privateAliases = Get-ChildItem Alias: | Where-Object { $sysAliases -inotcontains $_ }
}

Describe 'Exported Functions' {
    It 'Have Parameter Descriptions' {
        $psDataFile = Import-PowerShellDataFile "$src/Pode.psd1"
        $funcs = $psDataFile.FunctionsToExport
        $found = @()

        foreach ($func in $funcs) {
            $params = (Get-Help -Name $func -Detailed).parameters.parameter
            foreach ($param in $params) {
                if (!$param.Description) {
                    $found += "$($func): $($param.Name)"
                }
            }
        }

        $found | Should-BeCollection @()
    }

    It 'Are in PSD1' {
        $psDataFile = Import-PowerShellDataFile "$src/Pode.psd1"
        $funcs = $psDataFile.FunctionsToExport
        $missing = @()

        foreach ($func in $publicFuncs) {
            if ($func.Name -inotin $funcs) {
                $missing += $func.Name
            }
        }

        $missing | Should-BeCollection @()
    }
}

Describe 'Exported Aliases' {
    It 'Are in PSD1' {
        $psDataFile = Import-PowerShellDataFile "$src/Pode.psd1"
        $aliases = $psDataFile.AliasesToExport
        $missing = @()

        foreach ($alias in $publicAliases) {
            if ($alias.Name -inotin $aliases) {
                $missing += $alias.Name
            }
        }

        $missing | Should-BeCollection @()
    }
}

Describe 'All Functions' {
    It 'Have Pode Tag' {
        $found = @()

        foreach ($func in ($publicFuncs + $privateFuncs)) {
            if (($func.Noun -cnotlike 'Pode*') -and ($func.Name -cne 'Pode')) {
                $found += $func.Name
            }
        }

        $found | Should-BeCollection @()
    }

    It 'Use Approved Verbs' {
        $found = @()
        $verbs = (Get-Verb).Verb

        foreach ($func in ($publicFuncs + $privateFuncs)) {
            if (![string]::IsNullOrEmpty($func.Verb) -and ($func.Verb -cnotin $verbs)) {
                $found += $func.Name
            }
        }

        $found | Should-BeCollection @()
    }
}

Describe 'All Aliases' {
    It 'Have Pode Tag' {
        $found = @()

        foreach ($alias in ($publicAliases + $privateAliases)) {
            if ($alias.Name -cnotlike '*-Pode*') {
                $found += $alias.Name
            }
        }

        $found | Should-BeCollection @()
    }

    It 'Use Approved Verbs' {
        $found = @()
        $verbs = (Get-Verb).Verb

        foreach ($alias in ($publicAliases + $privateAliases)) {
            if (($alias.Name -split '-')[0] -cnotin $verbs) {
                $found += $alias.Name
            }
        }

        $found | Should-BeCollection @()
    }
}

Describe 'Examples Script Headers' {
    Context 'Checking file: [<_>]' -ForEach ($ps1Files) {
        BeforeAll {
            $content = Get-Content -Path $_ -Raw
        }
        It 'should have a .SYNOPSIS section' {
            $hasSynopsis = $content -match '\.SYNOPSIS\s+([^\#]*)'
            $hasSynopsis | Should-Be $true
        }

        It 'should have a .DESCRIPTION section' {
            $hasDescription = $content -match '\.DESCRIPTION\s+([^\#]*)'
            $hasDescription | Should-Be $true
        }

        It 'should have a .NOTES section with Author and License' {
            $hasNotes = $content -match '\.NOTES\s+([^\#]*?)Author:\s*Pode Team\s*License:\s*MIT License'
            $hasNotes | Should-Be $true
        }

        It 'should have a .LINK section' {
            $hasDescription = $content -match '\.LINK\s+([^\#]*)'
            $hasDescription | Should-Be $true
        }

        It 'should have a .EXAMPLE section' {
            $hasDescription = $content -match '\.EXAMPLE\s+([^\#]*)'
            $hasDescription | Should-Be $true
        }
    }
}

Describe 'Check for Duplicate Function Definitions' {
    BeforeAll {
        $src = './src'

        # Retrieve all function definitions from the module files
        $functionNames = @{}
        $duplicatedFunctionNames = @{}
        $moduleFiles = Get-ChildItem -Path $src -Recurse -Include '*.ps1', '*.psm1'

        foreach ($file in $moduleFiles) {
            $content = Get-Content -Path $file.FullName -Force
            $lineNumber = 0
            foreach ($line in $content) {
                # Increment line number for accurate tracking
                $lineNumber++
                # Match function definitions (e.g., "function MyFunction {")
                if ($line -match 'function\s+([^\s{]+)\s*{') {
                    $functionName = $Matches[1]

                    # Check if function name already exists
                    if (! $functionNames.ContainsKey($functionName)) {
                        $functionNames[$functionName] = @{
                            FunctionName = $functionName
                            FilePath     = @( )
                            LineNumber   = @( )
                        }
                    }
                    else {
                        # Add to duplicated function names if not already tracked
                        $duplicatedFunctionNames[$functionName] = $functionNames[$functionName]
                    }
                    # Update the function details
                    $functionNames[$functionName].LineNumber += $lineNumber
                    $functionNames[$functionName].FilePath += $file.FullName
                }
            }
        }

        # Additional information in case of failure
        if ($duplicatedFunctionNames.Count -gt 0) {
            Write-host 'The following functions have multiple definitions:'
            foreach ($key in $duplicatedFunctionNames.Keys) {
                Write-host "Function: $($key)"
                for ($i = 0; $i -lt $duplicatedFunctionNames[$key].LineNumber.Count ; $i++) {
                    Write-host " - File: $($duplicatedFunctionNames[$key].FilePath[$i]), Line: $($duplicatedFunctionNames[$key].LineNumber[$i])"
                }
            }
        }
    }

    It 'should not have duplicate function definitions' {
        # Assert no duplicate function definitions
        $duplicatedFunctionNames.Count | Should-Be 0
    }
}

Describe 'Test Assertions' {
    It 'Use Pester 6 Should-* assertions, not the legacy Should syntax' {
        $found = @()

        foreach ($file in (Get-ChildItem -Path './tests' -Filter '*.ps1' -Recurse -File -Force)) {
            # parse rather than text-match, so comments and strings mentioning the legacy syntax are ignored
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $legacy = $ast.FindAll({
                    param($node)
                    ($node -is [System.Management.Automation.Language.CommandAst]) -and
                    ($node.GetCommandName() -imatch '^(Pester\\)?Should$')
                }, $true)

            foreach ($cmd in $legacy) {
                $found += "$($file.FullName):$($cmd.Extent.StartLineNumber): $($cmd.Extent.Text)"
            }
        }

        $found | Should-BeCollection @()
    }
}