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
