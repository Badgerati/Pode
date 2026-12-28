[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Add-PodeAuthIIS finds the minimal PodeContext in the global scope')]
param(
    [Parameter(Mandatory = $true)]
    [string]
    $Repository,

    [int]
    $Workers = 16,

    # Worker i starts i * StaggerMs after the common start signal.
    [int]
    $StaggerMs = 0,

    # Drop the type Add-PodeAuthIIS registered, so every request compiles it again (control).
    [switch]
    $DropRegisteredType
)

# Runs in a throwaway process: the type cache Add-Type keeps is per process, and the
# workers' Add-Type is replaced by a counting proxy.
$ErrorActionPreference = 'Stop'
$src = Join-Path $Repository 'src'
Import-Module (Join-Path $src 'Pode.psm1') -Force

# One token handle per request, as IIS hands one to each request; the method closes it.
Add-Type -Namespace PodeTests -Name ProcessToken -MemberDefinition @'
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    // TOKEN_DUPLICATE | TOKEN_QUERY
    public static IntPtr Open() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x000A, out token)) {
            throw new System.ComponentModel.Win32Exception();
        }
        return token;
    }
'@

# The account's own domain counts as local here, so the method takes its local-account branch
# and, with -NoLocalCheck, queries no directory.
$domain = ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -split '\\')[0]
$global:PodeContext = @{
    Server = @{
        Authentications = @{ Methods = @{} }
        ComputerName    = $domain
        Logging         = @{ Logger = @{ IsErrorLoggingEnabled = $false } }
    }
}

Add-PodeAuthIIS -Name 'IIS' -Sessionless -NoGroups -NoLocalCheck
$auth = $PodeContext.Server.Authentications.Methods['IIS']
$options = @($auth.Arguments)[0]
$registered = $options.CloseHandleType
$dllImport = $null
if ($null -ne $registered) {
    $closeHandle = $registered.GetMethod('CloseHandle', [type[]]@([System.IntPtr]))
    $dllImport = @($closeHandle.GetCustomAttributes([System.Runtime.InteropServices.DllImportAttribute], $false))[0].Value
}
if ($DropRegisteredType) {
    $options.CloseHandleType = $null
}

# Request runspaces as Pode builds them (New-PodeRunspaceState), plus an Add-Type that counts the
# calls compiling Win32CloseHandle (importing Pode also calls Add-Type, for assemblies).
$calls = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$state = [initialsessionstate]::CreateDefault()
$state.ImportPSModule((Join-Path $src 'Pode.psm1'))
$state.ImportPSModule((Join-Path $src 'Pode.Internal.psm1'))
$state.Variables.Add([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new('PodeContext', $PodeContext, $null))
$state.Variables.Add([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new('PodeLocale', $PodeLocale, $null))
$state.Variables.Add([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new('AddTypeCalls', $calls, $null))
$state.Commands.Add([System.Management.Automation.Runspaces.SessionStateFunctionEntry]::new('Add-Type', 'if ($args -contains "Win32CloseHandle") { $AddTypeCalls.Enqueue("Win32CloseHandle") }; Microsoft.PowerShell.Utility\Add-Type @args'))

$ready = [System.Threading.CountdownEvent]::new($Workers)
$gate = [System.Threading.ManualResetEvent]::new($false)
$requests = foreach ($i in 0..($Workers - 1)) {
    $token = [PodeTests.ProcessToken]::Open().ToInt64().ToString('X')
    $ps = [powershell]::Create($state)
    $null = $ps.AddScript({
            param($Ready, $Gate, $Token, $Delay)
            $null = $Ready.Signal()
            $null = $Gate.WaitOne()
            if ($Delay -gt 0) { Start-Sleep -Milliseconds $Delay }
            $auth = $PodeContext.Server.Authentications.Methods['IIS']
            try {
                # the validator call Test-PodeAuthValidation makes for this method
                $out = @(Invoke-PodeScriptBlock -ScriptBlock $auth.ScriptBlock -Arguments (@($Token) + @($auth.Arguments)) -UsingVariables $auth.UsingVariables -Return -Splat)
                $result = @($out | Where-Object { $_ -is [hashtable] })[0]
                @{
                    Error    = $null
                    Closed   = @($out | Where-Object { $_ -is [bool] })
                    Username = $result.User.Username
                    Message  = $result.Message
                }
            }
            catch {
                @{ Error = $_.Exception.Message; Closed = @(); Username = $null; Message = $null }
            }
        }).AddArgument($ready).AddArgument($gate).AddArgument($token).AddArgument($i * $StaggerMs)
    @{ PowerShell = $ps; Handle = $ps.BeginInvoke() }
}

# every runspace has opened and imported Pode; release them together
$allReady = $ready.Wait(120000)
$null = $gate.Set()
if (!$allReady) {
    throw 'The request runspaces did not open within 120 seconds'
}
$results = foreach ($request in $requests) {
    try {
        @($request.PowerShell.EndInvoke($request.Handle))[0]
    }
    finally {
        $request.PowerShell.Dispose()
    }
}
$gate.Dispose()
$ready.Dispose()

$expectedUser = ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -split '\\')[-1]
[ordered]@{
    edition        = $PSVersionTable.PSEdition
    registeredType = $(if ($null -ne $registered) { $registered.FullName } else { $null })
    dllImport      = $dllImport
    addTypeCalls   = $calls.Count
    requests       = @($results).Count
    errors         = @($results | Where-Object { $null -ne $_.Error } | ForEach-Object { $_.Error } | Select-Object -Unique)
    failed         = @($results | Where-Object { $null -ne $_.Error }).Count
    closed         = @($results | Where-Object { ($_.Closed.Count -eq 1) -and ($_.Closed[0] -eq $true) }).Count
    authenticated  = @($results | Where-Object { $_.Username -eq $expectedUser }).Count
} | ConvertTo-Json -Compress
