[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Get-PodeLogType' {
        It 'Returns null as the logger does not exist' {
            $PodeContext = @{ 'Server' = @{ 'Logging' = @{ 'Types' = @{}; } }; }
            Get-PodeLogType -Name 'test' | Should -Be $null
        }

        It 'Returns terminal logger for name' {
            $PodeContext = @{ 'Server' = @{ 'Logging' = @{ 'Types' = @{ 'test' = $null }; } }; }
            $result = (Get-PodeLogType -Name 'test')

            $result | Should -Be $null
        }

        It 'Returns custom logger for name' {
            $PodeContext = @{ 'Server' = @{ 'Logging' = @{ 'Types' = @{ 'test' = { Write-Host 'hello' } }; } }; }
            $result = (Get-PodeLogType -Name 'test')

            $result | Should -Not -Be $null
            $result.ToString() | Should -Be ({ Write-Host 'hello' }).ToString()
        }
    }

    # An unset -Version must be stored as 1, or the
    # logging runspace never builds the scriptblock's arguments.
    Describe 'Add-PodeLogType' {
        BeforeEach {
            Mock Test-PodeLogMethod { return $true }
            Mock Register-PodeLogTypeToMethod {}
            $logger = [pscustomobject]@{}
            $logger | Add-Member -MemberType ScriptMethod -Name RegisterType -Value { param($type) }
            $PodeContext = @{ Server = @{ Logging = @{ Types = @{}; Formatting = @{}; Logger = $logger } } }
        }

        It 'Stores Version 1 when -Version is not supplied' {
            Add-PodeLogType -Name 'custom' -Method 'method-id' -ScriptBlock { param($item) $item }
            $PodeContext.Server.Logging.Types['custom'].Version | Should -Be 1
        }

        It 'Keeps an explicit -Version 2' {
            Add-PodeLogType -Name 'custom' -Method 'method-id' -Version 2 -ScriptBlock { param($logEvent) $logEvent }
            $PodeContext.Server.Logging.Types['custom'].Version | Should -Be 2
        }

        It 'Stores Version 1 through the deprecated Add-PodeLogger alias' {
            Add-PodeLogger -Name 'custom' -Method 'method-id' -ScriptBlock { param($item) $item }
            $PodeContext.Server.Logging.Types['custom'].Version | Should -Be 1
        }
    }

    Describe 'Write-PodeLog' {
        BeforeEach {
            $PodeContext = @{
                Server = @{
                    Logging = @{
                        Logger = [Pode.Utilities.Logging.PodeLogger]::new()
                    }
                }
            }
        }

        AfterEach {
            $PodeContext.Server.Logging.Logger.Dispose()
        }

        It 'Does nothing when logging disabled' {
            $PodeContext.Server.Logging.Logger.IsEnabled = $false
            Write-PodeLog -Name 'test' -InputObject 'test'

            $PodeContext.Server.Logging.Logger.Count | Should -Be 0
        }

        It 'Adds a log item' {
            $logType = [Pode.Utilities.Logging.PodeLogType]::new('test', @('Informational'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            Write-PodeLog -Name 'test' -InputObject 'test'

            $PodeContext.Server.Logging.Logger.Count | Should -Be 1

            $logEvent = $null
            $PodeContext.Server.Logging.Logger.TryTake([ref]$logEvent, [System.Threading.CancellationToken]::None) | Should -Be $true
            $logEvent.Type.Name | Should -Be 'test'
            $logEvent.Data | Should -Be 'test'
        }
    }

    Describe 'Write-PodeErrorLog' {
        BeforeEach {
            $PodeContext = @{
                Server = @{
                    Logging = @{
                        Logger = [Pode.Utilities.Logging.PodeLogger]::new()
                    }
                }
            }
        }

        AfterEach {
            $PodeContext.Server.Logging.Logger.Dispose()
        }

        It 'Does nothing when logging disabled' {
            $PodeContext.Server.Logging.Logger.IsEnabled = $false

            try { throw 'some error' }
            catch {
                Write-PodeErrorLog -ErrorRecord $_
            }

            $PodeContext.Server.Logging.Logger.Count | Should -Be 0
        }

        It 'Adds an error log item' {
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            try { throw 'some error' }
            catch {
                Write-PodeErrorLog -ErrorRecord $_
            }

            $PodeContext.Server.Logging.Logger.Count | Should -Be 1

            $logEvent = $null
            $PodeContext.Server.Logging.Logger.TryTake([ref]$logEvent, [System.Threading.CancellationToken]::None) | Should -Be $true
            $logEvent.Data.Message | Should -Be 'some error'
        }

        It 'Adds an exception log item' {
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            $exp = [exception]::new('some error')
            Write-PodeErrorLog -Exception $exp

            $logEvent = $null
            $PodeContext.Server.Logging.Logger.TryTake([ref]$logEvent, [System.Threading.CancellationToken]::None) | Should -Be $true
            $logEvent.Data.Message | Should -Be 'some error'
        }

        It 'Does not log as Verbose not allowed' {
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            $exp = [exception]::new('some error')
            Write-PodeErrorLog -Exception $exp -Level Verbose

            $PodeContext.Server.Logging.Logger.Count | Should -Be 0
        }

        It 'Logs duplicates by default when deduplication is off' {
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            $exp = [exception]::new('dup error')
            Write-PodeErrorLog -Exception $exp
            Write-PodeErrorLog -Exception $exp

            $PodeContext.Server.Logging.Logger.Count | Should -Be 2
        }

        It 'Skips already-logged and handled exceptions when deduplication is enabled, unless -AllowDuplicate is set' {
            Enable-PodeErrorLogDeduplication
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            # Filtered Warning must NOT mark the exception, so subsequent Error still logs
            $exp = [exception]::new('filtered then logged')
            Write-PodeErrorLog -Exception $exp -Level Warning
            $PodeContext.Server.Logging.Logger.Count | Should -Be 0
            $exp.Data['PodeErrorLogged'] | Should -BeNullOrEmpty

            Write-PodeErrorLog -Exception $exp -Level Error
            $PodeContext.Server.Logging.Logger.Count | Should -Be 1
            $exp.Data['PodeErrorLogged'] | Should -BeTrue

            # Rethrown / second call is skipped
            Write-PodeErrorLog -Exception $exp -Level Error
            $PodeContext.Server.Logging.Logger.Count | Should -Be 1

            # -AllowDuplicate overrides deduplication (and forwards to -CheckInnerException)
            $inner = [exception]::new('inner error')
            $outer = [exception]::new('outer error', $inner)
            Write-PodeErrorLog -Exception $outer -CheckInnerException
            $PodeContext.Server.Logging.Logger.Count | Should -Be 3
            Write-PodeErrorLog -Exception $outer -CheckInnerException
            $PodeContext.Server.Logging.Logger.Count | Should -Be 3
            Write-PodeErrorLog -Exception $outer -CheckInnerException -AllowDuplicate
            $PodeContext.Server.Logging.Logger.Count | Should -Be 5

            # Set-PodeErrorHandled suppresses logging
            $handled = [exception]::new('handled by app')
            $handled | Set-PodeErrorHandled
            Write-PodeErrorLog -Exception $handled
            $PodeContext.Server.Logging.Logger.Count | Should -Be 5

            # Disable-PodeErrorLogDeduplication restores logging of marked exceptions
            Disable-PodeErrorLogDeduplication
            Write-PodeErrorLog -Exception $handled
            $PodeContext.Server.Logging.Logger.Count | Should -Be 6
        }

        It 'Captures the real caller Category instead of PodeHelpers or PodeLogger frames' {
            $logType = [Pode.Utilities.Logging.PodeLogErrorType]::new([Pode.Utilities.Logging.PodeLogger]::ERROR_LOG_TYPE_NAME, @('Error'), @('Server'), $false)
            $PodeContext.Server.Logging.Logger.RegisterType($logType)

            # Direct AddException(string, ...) call
            $PodeContext.Server.Logging.Logger.AddException('direct message', 'ctx-1', [Pode.Utilities.Logging.PodeLogLevel]::Error)
            $ev1 = $null
            $PodeContext.Server.Logging.Logger.TryTake([ref]$ev1, [System.Threading.CancellationToken]::None) | Should -BeTrue
            $ev1.Data.Category | Should -Not -BeNullOrEmpty
            $ev1.Data.Category | Should -Not -BeLike 'PodeLogger.*'
            $ev1.Data.Category | Should -Not -BeLike 'PodeHelpers.*'

            # Via PodeHelpers.WriteErrorMessage(...)
            $prevLogger = [Pode.Utilities.PodeHelpers]::Logger
            [Pode.Utilities.PodeHelpers]::SetLogger($PodeContext.Server.Logging.Logger)
            try {
                [Pode.Utilities.PodeHelpers]::WriteErrorMessage('helper message', [Pode.Utilities.Logging.PodeLogLevel]::Error)
                $ev2 = $null
                $PodeContext.Server.Logging.Logger.TryTake([ref]$ev2, [System.Threading.CancellationToken]::None) | Should -BeTrue
                $ev2.Data.Category | Should -Not -BeNullOrEmpty
                $ev2.Data.Category | Should -Not -BeLike 'PodeHelpers.*'
                $ev2.Data.Category | Should -Not -BeLike 'PodeLogger.*'
            }
            finally {
                [Pode.Utilities.PodeHelpers]::SetLogger($prevLogger)
            }
        }
    }

    Describe 'Protect-PodeLogItem' {
        BeforeEach {
            $item = 'Password=Hunter2, Email'
        }
        It 'Do nothing with no masks' {
            $PodeContext = @{ Server = @{ Logging = @{ Masking = @{
                            Patterns = @()
                        }
                    }
                }
            }

            Protect-PodeLogItem -Item $item | Should -Be $item
        }

        It 'Mask whole item' {
            $PodeContext = @{ Server = @{ Logging = @{ Masking = @{
                            Patterns = @('Password\=[a-z0-9]+')
                            Mask     = '********'
                        }
                    }
                }
            }

            Protect-PodeLogItem -Item $item | Should -Be '********, Email'
        }

        It 'Mask item but keep before' {
            $PodeContext = @{ Server = @{ Logging = @{ Masking = @{
                            Patterns = @('(?<keep_before>Password\=)[a-z0-9]+')
                            Mask     = '********'
                        }
                    }
                }
            }

            Protect-PodeLogItem -Item $item | Should -Be 'Password=********, Email'
        }

        It 'Mask item but keep after' {
            $PodeContext = @{ Server = @{ Logging = @{ Masking = @{
                            Patterns = @('Password\=(?<keep_after>[a-z0-9]+)')
                            Mask     = '********'
                        }
                    }
                }
            }

            Protect-PodeLogItem -Item $item | Should -Be '********Hunter2, Email'
        }

        It 'Mask item but keep before and after' {
            $PodeContext = @{ Server = @{ Logging = @{ Masking = @{
                            Patterns = @('(?<keep_before>Password\=)(?<keep_after>[a-z0-9]+)')
                            Mask     = '********'
                        }
                    }
                }
            }

            Protect-PodeLogItem -Item $item | Should -Be 'Password=********Hunter2, Email'
        }
    }

    Describe 'ConvertTo-PodeSyslog' {
        BeforeAll {
            $PodeContext = @{
                Server = @{
                    ComputerName = 'localhost'
                    AppName      = 'Pode'
                }
            }
        }

        It 'Converts a log item to RFC5424 syslog format' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffK')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now
            $msg | Should -Be "<131>1 $($strNow) localhost Pode $($processId) - - example"
        }

        It 'Converts a log item to RFC5424 syslog format, with custom AppName' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffK')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -AppName 'CustomApp'
            $msg | Should -Be "<131>1 $($strNow) localhost CustomApp $($processId) - - example"
        }

        It 'Converts a log item to RFC5424 syslog format, with Facility' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffK')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -Facility 19
            $msg | Should -Be "<155>1 $($strNow) localhost Pode $($processId) - - example"
        }

        It 'Converts a log item to RFC5424 syslog format, with Tags' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffK')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id
            $tags = @{ tag1 = 'value1' }

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -Tags $tags
            $msg | Should -Be "<131>1 $($strNow) localhost Pode $($processId) - [tag1=`"value1`"] example"
        }

        It 'Converts a log item to RFC3164 syslog format' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('MMM dd HH:mm:ss')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -Format 'RFC3164'
            $msg | Should -Be "<131>$($strNow) localhost Pode[$($processId)]: example"
        }

        It 'Converts a log item to RFC3164 syslog format, with custom AppName' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('MMM dd HH:mm:ss')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -Format 'RFC3164' -AppName 'CustomApp'
            $msg | Should -Be "<131>$($strNow) localhost CustomApp[$($processId)]: example"
        }

        It 'Converts a log item to RFC3164 syslog format, with Facility' {
            $now = [datetime]::UtcNow
            $strNow = $now.ToString('MMM dd HH:mm:ss')
            $processId = [System.Diagnostics.Process]::GetCurrentProcess().Id

            $msg = ConvertTo-PodeSyslog -Message 'example' -Level 'Error' -Timestamp $now -Format 'RFC3164' -Facility 19
            $msg | Should -Be "<155>$($strNow) localhost Pode[$($processId)]: example"
        }
    }
}