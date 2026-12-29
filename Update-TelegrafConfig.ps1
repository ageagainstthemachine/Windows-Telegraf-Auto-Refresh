#Requires -Version 5.1 -PSEdition Desktop
#Downloads the Telegraf config, and restarts Telegraf only if the config has changed and is valid.
#A scheduled task runs this as SYSTEM. To run it by hand, use a PowerShell window opened as administrator.
#
#Each result has an exit code. All but "nothing changed" are also written to the Application event log, from the
#source TelegrafAutoRefresh, with the event ID 1000 + the exit code:
#  0  the config is up to date (no event), or it was updated
#  1  unexpected error
#  2  the download failed
#  3  the config was rejected
#  4  reserved for going back to the previous config
#  5  Telegraf is not running

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Force')]
param (
    #Tries a config again that was rejected before. For now every refresh does that, so this changes nothing yet.
    [switch] $Force
)
$ErrorActionPreference = 'Stop'

#An error with the exit code that belongs to it. Any other error ends in exit code 1.
function New-Failure([int] $ExitCode, [string] $Message)
{
    $failure = New-Object InvalidOperationException $Message
    $failure.Data['ExitCode'] = $ExitCode
    return $failure
}

#Returns the URL if it is one the token may be sent to
function Assert-ConfigUrl([string] $Url)
{
    $uri = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref] $uri) -or $uri.Scheme -notin 'http', 'https' -or -not $uri.Host)
    {
        throw 'The config URL must be a complete address that starts with https:// or http://.'
    }
    #Everyone on the computer can read the URL, so it must not hold anything secret. The messages don't repeat it.
    if ($uri.UserInfo) { throw 'The config URL must not contain a user name or password.' }
    if ($Url -match '[?#]') { throw 'The config URL must not contain a question mark or a number sign.' }
    return $uri.AbsoluteUri
}

#Returns the config as the exact bytes the server sent
function Get-RemoteConfig([string] $Url, [string] $Token, [int] $MaxBytes = 5MB, [int] $Seconds = 60)
{
    #TLS 1.3 can only be asked for where Windows has it, from Windows 11 and Server 2022
    $protocols = [Net.SecurityProtocolType]::Tls12
    if ([Environment]::OSVersion.Version.Build -ge 20348) { $protocols = $protocols -bor 12288 }
    [Net.ServicePointManager]::SecurityProtocol = $protocols
    #In case something in this PowerShell session has turned off the certificate check
    [Net.ServicePointManager]::ServerCertificateValidationCallback = $null

    $clock = [Diagnostics.Stopwatch]::StartNew()
    $response = $null
    try
    {
        $request = [Net.HttpWebRequest] [Net.WebRequest]::Create($Url)
        #The token must only go to the configured server: no redirects, and no proxy
        $request.AllowAutoRedirect = $false
        $request.Proxy = $null
        $request.KeepAlive = $false
        $request.Timeout = $Seconds * 1000
        $request.ReadWriteTimeout = 10000
        $request.Accept = 'application/toml'
        $request.Headers['Authorization'] = "Token $Token"

        $response = $request.GetResponse()
        $status = [int] $response.StatusCode
        if ($status -ge 300 -and $status -lt 400)
        {
            throw (New-Failure 2 "The server answered with a redirect ($status), which is not followed. Use the address it redirects to as the config URL.")
        }
        if ($status -ne 200) { throw (New-Failure 2 "The server answered with status $status instead of the config.") }

        $stream = $response.GetResponseStream()
        $content = New-Object IO.MemoryStream
        $buffer = New-Object byte[] 65536
        while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0)
        {
            $content.Write($buffer, 0, $count)
            if ($content.Length -gt $MaxBytes) { throw (New-Failure 2 "The server sent more than $MaxBytes bytes.") }
            if ($clock.Elapsed.TotalSeconds -gt $Seconds) { throw (New-Failure 2 "The download took more than $Seconds seconds.") }
        }
        #HttpWebRequest doesn't report a connection that closes too early
        if ($response.ContentLength -ge 0 -and $content.Length -ne $response.ContentLength)
        {
            throw (New-Failure 2 'The connection closed before the whole config had arrived.')
        }
        #The comma keeps PowerShell from returning the bytes one by one
        return , $content.ToArray()
    }
    catch
    {
        $problem = $_.Exception.GetBaseException()
        if ($problem.Data['ExitCode']) { throw $problem }
        #Only the number of an error answer is reported, as the text comes from the server
        $refused = if ($problem -is [Net.WebException]) { $problem.Response }
        $reason = if ($refused)
        {
            $status = [int] $refused.StatusCode
            $refused.Close()
            $hint = switch ($status)
            {
                401 { ' The token is wrong, or may not read this config.' }
                404 { ' There is no config at this address, or the token may not read it.' }
            }
            "The server answered with status $status.$hint"
        }
        else { $problem.Message }
        throw (New-Failure 2 $reason)
    }
    finally { if ($response) { $response.Close() } }
}

#Telegraf's own check accepts a config without inputs or outputs, but Telegraf refuses to run on one.
#This looks for section headers such as [[inputs.cpu]], after removing the comments and strings that could contain
#that text. A few rare forms that Telegraf accepts are not recognised, such as inputs = { cpu = {} }. They are rejected.
function Assert-Plugin([byte[]] $Config)
{
    $text = [Text.Encoding]::UTF8.GetString($Config).TrimStart([char] 0xFEFF)
    $stringsAndComments = '"""(?:\\[\s\S]|[^\\])*?"""(?!")', "'''[\s\S]*?'''(?!')", '"(?:\\.|[^"\\\r\n])*"', "'[^'\r\n]*'", '#[^\r\n]*' -join '|'
    $text = [regex]::Replace($text, $stringsAndComments, '""')
    #Older configs can say "plugins" instead of "inputs"
    foreach ($kind in @{ Name = 'inputs'; Pattern = 'inputs|plugins' }, @{ Name = 'outputs'; Pattern = 'outputs' })
    {
        if ($text -cnotmatch "(?m)^[ \t]*\[{1,2}[ \t]*(?:$($kind.Pattern))[ \t]*\.[ \t]*(?:[\w-]+|`"`")")
        {
            throw (New-Failure 3 "The config has no $($kind.Name), so Telegraf would not run on it.")
        }
    }
}

#Runs a program without a window and with a time limit
function Invoke-Program([string] $File, [string] $Arguments, [int] $Seconds = 60)
{
    $start = New-Object Diagnostics.ProcessStartInfo $File, $Arguments
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.WorkingDirectory = [Environment]::SystemDirectory
    $process = [Diagnostics.Process]::Start($start)
    try
    {
        #Both are read while it runs, because a program stops when nobody empties a full pipe
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($Seconds * 1000))
        {
            $process.Kill()
            throw "$(Split-Path -Leaf $File) did not finish within $Seconds seconds."
        }
        New-Object PSObject -Property @{ ExitCode = $process.ExitCode; Output = "$($output.Result)$($errors.Result)" }
    }
    finally { $process.Dispose() }
}

#What Telegraf prints is not passed on, because it can quote the config
function Assert-ConfigLoad([string] $Telegraf, [string] $Path)
{
    if ((Invoke-Program $Telegraf "config check --config `"$Path`"").ExitCode -ne 0)
    {
        throw (New-Failure 3 'The config is not valid: it does not pass "telegraf config check".')
    }
}

#Written through to the disk, so that a power cut can't leave an empty file in place of the config
function Write-ConfigFile([string] $Path, [byte[]] $Config)
{
    $stream = [IO.File]::Create($Path)
    try
    {
        $stream.Write($Config, 0, $Config.Length)
        $stream.Flush($true)
    }
    finally { $stream.Close() }
}

function Test-SameContent([string] $Path, [byte[]] $Config)
{
    [IO.File]::Exists($Path) -and [Linq.Enumerable]::SequenceEqual([byte[]] [IO.File]::ReadAllBytes($Path), $Config)
}

#Only one refresh at a time. The lock is a file in the restricted folder, because any user could take a named mutex
#and block the refresh with it. Windows removes the file when the refresh ends, however it ends.
function Open-RefreshLock([string] $Path, [int] $Seconds = 60)
{
    $limit = (Get-Date).AddSeconds($Seconds)
    while ($true)
    {
        try { return [IO.File]::Create($Path, 1, [IO.FileOptions]::DeleteOnClose) }
        catch
        {
            #32 is "in use by another process", and 5 is "access denied", which Windows also says while the other refresh
            #is just removing the file. Anything else won't go away by waiting.
            $reason = $_.Exception.GetBaseException().HResult -band 0xFFFF
            if ($reason -notin 5, 32) { throw }
            if ((Get-Date) -gt $limit) { if ($reason -eq 32) { throw 'Another refresh is still running.' } else { throw } }
            Start-Sleep -Milliseconds 500
        }
    }
}

#The token is kept where only the Telegraf service, SYSTEM and administrators can read it
function Get-ServiceToken([string] $Name)
{
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Services\$Name")
    if (-not $key) { throw "The service $Name is not installed." }
    #Never pass the token to a cmdlet, not even through a pipeline. With module logging on, Windows writes everything
    #that cmdlets get to a log that ordinary users can read.
    try { $line = @(@($key.GetValue('Environment')) -like 'INFLUX_TOKEN=?*')[0] }
    finally { $key.Close() }
    if (-not $line) { throw "The service $Name has no token." }
    return $line.Substring('INFLUX_TOKEN='.Length)
}

function Test-TelegrafRunning([string] $Name)
{
    (Get-Service $Name).Status -eq 'Running'
}

#Also starts Telegraf if it is stopped
function Restart-Telegraf([string] $Name)
{
    $service = Get-Service $Name
    try
    {
        if ($service.Status -ne 'Stopped')
        {
            $service.Stop()
            #Telegraf first sends its last metrics, which takes a while if the server doesn't answer
            $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(120))
        }
        $service.Start()
        $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(60))
    }
    catch { throw (New-Failure 5 "Telegraf could not be restarted: $($_.Exception.GetBaseException().Message)") }
    finally { $service.Dispose() }
    #Telegraf says it is running before it has tried its inputs and outputs, so look again a little later
    Start-Sleep -Seconds 10
    if (-not (Test-TelegrafRunning $Name)) { throw (New-Failure 5 'Telegraf stopped again right after it was started.') }
}

function Write-RefreshEvent([int] $ExitCode, [string] $Message)
{
    $type = switch ($ExitCode) { 0 { 'Information' } 2 { 'Warning' } default { 'Error' } }
    [Diagnostics.EventLog]::WriteEntry('TelegrafAutoRefresh', $Message, $type, 1000 + $ExitCode)
}

#One refresh. Returns the exit code.
function Invoke-Refresh([string] $Root = $PSScriptRoot)
{
    $telegraf = Join-Path $Root 'telegraf.exe'
    $folder = Join-Path $Root 'config'
    $current = Join-Path $folder 'telegraf.conf'
    $previous = Join-Path $folder 'telegraf.previous.conf'
    $new = Join-Path $folder 'telegraf.new.conf'
    $token = ''
    $lock = $null
    $code = 0
    $changed = $false
    try
    {
        $lock = Open-RefreshLock (Join-Path $folder 'refresh.lock')
        $settings = Get-Content -LiteralPath (Join-Path $Root 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $url = Assert-ConfigUrl $settings.configUrl
        $token = Get-ServiceToken $settings.serviceName
        $config = Get-RemoteConfig $url $token
        $running = Test-TelegrafRunning $settings.serviceName

        if (Test-SameContent $current $config) { $message = 'The config has not changed.' }
        else
        {
            Write-ConfigFile $new $config
            Assert-ConfigLoad $telegraf $new
            Assert-Plugin $config
            #One step for Windows, so there is always a complete config in place. The old one becomes the previous one.
            if ([IO.File]::Exists($current)) { [IO.File]::Replace($new, $current, $previous) }
            else { [IO.File]::Move($new, $current) }
            $changed = $true
            $message = 'The config was updated.'
            if ($running)
            {
                Restart-Telegraf $settings.serviceName
                $message = 'The config was updated, and Telegraf was restarted.'
            }
        }
        if (-not $running) { throw (New-Failure 5 "$message Telegraf is not running, and was not started.") }
    }
    catch
    {
        $problem = $_.Exception.GetBaseException()
        $code = if ($problem.Data['ExitCode']) { $problem.Data['ExitCode'] } else { 1 }
        $what = switch ($code)
        {
            2 { 'The config could not be downloaded. Telegraf was left as it is.' }
            3 { 'The new config was rejected. Telegraf was left as it is.' }
            5 { 'Telegraf is not running.' }
            default { 'The refresh failed.' }
        }
        $message = "$what`r`n$($problem.Message)"
        if ($changed -and $code -eq 5) { $message += "`r`nThe config from before this refresh is in $previous." }
    }
    finally
    {
        if ($lock)
        {
            [IO.File]::Delete($new)
            $lock.Close()
        }
    }

    #No message should ever contain the token. This makes sure.
    if ($token) { $message = $message.Replace($token, '(token)') }
    Write-Host $message
    if ($changed -or $code -ne 0)
    {
        try { Write-RefreshEvent $code $message }
        catch { Write-Host "This could not be written to the event log: $($_.Exception.GetBaseException().Message)" }
    }
    return $code
}

#The installer and the tests load this file with a dot, to use its functions
if ($MyInvocation.InvocationName -ne '.')
{
    $user = [Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
    {
        Write-Host 'Run this in a PowerShell window that was opened with "Run as administrator".'
        exit 1
    }
    #As SYSTEM, only load modules that belong to Windows, not from other folders in the search path
    $modulePath = $env:PSModulePath
    $env:PSModulePath = "$PSHOME\Modules"
    try { $exitCode = Invoke-Refresh }
    finally { $env:PSModulePath = $modulePath }
    exit $exitCode
}
