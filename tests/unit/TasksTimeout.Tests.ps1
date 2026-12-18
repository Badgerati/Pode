[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Set-PodeTaskProcessOutcome' {
        BeforeEach {
            $PodeContext = @{
                Tasks = @{
                    Items = @{
                        demo = @{
                            Name      = 'demo'
                            Retry     = @{ Delay = 2; Max = 3; AutoRetry = $true }
                            Retention = @{ Completed = 5; Failed = 5 }
                        }
                    }
                }
            }
        }

        It 'Transitions Running -> Completed, clears ExpireTime, and rejects subsequent Failed' {
            $t1 = [datetime]::UtcNow
            $proc = @{
                ID            = 'p1'
                Task          = 'demo'
                State         = 'Running'
                CompletedTime = $null
                ExpireTime    = $t1.AddSeconds(10)
                Exception     = $null
                Retry         = @{ Count = 0; From = $null }
            }

            $ok1 = Set-PodeTaskProcessOutcome -Process $proc -State Completed -Time $t1
            $ok1 | Should -BeTrue
            $proc.State | Should -Be 'Completed'
            $proc.CompletedTime | Should -Be $t1
            $proc.ExpireTime | Should -BeNullOrEmpty

            $err = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('late timeout'), 'PodeTaskTimedOut', 'OperationTimeout', 'p1')
            $ok2 = Set-PodeTaskProcessOutcome -Process $proc -State Failed -Exception $err -Time $t1.AddSeconds(5)
            $ok2 | Should -BeFalse
            $proc.State | Should -Be 'Completed'
            $proc.Exception | Should -BeNullOrEmpty
        }

        It 'Transitions Running -> Failed with TimeoutException, sets Retry.From, and rejects subsequent Completed' {
            $t1 = [datetime]::UtcNow
            $proc = @{
                ID            = 'p2'
                Task          = 'demo'
                State         = 'Running'
                CompletedTime = $null
                ExpireTime    = $t1.AddSeconds(-1)
                Exception     = $null
                Retry         = @{ Count = 0; From = $null }
            }

            $err = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('timed out'), 'PodeTaskTimedOut', 'OperationTimeout', 'p2')
            $ok1 = Set-PodeTaskProcessOutcome -Process $proc -State Failed -Exception $err -Time $t1
            $ok1 | Should -BeTrue
            $proc.State | Should -Be 'Failed'
            $proc.Exception.Exception | Should -BeOfType ([System.TimeoutException])
            $proc.ExpireTime | Should -BeNullOrEmpty
            $proc.Retry.From | Should -Be $t1.AddMinutes(2)
            (Test-PodeTaskFailed -Process $proc) | Should -BeTrue
            (Test-PodeTaskCompleted -Process $proc) | Should -BeTrue

            $ok2 = Set-PodeTaskProcessOutcome -Process $proc -State Completed -Time $t1.AddSeconds(3)
            $ok2 | Should -BeFalse
            $proc.State | Should -Be 'Failed'
            $proc.CompletedTime | Should -Be $t1
        }
    }

    Describe 'Start-PodeTaskHousekeeper timeout and retention behaviour' {
        It 'Retains completed task past ExpireTime and fails expired running task with TimeoutException' {
            $capturedTimer = $null
            Mock Add-PodeTimer {
                param($Name, $Interval, $ScriptBlock)
                $script:capturedTimer = $ScriptBlock
            }
            Mock Close-PodeTaskInternal { }
            Mock Write-PodeErrorLog { }

            $now = [datetime]::UtcNow
            $quick = @{
                ID            = 'q1'
                Task          = 'quick'
                State         = 'Completed'
                CompletedTime = $now.AddSeconds(-20)
                ExpireTime    = $now.AddSeconds(-10)
                Exception     = $null
                Timeout       = @{ Value = 10; From = 'Start' }
                Retry         = @{ Count = 0; From = $null }
                Runspace      = @{ Handler = @{ IsCompleted = $true } }
            }
            $slow = @{
                ID            = 's1'
                Task          = 'slow'
                State         = 'Running'
                CompletedTime = $null
                ExpireTime    = $now.AddSeconds(-5)
                Exception     = $null
                Timeout       = @{ Value = 10; From = 'Start' }
                Retry         = @{ Count = 0; From = $null }
                Runspace      = @{ Handler = @{ IsCompleted = $false } }
            }

            $PodeContext = @{
                Tasks = @{
                    Enabled   = $true
                    Items     = @{
                        quick = @{ Name = 'quick'; Retention = @{ Completed = 5; Failed = 5 }; Retry = @{ Max = 0; Delay = 0; AutoRetry = $false } }
                        slow  = @{ Name = 'slow'; Retention = @{ Completed = 5; Failed = 5 }; Retry = @{ Max = 0; Delay = 0; AutoRetry = $false } }
                    }
                    Processes = [hashtable]::Synchronized(@{ q1 = $quick; s1 = $slow })
                }
            }

            Start-PodeTaskHousekeeper
            & $script:capturedTimer

            # quick must stay Completed and not be closed
            $quick.State | Should -Be 'Completed'
            Should -Invoke Close-PodeTaskInternal -Times 0 -ParameterFilter { $Process.ID -eq 'q1' }

            # slow must transition to Failed with TimeoutException, logged once, and kept (not discarded)
            $slow.State | Should -Be 'Failed'
            $slow.Exception.Exception | Should -BeOfType ([System.TimeoutException])
            $slow.ExpireTime | Should -BeNullOrEmpty
            Should -Invoke Close-PodeTaskInternal -Times 1 -ParameterFilter { ($Process.ID -eq 's1') -and $Keep }
            Should -Invoke Write-PodeErrorLog -Times 1
        }

        It 'Close-PodeTaskInternal -Keep disposes pipeline only once and preserves Result until removal' {
            $ps = [powershell]::Create()
            $null = $ps.AddScript({ 'ok' })
            $h = $ps.BeginInvoke()
            $null = $h.AsyncWaitHandle.WaitOne(5000)

            $res = [System.Management.Automation.PSDataCollection[psobject]]::new()
            $res.Add('payload')

            $proc = @{
                ID               = 'keep-1'
                Task             = 'slow'
                Runspace         = @{ Pipeline = $ps; Handler = $h }
                Result           = $res
                PipelineDisposed = $false
            }
            $PodeContext = @{
                Tasks = @{
                    Processes = [hashtable]::Synchronized(@{ 'keep-1' = $proc })
                }
            }

            Close-PodeTaskInternal -Process $proc -Keep
            $proc.PipelineDisposed | Should -BeTrue
            # Result must remain readable (e.g. for Wait-PodeTask) while retained
            { $proc.Result.ReadAll() } | Should -Not -Throw

            # Second -Keep pass must not throw on already-disposed pipeline
            { Close-PodeTaskInternal -Process $proc -Keep } | Should -Not -Throw

            # Final close without -Keep removes process and disposes Result
            Close-PodeTaskInternal -Process $proc
            $PodeContext.Tasks.Processes.ContainsKey('keep-1') | Should -BeFalse
        }
    }
}
