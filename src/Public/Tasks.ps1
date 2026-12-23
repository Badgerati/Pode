<#
.SYNOPSIS
Adds a new Task.

.DESCRIPTION
Adds a new Task, which can be asynchronously or synchronously invoked.

.PARAMETER Name
The Name of the Task.

.PARAMETER ScriptBlock
The script for the Task.

.PARAMETER FilePath
A literal, or relative, path to a file containing a ScriptBlock for the Task's logic.

.PARAMETER ArgumentList
A hashtable of arguments to supply to the Task's ScriptBlock.

.PARAMETER Timeout
A Timeout, in seconds, to abort running the Task process. (Default: -1 [never timeout])

.PARAMETER TimeoutFrom
Where to start the Timeout from, either 'Create', 'Start'. (Default: 'Create')

.PARAMETER MaxRetries
The maximum number of retries to attempt if the Task fails. (Default: 0)

.PARAMETER RetryDelay
The delay, in minutes, between automatically retrying failed task processes. (Default: 0)

.PARAMETER CompletedRetentionPeriod
The number of minutes to retain completed task processes before automatically closing and removing them. (Default: 1)

.PARAMETER FailedRetentionPeriod
The number of minutes to retain failed task processes before automatically closing and removing them. (Default: 1)

.PARAMETER AutoRetry
If supplied, the Task will automatically retry processes if they fail.

.EXAMPLE
Add-PodeTask -Name 'Example1' -ScriptBlock { Invoke-SomeLogic }

.EXAMPLE
Add-PodeTask -Name 'Example1' -ScriptBlock { return Get-SomeObject }

.EXAMPLE
Add-PodeTask -Name 'Example1' -ScriptBlock { return Get-SomeObject } -MaxRetries 3 -RetryDelay 5 -AutoRetry
#>
function Add-PodeTask {
    [CmdletBinding(DefaultParameterSetName = 'Script')]
    param(
        [Parameter(Mandatory = $true)]
        [string]
        $Name,

        [Parameter(Mandatory = $true, ParameterSetName = 'Script')]
        [scriptblock]
        $ScriptBlock,

        [Parameter(Mandatory = $true, ParameterSetName = 'File')]
        [string]
        $FilePath,

        [Parameter()]
        [hashtable]
        $ArgumentList,

        [Parameter()]
        [int]
        $Timeout = -1,

        [Parameter()]
        [ValidateSet('Create', 'Start')]
        [string]
        $TimeoutFrom = 'Create',

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int]
        $MaxRetries = 0,

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int]
        $RetryDelay = 0,

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int]
        $CompletedRetentionPeriod = 1,

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int]
        $FailedRetentionPeriod = 1,

        [switch]
        $AutoRetry
    )

    # ensure the task doesn't already exist
    if ($PodeContext.Tasks.Items.ContainsKey($Name)) {
        # [Task] Task already defined
        throw ($PodeLocale.taskAlreadyDefinedExceptionMessage -f $Name)
    }

    # if we have a file path supplied, load that path as a scriptblock
    if ($PSCmdlet.ParameterSetName -ieq 'file') {
        $ScriptBlock = Convert-PodeFileToScriptBlock -FilePath $FilePath
    }

    # Modify the ScriptBlock to replace 'Start-Sleep' with 'Start-PodeSleep'
    $ScriptBlock = ConvertTo-PodeSleep -ScriptBlock $ScriptBlock

    # check for scoped vars
    $ScriptBlock, $usingVars = Convert-PodeScopedVariables -ScriptBlock $ScriptBlock -PSSession $PSCmdlet.SessionState

    # add the task
    $task = @{
        Name           = $Name
        Script         = $ScriptBlock
        UsingVariables = $usingVars
        Arguments      = (Protect-PodeValue -Value $ArgumentList -Default @{})
        Timeout        = @{
            Value = $Timeout
            From  = $TimeoutFrom
        }
        Retry          = @{
            Max       = $MaxRetries
            Delay     = $RetryDelay
            AutoRetry = $AutoRetry.IsPresent
        }
        Retention      = @{
            Completed = $CompletedRetentionPeriod
            Failed    = $FailedRetentionPeriod
        }
    }

    if (!$PodeContext.Tasks.Items.TryAdd($Name, $task)) {
        # [Task] Task already defined
        throw ($PodeLocale.taskAlreadyDefinedExceptionMessage -f $Name)
    }

    $PodeContext.Tasks.Enabled = $true
}

<#
.SYNOPSIS
Set the maximum number of concurrent Tasks.

.DESCRIPTION
Set the maximum number of concurrent Tasks.

.PARAMETER Maximum
The Maximum number of Tasks to run.

.EXAMPLE
Set-PodeTaskConcurrency -Maximum 10
#>
function Set-PodeTaskConcurrency {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [int]
        $Maximum
    )

    # error if <=0
    if ($Maximum -le 0) {
        # Maximum concurrent tasks must be >=1 but got
        throw ($PodeLocale.maximumConcurrentTasksInvalidExceptionMessage -f $Maximum)

    }

    # ensure max > min
    $_min = 1
    if ($null -ne $PodeContext.RunspacePools.Tasks) {
        $_min = $PodeContext.RunspacePools.Tasks.Pool.GetMinRunspaces()
    }

    if ($_min -gt $Maximum) {
        # Maximum concurrent tasks cannot be less than the minimum of $_min but got $Maximum
        throw ($PodeLocale.maximumConcurrentTasksLessThanMinimumExceptionMessage -f $_min, $Maximum)
    }

    # set the max tasks
    $PodeContext.Threads.Tasks = $Maximum
    if ($null -ne $PodeContext.RunspacePools.Tasks) {
        $null = $PodeContext.RunspacePools.Tasks.Pool.SetMaxRunspaces($Maximum)
    }
}

<#
.SYNOPSIS
Invoke a Task.

.DESCRIPTION
Invoke a Task either asynchronously or synchronously, with support for returning values.
The function returns the Task process object which was triggered.

.PARAMETER Name
The Name of the Task.

.PARAMETER ArgumentList
A hashtable of arguments to supply to the Task's ScriptBlock.

.PARAMETER Timeout
A Timeout, in seconds, to abort running the Task process. (Default: -1 [never timeout])

.PARAMETER TimeoutFrom
Where to start the Timeout from, either 'Default', 'Create', or 'Start'. (Default: 'Default' - will use the value from Add-PodeTask)

.PARAMETER Wait
If supplied, Pode will wait until the Task process has finished executing, clean-up, and then return any values.

.OUTPUTS
The triggered Task process.

.EXAMPLE
Invoke-PodeTask -Name 'Example1' -Wait -Timeout 5

.EXAMPLE
$task = Invoke-PodeTask -Name 'Example1'

.EXAMPLE
Invoke-PodeTask -Name 'Example1' | Wait-PodeTask -Timeout 3
#>
function Invoke-PodeTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [string]
        $Name,

        [Parameter()]
        [hashtable]
        $ArgumentList = $null,

        [Parameter()]
        [int]
        $Timeout = -1,

        [Parameter()]
        [ValidateSet('Default', 'Create', 'Start')]
        [string]
        $TimeoutFrom = 'Default',

        [switch]
        $Wait
    )

    process {
        # ensure the task exists
        $taskItem = $null
        if (!$PodeContext.Tasks.Items.TryGetValue($Name, [ref]$taskItem)) {
            # Task does not exist
            throw ($PodeLocale.taskDoesNotExistExceptionMessage -f $Name)
        }

        # run task logic
        $task = Invoke-PodeTaskInternal -Task $taskItem -ArgumentList $ArgumentList -Timeout $Timeout -TimeoutFrom $TimeoutFrom

        # wait, and return result?
        if ($Wait) {
            return (Wait-PodeTask -Process $task -Timeout $Timeout)
        }

        # return task
        return $task
    }
}

<#
.SYNOPSIS
Removes a specific Task.

.DESCRIPTION
Removes a specific Task.

.PARAMETER Name
The Name of Task to be removed.

.EXAMPLE
Remove-PodeTask -Name 'Example1'
#>
function Remove-PodeTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [string]
        $Name
    )

    process {
        $null = $PodeContext.Tasks.Items.TryRemove($Name, [ref]$null)
    }
}

<#
.SYNOPSIS
Removes all Tasks.

.DESCRIPTION
Removes all Tasks.

.EXAMPLE
Clear-PodeTasks
#>
function Clear-PodeTasks {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    param()

    $PodeContext.Tasks.Items.Clear()
}

<#
.SYNOPSIS
Edits an existing Task.

.DESCRIPTION
Edits an existing Task's properties, such as scriptblock.

.PARAMETER Name
The Name of the Task.

.PARAMETER ScriptBlock
The new ScriptBlock for the Task.

.PARAMETER ArgumentList
Any new Arguments for the Task.

.EXAMPLE
Edit-PodeTask -Name 'Example1' -ScriptBlock { Invoke-SomeNewLogic }
#>
function Edit-PodeTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [string]
        $Name,

        [Parameter()]
        [scriptblock]
        $ScriptBlock,

        [Parameter()]
        [hashtable]
        $ArgumentList
    )

    process {
        # ensure the task exists
        $_task = $null
        if (!$PodeContext.Tasks.Items.TryGetValue($Name, [ref]$_task)) {
            # Task does not exist
            throw ($PodeLocale.taskDoesNotExistExceptionMessage -f $Name)
        }

        # edit scriptblock if supplied
        if (!(Test-PodeIsEmpty $ScriptBlock)) {
            $ScriptBlock, $usingVars = Convert-PodeScopedVariables -ScriptBlock $ScriptBlock -PSSession $PSCmdlet.SessionState
            $_task.Script = $ScriptBlock
            $_task.UsingVariables = $usingVars
        }

        # edit arguments if supplied
        if (!(Test-PodeIsEmpty $ArgumentList)) {
            $_task.Arguments = $ArgumentList
        }
    }
}

<#
.SYNOPSIS
Returns any defined Tasks.

.DESCRIPTION
Returns any defined Tasks, with support for filtering.

.PARAMETER Name
Any Task Names to filter the Tasks.

.EXAMPLE
Get-PodeTask

.EXAMPLE
Get-PodeTask -Name Example1, Example2
#>
function Get-PodeTask {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string[]]
        $Name
    )

    $tasks = $PodeContext.Tasks.Items.Values

    # further filter by task names
    if (($null -ne $Name) -and ($Name.Length -gt 0)) {
        $tasks = @(foreach ($_name in $Name) {
                foreach ($task in $tasks) {
                    if ($task.Name -ine $_name) {
                        continue
                    }

                    $task
                }
            })
    }

    # return
    return $tasks
}

<#
.SYNOPSIS
Automatically loads task ps1 files

.DESCRIPTION
Automatically loads task ps1 files from either a /tasks folder, or a custom folder. Saves space dot-sourcing them all one-by-one.

.PARAMETER Path
Optional Path to a folder containing ps1 files, can be relative or literal.

.EXAMPLE
Use-PodeTasks

.EXAMPLE
Use-PodeTasks -Path './my-tasks'
#>
function Use-PodeTasks {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]
        $Path
    )

    Use-PodeFolder -Path $Path -DefaultPath 'tasks'
}

<#
.SYNOPSIS
Close and dispose of a Task.

.DESCRIPTION
Close and dispose of a Task, even if still running.

.PARAMETER Process
The Task to be closed.

.EXAMPLE
Invoke-PodeTask -Name 'Example1' | Close-PodeTask
#>
function Close-PodeTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [Alias('Task')]
        [hashtable]
        $Process
    )

    process {
        Close-PodeTaskInternal -Process $Process
    }
}

<#
.SYNOPSIS
Test if a running Task process has completed (including failed).

.DESCRIPTION
Test if a running Task process has completed (including failed).

.PARAMETER Process
The Task process to be check. The process returned by either Invoke-PodeTask or Get-PodeTaskProcess.

.EXAMPLE
Invoke-PodeTask -Name 'Example1' | Test-PodeTaskCompleted
#>
function Test-PodeTaskCompleted {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [Alias('Task')]
        [hashtable]
        $Process
    )

    process {
        return ([bool]$Process.Runspace.Handler.IsCompleted) -or
        ($Process.State -ieq 'Completed') -or
        ($Process.State -ieq 'Failed')
    }
}

<#
.SYNOPSIS
Test if a running Task process has failed.

.DESCRIPTION
Test if a running Task process has failed.

.PARAMETER Process
The Task process to be check. The process returned by either Invoke-PodeTask or Get-PodeTaskProcess.

.EXAMPLE
Invoke-PodeTask -Name 'Example1' | Test-PodeTaskFailed
#>
function Test-PodeTaskFailed {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [Alias('Task')]
        [hashtable]
        $Process
    )

    process {
        return ($Process.State -ieq 'Failed')
    }
}

<#
.SYNOPSIS
Waits for a Task process to finish, cleans up, and returns a result if there is one.

.DESCRIPTION
Waits for a Task process to finish, cleans up, and returns a result if there is one.

.PARAMETER Process
The Task process to wait on. The process returned by either Invoke-PodeTask or Get-PodeTaskProcess.

.PARAMETER Timeout
An optional Timeout in milliseconds.

.EXAMPLE
$context = Wait-PodeTask -Task $listener.GetContextAsync()

.EXAMPLE
$result = Invoke-PodeTask -Name 'Example1' | Wait-PodeTask
#>
function Wait-PodeTask {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [Alias('Task')]
        $Process,

        [Parameter()]
        [int]
        $Timeout = -1
    )

    begin {
        $pipelineItemCount = 0
    }

    process {
        $pipelineItemCount++
    }

    end {
        if ($pipelineItemCount -gt 1) {
            throw ($PodeLocale.fnDoesNotAcceptArrayAsPipelineInputExceptionMessage -f $($MyInvocation.MyCommand.Name))
        }

        if ($Process -is [System.Threading.Tasks.Task]) {
            return (Wait-PodeTaskNetInternal -Task $Process -Timeout $Timeout)
        }

        if ($Process -is [hashtable]) {
            return (Wait-PodeTaskProcessInternal -Process $Process -Timeout $Timeout)
        }

        # Task type is invalid, expected either [System.Threading.Tasks.Task] or [hashtable]
        throw ($PodeLocale.invalidTaskTypeExceptionMessage)
    }
}

<#
.SYNOPSIS
Get all Task Processes.

.DESCRIPTION
Get all Task Processes, with support for filtering. These are the processes created when using Invoke-PodeTask.

.PARAMETER Name
An optional Name of the Task to filter by, can be one or more.

.PARAMETER Id
An optional ID of the Task process to filter by, can be one or more.

.PARAMETER State
An optional State of the Task process to filter by, can be one or more.

.EXAMPLE
Get-PodeTaskProcess

.EXAMPLE
Get-PodeTaskProcess -Name 'TaskName'

.EXAMPLE
Get-PodeTaskProcess -Id 'TaskId'

.EXAMPLE
Get-PodeTaskProcess -State 'Running'
#>
function Get-PodeTaskProcess {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string[]]
        $Name,

        [Parameter()]
        [string[]]
        $Id,

        [Parameter()]
        [ValidateSet('All', 'Pending', 'Running', 'Completed', 'Failed')]
        [string[]]
        $State = 'All'
    )

    $processes = $PodeContext.Tasks.Processes.Values

    # filter processes by name
    if (($null -ne $Name) -and ($Name.Length -gt 0)) {
        $processes = @(foreach ($_name in $Name) {
                foreach ($process in $processes) {
                    if ($process.Task -ine $_name) {
                        continue
                    }

                    $process
                }
            })
    }

    # filter processes by id
    if (($null -ne $Id) -and ($Id.Length -gt 0)) {
        $processes = @(foreach ($_id in $Id) {
                foreach ($process in $processes) {
                    if ($process.ID -ine $_id) {
                        continue
                    }

                    $process
                }
            })
    }

    # filter processes by status
    if ($State -inotcontains 'All') {
        $processes = @(foreach ($process in $processes) {
                if ($State -inotcontains $process.State) {
                    continue
                }

                $process
            })
    }

    # return processes
    return $processes
}

<#
.SYNOPSIS
Restart a Task process which has failed.

.DESCRIPTION
Restart a Task process which has failed.

.PARAMETER Process
The Task process to be restarted. The process returned by either Invoke-PodeTask or Get-PodeTaskProcess.

.PARAMETER Timeout
A Timeout, in seconds, to abort running the Task process. (Default: -1 [never timeout])

.PARAMETER Wait
If supplied, Pode will wait until the Task process has finished

.EXAMPLE
$task = Invoke-PodeTask -Name 'Example1' -Wait
if (Test-PodeTaskFailed -Process $task) {
    Restart-PodeTaskProcess -Process $task
}

.EXAMPLE
Get-PodeTaskProcess -State 'Failed' | ForEach-Object { Restart-PodeTaskProcess -Process $_ }
#>
function Restart-PodeTaskProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [Alias('Task')]
        [hashtable]
        $Process,

        [Parameter()]
        [int]
        $Timeout = -1,

        [switch]
        $Wait
    )

    process {
        $initialRetryCount = if ($null -ne $Process.Retry) { [int]$Process.Retry.Count } else { 0 }
        $waitTimeout = $Timeout
        $task = Restart-PodeTaskInternal -ProcessId $Process.ID

        # if -Wait was supplied and restart deferred while the old pipeline finishes stopping,
        # wait for the old pipeline (respecting -Timeout) and complete the restart before waiting
        if ($Wait -and ($null -eq $task) -and $Process.RestartRequested) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $oldHandler = if ($null -ne $Process.Runspace) { $Process.Runspace.Handler } else { $null }
            $ended = $true

            if (($null -ne $oldHandler) -and ($null -ne $oldHandler.AsyncWaitHandle)) {
                try {
                    if ($Timeout -gt 0) {
                        $ended = $oldHandler.AsyncWaitHandle.WaitOne($Timeout * 1000)
                    }
                    else {
                        $ended = $oldHandler.AsyncWaitHandle.WaitOne()
                    }
                }
                catch [System.ObjectDisposedException] {
                    $ended = $true
                }
            }

            $remainingMs = if ($Timeout -gt 0) { ($Timeout * 1000) - $sw.ElapsedMilliseconds } else { -1 }

            if (!$ended -or (($Timeout -gt 0) -and ($remainingMs -le 0))) {
                # timed out waiting for the old pipeline; cancel the pending restart so the housekeeper
                # does not launch an orphaned retry after -Timeout has elapsed
                [System.Threading.Monitor]::Enter($Process)
                try {
                    $Process.RestartRequested = $false
                }
                finally {
                    [System.Threading.Monitor]::Exit($Process)
                }

                return
            }

            # only retry if the housekeeper has not already restarted this process
            $currentRetryCount = if ($null -ne $Process.Retry) { [int]$Process.Retry.Count } else { 0 }
            if ($currentRetryCount -eq $initialRetryCount) {
                $task = Restart-PodeTaskInternal -ProcessId $Process.ID
            }

            # if the housekeeper is mid-restart, wait briefly for it to finish assigning Runspace
            if (($null -eq $task) -and $Process.Restarting) {
                while ($Process.Restarting -and (($Timeout -le 0) -or ($sw.ElapsedMilliseconds -lt ($Timeout * 1000)))) {
                    [System.Threading.Thread]::Sleep(10)
                }
            }

            # if the housekeeper already completed this deferred restart, wait on the restarted process
            $currentRetryCount = if ($null -ne $Process.Retry) { [int]$Process.Retry.Count } else { 0 }
            if (($null -eq $task) -and !$Process.RemoveRequested -and ($currentRetryCount -gt $initialRetryCount) -and ($null -ne $Process.Runspace)) {
                $task = $Process
            }

            if ($Timeout -gt 0) {
                $remainingMs = ($Timeout * 1000) - $sw.ElapsedMilliseconds
                $waitTimeout = if ($remainingMs -gt 0) { [int][Math]::Ceiling($remainingMs / 1000) } else { 0 }
            }
        }

        if ($Wait -and ($null -ne $task)) {
            return (Wait-PodeTask -Process $task -Timeout $waitTimeout)
        }

        return $task
    }
}