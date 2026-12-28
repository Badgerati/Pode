[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'New-PodeContext Tasks and Schedules collections' {
        It 'Initializes Tasks and Schedules Items and Processes as case-insensitive ConcurrentDictionaries' {
            $ctx = New-PodeContext -Console @{ Quiet = $true } -IgnoreServerConfig -Daemon
            try {
                foreach ($collection in @(
                        $ctx.Tasks.Items,
                        $ctx.Tasks.Processes,
                        $ctx.Schedules.Items,
                        $ctx.Schedules.Processes
                    )) {
                    $collection | Should-HaveType ([System.Collections.Concurrent.ConcurrentDictionary[string, object]])
                    $null = $collection.TryAdd('SampleKey', @{ Name = 'SampleKey' })
                    $collection.ContainsKey('samplekey') | Should-BeTrue
                    $collection['SAMPLEKEY'].Name | Should-Be 'SampleKey'
                }
            }
            finally {
                if (($null -ne $ctx) -and ($null -ne $ctx.Server.Logging.Logger)) {
                    $ctx.Server.Logging.Logger.Dispose()
                }
            }
        }
    }

    Describe 'Task CRUD with ConcurrentDictionary' {
        It 'Adds, edits, queries, removes, and clears tasks case-insensitively' {
            $PodeContext = @{
                Tasks = @{
                    Enabled   = $false
                    Items     = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
                    Processes = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
                }
            }

            Add-PodeTask -Name 'Alpha' -ScriptBlock { 'v1' }
            $PodeContext.Tasks.Enabled | Should-BeTrue
            $PodeContext.Tasks.Items.ContainsKey('alpha') | Should-BeTrue

            { Add-PodeTask -Name 'ALPHA' -ScriptBlock { 'dup' } } | Should-Throw

            Edit-PodeTask -Name 'alpha' -ScriptBlock { 'v2' }
            (Get-PodeTask -Name 'Alpha').Script.ToString().Trim() | Should-Be "'v2'"

            Remove-PodeTask -Name 'ALPHA'
            $PodeContext.Tasks.Items.Count | Should-Be 0

            Add-PodeTask -Name 'Beta' -ScriptBlock { 'b' }
            Clear-PodeTasks
            $PodeContext.Tasks.Items.Count | Should-Be 0
        }

        It 'Removes process via TryRemove in Close-PodeTaskInternal and Close-PodeScheduleInternal' {
            Mock Close-PodeDisposable {}

            $taskProcesses = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
            $scheduleProcesses = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)

            $taskProc = @{
                ID               = 't-1'
                State            = 'Completed'
                Runspace         = @{ Pipeline = $null }
                Result           = $null
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
                RestartRequested = $false
                Restarting       = $false
            }
            $schedProc = @{
                ID               = 's-1'
                Runspace         = @{ Pipeline = $null }
                PipelineDisposed = $false
                StopRequested    = $false
                RemoveRequested  = $false
            }
            $null = $taskProcesses.TryAdd('t-1', $taskProc)
            $null = $scheduleProcesses.TryAdd('s-1', $schedProc)

            $PodeContext = @{
                Tasks     = @{ Processes = $taskProcesses }
                Schedules = @{ Processes = $scheduleProcesses }
            }

            Close-PodeTaskInternal -Process $taskProc -Keep
            $taskProcesses.ContainsKey('t-1') | Should-BeTrue

            Close-PodeTaskInternal -Process $taskProc
            $taskProcesses.ContainsKey('t-1') | Should-BeFalse

            Close-PodeScheduleInternal -Process $schedProc
            $scheduleProcesses.ContainsKey('s-1') | Should-BeFalse
        }
    }

    Describe 'Get-PodeTaskProcess' {
        It 'Returns matching processes when unfiltered and when filtered by Name, Id, and State' {
            $processes = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
            $null = $processes.TryAdd('1', @{ ID = '1'; Task = 'Alpha'; State = 'Running' })
            $null = $processes.TryAdd('2', @{ ID = '2'; Task = 'Beta'; State = 'Completed' })

            $PodeContext = @{
                Tasks = @{
                    Processes = $processes
                }
            }

            @(Get-PodeTaskProcess).Count | Should-Be 2
            @(Get-PodeTaskProcess -Name 'Alpha').ID | Should-BeCollection @('1')
            @(Get-PodeTaskProcess -Id '2').Task | Should-BeCollection @('Beta')
            @(Get-PodeTaskProcess -State 'Running').ID | Should-BeCollection @('1')
        }

        It 'Does not throw Collection was modified under concurrent additions and removals' {
            $PodeContext = New-PodeContext -Console @{ Quiet = $true } -IgnoreServerConfig -Daemon
            $processes = $PodeContext.Tasks.Processes
            $ctrl = [hashtable]::Synchronized(@{ Stop = $false })
            $ps = $null
            $handle = $null

            try {
                $ps = [powershell]::Create()
                $null = $ps.AddScript({
                        param($d, $c)
                        $i = 0
                        while (!$c.Stop) {
                            $null = $d.TryAdd("k$i", @{ ID = "k$i"; Task = 'Refresh-Source'; State = 'Running' })
                            if ($i -ge 100) {
                                $null = $d.TryRemove("k$($i - 100)", [ref]$null)
                            }
                            $i++
                            if (($i % 50) -eq 0) { $null = [System.Threading.Thread]::Yield() }
                        }
                    }).AddArgument($processes).AddArgument($ctrl)
                $handle = $ps.BeginInvoke()

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while (($processes.Count -lt 50) -and !$handle.IsCompleted -and ($sw.ElapsedMilliseconds -lt 5000)) {
                    [System.Threading.Thread]::Sleep(5)
                }

                if ($handle.IsCompleted -and ($null -ne $ps.InvocationStateInfo.Reason)) {
                    throw $ps.InvocationStateInfo.Reason
                }

                if ($ps.HadErrors) {
                    throw "Writer runspace failed: $(($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join '; ')"
                }

                $processes.Count | Should-BeGreaterThanOrEqual 50

                $errors = 0
                for ($j = 0; $j -lt 500; $j++) {
                    try {
                        $null = Get-PodeTaskProcess -Name 'Refresh-Source' -State 'Running', 'Pending'
                        $null = Get-PodeTaskProcess
                        foreach ($key in $processes.Keys) {
                            $item = $null
                            $null = $processes.TryGetValue($key, [ref]$item)
                        }
                    }
                    catch {
                        $errors++
                    }
                }
                $errors | Should-Be 0
            }
            finally {
                $ctrl.Stop = $true
                if ($null -ne $handle) {
                    $null = $handle.AsyncWaitHandle.WaitOne(5000)
                }
                if ($null -ne $ps) {
                    $ps.Dispose()
                }
                if (($null -ne $PodeContext) -and ($null -ne $PodeContext.Server.Logging.Logger)) {
                    $PodeContext.Server.Logging.Logger.Dispose()
                }
            }
        }
    }

    Describe 'Get-PodeScheduleProcess' {
        It 'Does not throw Collection was modified under concurrent additions and removals' {
            $PodeContext = New-PodeContext -Console @{ Quiet = $true } -IgnoreServerConfig -Daemon
            $processes = $PodeContext.Schedules.Processes
            $ctrl = [hashtable]::Synchronized(@{ Stop = $false })
            $ps = $null
            $handle = $null

            try {
                $ps = [powershell]::Create()
                $null = $ps.AddScript({
                        param($d, $c)
                        $i = 0
                        while (!$c.Stop) {
                            $null = $d.TryAdd("s$i", @{ ID = "s$i"; Schedule = 'Refresh-Apps'; State = 'Running' })
                            if ($i -ge 100) {
                                $null = $d.TryRemove("s$($i - 100)", [ref]$null)
                            }
                            $i++
                            if (($i % 50) -eq 0) { $null = [System.Threading.Thread]::Yield() }
                        }
                    }).AddArgument($processes).AddArgument($ctrl)
                $handle = $ps.BeginInvoke()

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while (($processes.Count -lt 50) -and !$handle.IsCompleted -and ($sw.ElapsedMilliseconds -lt 5000)) {
                    [System.Threading.Thread]::Sleep(5)
                }

                if ($handle.IsCompleted -and ($null -ne $ps.InvocationStateInfo.Reason)) {
                    throw $ps.InvocationStateInfo.Reason
                }

                if ($ps.HadErrors) {
                    throw "Writer runspace failed: $(($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join '; ')"
                }

                $processes.Count | Should-BeGreaterThanOrEqual 50

                $errors = 0
                for ($j = 0; $j -lt 500; $j++) {
                    try {
                        $null = Get-PodeScheduleProcess -Name 'Refresh-Apps' -State 'Running', 'Pending'
                        $null = Get-PodeScheduleProcess
                        foreach ($key in $processes.Keys) {
                            $item = $null
                            $null = $processes.TryGetValue($key, [ref]$item)
                        }
                    }
                    catch {
                        $errors++
                    }
                }
                $errors | Should-Be 0
            }
            finally {
                $ctrl.Stop = $true
                if ($null -ne $handle) {
                    $null = $handle.AsyncWaitHandle.WaitOne(5000)
                }
                if ($null -ne $ps) {
                    $ps.Dispose()
                }
                if (($null -ne $PodeContext) -and ($null -ne $PodeContext.Server.Logging.Logger)) {
                    $PodeContext.Server.Logging.Logger.Dispose()
                }
            }
        }
    }
}
