[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Initial task and schedule runspace creation' {
        BeforeEach {
            $PodeContext = @{
                Tasks     = @{ Processes = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new() }
                Schedules = @{ Processes = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new() }
            }
            $definition = @{ Name = 'work'; Timeout = @{ Value = -1; From = 'Create' } }
            Mock Write-PodeErrorLog {}
            Mock New-PodeGuid { 'new-id' }
        }

        It 'Removes a task that could not start and closes its output collection' {
            Mock Add-PodeRunspace {
                $script:outputStream = $OutputStream
                throw 'Task launch failed'
            }
            $null = $PodeContext.Tasks.Processes.TryAdd('other', @{})

            Invoke-PodeTaskInternal -Task $definition | Should -BeNullOrEmpty

            $PodeContext.Tasks.Processes.ContainsKey('new-id') | Should -BeFalse
            $PodeContext.Tasks.Processes.ContainsKey('other') | Should -BeTrue
            $script:outputStream.IsOpen | Should -BeFalse
            Should -Invoke Write-PodeErrorLog -Exactly -Times 1
        }

        It 'Removes only the schedule process that failed to start' {
            Mock Add-PodeRunspace { throw 'Schedule launch failed' }
            $null = $PodeContext.Schedules.Processes.TryAdd('other', @{})

            Invoke-PodeInternalScheduleLogic -Schedule $definition

            $PodeContext.Schedules.Processes.ContainsKey('new-id') | Should -BeFalse
            $PodeContext.Schedules.Processes.ContainsKey('other') | Should -BeTrue
            Should -Invoke Write-PodeErrorLog -Exactly -Times 1
        }

        It 'Leaves existing processes alone when the ID is already registered' {
            Mock Add-PodeRunspace { throw 'Unexpected launch' }
            $null = $PodeContext.Tasks.Processes.TryAdd('new-id', @{ Task = 'old' })
            $null = $PodeContext.Schedules.Processes.TryAdd('new-id', @{ Schedule = 'old' })

            Invoke-PodeTaskInternal -Task $definition | Should -BeNullOrEmpty
            Invoke-PodeInternalScheduleLogic -Schedule $definition

            $PodeContext.Tasks.Processes['new-id'].Task | Should -Be 'old'
            $PodeContext.Schedules.Processes['new-id'].Schedule | Should -Be 'old'
            Should -Invoke Add-PodeRunspace -Exactly -Times 0
        }

        It 'Keeps both launched processes and the open task output collection' {
            Mock Add-PodeRunspace { @{ Handler = @{ IsCompleted = $false } } }
            $task = Invoke-PodeTaskInternal -Task $definition
            try {
                Invoke-PodeInternalScheduleLogic -Schedule $definition
                $PodeContext.Tasks.Processes['new-id'].Runspace.Handler.IsCompleted | Should -BeFalse
                $task.Result.IsOpen | Should -BeTrue
                $PodeContext.Schedules.Processes['new-id'].Runspace.Handler.IsCompleted | Should -BeFalse
                Should -Invoke Write-PodeErrorLog -Exactly -Times 0
            }
            finally {
                Close-PodeDisposable -Disposable $task.Result
            }
        }
    }
}
