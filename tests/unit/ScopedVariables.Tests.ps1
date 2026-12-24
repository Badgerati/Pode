[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Get-PodeScopedVariableUsingVariable' {
        It 'Ignores $using: variables that belong to ForEach-Object -Parallel' {
            $scriptBlock = {
                $test = 'value'
                1..2 | ForEach-Object -Parallel { $using:test }
                1..2 | % -Par { $using:test['a'] } -ThrottleLimit 2
            }

            @(Get-PodeScopedVariableUsingVariable -ScriptBlock $scriptBlock).Count | Should -Be 0
        }

        It 'Still returns $using: variables outside ForEach-Object -Parallel' {
            $scriptBlock = {
                $using:outer
                1..2 | ForEach-Object -Process { $using:process }
                1..2 | ForEach-Object -Parallel { $using:inner }
            }

            $result = @(Get-PodeScopedVariableUsingVariable -ScriptBlock $scriptBlock)
            $result.SubExpression.VariablePath.UserPath | Should -Be @('outer', 'process')
        }
    }

    Describe 'Convert-PodeScopedVariableInbuiltUsing' {
        It 'Leaves a script that declares its variable and uses it in ForEach-Object -Parallel unchanged' {
            $scriptBlock = {
                $local = 'value'
                1 | ForEach-Object -Parallel { $using:local }
            }

            $converted, $usingVars = Convert-PodeScopedVariableInbuiltUsing -ScriptBlock $scriptBlock -PSSession $ExecutionContext.SessionState

            $usingVars | Should -BeNullOrEmpty
            & $converted | Should -Be 'value'
        }
    }
}
