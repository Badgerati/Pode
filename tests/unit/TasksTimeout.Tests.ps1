[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    BeforeAll {
        function script:New-TestConcurrentDict {
            param([hashtable]$Initial = @{})

            $dict = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
            foreach ($key in $Initial.Keys) {
                $null = $dict.TryAdd($key, $Initial[$key])
            }

            return $dict
        }
    }

    Describe 'Set-PodeTaskProcessOutcome' {
        BeforeEach {
            $PodeContext = @{
                Tasks = @{
                    Items = New-TestConcurrentDict @{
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

            $ok1 = Set-PodeTaskProcessOutcome -Process $proc -State Completed -Time $t1 -PassThru
            $ok1 | Should -BeTrue
            $proc.State | Should -Be 'Completed'
            $proc.CompletedTime | Should -Be $t1
            $proc.ExpireTime | Should -BeNullOrEmpty

            $err = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('late timeout'), 'PodeTaskTimedOut', 'OperationTimeout', 'p1')
            $ok2 = Set-PodeTaskProcessOutcome -Process $proc -State Failed -Exception $err -Time $t1.AddSeconds(5) -PassThru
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
            $ok1 = Set-PodeTaskProcessOutcome -Process $proc -State Failed -Exception $err -Time $t1 -PassThru
            $ok1 | Should -BeTrue
            $proc.State | Should -Be 'Failed'
            $proc.Exception.Exception | Should -BeOfType ([System.TimeoutException])
            $proc.ExpireTime | Should -BeNullOrEmpty
            $proc.Retry.From | Should -Be $t1.AddMinutes(2)
            (Test-PodeTaskFailed -Process $proc) | Should -BeTrue
            (Test-PodeTaskCompleted -Process $proc) | Should -BeTrue

            $ok2 = Set-PodeTaskProcessOutcome -Process $proc -State Completed -Time $t1.AddSeconds(3) -PassThru
            $ok2 | Should -BeFalse
            $proc.State | Should -Be 'Failed'
            $proc.CompletedTime | Should -Be $t1
        }

        It 'Emits no pipeline output unless -PassThru is supplied' {
            $t1 = [datetime]::UtcNow
            $proc = @{
                ID            = 'p3'
                Task          = 'demo'
                State         = 'Running'
                CompletedTime = $null
                ExpireTime    = $t1.AddSeconds(10)
                Exception     = $null
                Retry         = @{ Count = 0; From = $null }
            }

            $out1 = @(Set-PodeTaskProcessOutcome -Process $proc -State Completed -Time $t1)
            $out1.Count | Should -Be 0
            $proc.State | Should -Be 'Completed'

            $out2 = @(Set-PodeTaskProcessOutcome -Process $proc -State Failed -Time $t1.AddSeconds(1))
            $out2.Count | Should -Be 0
            $proc.State | Should -Be 'Completed'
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
                ID               = 'q1'
                Task             = 'quick'
                State            = 'Completed'
                CompletedTime    = $now.AddSeconds(-20)
                ExpireTime       = $now.AddSeconds(-10)
                Exception        = $null
                Timeout          = @{ Value = 10; From = 'Start' }
                Retry            = @{ Count = 0; From = $null }
                Runspace         = @{ Handler = @{ IsCompleted = $true } }
                Restarting       = $false
                RemoveRequested  = $false
                RestartRequested = $false
            }
            $slow = @{
                ID               = 's1'
                Task             = 'slow'
                State            = 'Running'
                CompletedTime    = $null
                ExpireTime       = $now.AddSeconds(-5)
                Exception        = $null
                Timeout          = @{ Value = 10; From = 'Start' }
                Retry            = @{ Count = 0; From = $null }
                Runspace         = @{ Handler = @{ IsCompleted = $false } }
                Restarting       = $false
                RemoveRequested  = $false
                RestartRequested = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Enabled   = $true
                    Items     = New-TestConcurrentDict @{
                        quick = @{ Name = 'quick'; Retention = @{ Completed = 5; Failed = 5 }; Retry = @{ Max = 0; Delay = 0; AutoRetry = $false } }
                        slow  = @{ Name = 'slow'; Retention = @{ Completed = 5; Failed = 5 }; Retry = @{ Max = 0; Delay = 0; AutoRetry = $false } }
                    }
                    Processes = New-TestConcurrentDict @{ q1 = $quick; s1 = $slow }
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
            Should -Invoke Close-PodeTaskInternal -Times 1 -Exactly -ParameterFilter { ($Process.ID -eq 's1') -and $Keep }
            Should -Invoke Write-PodeErrorLog -Times 1 -Exactly
        }

        It 'Does not allow a stale Close-PodeTaskInternal -Keep call to stop or dispose a manually restarted pipeline' {
            $oldPipeline = [powershell]::Create()
            $null = $oldPipeline.AddScript({ 'old' })
            $oldHandler = $oldPipeline.BeginInvoke()
            $null = $oldHandler.AsyncWaitHandle.WaitOne(5000)

            $newPipeline = [powershell]::Create()
            $null = $newPipeline.AddScript({ Start-Sleep -Seconds 30 })
            $newHandler = $newPipeline.BeginInvoke()

            Mock Add-PodeRunspace {
                return @{ Pipeline = $newPipeline; Handler = $newHandler }
            }

            $proc = @{
                ID               = 'r1'
                Task             = 'retryable'
                Parameters       = @{ ProcessId = 'r1'; ArgumentList = $null }
                State            = 'Failed'
                CreateTime       = [datetime]::UtcNow.AddMinutes(-2)
                StartTime        = [datetime]::UtcNow.AddMinutes(-2)
                CompletedTime    = [datetime]::UtcNow.AddMinutes(-1)
                EndedTime        = [datetime]::UtcNow.AddMinutes(-1)
                ExpireTime       = $null
                Exception        = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('timed out'), 'PodeTaskTimedOut', 'OperationTimeout', 'r1')
                Timeout          = @{ Value = 30; From = 'Start' }
                Retry            = @{ Count = 0; From = [datetime]::UtcNow.AddMinutes(-1) }
                Runspace         = @{ Pipeline = $oldPipeline; Handler = $oldHandler }
                Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = New-TestConcurrentDict @{
                        retryable = @{ Name = 'retryable'; Retry = @{ Max = 3; Delay = 1; AutoRetry = $false }; Retention = @{ Completed = 5; Failed = 5 } }
                    }
                    Processes = New-TestConcurrentDict @{ r1 = $proc }
                }
            }

            try {
                # Simulate manual restart completing before a stale housekeeper Close-PodeTaskInternal -Keep executes
                $restarted = Restart-PodeTaskInternal -ProcessId 'r1'
                $restarted.State | Should -Be 'Pending'

                (Close-PodeTaskInternal -Process $proc -Keep -PassThru) | Should -BeFalse
                $proc.StopRequested | Should -BeFalse
                $proc.PipelineDisposed | Should -BeFalse
                $newHandler.IsCompleted | Should -BeFalse

                $proc.State = 'Running'
                (Close-PodeTaskInternal -Process $proc -Keep -PassThru) | Should -BeFalse
                $proc.StopRequested | Should -BeFalse
                $proc.PipelineDisposed | Should -BeFalse
                $newHandler.IsCompleted | Should -BeFalse
            }
            finally {
                try { $newPipeline.Stop() } catch { $null = $_ }
                try { $newPipeline.Dispose() } catch { $null = $_ }
                try { $oldPipeline.Dispose() } catch { $null = $_ }
                try { $proc.Result.Dispose() } catch { $null = $_ }
            }
        }

        It 'Does not mutate StopRequested or PipelineDisposed if Runspace is swapped mid-Close-PodeRunspacePipeline' {
            $oldPipeline = [System.IO.MemoryStream]::new()
            $newPipeline = [System.IO.MemoryStream]::new()
            $script:SwapTarget = $null
            $script:SwapNewPipeline = $newPipeline
            $script:MockEndedResult = $false

            Mock Test-PodePipelineEnded {
                # Simulate a concurrent restart replacing Runspace between Lock 1 and Lock 2/3
                $script:SwapTarget.Runspace = @{ Pipeline = $script:SwapNewPipeline; Handler = $null }
                return $script:MockEndedResult
            }

            try {
                # 1) -Keep path while pipeline appears not ended (Lock 2)
                $procKeep = @{
                    ID               = 'swap-1'
                    State            = 'Failed'
                    Runspace         = @{ Pipeline = $oldPipeline; Handler = $null }
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                }
                $script:SwapTarget = $procKeep
                $script:MockEndedResult = $false

                (Close-PodeRunspacePipeline -Process $procKeep -Keep) | Should -BeFalse
                $procKeep.StopRequested | Should -BeFalse
                $procKeep.PipelineDisposed | Should -BeFalse
                $procKeep.RemoveRequested | Should -BeFalse

                # 2) Non-Keep path while pipeline appears ended (Lock 3): marks RemoveRequested instead of disposing new pipeline
                $procRemove = @{
                    ID               = 'swap-2'
                    State            = 'Failed'
                    Runspace         = @{ Pipeline = $oldPipeline; Handler = $null }
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                }
                $script:SwapTarget = $procRemove
                $script:MockEndedResult = $true

                (Close-PodeRunspacePipeline -Process $procRemove) | Should -BeFalse
                $procRemove.PipelineDisposed | Should -BeFalse
                $procRemove.RemoveRequested | Should -BeTrue
            }
            finally {
                $oldPipeline.Dispose()
                $newPipeline.Dispose()
            }
        }
    }

    Describe 'Get-PodeTaskScriptBlock outcome and timestamp guards' {
        It 'Skips task execution if already failed by a create-time timeout before running' {
            $script:RanTask = $false
            Mock Reset-PodeRunspaceName { }

            $timeoutTime = [datetime]::UtcNow.AddSeconds(-5)
            $timeoutErr = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('timed out in queue'), 'PodeTaskTimedOut', 'OperationTimeout', 'queued-1')

            $proc = @{
                ID               = 'queued-1'
                Task             = 'demo'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                StartTime        = $null
                CompletedTime    = $timeoutTime
                EndedTime        = $null
                ExpireTime       = $null
                Exception        = $timeoutErr
                Timeout          = @{ Value = 1; From = 'Create' }
                Retry            = @{ Count = 0; From = $timeoutTime }
                State            = 'Failed'
                PipelineDisposed = $false
                StopRequested    = $true
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Threading = @{ Lockables = @{ Global = [object]::new() } }
                Tasks     = @{
                    Items     = New-TestConcurrentDict @{
                        demo = @{
                            Name      = 'demo'
                            Script    = { $script:RanTask = $true }
                            Arguments = @{}
                            Retry     = @{ Max = 1; Delay = 0 }
                        }
                    }
                    Processes = New-TestConcurrentDict @{ 'queued-1' = $proc }
                }
            }

            $sb = Get-PodeTaskScriptBlock
            & $sb 'queued-1' $null

            $script:RanTask | Should -BeFalse
            $proc.State | Should -Be 'Failed'
            $proc.CompletedTime | Should -Be $timeoutTime
            $proc.EndedTime | Should -Not -BeNullOrEmpty
            $proc.Exception | Should -Be $timeoutErr
        }

        It 'Does not re-log or overwrite TimeoutException when a timed-out task throws in catch and unwinds in finally' {
            Mock Write-PodeErrorLog { }
            Mock Reset-PodeRunspaceName { }

            $timeoutTime = [datetime]::UtcNow.AddSeconds(-10)
            $timeoutErr = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('timed out'), 'PodeTaskTimedOut', 'OperationTimeout', 'timed-1')

            $proc = @{
                ID               = 'timed-1'
                Task             = 'demo'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                StartTime        = $null
                CompletedTime    = $null
                EndedTime        = $null
                ExpireTime       = [datetime]::MaxValue
                Exception        = $null
                Timeout          = @{ Value = 5; From = 'Start' }
                Retry            = @{ Count = 0; From = $null }
                State            = 'Pending'
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $simulateTimeout = {
                Set-PodeTaskProcessOutcome -Process $proc -State Failed -Exception $timeoutErr -Time $timeoutTime
            }

            $PodeContext = @{
                Threading = @{ Lockables = @{ Global = [object]::new() } }
                Tasks     = @{
                    Items     = New-TestConcurrentDict @{
                        demo = @{
                            Name      = 'demo'
                            Script    = {
                                param($OnTimeout)
                                # Simulate housekeeper timing out the process while the script is running
                                & $OnTimeout
                                throw 'secondary abort error'
                            }
                            Arguments = @{
                                OnTimeout = $simulateTimeout
                            }
                            Retry     = @{ Max = 1; Delay = 2 }
                        }
                    }
                    Processes = New-TestConcurrentDict @{ 'timed-1' = $proc }
                }
            }

            $sb = Get-PodeTaskScriptBlock
            & $sb 'timed-1' $null

            $proc.State | Should -Be 'Failed'
            $proc.Exception | Should -Be $timeoutErr
            $proc.CompletedTime | Should -Be $timeoutTime
            $proc.EndedTime | Should -Not -BeNullOrEmpty
            $proc.EndedTime | Should -BeGreaterOrEqual $timeoutTime
            Should -Invoke Write-PodeErrorLog -Times 0 -Exactly
        }
    }
}
