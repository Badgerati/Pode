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

        function script:Start-BlockedPipeline {
            $started = [System.Threading.ManualResetEventSlim]::new($false)
            $gate = [System.Threading.ManualResetEventSlim]::new($false)
            $ps = [powershell]::Create()
            $null = $ps.AddScript({
                    param($StartedEvent, $ReleaseGate)
                    $StartedEvent.Set()
                    $null = $ReleaseGate.Wait(10000)
                }).AddArgument($started).AddArgument($gate)
            $handler = $ps.BeginInvoke()

            if (!$started.Wait(5000)) {
                throw 'Blocked test pipeline did not start in time'
            }

            # allow the script to enter $ReleaseGate.Wait() before BeginStop() is called
            [System.Threading.Thread]::Sleep(25)

            return @{
                Pipeline = $ps
                Handler  = $handler
                Started  = $started
                Gate     = $gate
            }
        }

        function script:Stop-BlockedPipeline {
            param([hashtable]$State)

            if ($null -eq $State) {
                return
            }

            if ($null -ne $State.Gate) {
                try { $State.Gate.Set() } catch { $null = $_ }
            }

            if ($null -ne $State.Handler) {
                try { $null = $State.Handler.AsyncWaitHandle.WaitOne(5000) } catch { $null = $_ }
            }

            if ($null -ne $State.Pipeline) {
                try { $State.Pipeline.Dispose() } catch { $null = $_ }
            }

            if ($null -ne $State.Gate) {
                try { $State.Gate.Dispose() } catch { $null = $_ }
            }

            if ($null -ne $State.Started) {
                try { $State.Started.Dispose() } catch { $null = $_ }
            }
        }
    }

    Describe 'Close-PodeTaskInternal (non-blocking)' {
        It 'Returns promptly when closing a task stuck in an uninterruptible call and defers disposal' {
            $blocked = Start-BlockedPipeline
            try {
                $result = [System.Management.Automation.PSDataCollection[psobject]]::new()
                $proc = @{
                    ID               = 'stuck-1'
                    Task             = 'wedged'
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = $result
                    State            = 'Running'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Tasks = @{
                        Processes = New-TestConcurrentDict @{ 'stuck-1' = $proc }
                    }
                }

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $released = Close-PodeTaskInternal -Process $proc -PassThru
                $sw.Stop()

                $released | Should -BeFalse
                $sw.ElapsedMilliseconds | Should -BeLessThan 800
                $proc.StopRequested | Should -BeTrue
                $proc.RemoveRequested | Should -BeTrue
                $proc.PipelineDisposed | Should -BeFalse
                $PodeContext.Tasks.Processes.ContainsKey('stuck-1') | Should -BeTrue

                # once the uninterruptible wait finishes, a second pass disposes and removes it
                $blocked.Gate.Set()
                $null = $blocked.Handler.AsyncWaitHandle.WaitOne(5000)
                $released2 = Close-PodeTaskInternal -Process $proc -PassThru
                $released2 | Should -BeTrue
                $proc.PipelineDisposed | Should -BeTrue
                $PodeContext.Tasks.Processes.ContainsKey('stuck-1') | Should -BeFalse
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Returns false when Process is null and -PassThru is supplied' {
            $res = Close-PodeTaskInternal -Process $null -PassThru
            $res | Should -BeOfType [bool]
            $res | Should -BeFalse

            (Close-PodeTaskInternal -Process $null) | Should -BeNullOrEmpty
            (Close-PodeRunspacePipeline -Process $null) | Should -BeFalse
        }

        It 'Defers Close-PodeTaskInternal while Restarting is true instead of removing process mid-restart' {
            $result = [System.Management.Automation.PSDataCollection[psobject]]::new()
            $proc = @{
                ID               = 'restarting-1'
                Task             = 'wedged'
                Runspace         = $null
                Result           = $result
                State            = 'Failed'
                PipelineDisposed = $true
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $true
                Restarting       = $true
            }

            $PodeContext = @{
                Tasks = @{
                    Processes = New-TestConcurrentDict @{ 'restarting-1' = $proc }
                }
            }

            $released = Close-PodeTaskInternal -Process $proc -PassThru
            $released | Should -BeFalse
            $proc.RemoveRequested | Should -BeTrue
            $proc.RestartRequested | Should -BeFalse
            $PodeContext.Tasks.Processes.ContainsKey('restarting-1') | Should -BeTrue

            # once Restarting clears, a subsequent close disposes Result and removes the process
            $proc.Restarting = $false
            $released2 = Close-PodeTaskInternal -Process $proc -PassThru
            $released2 | Should -BeTrue
            $PodeContext.Tasks.Processes.ContainsKey('restarting-1') | Should -BeFalse
        }

        It 'Defers Restart-PodeTaskInternal while the old pipeline is still stopping and completes restart on housekeeper pass' {
            $script:HousekeeperScript = $null
            $script:RestartRunspaceCalls = 0
            Mock Add-PodeTimer {
                param($Name, $Interval, $ScriptBlock)
                $script:HousekeeperScript = $ScriptBlock
            }
            Mock Add-PodeRunspace {
                $script:RestartRunspaceCalls++
                return @{ Pipeline = $null; Handler = [pscustomobject]@{ IsCompleted = $false } }
            }

            $blocked = Start-BlockedPipeline
            try {
                $proc = @{
                    ID               = 'stuck-r1'
                    Task             = 'wedged'
                    Parameters       = @{}
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                    Timeout          = @{ Value = -1; From = 'Create' }
                    Retry            = @{ Count = 0; From = $null }
                    State            = 'Failed'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Tasks = @{
                        Enabled   = $true
                        Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0; AutoRetry = $false }; Retention = @{ Completed = 1; Failed = 1 } } }
                        Processes = New-TestConcurrentDict @{ 'stuck-r1' = $proc }
                    }
                }

                Start-PodeTaskHousekeeper
                $script:HousekeeperScript | Should -Not -BeNullOrEmpty

                # Manual restart while old pipeline is still running defers and sets RestartRequested
                $ret = Restart-PodeTaskInternal -ProcessId 'stuck-r1'
                $ret | Should -BeNullOrEmpty
                $proc.Restarting | Should -BeFalse
                $proc.Retry.Count | Should -Be 0
                $proc.StopRequested | Should -BeTrue
                $proc.RestartRequested | Should -BeTrue
                $script:RestartRunspaceCalls | Should -Be 0

                # Housekeeper pass while old pipeline is still running keeps waiting without launching a duplicate
                & $script:HousekeeperScript
                $proc.RestartRequested | Should -BeTrue
                $script:RestartRunspaceCalls | Should -Be 0

                # Once the old pipeline ends, the next housekeeper pass completes the deferred restart even with AutoRetry = $false
                $blocked.Gate.Set()
                $null = $blocked.Handler.AsyncWaitHandle.WaitOne(5000)
                & $script:HousekeeperScript
                $script:RestartRunspaceCalls | Should -Be 1
                $proc.RestartRequested | Should -BeFalse
                $proc.State | Should -Be 'Pending'
                $proc.Retry.Count | Should -Be 1
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Cancels a pending RestartRequested when Close-PodeTaskInternal removes the process' {
            $script:HousekeeperScript = $null
            $script:RestartRunspaceCalls = 0
            Mock Add-PodeTimer {
                param($Name, $Interval, $ScriptBlock)
                $script:HousekeeperScript = $ScriptBlock
            }
            Mock Add-PodeRunspace {
                $script:RestartRunspaceCalls++
                return @{ Pipeline = $null; Handler = [pscustomobject]@{ IsCompleted = $false } }
            }

            $blocked = Start-BlockedPipeline
            try {
                $proc = @{
                    ID               = 'stuck-cancel-1'
                    Task             = 'wedged'
                    Parameters       = @{}
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                    Timeout          = @{ Value = -1; From = 'Create' }
                    Retry            = @{ Count = 0; From = $null }
                    State            = 'Failed'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Tasks = @{
                        Enabled   = $true
                        Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0; AutoRetry = $false }; Retention = @{ Completed = 1; Failed = 1 } } }
                        Processes = New-TestConcurrentDict @{ 'stuck-cancel-1' = $proc }
                    }
                }

                Start-PodeTaskHousekeeper

                $null = Restart-PodeTaskInternal -ProcessId 'stuck-cancel-1'
                $proc.RestartRequested | Should -BeTrue

                # Close-PodeTaskInternal without -Keep supersedes the pending restart
                $released = Close-PodeTaskInternal -Process $proc -PassThru
                $released | Should -BeFalse
                $proc.RemoveRequested | Should -BeTrue
                $proc.RestartRequested | Should -BeFalse

                # Once the old pipeline ends, housekeeper removes the process instead of restarting it
                $blocked.Gate.Set()
                $null = $blocked.Handler.AsyncWaitHandle.WaitOne(5000)
                & $script:HousekeeperScript
                $script:RestartRunspaceCalls | Should -Be 0
                $PodeContext.Tasks.Processes.ContainsKey('stuck-cancel-1') | Should -BeFalse
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Waits for old pipeline and returns restarted result when Restart-PodeTaskProcess -Wait defers' {
            $blocked = Start-BlockedPipeline
            $releaser = $null
            try {
                Mock Add-PodeRunspace {
                    param($OutputStream)
                    $ps2 = [powershell]::Create()
                    $null = $ps2.AddScript({ 'restarted-ok' })
                    $h2 = $ps2.BeginInvoke($OutputStream, $OutputStream)
                    return @{ Pipeline = $ps2; Handler = $h2 }
                }

                $proc = @{
                    ID               = 'wait-defer-1'
                    Task             = 'wedged'
                    Parameters       = @{}
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                    Timeout          = @{ Value = -1; From = 'Create' }
                    Retry            = @{ Count = 0; From = $null }
                    State            = 'Failed'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Tasks = @{
                        Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0; AutoRetry = $false } } }
                        Processes = New-TestConcurrentDict @{ 'wait-defer-1' = $proc }
                    }
                }

                # Wait until Restart-PodeTaskInternal actually defers (RestartRequested = $true), then release the old pipeline
                $releaser = [powershell]::Create()
                $null = $releaser.AddScript({
                        param($TargetProcess, $ReleaseGate)
                        $deadline = [datetime]::UtcNow.AddSeconds(5)
                        while (!$TargetProcess.RestartRequested -and ([datetime]::UtcNow -lt $deadline)) {
                            [System.Threading.Thread]::Sleep(10)
                        }
                        $observed = [bool]$TargetProcess.RestartRequested
                        $ReleaseGate.Set()
                        return $observed
                    }).AddArgument($proc).AddArgument($blocked.Gate)
                $releaseHandle = $releaser.BeginInvoke()

                $res = Restart-PodeTaskProcess -Process $proc -Wait -Timeout 5
                $observedDeferral = $releaser.EndInvoke($releaseHandle)

                @($observedDeferral)[-1] | Should -BeTrue
                $res | Should -Be 'restarted-ok'
                $proc.Retry.Count | Should -Be 1
                $proc.RestartRequested | Should -BeFalse
                $PodeContext.Tasks.Processes.ContainsKey('wait-defer-1') | Should -BeFalse
            }
            finally {
                if ($null -ne $releaser) {
                    try { $releaser.Dispose() } catch { $null = $_ }
                }
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Respects -Timeout in Restart-PodeTaskProcess -Wait and cancels pending restart when old pipeline stays blocked' {
            $blocked = Start-BlockedPipeline
            try {
                $proc = @{
                    ID               = 'wait-timeout-1'
                    Task             = 'wedged'
                    Parameters       = @{}
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                    Timeout          = @{ Value = -1; From = 'Create' }
                    Retry            = @{ Count = 0; From = $null }
                    State            = 'Failed'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Tasks = @{
                        Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0; AutoRetry = $false } } }
                        Processes = New-TestConcurrentDict @{ 'wait-timeout-1' = $proc }
                    }
                }

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $res = Restart-PodeTaskProcess -Process $proc -Wait -Timeout 1
                $sw.Stop()

                $res | Should -BeNullOrEmpty
                $sw.ElapsedMilliseconds | Should -BeLessThan 2500
                $proc.RestartRequested | Should -BeFalse
                $proc.Retry.Count | Should -Be 0
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Drains and disposes stopping task pipelines during Close-PodeRunspace shutdown' {
            $blocked = Start-BlockedPipeline
            try {
                Mock Close-PodeCancellationTokenRequest { }
                Mock Invoke-PodeGC { }
                Mock Start-Sleep {
                    param($Seconds, $Milliseconds)
                    if ($Milliseconds) {
                        [System.Threading.Thread]::Sleep(10)
                    }
                }
                Mock Close-PodeRunspacePool {
                    # simulate pool closure releasing a pipeline that was still stopping past the pre-pool drain
                    $blocked.Gate.Set()
                    $null = $blocked.Handler.AsyncWaitHandle.WaitOne(5000)
                }

                $proc = @{
                    ID               = 'shutdown-1'
                    Task             = 'wedged'
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                    State            = 'Running'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                    RestartRequested = $false
                    Restarting       = $false
                }

                $PodeContext = @{
                    Server    = @{ IsServerless = $false }
                    Listeners = @()
                    Consumers = @()
                    Watchers  = @()
                    Runspaces = @(@{ Stopped = $true })
                    Schedules = @{ Processes = New-TestConcurrentDict }
                    Tasks     = @{ Processes = New-TestConcurrentDict @{ 'shutdown-1' = $proc } }
                }

                Close-PodeRunspace -ClosePool

                $proc.StopRequested | Should -BeTrue
                $proc.PipelineDisposed | Should -BeTrue
                $PodeContext.Tasks.Processes.ContainsKey('shutdown-1') | Should -BeFalse
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }

        It 'Clears RestartRequested when task is removed or Retry.Count has reached Max' {
            $procMax = @{
                ID               = 'max-1'
                Task             = 'wedged'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                Timeout          = @{ Value = -1; From = 'Create' }
                Retry            = @{ Count = 2; From = $null }
                State            = 'Failed'
                PipelineDisposed = $true
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $true
                Restarting       = $false
            }

            $procMissing = @{
                ID               = 'missing-1'
                Task             = 'deleted-task'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                Timeout          = @{ Value = -1; From = 'Create' }
                Retry            = @{ Count = 0; From = $null }
                State            = 'Failed'
                PipelineDisposed = $true
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $true
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 2; Delay = 0 } } }
                    Processes = New-TestConcurrentDict @{ 'max-1' = $procMax; 'missing-1' = $procMissing }
                }
            }

            (Restart-PodeTaskInternal -ProcessId 'max-1') | Should -BeNullOrEmpty
            $procMax.RestartRequested | Should -BeFalse

            (Restart-PodeTaskInternal -ProcessId 'missing-1') | Should -BeNullOrEmpty
            $procMissing.RestartRequested | Should -BeFalse
        }

        It 'Logs task failure via Write-PodeErrorLog before publishing State = Failed' {
            $script:StateDuringLog = $null
            Mock Write-PodeErrorLog {
                $script:StateDuringLog = $PodeContext.Tasks.Processes['err-order-1'].State
            }
            Mock Reset-PodeRunspaceName { }
            Mock Invoke-PodeGC { }

            $proc = @{
                ID               = 'err-order-1'
                Task             = 'failing'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                Timeout          = @{ Value = -1; From = 'Create' }
                Retry            = @{ Count = 0; From = $null }
                State            = 'Pending'
                ExpireTime       = [datetime]::MaxValue
                Exception        = $null
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Threading = @{ Lockables = @{ Global = [object]::new() } }
                Tasks     = @{
                    Items     = New-TestConcurrentDict @{
                        failing = @{
                            Name      = 'failing'
                            Script    = { throw 'boom' }
                            Arguments = @{}
                            Retry     = @{ Max = 1; Delay = 0 }
                        }
                    }
                    Processes = New-TestConcurrentDict @{ 'err-order-1' = $proc }
                }
            }

            $sb = Get-PodeTaskScriptBlock
            & $sb 'err-order-1' $null

            $script:StateDuringLog | Should -Be 'Running'
            $proc.State | Should -Be 'Failed'
            $proc.Exception.Exception.Message | Should -Be 'boom'
        }

        It 'Does not stamp StopRequested when closing an already-completed pipeline' {
            $ps = [powershell]::Create()
            $null = $ps.AddScript({ 'done' })
            $handler = $ps.BeginInvoke()
            $null = $handler.AsyncWaitHandle.WaitOne(5000)

            $proc = @{
                ID               = 'done-1'
                Task             = 'quick'
                Runspace         = @{ Pipeline = $ps; Handler = $handler }
                Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                State            = 'Completed'
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Processes = New-TestConcurrentDict @{ 'done-1' = $proc }
                }
            }

            $released = Close-PodeTaskInternal -Process $proc -PassThru
            $released | Should -BeTrue
            $proc.StopRequested | Should -BeFalse
            $proc.PipelineDisposed | Should -BeTrue
            $PodeContext.Tasks.Processes.ContainsKey('done-1') | Should -BeFalse
        }

        It 'Does not resurrect a process with RemoveRequested set during Restart-PodeTaskInternal' {
            $proc = @{
                ID               = 'closing-1'
                Task             = 'wedged'
                Parameters       = @{}
                Runspace         = $null
                Result           = $null
                Timeout          = @{ Value = -1; From = 'Create' }
                Retry            = @{ Count = 0; From = $null }
                State            = 'Failed'
                PipelineDisposed = $true
                StopRequested    = $true
                RemoveRequested  = $true
                RestartRequested = $true
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0 } } }
                    Processes = New-TestConcurrentDict @{ 'closing-1' = $proc }
                }
            }

            $ret = Restart-PodeTaskInternal -ProcessId 'closing-1'
            $ret | Should -BeNullOrEmpty
            $proc.RemoveRequested | Should -BeTrue
            $proc.RestartRequested | Should -BeFalse
            $proc.Retry.Count | Should -Be 0
        }

        It 'Clears stale Runspace and restores Failed state if Add-PodeRunspace throws during restart' {
            Mock Add-PodeRunspace { throw 'runspace pool closed' }
            Mock Write-PodeErrorLog { }

            $ps = [powershell]::Create()
            $null = $ps.AddScript({ 'done' })
            $handler = $ps.BeginInvoke()
            $null = $handler.AsyncWaitHandle.WaitOne(5000)

            $proc = @{
                ID               = 'fail-restart-1'
                Task             = 'wedged'
                Parameters       = @{}
                Runspace         = @{ Pipeline = $ps; Handler = $handler }
                Result           = [System.Management.Automation.PSDataCollection[psobject]]::new()
                Timeout          = @{ Value = -1; From = 'Create' }
                Retry            = @{ Count = 0; From = $null }
                State            = 'Failed'
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = New-TestConcurrentDict @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0 } } }
                    Processes = New-TestConcurrentDict @{ 'fail-restart-1' = $proc }
                }
            }

            $ret = Restart-PodeTaskInternal -ProcessId 'fail-restart-1'
            $ret | Should -BeNullOrEmpty
            $proc.Runspace | Should -BeNullOrEmpty
            $proc.State | Should -Be 'Failed'
            $proc.Restarting | Should -BeFalse
            $proc.Exception.Exception.Message | Should -Be 'runspace pool closed'
        }
    }

    Describe 'Close-PodeScheduleInternal (non-blocking)' {
        It 'Returns promptly when closing a schedule stuck in an uninterruptible call' {
            $blocked = Start-BlockedPipeline
            try {
                $proc = @{
                    ID               = 'sched-1'
                    Schedule         = 'wedged-sched'
                    Runspace         = @{ Pipeline = $blocked.Pipeline; Handler = $blocked.Handler }
                    State            = 'Running'
                    PipelineDisposed = $false
                    StopRequested    = $false
                    RemoveRequested  = $false
                }

                $PodeContext = @{
                    Schedules = @{
                        Processes = New-TestConcurrentDict @{ 'sched-1' = $proc }
                    }
                }

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                Close-PodeScheduleInternal -Process $proc
                $sw.Stop()

                $sw.ElapsedMilliseconds | Should -BeLessThan 800
                $proc.StopRequested | Should -BeTrue
                $proc.RemoveRequested | Should -BeTrue
                $PodeContext.Schedules.Processes.ContainsKey('sched-1') | Should -BeTrue

                $blocked.Gate.Set()
                $null = $blocked.Handler.AsyncWaitHandle.WaitOne(5000)
                Close-PodeScheduleInternal -Process $proc
                $proc.PipelineDisposed | Should -BeTrue
                $PodeContext.Schedules.Processes.ContainsKey('sched-1') | Should -BeFalse
            }
            finally {
                Stop-BlockedPipeline -State $blocked
            }
        }
    }
}
