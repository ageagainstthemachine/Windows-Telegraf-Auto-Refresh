#What the end-to-end tests share. They load this file with a dot.
#It changes the system and only works elevated in CI, never on someone's own PC.
#Set TELEGRAF_VERSION to test with another version of Telegraf.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param ()

$script:repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
#For Invoke-Program, which has a time limit
. (Join-Path $repo 'Update-TelegrafConfig.ps1')

$script:installDir = 'C:\Program Files\Telegraf'
$script:configDir = Join-Path $installDir 'config'
$script:currentConfig = Join-Path $configDir 'telegraf.conf'
$script:serviceKey = 'SYSTEM\CurrentControlSet\Services\telegraf'
$script:taskName = 'Telegraf Auto Refresh'
$script:powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$script:port = 18086
$script:url = "http://127.0.0.1:$port/api/v2/telegrafs/0123456789abcdef"
#Put together here, because Windows can log the text of a script, and the tests search the logs for the token
$script:token = "Test-Token_$([guid]::NewGuid().ToString('N'))=="
#To change the token to
$script:secondToken = "Second-Token_$([guid]::NewGuid().ToString('N'))=="
#Everything the scripts under test print
$script:printed = ''

$temp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$script:work = Join-Path $temp "end to end (a & b) $PID"
$script:served = Join-Path $work 'served.conf'
$script:metrics = Join-Path $work 'metrics.json'
$script:tokenFile = Join-Path $work 'token.txt'
$script:secondTokenFile = Join-Path $work 'second token.txt'
$script:job = $null

function Assert-CI
{
    if ($env:CI -ne 'true') { throw 'These tests install a service and create a user. They only run in CI.' }
}

function Wait-Until([scriptblock] $Condition, [int] $Seconds = 30)
{
    $limit = (Get-Date).AddSeconds($Seconds)
    do
    {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $limit)
    return $false
}

function Test-Port
{
    $client = New-Object Net.Sockets.TcpClient
    try { $client.Connect('127.0.0.1', $port); $true } catch { $false } finally { $client.Close() }
}

function Stop-ConfigServer
{
    if ($script:job) { Remove-Job $script:job -Force }
    $script:job = $null
    if (-not (Wait-Until { -not (Test-Port) })) { throw 'The fake config server does not stop.' }
}

#As a job, because Windows logs the command line of every new PowerShell, and this one gets the token
function Start-ConfigServer([string] $ServerToken = $token)
{
    Stop-ConfigServer
    $script:job = Start-Job -FilePath (Join-Path $PSScriptRoot 'FakeConfigServer.ps1') -ArgumentList $port, $ServerToken, $served
    if (-not (Wait-Until { Test-Port })) { throw 'The fake config server did not start.' }
}

#The marker shows which config Telegraf is running, and token_seen whether it has the token.
#With a dead output, the config passes every check, but Telegraf stops after 15 seconds because it can't connect.
function Set-ServedConfig([string] $Marker, [switch] $NoInput, [switch] $NoOutput, [switch] $DeadOutput)
{
    $text = "[agent]`r`n  interval = `"1s`"`r`n  flush_interval = `"1s`"`r`n"
    if (-not $NoInput)
    {
        $text += "[[inputs.internal]]`r`n  collect_memstats = false`r`n" +
        "  [inputs.internal.tags]`r`n    marker = `"$Marker`"`r`n    token_seen = `"`$INFLUX_TOKEN`"`r`n"
    }
    if (-not $NoOutput) { $text += "[[outputs.file]]`r`n  files = ['$metrics']`r`n  data_format = `"json`"`r`n" }
    if ($DeadOutput) { $text += "[[outputs.socket_writer]]`r`n  address = `"tcp://127.0.0.1:1`"`r`n" }
    [IO.File]::WriteAllText($served, $text)
}

#Whether Telegraf writes new metrics with this marker and token
function Test-Metric([string] $Marker, [string] $SeenToken = $token)
{
    #Older lines are skipped, because the same config can have run before
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Wait-Until {
        if (-not (Test-Path -LiteralPath $metrics)) { return $false }
        foreach ($line in Get-Content -LiteralPath $metrics -Tail 20)
        {
            if ($line -match "`"marker`":`"$Marker`",`"token_seen`":`"$SeenToken`"" -and $line -match '"timestamp":(\d+)' -and [long] $Matches[1] -ge $since) { return $true }
        }
        return $false
    }
}

#Runs a script the way a person or a scheduled task would, in a new PowerShell
function Invoke-Script([string] $Path, [string] $Arguments = '')
{
    Assert-CI
    $result = Invoke-Program $powershell "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path`" $Arguments" -Seconds 600
    Write-Host "> $(Split-Path -Leaf $Path) => $($result.ExitCode)`n$($result.Output)"
    $script:printed += $result.Output
    return $result
}

#Runs a script, and kills it as soon as the condition is true, like a power cut
function Stop-ScriptWhen([string] $Path, [string] $Arguments, [scriptblock] $Reached)
{
    Assert-CI
    $process = Start-Process $powershell "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path`" $Arguments" -WindowStyle Hidden -PassThru
    $null = $process.Handle
    $stopped = Wait-Until -Seconds 180 { $process.HasExited -or (& $Reached) }
    if (-not $stopped -or $process.HasExited) { throw "$(Split-Path -Leaf $Path) did not get to the point where it should be killed." }
    $process.Kill()
    $process.WaitForExit()
}
function Invoke-Installer([string] $ConfigUrl = $url, [string] $More = '')
{
    Invoke-Script (Join-Path $package 'Install-TelegrafAutoRefresh.ps1') "-ConfigUrl `"$ConfigUrl`" -TokenFile `"$tokenFile`" $More"
}

function Invoke-InstalledRefresh
{
    Invoke-Script (Join-Path $installDir 'Update-TelegrafConfig.ps1')
}

function Get-ServiceInfo
{
    Get-CimInstance Win32_Service -Filter "Name='telegraf'" -OperationTimeoutSec 20
}

function Get-RefreshTask
{
    Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
}

function Get-RefreshEvent([int] $Id)
{
    @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'TelegrafAutoRefresh'; Id = $Id; StartTime = $started } -ErrorAction SilentlyContinue)
}

#The installation as it is now, to see whether something has changed
function Get-Installation
{
    Get-ChildItem -LiteralPath $installDir -Recurse -Force -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)" }
    "token $((Get-ItemProperty "HKLM:\$serviceKey").Environment)"
    "start mode $((Get-ServiceInfo).StartMode)"
    $task = Get-RefreshTask
    "task every $($task.Triggers[0].Repetition.Interval), enabled: $($task.Settings.Enabled), limit: $($task.Settings.ExecutionTimeLimit)"
}

#Runs the script block while administrators can't create anything in a registry key. Opening the key for writing then fails,
#so a step that does so can be made to fail. Windows itself is an administrator, too, but doesn't need this right here.
function Use-DeniedKey([string] $Key, [scriptblock] $Script)
{
    Assert-CI
    $administrators = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'
    $rule = New-Object Security.AccessControl.RegistryAccessRule $administrators, 'CreateSubKey', 'Deny'
    $problem = $null
    $open = { [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Key, 'ReadWriteSubTree', 'ReadPermissions, ChangePermissions') }
    foreach ($change in 'AddAccessRule', 'RemoveAccessRuleSpecific')
    {
        $handle = & $open
        $acl = $handle.GetAccessControl('Access')
        $acl.$change($rule)
        $handle.SetAccessControl($acl)
        $handle.Close()
        if ($change -eq 'AddAccessRule') { try { & $Script } catch { $problem = $_ } }
    }
    if ($problem) { throw $problem }
}

#Keeps a file open while the script block runs. With 'None' nobody can read it, and with 'Read' nobody can replace it.
function Use-LockedFile([string] $Path, [string] $Share, [scriptblock] $Script)
{
    $handle = [IO.File]::Open($Path, 'Open', 'Read', $Share)
    try { & $Script }
    finally { $handle.Close() }
}

#Everything an installation could add to or remove from the system
function Get-Snapshot
{
    #Windows itself adds and removes services: for each user who signs in, and drivers that Defender only needs for a moment
    $temporary = '_[0-9a-f]{4,}$|^MpKsl|^KslD$'
    Get-CimInstance Win32_Service | Where-Object { $_.Name -notmatch $temporary } | ForEach-Object { "service $($_.Name)" }
    Get-ChildItem HKLM:\SYSTEM\CurrentControlSet\Services -Name | Where-Object { $_ -notmatch $temporary } | ForEach-Object { "service key $_" }
    Get-ChildItem HKLM:\SYSTEM\CurrentControlSet\Services\EventLog\Application -Name | ForEach-Object { "event source $_" }
    #Windows' own tasks are in subfolders, and change by themselves
    Get-ScheduledTask -TaskPath '\' -ErrorAction SilentlyContinue | ForEach-Object { "task $($_.TaskName)" }
    [Environment]::GetEnvironmentVariables('Machine').Keys | ForEach-Object { "machine variable $_" }
    Get-ChildItem -LiteralPath $env:ProgramFiles -Force | ForEach-Object { "program folder $($_.Name)" }
    Get-ChildItem -LiteralPath $installDir -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { "file $($_.FullName)" }
}

function Compare-Snapshot([string[]] $Before)
{
    Compare-Object $Before @(Get-Snapshot) | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }
}

#Removes everything an install can leave behind, so that a failed test doesn't affect the next context
function Reset-Machine
{
    if ($env:CI -ne 'true') { return }
    Get-RefreshTask | Unregister-ScheduledTask -Confirm:$false
    if (Get-Service telegraf -ErrorAction SilentlyContinue) { & sc.exe delete telegraf | Out-Null }
    Get-Process telegraf -ErrorAction SilentlyContinue | Stop-Process -Force
    foreach ($source in 'telegraf', 'TelegrafAutoRefresh')
    {
        Remove-Item "HKLM:\SYSTEM\CurrentControlSet\Services\EventLog\Application\$source" -Recurse -ErrorAction SilentlyContinue
    }
    $gone = Wait-Until {
        Remove-Item -LiteralPath $installDir -Recurse -Force -ErrorAction SilentlyContinue
        -not (Test-Path $installDir) -and -not (Get-Service telegraf -ErrorAction SilentlyContinue)
    }
    if (-not $gone) { throw 'Could not clean up the Telegraf installation.' }
    Remove-Item "HKLM:\$serviceKey" -Recurse -ErrorAction SilentlyContinue
}

#The release files, a token file, and the strictest logging
function Initialize-EndToEnd
{
    Assert-CI
    $script:started = Get-Date
    $null = New-Item -ItemType Directory -Path $work -Force
    #A line break at the end, as most editors add
    [IO.File]::WriteAllText($tokenFile, "$token`r`n")
    [IO.File]::WriteAllText($secondTokenFile, "$secondToken`r`n")

    #The files of a release, in a folder like the one a second download gets
    & (Join-Path $repo 'build\Build-Release.ps1')
    $release = Join-Path $work 'release (1)'
    Expand-Archive -Path (Join-Path $repo 'dist\*.zip') -DestinationPath $release
    $script:package = (Get-ChildItem $release -Directory).FullName
    $version = if ($env:TELEGRAF_VERSION) { $env:TELEGRAF_VERSION } else { '1.41.0' }
    Copy-Item -LiteralPath (& (Join-Path $repo 'build\Get-Telegraf.ps1') -Version $version) -Destination $package
    #As when it comes from a disc image, which must not keep the uninstaller from deleting its copy
    (Get-Item (Join-Path $package 'telegraf.exe')).IsReadOnly = $true

    #The strictest logging that a company can switch on. Windows then logs every value that is passed to a cmdlet,
    #in logs that ordinary users can read. The logs get more room, so that nothing is overwritten before it is searched.
    $script:policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell'
    $null = New-Item "$policy\ModuleLogging\ModuleNames", "$policy\ScriptBlockLogging" -Force
    Set-ItemProperty "$policy\ModuleLogging" EnableModuleLogging 1 -Type DWord
    Set-ItemProperty "$policy\ModuleLogging\ModuleNames" '*' '*'
    Set-ItemProperty "$policy\ScriptBlockLogging" EnableScriptBlockLogging 1 -Type DWord
    foreach ($log in 'Windows PowerShell', 'Microsoft-Windows-PowerShell/Operational') { & wevtutil.exe sl $log /ms:268435456 }
    Reset-Machine
}

function Complete-EndToEnd
{
    Stop-ConfigServer
    Reset-Machine
    if ($env:CI -eq 'true' -and $policy) { foreach ($key in 'ModuleLogging', 'ScriptBlockLogging') { Remove-Item "$policy\$key" -Recurse -ErrorAction SilentlyContinue } }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

#Searches everything that others could read for the tokens. The known text is one that the scripts have printed.
function Assert-TokenHidden([string[]] $ScriptNames, [string] $KnownEvent, [string] $KnownOutput)
{
    $logs = 'Application', 'System', 'Windows PowerShell', 'Microsoft-Windows-PowerShell/Operational', 'Microsoft-Windows-TaskScheduler/Operational'
    $events = foreach ($log in $logs)
    {
        #As XML, which has everything that is in an event
        Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $started } -ErrorAction SilentlyContinue | ForEach-Object {
            $xml = $_.ToXml()
            #These have the values passed to cmdlets, and errors. The tests pass the token around themselves, so only the scripts count.
            if ($_.Id -notin 800, 4100, 4103 -or $xml -match 'Host ?Application ?= ?[^\n]*(Install-TelegrafAutoRefresh|Update-TelegrafConfig)\.ps1') { $xml }
        }
    }
    #Shows that the values passed to cmdlets were logged
    foreach ($scriptName in $ScriptNames)
    {
        @($events -match "<EventID>4103</EventID>[\s\S]*ParameterBinding[\s\S]*$scriptName\.ps1").Count | Should -BeGreaterThan 0 -Because "$scriptName should be logged"
    }
    $places = @{
        'event logs'      = @{ Text = $events -join "`n"; Known = $KnownEvent }
        'script output'   = @{ Text = $printed; Known = $KnownOutput }
        'scheduled task'  = @{ Text = Export-ScheduledTask -TaskPath '\' -TaskName $taskName; Known = 'Update-TelegrafConfig.ps1' }
        'settings.json'   = @{ Text = Get-Content (Join-Path $installDir 'settings.json') -Raw; Known = $url }
        'service command' = @{ Text = (Get-ServiceInfo).PathName; Known = 'telegraf.exe' }
    }
    foreach ($place in $places.Keys)
    {
        #Finding something that is there shows that the search works
        $places[$place].Text.Contains($places[$place].Known) | Should -BeTrue -Because "the $place should contain $($places[$place].Known)"
        foreach ($secret in $token, $secondToken) { $places[$place].Text.Contains($secret) | Should -BeFalse -Because "the $place must not contain a token" }
    }
}
