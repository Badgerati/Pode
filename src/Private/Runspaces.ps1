<#
.SYNOPSIS
    Adds a new runspace to Pode with the specified type and script block.

.DESCRIPTION
    The `Add-PodeRunspace` function creates a new PowerShell runspace within Pode
    based on the provided type and script block. This function allows for additional
    customization through parameters, output streaming, and runspace management options.

.PARAMETER Type
    The type of runspace to create. Accepted values are:
    'Main', 'Signals', 'Schedules', 'Gui', 'Web', 'Smtp', 'Tcp', 'Tasks',
    'WebSockets', 'Files', 'Timers'.

.PARAMETER ScriptBlock
    The script block to execute within the runspace. This script block will be
    added to the runspace's pipeline.

.PARAMETER Parameters
    Optional parameters to pass to the script block.

.PARAMETER OutputStream
    A PSDataCollection object to handle output streaming for the runspace.

.PARAMETER Forget
    If specified, the pipeline's output will not be stored or remembered.

.PARAMETER NoProfile
    If specified, the runspace will not load any modules or profiles.

.PARAMETER PassThru
    If specified, returns the pipeline and handler for custom processing.

.PARAMETER Name
    If specified, is used as base name for the runspace.

.EXAMPLE
    Add-PodeRunspace -Type 'Tasks' -ScriptBlock {
        # Your script code here
    }
#>
function Add-PodeRunspace {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Main', 'Signals', 'Schedules', 'Gui', 'Web', 'Smtp', 'Tcp', 'Tasks', 'WebSockets', 'Files', 'Timers', 'Logs')]
        [string]
        $Type,

        [Parameter(Mandatory = $true)]
        [ValidateNotNull()]
        [scriptblock]
        $ScriptBlock,

        [Parameter()]
        $Parameters,

        [Parameter()]
        [System.Management.Automation.PSDataCollection[psobject]]
        $OutputStream = $null,

        [switch]
        $Forget,

        [switch]
        $NoProfile,

        [switch]
        $PassThru,

        [string]
        $Name = 'Generic'
    )

    try {
        # Define the script block to open the runspace and set its state.
        $openRunspaceScript = {
            param([string]$Type, [string]$Name, [bool]$NoProfile)
            try {
                # Set the runspace name.
                Set-PodeCurrentRunspaceName -Name $Name

                # Set runspace location to server root
                Set-Location $PodeContext.Server.Root

                if (!$NoProfile) {
                    # Import necessary internal Pode modules for the runspace.
                    Import-PodeModulesInternal

                    # Add required PowerShell drives.
                    Add-PodePSDrivesInternal
                }

                # Mark the runspace as 'Ready' to process requests.
                $PodeContext.RunspacePools[$Type].State = 'Ready'
            }
            catch {
                # Handle errors, setting the runspace state to 'Error' if applicable.
                if ($PodeContext.RunspacePools[$Type].State -ieq 'waiting') {
                    $PodeContext.RunspacePools[$Type].State = 'Error'
                }

                # Output the error details to the default stream and rethrow.
                $_ | Out-Default
                $_.ScriptStackTrace | Out-Default
                throw
            }
        }

        # Create a PowerShell pipeline.
        $ps = [powershell]::Create()
        $ps.RunspacePool = $PodeContext.RunspacePools[$Type].Pool

        # create the name and increment the last Id for the type
        $rsId = ++$PodeContext.RunspacePools[$Type].LastId
        $rsName = "Pode_$($Type)_$($Name)_$($rsId)"

        # Add the script block and parameters to the pipeline.
        $null = $ps.AddScript($openRunspaceScript)
        $null = $ps.AddParameters(@{
                Type      = $Type
                Name      = $rsName
                NoProfile = $NoProfile.IsPresent
            })

        # Add the main script block to the pipeline.
        $null = $ps.AddScript($ScriptBlock)

        # Add any provided parameters to the script block.
        if (!(Test-PodeIsEmpty $Parameters)) {
            $Parameters.Keys | ForEach-Object {
                $null = $ps.AddParameter($_, $Parameters[$_])
            }
        }

        # Begin invoking the pipeline, with or without output streaming.
        if ($null -eq $OutputStream) {
            $pipeline = $ps.BeginInvoke()
        }
        else {
            $pipeline = $ps.BeginInvoke($OutputStream, $OutputStream)
        }

        # Handle forgetting, returning, or storing the pipeline.
        if ($Forget) {
            $null = $pipeline
        }
        elseif ($PassThru) {
            return @{
                Pipeline = $ps
                Handler  = $pipeline
            }
        }
        else {
            $PodeContext.Runspaces += @{
                Pool     = $Type
                Pipeline = $ps
                Handler  = $pipeline
                Stopped  = $false
                Name     = $Name
                Id       = $rsId
            }
        }
    }
    catch {
        # Log and throw any exceptions encountered during execution.
        $_ | Write-PodeErrorLog
        throw
    }
}

<#
.SYNOPSIS
    Closes and disposes of the Pode runspaces, listeners, consumers, watchers, and optionally runspace pools.

.DESCRIPTION
    This function checks and waits for all Listeners, Consumers, and Watchers to be disposed of
    before proceeding to close and dispose of the runspaces and optionally the runspace pools.
    It ensures a clean shutdown by managing the disposal of resources in a specified order.
    The function handles serverless and regular server environments differently, skipping
    disposal actions in serverless contexts.

.PARAMETER ClosePool
    Specifies whether to close and dispose of the runspace pools along with the runspaces.
    This is optional and should be specified if the pools need to be explicitly closed.

.EXAMPLE
    Close-PodeRunspace -ClosePool
    This example closes all runspaces and their associated pools, ensuring that all resources are properly disposed of.

.OUTPUTS
    None
    Outputs from this function are primarily internal state changes and verbose logging.
#>
function Close-PodeRunspace {
    param(
        [switch]
        $ClosePool
    )

    # Early return if server is serverless, as disposal is not required.
    if ($PodeContext.Server.IsServerless) {
        return
    }

    try {
        # Only proceed if there are runspaces to dispose of.
        if (!(Test-PodeIsEmpty $PodeContext.Runspaces)) {
            # Close the Terminate cancellation token to dispose the Listeners
            Write-Verbose 'Closing the Terminate cancellation token to dispose the Listeners'
            Close-PodeCancellationTokenRequest -Type Terminate

            # Wait until all Listeners, Consumers, and Watchers are disposed, and there are no client connection events.
            Write-Verbose 'Waiting until all Listeners and Events are disposed'
            $count = 0
            $continue = $false

            # Attempts to dispose of resources for up to 10 seconds.
            while ($count -lt 10) {
                Write-Verbose "Dispose attempt: $($count + 1)"
                Start-Sleep -Seconds 1
                $count++
                $continue = $false

                # Check each listener, consumer, and watcher; if any are not disposed, continue waiting.
                foreach ($listener in $PodeContext.Listeners) {
                    if (($listener.ClientConnectionEvents.Count -gt 0) -or !$listener.IsDisposed) {
                        Write-Verbose "-> [Listener]: $($listener.Type) - Disposed: $($listener.IsDisposed) - Client Connections: $($listener.ClientConnectionEvents.Count)"
                        $continue = $true
                        break
                    }
                }

                foreach ($consumer in $PodeContext.Consumers) {
                    if (!$consumer.IsDisposed) {
                        Write-Verbose "-> [Consumer]: $($consumer.Type) - Disposed: $($consumer.IsDisposed)"
                        $continue = $true
                        break
                    }
                }

                foreach ($watcher in $PodeContext.Watchers) {
                    if (!$watcher.IsDisposed) {
                        Write-Verbose "-> [Watcher]: $($watcher.Type) - Disposed: $($watcher.IsDisposed)"
                        $continue = $true
                        break
                    }
                }

                # If non-disposed resources exist, continue waiting.
                if ($continue) {
                    continue
                }

                break
            }

            Write-Verbose 'All Listeners disposed'

            # now close the Cancellation token
            Write-Verbose 'Closing the Cancellation cancellation token'
            Close-PodeCancellationTokenRequest -Type Cancellation

            # now dispose runspaces
            Write-Verbose 'Disposing Runspaces'
            $runspaceErrors = @(foreach ($item in $PodeContext.Runspaces) {
                    if ($item.Stopped) {
                        continue
                    }

                    try {
                        # only do this, if the pool is in error
                        if ($PodeContext.RunspacePools[$item.Pool].State -ieq 'error') {
                            $item.Pipeline.EndInvoke($item.Handler)
                        }
                    }
                    catch {
                        "$($item.Pool) runspace failed to load: $($_.Exception.InnerException.Message)"
                    }

                    Close-PodeDisposable -Disposable $item.Pipeline
                    $item.Stopped = $true
                })

            # dispose of schedule runspaces
            if ($PodeContext.Schedules.Processes.Count -gt 0) {
                foreach ($key in $PodeContext.Schedules.Processes.Keys) {
                    $process = $null
                    if ($PodeContext.Schedules.Processes.TryGetValue($key, [ref]$process)) {
                        Close-PodeScheduleInternal -Process $process
                    }
                }
            }

            # dispose of task runspaces
            if ($PodeContext.Tasks.Processes.Count -gt 0) {
                foreach ($key in $PodeContext.Tasks.Processes.Keys) {
                    $process = $null
                    if ($PodeContext.Tasks.Processes.TryGetValue($key, [ref]$process)) {
                        Close-PodeTaskInternal -Process $process
                    }
                }
            }

            # briefly wait for any stopping schedule/task pipelines to finish and dispose before tearing down pools
            if (($PodeContext.Schedules.Processes.Count -gt 0) -or ($PodeContext.Tasks.Processes.Count -gt 0)) {
                $drainDeadline = [datetime]::UtcNow.AddSeconds(2)
                while ((($PodeContext.Schedules.Processes.Count -gt 0) -or ($PodeContext.Tasks.Processes.Count -gt 0)) -and ([datetime]::UtcNow -lt $drainDeadline)) {
                    Start-Sleep -Milliseconds 100

                    if ($PodeContext.Schedules.Processes.Count -gt 0) {
                        foreach ($key in $PodeContext.Schedules.Processes.Keys) {
                            $process = $null
                            if ($PodeContext.Schedules.Processes.TryGetValue($key, [ref]$process)) {
                                Close-PodeScheduleInternal -Process $process
                            }
                        }
                    }

                    if ($PodeContext.Tasks.Processes.Count -gt 0) {
                        foreach ($key in $PodeContext.Tasks.Processes.Keys) {
                            $process = $null
                            if ($PodeContext.Tasks.Processes.TryGetValue($key, [ref]$process)) {
                                Close-PodeTaskInternal -Process $process
                            }
                        }
                    }
                }
            }

            $PodeContext.Runspaces = @()
            Write-Verbose 'Runspaces disposed'
        }

        # close/dispose the runspace pools
        if ($ClosePool) {
            Close-PodeRunspacePool

            # final sweep for any schedule/task pipelines that finished while pools were closing
            if (($null -ne $PodeContext.Schedules) -and ($null -ne $PodeContext.Schedules.Processes) -and ($PodeContext.Schedules.Processes.Count -gt 0)) {
                foreach ($key in $PodeContext.Schedules.Processes.Keys) {
                    $process = $null
                    if ($PodeContext.Schedules.Processes.TryGetValue($key, [ref]$process)) {
                        Close-PodeScheduleInternal -Process $process
                    }
                }
            }

            if (($null -ne $PodeContext.Tasks) -and ($null -ne $PodeContext.Tasks.Processes) -and ($PodeContext.Tasks.Processes.Count -gt 0)) {
                foreach ($key in $PodeContext.Tasks.Processes.Keys) {
                    $process = $null
                    if ($PodeContext.Tasks.Processes.TryGetValue($key, [ref]$process)) {
                        Close-PodeTaskInternal -Process $process
                    }
                }
            }
        }

        # Check for and throw runspace errors if any occurred during disposal.
        if (($null -ne $runspaceErrors) -and ($runspaceErrors.Length -gt 0)) {
            foreach ($err in $runspaceErrors) {
                if ($null -eq $err) {
                    continue
                }

                throw $err
            }
        }

        # garbage collect
        Invoke-PodeGC
    }
    catch {
        $_ | Write-PodeErrorLog
        throw
    }
}

<#
.SYNOPSIS
    Resets the name of the current Pode runspace by modifying its structure.

.DESCRIPTION
    The `Reset-PodeRunspaceName` function updates the name of the current runspace if it begins with "Pode_".
    It replaces the portion of the name after the second underscore with "waiting" while retaining the final number.
    Additionally, it prepends an underscore (`_`) to the modified name.

.PARAMETER None
    This function does not take any parameters.

.NOTES
    - The function assumes the current runspace follows the naming convention "Pode_*".
    - If the current runspace name does not start with "Pode_", no changes are made.
    - Useful for managing or resetting runspace names in Pode applications.

.EXAMPLE
    # Example 1: Current runspace name is Pode_Tasks_Test_1
    Reset-PodeRunspaceName
    # After execution: Runspace name becomes _Pode_Tasks_waiting_1

    # Example 2: Current runspace name is NotPode_Runspace
    Reset-PodeRunspaceName
    # No changes are made because the name does not start with "Pode_".

.EXAMPLE
    # Example 3: Runspace with custom name
    Reset-PodeRunspaceName
    # Before: Pode_CustomRoute_Process_5
    # After:  _Pode_CustomRoute_waiting_5

.OUTPUTS
    None.

#>
function Reset-PodeRunspaceName {
    # Get the current runspace
    $currentRunspace = [System.Management.Automation.Runspaces.Runspace]::DefaultRunspace

    # Check if the runspace name starts with 'Pode_'
    if (!$currentRunspace.Name.StartsWith('Pode_')) {
        return
    }

    # Update the runspace name with the required format
    $currentRunspace.Name = "_$($currentRunspace.Name -replace '^(Pode_[^_]+_).+?(_\d+)$', '${1}idle${2}')"
}

function Get-PodeRunspace {
    param(
        [Parameter()]
        [ValidateSet('Main', 'Signals', 'Schedules', 'Gui', 'Web', 'Smtp', 'Tcp', 'Tasks', 'WebSockets', 'Files', 'Timers')]
        [string]
        $Type = $null,

        [Parameter()]
        [string]
        $Name = $null
    )

    $runspaces = $PodeContext.Runspaces

    # find the runspaces by type, if specified
    if (![string]::IsNullOrEmpty($Type)) {
        $runspaces = @(foreach ($rs in $runspaces) {
                if ($rs.Pool -ieq $Type) {
                    $rs
                }
            })
    }

    # filter by name, if specified
    if (![string]::IsNullOrEmpty($Name)) {
        $runspaces = @(foreach ($rs in $runspaces) {
                if ($rs.Name -ieq $Name) {
                    $rs
                }
            })
    }

    # return the runspaces
    return $runspaces
}

function Test-PodeRunspace {
    param(
        [Parameter()]
        [ValidateSet('Main', 'Signals', 'Schedules', 'Gui', 'Web', 'Smtp', 'Tcp', 'Tasks', 'WebSockets', 'Files', 'Timers')]
        [string]
        $Type = $null,

        [Parameter()]
        [string]
        $Name = $null
    )

    return (Get-PodeRunspace -Type $Type -Name $Name).Count -gt 0
}

<#
.SYNOPSIS
    Tests whether a runspace PowerShell pipeline has finished executing.

.DESCRIPTION
    Checks the async handler and pipeline InvocationStateInfo (treating already-disposed pipelines as ended)
    to determine whether a background Task or Schedule pipeline can be safely disposed without blocking.

.PARAMETER Pipeline
    The PowerShell pipeline instance.

.PARAMETER Handler
    The IAsyncResult returned by BeginInvoke().

.OUTPUTS
    [bool] True if the pipeline has ended or is null/disposed; otherwise false.
#>
function Test-PodePipelineEnded {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        $Pipeline,

        [Parameter()]
        $Handler
    )

    if (($null -ne $Handler) -and [bool]$Handler.IsCompleted) {
        return $true
    }

    if ($null -eq $Pipeline) {
        return $true
    }

    try {
        return ($Pipeline.InvocationStateInfo.State -iin 'Completed', 'Failed', 'Stopped', 'Disconnected', 'NotStarted')
    }
    catch [System.ObjectDisposedException] {
        return $true
    }
}

<#
.SYNOPSIS
    Stops and disposes a Task or Schedule process pipeline without blocking.

.DESCRIPTION
    Requests asynchronous stop via BeginStop() if the pipeline is still running, defers disposal
    (marking RemoveRequested unless -Keep is supplied) if the pipeline has not yet ended, and
    disposes the pipeline exactly once after it has ended.

.PARAMETER Process
    The Task or Schedule process hashtable containing Runspace, PipelineDisposed, StopRequested, and RemoveRequested.

.PARAMETER Keep
    If supplied, does not mark RemoveRequested when the pipeline is still stopping, and skips
    closing stateful processes that are no longer in a terminal state (Completed or Failed).

.OUTPUTS
    [bool] True if the pipeline has ended and been disposed (or was already absent/disposed);
    false if Process is null, the pipeline is still stopping, -Keep was supplied for a non-terminal
    process, or Process.Runspace was concurrently replaced.
#>
function Close-PodeRunspacePipeline {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [hashtable]
        $Process,

        [switch]
        $Keep
    )

    if ($null -eq $Process) {
        return $false
    }

    $pipeline = $null
    $handler = $null
    $alreadyDisposed = $false
    [System.Threading.Monitor]::Enter($Process)
    try {
        # when -Keep is set on a stateful task process, only close if still terminal so a stale
        # housekeeper call cannot stop or dispose a manually restarted Pending/Running pipeline
        if ($Keep -and $Process.ContainsKey('State') -and ($Process.State -inotin 'Completed', 'Failed')) {
            return $false
        }

        $alreadyDisposed = [bool]$Process.PipelineDisposed
        if (!$alreadyDisposed -and ($null -ne $Process.Runspace)) {
            $pipeline = $Process.Runspace.Pipeline
            $handler = $Process.Runspace.Handler
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($Process)
    }

    if (($null -ne $pipeline) -and !$alreadyDisposed) {
        # check whether the pipeline has already ended before requesting a stop,
        # so completed processes reaped after retention aren't stamped StopRequested
        $ended = Test-PodePipelineEnded -Pipeline $pipeline -Handler $handler

        if (!$ended) {
            $shouldStop = $false
            $swapped = $false
            [System.Threading.Monitor]::Enter($Process)
            try {
                if (($null -eq $Process.Runspace) -or ![object]::ReferenceEquals($Process.Runspace.Pipeline, $pipeline)) {
                    $swapped = $true
                    if (!$Keep) {
                        $Process.RemoveRequested = $true
                    }
                }
                elseif (!$Process.PipelineDisposed -and !$Process.StopRequested) {
                    $Process.StopRequested = $true
                    $shouldStop = $true
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($Process)
            }

            if ($swapped) {
                return $false
            }

            if ($shouldStop) {
                try {
                    if ($pipeline.InvocationStateInfo.State -eq 'Running') {
                        $null = $pipeline.BeginStop($null, $null)
                    }
                }
                catch {
                    # already stopping, completed or disposed
                    $null = $_
                }
            }

            $ended = Test-PodePipelineEnded -Pipeline $pipeline -Handler $handler

            if (!$ended) {
                if (!$Keep) {
                    [System.Threading.Monitor]::Enter($Process)
                    try {
                        $Process.RemoveRequested = $true
                    }
                    finally {
                        [System.Threading.Monitor]::Exit($Process)
                    }
                }

                return $false
            }
        }

        $shouldDispose = $false
        $swapped = $false
        [System.Threading.Monitor]::Enter($Process)
        try {
            if (($null -eq $Process.Runspace) -or ![object]::ReferenceEquals($Process.Runspace.Pipeline, $pipeline)) {
                $swapped = $true
                if (!$Keep) {
                    $Process.RemoveRequested = $true
                }
            }
            elseif (!$Process.PipelineDisposed) {
                $Process.PipelineDisposed = $true
                $shouldDispose = $true
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($Process)
        }

        if ($swapped) {
            return $false
        }

        if ($shouldDispose) {
            Close-PodeDisposable -Disposable $pipeline
        }
    }

    return $true
}