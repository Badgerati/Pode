[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Get-PodeTaskProcess' {
        It 'Returns matching processes when unfiltered and when filtered by Name, Id, and State' {
            $processes = [hashtable]::Synchronized(@{
                    '1' = @{ ID = '1'; Task = 'Alpha'; State = 'Running' }
                    '2' = @{ ID = '2'; Task = 'Beta'; State = 'Completed' }
                })

            $PodeContext = @{
                Tasks = @{
                    Processes = $processes
                }
            }

            @(Get-PodeTaskProcess).Count | Should -Be 2
            @(Get-PodeTaskProcess -Name 'Alpha').ID | Should -Be @('1')
            @(Get-PodeTaskProcess -Id '2').Task | Should -Be @('Beta')
            @(Get-PodeTaskProcess -State 'Running').ID | Should -Be @('1')
        }

        It 'Does not throw Collection was modified under concurrent additions and removals' {
            $processes = [hashtable]::Synchronized(@{})
            $ctrl = [hashtable]::Synchronized(@{ Stop = $false })

            $PodeContext = @{
                Tasks = @{
                    Processes = $processes
                }
            }

            $ps = [powershell]::Create()
            $null = $ps.AddScript({
                    param($h, $c)
                    $i = 0
                    while (!$c.Stop) {
                        $h["k$i"] = @{ ID = "k$i"; Task = 'Refresh-Source'; State = 'Running' }
                        if ($i -ge 100) {
                            $null = $h.Remove("k$($i - 100)")
                        }
                        $i++
                        if (($i % 50) -eq 0) { $null = [System.Threading.Thread]::Yield() }
                    }
                }).AddArgument($processes).AddArgument($ctrl)
            $handle = $ps.BeginInvoke()

            try {
                while ($processes.Count -lt 50) { [System.Threading.Thread]::Sleep(5) }

                $errors = 0
                for ($j = 0; $j -lt 500; $j++) {
                    try {
                        $null = Get-PodeTaskProcess -Name 'Refresh-Source' -State 'Running', 'Pending'
                        $null = Get-PodeTaskProcess
                    }
                    catch {
                        $errors++
                    }
                }
                $errors | Should -Be 0
            }
            finally {
                $ctrl.Stop = $true
                $null = $handle.AsyncWaitHandle.WaitOne(5000)
                $ps.Dispose()
            }
        }
    }
}
