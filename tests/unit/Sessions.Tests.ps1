[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Get-PodeSession' {
        Context 'Invalid parameters supplied' {
            It 'Throws null value error' {
                $PodeContext = @{
                    Server = @{
                        Sessions = @{
                            Name = $null
                        }
                    }
                }

                { Get-PodeSession } | Should -Throw -ErrorId 'ParameterArgumentValidationErrorEmptyStringNotAllowed,Test-PodeCookieSigned'
            }

            It 'Throws an empry string value error' {
                $PodeContext = @{
                    Server = @{
                        Sessions = @{
                            Name = [string]::Empty
                        }
                    }
                }

                { Get-PodeSession } | Should -Throw -ErrorId 'ParameterArgumentValidationErrorEmptyStringNotAllowed,Test-PodeCookieSigned'
            }
        }

        Context 'Valid parameters' {
            It 'Returns no session details for invalid sessionId' {
                $WebEvent = @{ Cookies = @{} }

                $PodeContext = @{
                    Server = @{
                        Cookies  = @{}
                        Sessions = @{
                            Name   = 'pode.sid'
                            Secret = 'key'
                            Info   = @{ 'Duration' = 60 }
                        }
                    }
                }

                $data = Get-PodeSession
                $data | Should -Be $null
            }

            It 'Returns no session details for invalid signed sessionId' {
                $cookie = [System.Net.Cookie]::new('pode.sid', 's:value.kPv88V5o2uJ29sqh2a7P/f3dxcg+JdZJZT3GTIE=')

                $WebEvent = @{ Cookies = @{
                        'pode.sid' = $cookie
                    }
                }

                $PodeContext = @{
                    Server = @{
                        Cookies  = @{}
                        Sessions = @{
                            Name   = 'pode.sid'
                            Secret = 'key'
                            Info   = @{ 'Duration' = 60 }
                        }
                    }
                }

                $data = Get-PodeSession
                $data | Should -Be $null
            }

            It 'Returns session details' {
                $cookie = [System.Net.Cookie]::new('pode.sid', 's:value.kPv88V50o2uJ29sqch2a7P/f3dxcg+J/dZJZT3GTJIE=')

                $WebEvent = @{ Cookies = @{
                        'pode.sid' = $cookie
                    }
                }

                $PodeContext = @{
                    Server = @{
                        Cookies  = @{}
                        Sessions = @{
                            Name   = 'pode.sid'
                            Secret = 'key'
                            Info   = @{ 'Duration' = 60 }
                        }
                    }
                }

                $data = Get-PodeSession
                $data | Should -Not -Be $null
                $data.Id | Should -Be 'value'
                $data.Name | Should -Be 'pode.sid'
            }
        }
    }

    Describe 'Set-PodeSessionDataHash' {
        Context 'Invalid parameters supplied' {
            It 'Throws null value error' {
                { Set-PodeSessionDataHash } | Should -Throw -ExpectedMessage $PodeLocale.noSessionToCalculateDataHashExceptionMessage #'*No session available*'
            }
        }

        Context 'Valid parameters' {
            It 'Sets a hash for no data' {
                $WebEvent = @{
                    Session = @{}
                }
                Set-PodeSessionDataHash
                $WebEvent.Session.Data | Should -Not -Be $null

                $crypto = [System.Security.Cryptography.SHA256]::Create()
                $hash = $crypto.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($WebEvent.Session.Data | ConvertTo-Json -Depth 10 -Compress)))
                $hash = [System.Convert]::ToBase64String($hash)

                $WebEvent.Session.DataHash | Should -Be $hash
            }

            It 'Sets a hash for data' {
                $WebEvent = @{
                    Session = @{ 'Data' = @{ 'Counter' = 2; } }
                }
                Set-PodeSessionDataHash
                $WebEvent.Session.Data | Should -Not -Be $null

                $crypto = [System.Security.Cryptography.SHA256]::Create()
                $hash = $crypto.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($WebEvent.Session.Data | ConvertTo-Json -Depth 10 -Compress)))
                $hash = [System.Convert]::ToBase64String($hash)

                $WebEvent.Session.DataHash | Should -Be $hash
            }
        }
    }

    Describe 'New-PodeSession' {
        BeforeAll {
            Mock 'Invoke-PodeScriptBlock' { return 'value' }
        }
        It 'Creates a new session object' {
            $WebEvent = @{
                Session = @{}
            }

            $PodeContext = @{
                Server = @{
                    Cookies  = @{}
                    Sessions = @{
                        Name       = 'pode.sid'
                        Secret     = 'key'
                        Info       = @{ 'Duration' = 60 }
                        GenerateId = {}
                    }
                }
            }

            $WebEvent.Session = New-PodeSession
            Set-PodeSessionDataHash

            $WebEvent.Session | Should -Not -Be $null
            $WebEvent.Session.Id | Should -Be 'value'
            $WebEvent.Session.Name | Should -Be 'pode.sid'
            $WebEvent.Session.Data.Count | Should -Be 0

            $crypto = [System.Security.Cryptography.SHA256]::Create()
            $hash = $crypto.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($WebEvent.Session.Data | ConvertTo-Json -Depth 10 -Compress)))
            $hash = [System.Convert]::ToBase64String($hash)

            $WebEvent.Session.DataHash | Should -Be $hash
        }
    }

    Describe 'Test-PodeSessionDataHash' {
        Context 'Valid parameters' {
            It 'Returns false for no hash set' {
                $WebEvent = @{
                    Session = @{}
                }
                Test-PodeSessionDataHash | Should -Be $false
            }

            It 'Returns false for invalid hash' {
                $WebEvent = @{
                    Session = @{ 'DataHash' = 'fake' }
                }
                Test-PodeSessionDataHash | Should -Be $false
            }

            It 'Returns true for a valid hash' {
                $WebEvent = @{
                    Session = @{
                        'Data' = @{ 'Counter' = 2; }
                    }
                }

                $crypto = [System.Security.Cryptography.SHA256]::Create()
                $hash = $crypto.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($WebEvent.Session.Data | ConvertTo-Json -Depth 10 -Compress)))
                $hash = [System.Convert]::ToBase64String($hash)
                $WebEvent.Session.DataHash = $hash

                Test-PodeSessionDataHash | Should -Be $true
            }

            It 'Returns false after data is modified' {
                $WebEvent = @{
                    Session = @{
                        Data = [hashtable]::Synchronized(@{ Counter = 1 })
                    }
                }

                Set-PodeSessionDataHash
                Test-PodeSessionDataHash | Should -Be $true

                $WebEvent.Session.Data.Counter = 2
                Test-PodeSessionDataHash | Should -Be $false
            }

            It 'Handles non-ICollection session data without SyncRoot' {
                $WebEvent = @{
                    Session = @{
                        Data = [pscustomobject]@{ Counter = 42 }
                    }
                }

                { Set-PodeSessionDataHash } | Should -Not -Throw
                Test-PodeSessionDataHash | Should -Be $true
            }

            It 'Does not throw under concurrent writes to Session.Data' {
                $shared = [hashtable]::Synchronized(@{ Init = 1 })
                $ctrl = [hashtable]::Synchronized(@{ Stop = $false })
                $ps = [powershell]::Create()
                $null = $ps.AddScript({
                        param($h, $c)
                        $i = 0
                        while (!$c.Stop) {
                            $h["k$($i % 40)"] = $i
                            if ($i -gt 40) { $h.Remove("k$(($i - 20) % 40)") }
                            $i++
                            if (($i % 50) -eq 0) { $null = [System.Threading.Thread]::Yield() }
                        }
                    }).AddArgument($shared).AddArgument($ctrl)
                $handle = $ps.BeginInvoke()

                try {
                    $WebEvent = @{ Session = @{ Data = $shared } }
                    $errors = 0
                    for ($j = 0; $j -lt 200; $j++) {
                        try { Set-PodeSessionDataHash }
                        catch { $errors++ }
                    }
                    $errors | Should -Be 0
                }
                finally {
                    $ctrl.Stop = $true
                    $null = $handle.AsyncWaitHandle.WaitOne(5000)
                    $ps.Dispose()
                }
            }
        }
    }

    Describe 'Get-PodeSessionInMemStore' {
        It 'Returns a valid storage object with a case-insensitive ConcurrentDictionary Memory store' {
            $store = Get-PodeSessionInMemStore
            $store | Should -Not -Be $null

            $members = @(($store | Get-Member).Name)
            $members.Contains('Memory' ) | Should -Be $true
            $members.Contains('Delete' ) | Should -Be $true
            $members.Contains('Get' ) | Should -Be $true
            $members.Contains('Set' ) | Should -Be $true

            $store.Memory | Should -BeOfType 'System.Collections.Concurrent.ConcurrentDictionary[string, object]'
        }

        It 'Sets, gets, expires, and deletes sessions case-insensitively' {
            $store = Get-PodeSessionInMemStore
            $PodeContext = @{
                Server = @{
                    Sessions = @{
                        Store = $store
                        Info  = @{ Scope = @{ IsBrowser = $true } }
                    }
                }
            }

            $future = [datetime]::UtcNow.AddMinutes(10)
            $past = [datetime]::UtcNow.AddMinutes(-1)

            & $store.Set 'Session-1' @{ Counter = 1 } $future
            (& $store.Get 'session-1').Counter | Should -Be 1
            (& $store.Get 'missing') | Should -BeNullOrEmpty
            (& $store.Get $null) | Should -BeNullOrEmpty

            # overwrites existing entry (e.g. -Extend)
            & $store.Set 'Session-1' @{ Counter = 2 } $future
            (& $store.Get 'SESSION-1').Counter | Should -Be 2

            # expired session is removed on Get
            & $store.Set 'Expired-1' @{ Counter = 9 } $past
            (& $store.Get 'Expired-1') | Should -BeNullOrEmpty
            $store.Memory.ContainsKey('Expired-1') | Should -BeFalse

            # Delete removes session
            & $store.Delete 'session-1'
            $store.Memory.ContainsKey('Session-1') | Should -BeFalse
            { & $store.Delete $null } | Should -Not -Throw
        }
    }

    Describe 'Set-PodeSessionInMemClearDown' {
        It 'Adds a new schedule for clearing down' {
            $PodeContext = @{
                'Schedules' = @{
                    Items = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
                }
            }
            Set-PodeSessionInMemClearDown
            $PodeContext.Schedules.Items.Count | Should -Be 1
            $PodeContext.Schedules.Items.ContainsKey('__pode_session_inmem_cleanup__') | Should -Be $true
        }

        It 'Removes expired and orphaned/expired-parent sessions while keeping valid ones' {
            $store = Get-PodeSessionInMemStore
            $PodeContext = @{
                Server    = @{
                    IsServerless = $false
                    Sessions     = @{
                        Store = $store
                    }
                }
                Schedules = @{
                    Items = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
                }
            }

            Set-PodeSessionInMemClearDown
            $cleanupScript = $PodeContext.Schedules.Items['__pode_session_inmem_cleanup__'].Script

            $future = [datetime]::UtcNow.AddMinutes(10)
            $past = [datetime]::UtcNow.AddMinutes(-1)

            & $store.Set 'valid-parent' @{ Metadata = @{} } $future
            & $store.Set 'valid-child' @{ Metadata = @{ Parent = 'valid-parent' } } $future
            & $store.Set 'expired-session' @{ Metadata = @{} } $past
            & $store.Set 'orphaned-child' @{ Metadata = @{ Parent = 'missing-parent' } } $future
            & $store.Set 'expired-parent' @{ Metadata = @{} } $past
            & $store.Set 'child-of-expired-parent' @{ Metadata = @{ Parent = 'expired-parent' } } $future

            & $cleanupScript

            $store.Memory.ContainsKey('valid-parent') | Should -BeTrue
            $store.Memory.ContainsKey('valid-child') | Should -BeTrue
            $store.Memory.ContainsKey('expired-session') | Should -BeFalse
            $store.Memory.ContainsKey('orphaned-child') | Should -BeFalse
            $store.Memory.ContainsKey('expired-parent') | Should -BeFalse
            $store.Memory.ContainsKey('child-of-expired-parent') | Should -BeFalse
        }

        It 'Does not throw Collection was modified under concurrent session writes during cleardown' {
            $store = Get-PodeSessionInMemStore
            $PodeContext = @{
                Server    = @{
                    IsServerless = $false
                    Sessions     = @{
                        Store = $store
                    }
                }
                Schedules = @{
                    Items = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([System.StringComparer]::InvariantCultureIgnoreCase)
                }
            }

            Set-PodeSessionInMemClearDown
            $cleanupScript = $PodeContext.Schedules.Items['__pode_session_inmem_cleanup__'].Script

            $ctrl = [hashtable]::Synchronized(@{ Stop = $false })
            $ps = $null
            $handle = $null

            try {
                $ps = [powershell]::Create()
                $null = $ps.AddScript({
                        param($mem, $c)
                        $i = 0
                        while (!$c.Stop) {
                            $expiry = if (($i % 3) -eq 0) { [datetime]::UtcNow.AddMinutes(-1) } else { [datetime]::UtcNow.AddMinutes(5) }
                            $mem["s$($i % 80)"] = [hashtable]::Synchronized(@{
                                    Data   = @{ Metadata = @{} }
                                    Expiry = $expiry
                                })
                            if ($i -ge 80) {
                                $null = $mem.TryRemove("s$(($i - 40) % 80)", [ref]$null)
                            }
                            $i++
                            if (($i % 50) -eq 0) { $null = [System.Threading.Thread]::Yield() }
                        }
                    }).AddArgument($store.Memory).AddArgument($ctrl)
                $handle = $ps.BeginInvoke()

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while (($store.Memory.Count -lt 30) -and !$handle.IsCompleted -and ($sw.ElapsedMilliseconds -lt 5000)) {
                    [System.Threading.Thread]::Sleep(5)
                }

                if ($handle.IsCompleted -and ($null -ne $ps.InvocationStateInfo.Reason)) {
                    throw $ps.InvocationStateInfo.Reason
                }

                if ($ps.HadErrors) {
                    throw "Writer runspace failed: $(($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join '; ')"
                }

                $store.Memory.Count | Should -BeGreaterOrEqual 30

                $errors = 0
                for ($j = 0; $j -lt 300; $j++) {
                    try {
                        & $cleanupScript
                    }
                    catch {
                        $errors++
                    }
                }
                $errors | Should -Be 0
            }
            finally {
                $ctrl.Stop = $true
                if ($null -ne $handle) {
                    $null = $handle.AsyncWaitHandle.WaitOne(5000)
                }
                if ($null -ne $ps) {
                    $ps.Dispose()
                }
            }
        }
    }

    Describe 'Set-PodeSession' {
        It 'Sets a new cookie on the response' {
            Mock Set-PodeCookie { }
            Mock Get-PodeSessionExpiry { return ([datetime]::UtcNow) }

            $WebEvent = @{
                Session = @{
                    'Name'   = 'name'
                    'Id'     = 'sessionId'
                    'Cookie' = @{}
                }
            }

            Set-PodeSession

            Should -Invoke Set-PodeCookie -Times 1 -Scope It
            Should -Invoke Get-PodeSessionExpiry -Times 1 -Scope It
        }
    }

    Describe 'Remove-PodeSession' {
        It 'Throws an error if sessions are not configured' {
            Mock Test-PodeSessionsEnabled { return $false }
            { Remove-PodeSession } | Should -Throw $PodeLocale.sessionsNotConfiguredExceptionMessage # Sessions have not been configured.
        }

        It 'Does nothing if there is no session' {
            Mock Test-PodeSessionsEnabled { return $true }
            Mock Remove-PodeAuthSession {}

            $WebEvent = @{}
            Remove-PodeSession

            Should -Invoke Remove-PodeAuthSession -Times 0 -Scope It
        }

        It 'Call removes the session' {
            Mock Test-PodeSessionsEnabled { return $true }
            Mock Remove-PodeAuthSession {}

            $WebEvent = @{ Session = @{} }
            Remove-PodeSession

            Should -Invoke Remove-PodeAuthSession -Times 1 -Scope It
        }
    }

    Describe 'Save-PodeSession' {
        It 'Throws an error if sessions are not configured' {
            Mock Test-PodeSessionsEnabled { return $false }
            { Save-PodeSession } | Should -Throw $PodeLocale.sessionsNotConfiguredExceptionMessage # Sessions have not been configured.
        }

        It 'Throws error if there is no session' {
            Mock Test-PodeSessionsEnabled { return $true }
            $WebEvent = @{}
            { Save-PodeSession } | Should -Throw -ExpectedMessage $PodeLocale.noSessionAvailableToSaveExceptionMessage # There is no session available to save.
        }

        It 'Call saves the session' {
            Mock Test-PodeSessionsEnabled { return $true }
            Mock Save-PodeSessionInternal {}

            $WebEvent = @{ Session = @{
                    Save = {}
                }
            }

            Save-PodeSession
            Should -Invoke Save-PodeSessionInternal -Times 1 -Scope It
        }
    }
}