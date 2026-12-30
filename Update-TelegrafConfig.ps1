#Requires -Version 5.1 -PSEdition Desktop
#Downloads the Telegraf config, and restarts Telegraf only if the config has changed and is valid.
#A scheduled task runs this as SYSTEM. To run it by hand, use a PowerShell window opened as administrator.
#
#Each result has an exit code. It is also written to the Application event log, from the source TelegrafAutoRefresh, with
#the event ID 1000 + the exit code. There is no event if nothing was done.
#  0  the config is up to date, or it was updated
#  1  unexpected error
#  2  the download failed
#  3  the new config is not valid
#  4  Telegraf did not stay running on the new config, so the previous one was put back
#  5  Telegraf is not running

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param (
    #Tries a config again that was rejected before (exit codes 3 and 4)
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

#The files in the config folder. Only administrators and SYSTEM can read them.
function Get-ConfigPath([string] $Root)
{
    $folder = Join-Path $Root 'config'
    @{
        #The config that Telegraf uses, and the one it used before
        Current  = "$folder\telegraf.conf"
        Previous = "$folder\telegraf.previous.conf"
        #A download that is still being checked
        New      = "$folder\telegraf.new.conf"
        #The last config that was rejected, and why and when
        Rejected = "$folder\telegraf.rejected.conf"
        Reason   = "$folder\telegraf.rejected.json"
        #Holds the hash of a new config from just before it is put in place until Telegraf has proven to run on it
        Unproven = "$folder\telegraf.unproven"
        #Each of these files is written under this name first
        Partial  = "$folder\telegraf.partial"
        Lock     = "$folder\refresh.lock"
    }
}

#Replaces the target in one step. Whatever happens, there is either the old or the new file, and it is complete.
function Move-File([string] $Path, [string] $Target)
{
    #[IO.File]::Replace takes two steps, and a power cut between them would leave no file at all. This part of .NET uses
    #the one Windows function that takes a single step.
    Add-Type -AssemblyName Microsoft.VisualBasic
    for ($try = 1; $true; $try++)
    {
        try { return [Microsoft.VisualBasic.FileIO.FileSystem]::MoveFile($Path, $Target, $true) }
        catch
        {
            #Another program, such as a backup or a virus scanner, can have one of the files open for a moment. Windows then
            #says 5, "access denied", for the target, and 32, "in use by another process", for the other one.
            if (($_.Exception.GetBaseException().HResult -band 0xFFFF) -notin 5, 32 -or $try -gt 10) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

#Writes the whole content to the disk under another name first, so that a power cut can't leave half a file
function Write-ConfigFile([string] $Path, [byte[]] $Content)
{
    $partial = Join-Path (Split-Path $Path) 'telegraf.partial'
    $stream = [IO.File]::Create($partial)
    try
    {
        $stream.Write($Content, 0, $Content.Length)
        $stream.Flush($true)
    }
    finally { $stream.Close() }
    Move-File $partial $Path
}

function Remove-ConfigFile([string[]] $Path)
{
    foreach ($file in $Path) { [IO.File]::Delete($file) }
}

function Get-ContentHash([byte[]] $Content)
{
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha256.ComputeHash($Content)).Replace('-', '') }
    finally { $sha256.Dispose() }
}

#Says whether the file exists and has the content with this hash
function Test-ContentHash([string] $Path, [string] $Hash)
{
    [IO.File]::Exists($Path) -and (Get-ContentHash ([IO.File]::ReadAllBytes($Path))) -eq $Hash
}

#Only one refresh at a time. The lock is a file in the restricted folder, because any user could take a named mutex
#and block the refresh with it. Windows removes the file when the refresh ends, however it ends.
#Waits long enough for a refresh that restarts Telegraf on a new config, and then again on the previous one.
function Open-RefreshLock([string] $Path, [int] $Seconds = 300)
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
            if ((Get-Date) -gt $limit) { if ($reason -eq 32) { throw 'Another refresh or an installation is still running.' } else { throw } }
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

#State, StartMode and ProcessId of the service. These texts are the same in every display language.
function Get-TelegrafState([string] $Name)
{
    $service = Get-CimInstance Win32_Service -Filter "Name='$Name'"
    if (-not $service) { throw "The service $Name is not installed." }
    return $service
}

#Windows refuses to stop a service that is still starting
function Wait-TelegrafStart([string] $Name)
{
    for ($second = 0; $second -lt 60 -and (Get-TelegrafState $Name).State -eq 'Start Pending'; $second++) { Start-Sleep -Seconds 1 }
}

function Stop-Telegraf([string] $Name)
{
    Wait-TelegrafStart $Name
    $service = Get-Service $Name
    try
    {
        if ($service.Status -notin 'Stopped', 'StopPending') { $service.Stop() }
        #Telegraf first sends its last metrics, which takes a while if the server doesn't answer
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(120))
    }
    catch { throw (New-Failure 5 "Telegraf could not be stopped: $($_.Exception.GetBaseException().Message)") }
    finally { $service.Dispose() }
}

#Telegraf says it is running before it has tried its outputs. If one can't connect, it waits 15 seconds, tries once more,
#and then stops. So this watches it for a minute, in which it must stay the same process.
function Start-Telegraf([string] $Name, [int] $WatchSeconds = 60)
{
    $service = Get-Service $Name
    try { $service.Start() }
    catch { throw (New-Failure 5 "Telegraf could not be started: $($_.Exception.GetBaseException().Message)") }
    finally { $service.Dispose() }
    Wait-TelegrafStart $Name
    $started = Get-TelegrafState $Name
    for ($second = 0; $second -le $WatchSeconds; $second++)
    {
        $now = Get-TelegrafState $Name
        if ($now.State -ne 'Running' -or $now.ProcessId -ne $started.ProcessId)
        {
            throw (New-Failure 5 "Telegraf stopped again $second seconds after it was started. The Application event log can have the reason, from the source $Name.")
        }
        if ($second -lt $WatchSeconds) { Start-Sleep -Seconds 1 }
    }
}

function Restart-Telegraf([string] $Name)
{
    Stop-Telegraf $Name
    Start-Telegraf $Name
}

#Remembers a rejected config, so that the next refresh doesn't try it again. The reason goes last, because it is what counts.
function Save-Rejection([hashtable] $Paths, [byte[]] $Config, [int] $ExitCode)
{
    Write-ConfigFile $Paths.Rejected $Config
    $reason = ConvertTo-Json @{ hash = Get-ContentHash $Config; exitCode = $ExitCode; time = [DateTime]::UtcNow.ToString('o') }
    Write-ConfigFile $Paths.Reason ([Text.Encoding]::UTF8.GetBytes($reason))
}

#Returns why this config was rejected before, or nothing if it should be tried
function Get-Rejection([hashtable] $Paths, [byte[]] $Config)
{
    try
    {
        $reason = [IO.File]::ReadAllText($Paths.Reason) | ConvertFrom-Json
        $time = [DateTime]::Parse($reason.time, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind')
    }
    #Missing or damaged. Trying the config again does no harm.
    catch { return }
    if ($reason.hash -ne (Get-ContentHash $Config) -or $reason.exitCode -notin 3, 4) { return }
    #After a day it gets another chance, because the cause can be gone without a change of the config: the server that Telegraf
    #sends to was down, or a file that the config names was missing. A time in the future means that the clock was set back.
    $hours = ([DateTime]::UtcNow - $time).TotalHours
    if ($hours -lt 0 -or $hours -ge 24) { return }
    return $reason
}

#Puts a new config in place, not proven yet. If this is interrupted, Resume-Config can tell how far it got.
function Set-NewConfig([hashtable] $Paths, [byte[]] $Config)
{
    Remove-ConfigFile $Paths.Reason, $Paths.Rejected
    #The previous config stays if there is nothing better: if the current one is missing, or isn't proven. The installer can
    #get here with one that isn't, while the service is disabled.
    if ([IO.File]::Exists($Paths.Current) -and -not [IO.File]::Exists($Paths.Unproven))
    {
        Write-ConfigFile $Paths.Previous ([IO.File]::ReadAllBytes($Paths.Current))
    }
    Write-ConfigFile $Paths.Unproven ([Text.Encoding]::ASCII.GetBytes((Get-ContentHash $Config)))
    Write-ConfigFile $Paths.Current $Config
}

#Restarts Telegraf on the new config that was put in place, and goes back to the previous one if it doesn't stay running
function Confirm-NewConfig([hashtable] $Paths, [string] $Name)
{
    $config = [IO.File]::ReadAllBytes($Paths.Current)
    #If it is already saved as rejected, it has failed before, and going back was interrupted
    if (-not (Test-ContentHash $Paths.Rejected (Get-ContentHash $config)))
    {
        #If Telegraf can't be stopped, that is not the fault of the new config. The next refresh goes on from here.
        Stop-Telegraf $Name
        try
        {
            Start-Telegraf $Name
            Remove-ConfigFile $Paths.Unproven
            return
        }
        catch
        {
            if ($_.Exception.GetBaseException().Data['ExitCode'] -ne 5) { throw }
            Write-Host "$($_.Exception.GetBaseException().Message) Going back to the previous config..."
        }
        if (-not [IO.File]::Exists($Paths.Previous))
        {
            Remove-ConfigFile $Paths.Unproven
            throw (New-Failure 5 'Telegraf did not stay running on the new config, and there is no previous one to go back to.')
        }
        Write-ConfigFile $Paths.Rejected $config
    }
    Write-ConfigFile $Paths.Current ([IO.File]::ReadAllBytes($Paths.Previous))
    Confirm-PreviousConfig $Paths $Name
}

#The last part of going back: the previous config is in place again, and Telegraf still has to run on it.
#This always ends in an error, because the new config was not used.
function Confirm-PreviousConfig([hashtable] $Paths, [string] $Name)
{
    Stop-Telegraf $Name
    try { Start-Telegraf $Name }
    catch
    {
        if ($_.Exception.GetBaseException().Data['ExitCode'] -ne 5) { throw }
        #Then the new config isn't to blame, so it is not remembered, and the next refresh tries it again
        Remove-ConfigFile $Paths.Rejected
        Remove-ConfigFile $Paths.Unproven
        throw (New-Failure 5 "Telegraf does not stay running on the new config, and not on the previous one either, which is in place again.`r`n$($_.Exception.GetBaseException().Message)")
    }
    Save-Rejection $Paths ([IO.File]::ReadAllBytes($Paths.Rejected)) 4
    Remove-ConfigFile $Paths.Unproven
    throw (New-Failure 4 "The new config is kept in $($Paths.Rejected). It is tried again when it changes, after 24 hours, or with -Force.")
}

#Finishes what a refresh was doing when it was interrupted, such as by a power cut. Returns whether there was something to finish.
function Resume-Config([hashtable] $Paths, [string] $Name)
{
    if (-not [IO.File]::Exists($Paths.Unproven)) { return $false }
    $hash = [IO.File]::ReadAllText($Paths.Unproven)
    if (Test-ContentHash $Paths.Current $hash) { Confirm-NewConfig $Paths $Name; return $true }
    if (Test-ContentHash $Paths.Rejected $hash) { Confirm-PreviousConfig $Paths $Name }
    #Interrupted just before the new config was put in place, so nothing has changed
    Remove-ConfigFile $Paths.Unproven
    return $false
}

function Write-RefreshEvent([int] $ExitCode, [string] $Message)
{
    $type = switch ($ExitCode) { 0 { 'Information' } 2 { 'Warning' } default { 'Error' } }
    [Diagnostics.EventLog]::WriteEntry('TelegrafAutoRefresh', $Message, $type, 1000 + $ExitCode)
}

#One refresh. Returns the exit code.
function Invoke-Refresh([string] $Root = $PSScriptRoot, [switch] $Force)
{
    $paths = Get-ConfigPath $Root
    $token = ''
    $lock = $null
    $code = 0
    $log = $false
    #What was done before the download, and why Telegraf isn't running if it could not be started
    $before = ''
    $down = ''
    try
    {
        $lock = Open-RefreshLock $paths.Lock
        $settings = Get-Content -LiteralPath (Join-Path $Root 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $name = $settings.serviceName
        if ((Get-TelegrafState $name).StartMode -eq 'Disabled') { $message = 'The Telegraf service is disabled, so nothing was done.' }
        else
        {
            #First everything that doesn't need the server, because that can be down
            Wait-TelegrafStart $name
            if (Resume-Config $paths $name)
            {
                $log = $true
                $before = "An interrupted update was finished, and Telegraf was restarted.`r`n"
            }
            elseif ((Get-TelegrafState $name).State -ne 'Running')
            {
                try
                {
                    Restart-Telegraf $name
                    $log = $true
                    $before = "Telegraf was not running, and was started.`r`n"
                }
                catch
                {
                    #The server may have a config that Telegraf does run on, so this goes on
                    $down = $_.Exception.GetBaseException()
                    if ($down.Data['ExitCode'] -ne 5) { throw }
                    $down = $down.Message
                }
            }

            $url = Assert-ConfigUrl $settings.configUrl
            $token = Get-ServiceToken $name
            $config = Get-RemoteConfig $url $token
            if (Test-ContentHash $paths.Current (Get-ContentHash $config))
            {
                #If the server gets the rejected config again after this, that is a change
                Remove-ConfigFile $paths.Reason, $paths.Rejected
                $message = 'The config has not changed.'
            }
            elseif (-not $Force -and ($rejection = Get-Rejection $paths $config))
            {
                $code = [int] $rejection.exitCode
                $message = "The server still has the config that was rejected before, so it was skipped. It is tried again when it changes, after 24 hours, or with -Force."
            }
            else
            {
                try
                {
                    Write-ConfigFile $paths.New $config
                    Assert-ConfigLoad (Join-Path $Root 'telegraf.exe') $paths.New
                    Assert-Plugin $config
                }
                catch
                {
                    if ($_.Exception.GetBaseException().Data['ExitCode'] -eq 3) { Save-Rejection $paths $config 3 }
                    throw
                }
                $log = $true
                Set-NewConfig $paths $config
                Confirm-NewConfig $paths $name
                $down = ''
                $message = 'The config was updated, and Telegraf was restarted.'
            }
            if ($down) { throw (New-Failure 5 $message) }
        }
    }
    catch
    {
        $log = $true
        $problem = $_.Exception.GetBaseException()
        $code = if ($problem.Data['ExitCode']) { $problem.Data['ExitCode'] } else { 1 }
        $what = switch ($code)
        {
            2 { 'The config could not be downloaded. Telegraf keeps the one it has.' }
            3 { 'The new config was rejected. Telegraf keeps the one it has.' }
            4 { 'Telegraf did not stay running on the new config, so the previous one was put back.' }
            5 { 'Telegraf is not running as it should.' }
            default { 'The refresh failed.' }
        }
        $message = "$what`r`n$($problem.Message)"
        #That Telegraf isn't running matters more than what is wrong with the download
        if ($down -and $code -ne 4)
        {
            $message = "Telegraf is not running, and could not be started.`r`n$down`r`n$($problem.Message)"
            $code = 5
        }
    }
    finally
    {
        if ($lock)
        {
            #If this fails, the next refresh overwrites and removes them
            try { Remove-ConfigFile $paths.New, $paths.Partial }
            catch { Write-Host "A temporary file could not be removed: $($_.Exception.GetBaseException().Message)" }
            $lock.Close()
        }
    }

    $message = $before + $message
    #No message should ever contain the token. This makes sure.
    if ($token) { $message = $message.Replace($token, '(token)') }
    Write-Host $message
    if ($log)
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
    try { $exitCode = Invoke-Refresh -Force:$Force }
    finally { $env:PSModulePath = $modulePath }
    exit $exitCode
}
