function Test-PodeTasksExist {
    return (($null -ne $PodeContext.Tasks) -and (($PodeContext.Tasks.Enabled) -or ($PodeContext.Tasks.Items.Count -gt 0)))
}

function Start-PodeTaskHousekeeper {
    if (!(Test-PodeTasksExist)) {
        return
    }

    Add-PodeTimer -Name '__pode_task_housekeeper__' -Interval 20 -ScriptBlock {
        try {
            # return if no task processes
            if ($PodeContext.Tasks.Processes.Count -eq 0) {
                return
            }

            # get the current time
            $now = [datetime]::UtcNow

            # loop through each process
            foreach ($key in $PodeContext.Tasks.Processes.Keys.Clone()) {
                try {
                    # get the process
                    $process = $PodeContext.Tasks.Processes[$key]
                    if ($null -eq $process) {
                        continue
                    }

                    # skip while a restart is swapping this process's pipeline
                    if ($process.Restarting) {
                        continue
                    }

                    # finish a removal requested while the pipeline was still stopping
                    if ($process.RemoveRequested) {
                        $null = Close-PodeTaskInternal -Process $process
                        continue
                    }

                    # finish a restart requested while the previous pipeline was still stopping
                    if ($process.RestartRequested) {
                        $null = Restart-PodeTaskInternal -ProcessId $process.ID
                        continue
                    }

                    # get the task
                    $task = $PodeContext.Tasks.Items[$process.Task]

                    # if completed, and no completed time set, then set one and continue
                    if ($process.Runspace.Handler.IsCompleted -and ($null -eq $process.CompletedTime)) {
                        $process.CompletedTime = $now
                        $process.State = 'Completed'
                        continue
                    }

                    # if the process is completed, then close and remove
                    if (($process.State -ieq 'Completed') -and ($process.CompletedTime.AddMinutes($task.Retention.Completed) -lt $now)) {
                        Close-PodeTaskInternal -Process $process
                        continue
                    }

                    # has the process failed?
                    if ($process.State -ieq 'Failed') {
                        # if we have hit the max retries, then close and remove
                        if ($process.Retry.Count -ge $task.Retry.Max) {
                            if ($process.CompletedTime.AddMinutes($task.Retention.Failed) -lt $now) {
                                Close-PodeTaskInternal -Process $process
                            }

                            continue
                        }

                        # if we aren't auto-retrying, then continue
                        if (!$task.Retry.AutoRetry) {
                            continue
                        }

                        # if the retry delay hasn't passed, then continue
                        if (($null -eq $process.Retry.From) -or ($process.Retry.From -gt $now)) {
                            continue
                        }

                        # restart the process
                        Restart-PodeTaskInternal -ProcessId $process.ID
                        continue
                    }

                    # if the process is running, and the expire time has passed, then close and remove
                    if ($process.ExpireTime -lt $now) {
                        Close-PodeTaskInternal -Process $process
                        continue
                    }
                }
                catch {
                    $_ | Write-PodeErrorLog
                }
            }

            $process = $null
        }
        catch {
            $_ | Write-PodeErrorLog
        }
    }
}

function Close-PodeTaskInternal {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [hashtable]
        $Process,

        [switch]
        $Keep,

        [switch]
        $PassThru
    )

    # return if no process
    if ($null -eq $Process) {
        if ($PassThru) {
            return $false
        }

        return
    }

    # if a restart is currently swapping the pipeline, defer removal to the housekeeper
    if (!$Keep) {
        $isRestarting = $false
        [System.Threading.Monitor]::Enter($Process)
        try {
            if ($Process.Restarting) {
                $Process.RemoveRequested = $true
                $Process.RestartRequested = $false
                $isRestarting = $true
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($Process)
        }

        if ($isRestarting) {
            if ($PassThru) {
                return $false
            }

            return
        }
    }

    # stop and dispose the pipeline without blocking; defer cleanup if it has not ended yet
    if (!(Close-PodeRunspacePipeline -Process $Process -Keep:$Keep)) {
        if (!$Keep) {
            [System.Threading.Monitor]::Enter($Process)
            try {
                $Process.RestartRequested = $false
            }
            finally {
                [System.Threading.Monitor]::Exit($Process)
            }
        }

        if ($PassThru) {
            return $false
        }

        return
    }

    # remove the process and dispose its result collection
    if (!$Keep) {
        $shouldRemove = $false
        [System.Threading.Monitor]::Enter($Process)
        try {
            $Process.RemoveRequested = $true
            $Process.RestartRequested = $false
            if (!$Process.Restarting) {
                $shouldRemove = $true
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($Process)
        }

        if (!$shouldRemove) {
            if ($PassThru) {
                return $false
            }

            return
        }

        Close-PodeDisposable -Disposable $Process.Result
        $null = $PodeContext.Tasks.Processes.Remove($Process.ID)
    }

    if ($PassThru) {
        return $true
    }
}

function Invoke-PodeTaskInternal {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]
        $Task,

        [Parameter()]
        [hashtable]
        $ArgumentList = $null,

        [Parameter()]
        [int]
        $Timeout = -1,

        [Parameter()]
        [ValidateSet('Default', 'Create', 'Start')]
        [string]
        $TimeoutFrom = 'Default'
    )

    try {
        # generate processId for task
        $processId = New-PodeGuid

        # setup event param
        $parameters = @{
            ProcessId    = $processId
            ArgumentList = $ArgumentList
        }

        # what's the timeout values to use?
        if ($TimeoutFrom -eq 'Default') {
            $TimeoutFrom = $Task.Timeout.From
        }

        if ($Timeout -eq -1) {
            $Timeout = $Task.Timeout.Value
        }

        # what is the expire time if using "create" timeout?
        $expireTime = [datetime]::MaxValue
        $createTime = [datetime]::UtcNow

        if (($TimeoutFrom -ieq 'Create') -and ($Timeout -ge 0)) {
            $expireTime = $createTime.AddSeconds($Timeout)
        }

        # add task process
        $result = [System.Management.Automation.PSDataCollection[psobject]]::new()
        $PodeContext.Tasks.Processes[$processId] = @{
            ID               = $processId
            Task             = $Task.Name
            Parameters       = $parameters
            Runspace         = $null
            Result           = $result
            CreateTime       = $createTime
            StartTime        = $null
            CompletedTime    = $null
            ExpireTime       = $expireTime
            Exception        = $null
            Timeout          = @{
                Value = $Timeout
                From  = $TimeoutFrom
            }
            Retry            = @{
                Count = 0
                From  = $null
            }
            State            = 'Pending'
            PipelineDisposed = $false
            StopRequested    = $false
            RemoveRequested  = $false
            RestartRequested = $false
            Restarting       = $false
        }

        # start the task runspace
        $scriptblock = Get-PodeTaskScriptBlock
        $runspace = Add-PodeRunspace -Type Tasks -Name $Task.Name -ScriptBlock $scriptblock -Parameters $parameters -OutputStream $result -PassThru

        # add runspace to process
        $PodeContext.Tasks.Processes[$processId].Runspace = $runspace

        # return the task process
        return $PodeContext.Tasks.Processes[$processId]
    }
    catch {
        $_ | Write-PodeErrorLog
    }
}

function Restart-PodeTaskInternal {
    param(
        [Parameter(Mandatory = $true)]
        [string]
        $ProcessId
    )

    try {
        # get the process, and return if not found
        $process = $PodeContext.Tasks.Processes[$ProcessId]
        if ($null -eq $process) {
            return
        }

        # claim the restart under the process lock so concurrent callers cannot both launch a replacement
        # or resurrect a process marked for removal via Close-PodeTask
        [System.Threading.Monitor]::Enter($process)
        try {
            if (($process.State -ine 'Failed') -or $process.Restarting -or $process.RemoveRequested) {
                if (($process.State -ine 'Failed') -or $process.RemoveRequested) {
                    $process.RestartRequested = $false
                }

                return
            }

            $process.Restarting = $true
        }
        finally {
            [System.Threading.Monitor]::Exit($process)
        }
    }
    catch {
        $_ | Write-PodeErrorLog
        return
    }

    $restarted = $false

    try {
        # get the task
        $task = $PodeContext.Tasks.Items[$process.Task]

        # return if the task no longer exists or we have hit the max retries
        if (($null -eq $task) -or ($process.Retry.Count -ge $task.Retry.Max)) {
            [System.Threading.Monitor]::Enter($process)
            try {
                $process.RestartRequested = $false
            }
            finally {
                [System.Threading.Monitor]::Exit($process)
            }

            return
        }

        # only restart once the old pipeline has actually ended; otherwise mark RestartRequested
        # so the housekeeper completes the restart on a subsequent pass (including manual restarts)
        if (!(Close-PodeTaskInternal -Process $process -Keep -PassThru)) {
            [System.Threading.Monitor]::Enter($process)
            try {
                if (!$process.RemoveRequested) {
                    $process.RestartRequested = $true
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($process)
            }

            return
        }

        # what is the expire time if using "create" timeout?
        $expireTime = [datetime]::MaxValue
        $createTime = [datetime]::UtcNow

        if (($process.Timeout.From -ieq 'Create') -and ($process.Timeout.Value -ge 0)) {
            $expireTime = $createTime.AddSeconds($process.Timeout.Value)
        }

        # reset the process state, old runspace reference, and pipeline flags together under the process lock
        $result = [System.Management.Automation.PSDataCollection[psobject]]::new()
        $oldResult = $null
        $aborted = $false

        [System.Threading.Monitor]::Enter($process)
        try {
            if ($process.RemoveRequested) {
                $process.RestartRequested = $false
                $aborted = $true
            }
            else {
                $oldResult = $process.Result
                $process.CreateTime = $createTime
                $process.ExpireTime = $expireTime
                $process.StartTime = $null
                $process.CompletedTime = $null
                $process.Runspace = $null
                $process.Result = $result
                $process.State = 'Pending'
                $process.Exception = $null
                $process.Retry.Count++
                $process.Retry.From = $null
                $process.PipelineDisposed = $false
                $process.StopRequested = $false
                $process.RemoveRequested = $false
                $process.RestartRequested = $false
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($process)
        }

        if ($aborted) {
            Close-PodeDisposable -Disposable $result
            return
        }

        # dispose old result collection now that the old pipeline has stopped and state has been swapped
        Close-PodeDisposable -Disposable $oldResult

        # start the task runspace
        $scriptblock = Get-PodeTaskScriptBlock
        $runspace = Add-PodeRunspace -Type Tasks -Name $process.Task -ScriptBlock $scriptblock -Parameters $process.Parameters -OutputStream $result -PassThru

        # add runspace to process
        $process.Runspace = $runspace
        $restarted = $true

        # return the task process
        return $process
    }
    catch {
        if (!$restarted) {
            [System.Threading.Monitor]::Enter($process)
            try {
                if ($process.State -ieq 'Pending') {
                    $process.State = 'Failed'
                    $process.CompletedTime = [datetime]::UtcNow
                    $process.ExpireTime = $null
                    $process.Exception = $_
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($process)
            }
        }

        $_ | Write-PodeErrorLog
    }
    finally {
        [System.Threading.Monitor]::Enter($process)
        try {
            $process.Restarting = $false
        }
        finally {
            [System.Threading.Monitor]::Exit($process)
        }
    }
}

function Get-PodeTaskScriptBlock {
    return {
        param($ProcessId, $ArgumentList)

        try {
            $process = $PodeContext.Tasks.Processes[$ProcessId]
            if ($null -eq $process) {
                # Task process does not exist: $ProcessId
                throw ($PodeLocale.taskProcessDoesNotExistExceptionMessage -f $ProcessId)
            }

            # set the start time and state
            $process.StartTime = [datetime]::UtcNow
            $process.State = 'Running'

            # set the expire time of timeout based on "start" time
            if (($process.Timeout.From -ieq 'Start') -and ($process.Timeout.Value -ge 0)) {
                $process.ExpireTime = $process.StartTime.AddSeconds($process.Timeout.Value)
            }

            # get the task, error if not found
            $task = $PodeContext.Tasks.Items[$process.Task]
            if ($null -eq $task) {
                # Task does not exist
                throw ($PodeLocale.taskDoesNotExistExceptionMessage -f $process.Task)
            }

            # build the script arguments
            $TaskEvent = @{
                Lockable  = $PodeContext.Threading.Lockables.Global
                Sender    = $task
                Timestamp = [DateTime]::UtcNow
                Count     = $process.Retry.Count
                Metadata  = @{}
            }

            $_args = @{ Event = $TaskEvent }

            if ($null -ne $task.Arguments) {
                foreach ($key in $task.Arguments.Keys) {
                    $_args[$key] = $task.Arguments[$key]
                }
            }

            if ($null -ne $ArgumentList) {
                foreach ($key in $ArgumentList.Keys) {
                    $_args[$key] = $ArgumentList[$key]
                }
            }

            # add any using variables
            if ($null -ne $task.UsingVariables) {
                foreach ($usingVar in $task.UsingVariables) {
                    $_args[$usingVar.NewName] = $usingVar.Value
                }
            }

            # invoke the script from the task
            Invoke-PodeScriptBlock -ScriptBlock $task.Script -Arguments $_args -Scoped -Splat -Return

            # set the state to completed
            $process.State = 'Completed'
        }
        catch {
            $err = $_

            # log the error before publishing Failed state so an immediate restart
            # cannot interrupt Write-PodeErrorLog via BeginStop()
            $err | Write-PodeErrorLog

            # update the state (publish State = 'Failed' last so Exception/Retry.From are visible)
            if ($null -ne $process) {
                $process.ExpireTime = $null
                if ($null -ne $task) {
                    $process.Retry.From = [datetime]::UtcNow.AddMinutes($task.Retry.Delay)
                }
                $process.Exception = $err
                $process.State = 'Failed'
            }
        }
        finally {
            if ($null -ne $process) {
                try {
                    [System.Threading.Monitor]::Enter($process)
                    try {
                        $process.CompletedTime = [datetime]::UtcNow

                        # a stopped pipeline skips the catch above, so record it as Failed unless already terminal
                        if ($process.StopRequested -and ($process.State -iin 'Pending', 'Running')) {
                            $stopError = [System.Management.Automation.ErrorRecord]::new([System.OperationCanceledException]::new("Task '$($process.Task)' process $($process.ID) was stopped before it finished."), 'PodeTaskStopped', 'OperationStopped', $process.ID)
                            $process.State = 'Failed'
                            $process.ExpireTime = $null
                            $process.Exception = $stopError
                        }
                    }
                    finally {
                        [System.Threading.Monitor]::Exit($process)
                    }
                }
                catch {
                    # housekeeper finishes cleanup once handler completes
                    $null = $_
                }
            }

            Reset-PodeRunspaceName
            Invoke-PodeGC
        }
    }
}

function Wait-PodeTaskNetInternal {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Threading.Tasks.Task]
        $Task,

        [Parameter()]
        [int]
        $Timeout = -1
    )

    # do we need a timeout?
    $timeoutTask = $null
    if ($Timeout -gt 0) {
        $timeoutTask = [System.Threading.Tasks.Task]::Delay($Timeout)
    }

    # set the check task
    if ($null -eq $timeoutTask) {
        $checkTask = $Task
    }
    else {
        $checkTask = [System.Threading.Tasks.Task]::WhenAny($Task, $timeoutTask)
    }

    # is there a cancel token to supply?
    if (($null -eq $PodeContext) -or ($null -eq $PodeContext.Tokens.Cancellation.Token)) {
        $checkTask.Wait()
    }
    else {
        $checkTask.Wait($PodeContext.Tokens.Cancellation.Token)
    }

    # if the main task isn't complete, it timed out
    if (($null -ne $timeoutTask) -and (!$Task.IsCompleted)) {
        # "Task has timed out after $($Timeout)ms")
        throw [System.TimeoutException]::new($PodeLocale.taskTimedOutExceptionMessage -f $Timeout)
    }

    # only return a value if the result has one
    if ($null -ne $Task.Result) {
        return $Task.Result
    }
}

function Wait-PodeTaskProcessInternal {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]
        $Process,

        [Parameter()]
        [int]
        $Timeout = -1
    )

    # timeout needs to be in milliseconds
    if ($Timeout -gt 0) {
        $Timeout *= 1000
    }

    # wait for the pipeline to finish processing
    $null = $Process.Runspace.Handler.AsyncWaitHandle.WaitOne($Timeout)

    # get the current result
    $result = $Process.Result.ReadAll()

    # close the task
    Close-PodeTask -Process $Process

    # only return a value if the result has one
    if (($null -ne $result) -and ($result.Count -gt 0)) {
        return $result
    }
}