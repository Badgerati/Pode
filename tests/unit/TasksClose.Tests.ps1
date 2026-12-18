[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Close-PodeTaskInternal (non-blocking)' {
        It 'Returns promptly when closing a task stuck in an uninterruptible call and defers disposal' {
            $ps = [powershell]::Create()
            $null = $ps.AddScript({ [System.Threading.Thread]::Sleep(1500) })
            $handler = $ps.BeginInvoke()

            $result = [System.Management.Automation.PSDataCollection[psobject]]::new()
            $proc = @{
                ID               = 'stuck-1'
                Task             = 'wedged'
                Runspace         = @{ Pipeline = $ps; Handler = $handler }
                Result           = $result
                State            = 'Running'
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Processes = [hashtable]::Synchronized(@{ 'stuck-1' = $proc })
                }
            }

            [System.Threading.Thread]::Sleep(150)

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $released = Close-PodeTaskInternal -Process $proc -PassThru
            $sw.Stop()

            $released | Should -BeFalse
            $sw.ElapsedMilliseconds | Should -BeLessThan 800
            $proc.StopRequested | Should -BeTrue
            $proc.RemoveRequested | Should -BeTrue
            $proc.PipelineDisposed | Should -BeFalse
            $PodeContext.Tasks.Processes.ContainsKey('stuck-1') | Should -BeTrue

            # once the uninterruptible sleep finishes, a second pass disposes and removes it
            $null = $handler.AsyncWaitHandle.WaitOne(5000)
            $released2 = Close-PodeTaskInternal -Process $proc -PassThru
            $released2 | Should -BeTrue
            $proc.PipelineDisposed | Should -BeTrue
            $PodeContext.Tasks.Processes.ContainsKey('stuck-1') | Should -BeFalse
        }

        It 'Defers Restart-PodeTaskInternal while the old pipeline is still stopping' {
            $ps = [powershell]::Create()
            $null = $ps.AddScript({ [System.Threading.Thread]::Sleep(1200) })
            $handler = $ps.BeginInvoke()

            $proc = @{
                ID               = 'stuck-r1'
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
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0 } } }
                    Processes = [hashtable]::Synchronized(@{ 'stuck-r1' = $proc })
                }
            }

            [System.Threading.Thread]::Sleep(150)

            $ret = Restart-PodeTaskInternal -ProcessId 'stuck-r1'
            $ret | Should -BeNullOrEmpty
            $proc.Restarting | Should -BeFalse
            $proc.Retry.Count | Should -Be 0
            $proc.StopRequested | Should -BeTrue

            $null = $handler.AsyncWaitHandle.WaitOne(5000)
            $null = Close-PodeTaskInternal -Process $proc -PassThru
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
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Processes = [hashtable]::Synchronized(@{ 'done-1' = $proc })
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
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0 } } }
                    Processes = [hashtable]::Synchronized(@{ 'closing-1' = $proc })
                }
            }

            $ret = Restart-PodeTaskInternal -ProcessId 'closing-1'
            $ret | Should -BeNullOrEmpty
            $proc.RemoveRequested | Should -BeTrue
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
                Restarting       = $false
            }

            $PodeContext = @{
                Tasks = @{
                    Items     = @{ wedged = @{ Name = 'wedged'; Retry = @{ Max = 3; Delay = 0 } } }
                    Processes = [hashtable]::Synchronized(@{ 'fail-restart-1' = $proc })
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
            $ps = [powershell]::Create()
            $null = $ps.AddScript({ [System.Threading.Thread]::Sleep(1500) })
            $handler = $ps.BeginInvoke()

            $proc = @{
                ID               = 'sched-1'
                Schedule         = 'wedged-sched'
                Runspace         = @{ Pipeline = $ps; Handler = $handler }
                State            = 'Running'
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
            }

            $PodeContext = @{
                Schedules = @{
                    Processes = [hashtable]::Synchronized(@{ 'sched-1' = $proc })
                }
            }

            [System.Threading.Thread]::Sleep(150)

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Close-PodeScheduleInternal -Process $proc
            $sw.Stop()

            $sw.ElapsedMilliseconds | Should -BeLessThan 800
            $proc.StopRequested | Should -BeTrue
            $proc.RemoveRequested | Should -BeTrue
            $PodeContext.Schedules.Processes.ContainsKey('sched-1') | Should -BeTrue

            $null = $handler.AsyncWaitHandle.WaitOne(5000)
            Close-PodeScheduleInternal -Process $proc
            $proc.PipelineDisposed | Should -BeTrue
            $PodeContext.Schedules.Processes.ContainsKey('sched-1') | Should -BeFalse
        }
    }
}
