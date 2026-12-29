#Requires -Version 5.1 -PSEdition Desktop
#Installs Telegraf as a Windows service with a config from InfluxDB 2, and a scheduled task that keeps the config up to date.
#Run it as administrator, or double-click Install.cmd. The exit code is 0 on success and 1 on failure.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param (
    #Address of the config, such as https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef
    [Parameter(Mandatory = $true)] [string] $ConfigUrl,
    #A file that holds only the InfluxDB token. Without it, the script asks for the token.
    [string] $TokenFile,
    #The telegraf.exe to install. By default, the one in the same folder as this script.
    [string] $TelegrafPath,
    [ValidateRange(5, 1440)] [int] $RefreshMinutes = 60
)
$ErrorActionPreference = 'Stop'
#As administrator, only load modules that belong to Windows. The user's own folder with modules comes first otherwise, and
#programs without administrator rights can change what is in it. This comes before anything that loads a module.
$modulePath = $env:PSModulePath
$env:PSModulePath = "$PSHOME\Modules"
#Not set as a default above, because Windows PowerShell doesn't know the folder of the script yet at that point
if (-not $TelegrafPath) { $TelegrafPath = "$PSScriptRoot\telegraf.exe" }

$serviceName = 'telegraf'
$taskName = 'Telegraf Auto Refresh'
$eventSource = 'TelegrafAutoRefresh'
$serviceKey = "SYSTEM\CurrentControlSet\Services\$serviceName"
$installDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Telegraf'
$configDir = Join-Path $installDir 'config'
$config = Join-Path $configDir 'telegraf.conf'
$telegraf = Join-Path $installDir 'telegraf.exe'
$scripts = 'Update-TelegrafConfig.ps1', 'Uninstall-TelegrafAutoRefresh.ps1', 'Uninstall.cmd'

#SIDs instead of names, because the names depend on the display language
$system = New-Object Security.Principal.SecurityIdentifier 'S-1-5-18'
$administrators = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'
$users = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-545'

#Creates a folder that only administrators and SYSTEM can change. The access rules are on it from the start, because
#someone who opens it before it is restricted would keep that access.
function New-RestrictedFolder([string] $Path, [switch] $UsersCanRead)
{
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($administrators)
    foreach ($account in $system, $administrators)
    {
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $account, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    if ($UsersCanRead)
    {
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $users, 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    $null = [IO.Directory]::CreateDirectory($Path, $acl)
}

#The same for the registry key of the service, which will hold the token
function New-RestrictedKey([string] $Path)
{
    $acl = New-Object Security.AccessControl.RegistrySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($account in $system, $administrators)
    {
        $acl.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule $account, 'FullControl', 'ContainerInherit', 'None', 'Allow'))
    }
    $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($Path, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, $acl)
    $key.Close()
}

function Set-ServiceToken([string] $Token)
{
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($serviceKey, $true)
    try { $key.SetValue('Environment', [string[]] @("INFLUX_TOKEN=$Token"), [Microsoft.Win32.RegistryValueKind]::MultiString) }
    finally { $key.Close() }
}

function Read-Token
{
    if ($TokenFile) { $text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $TokenFile).ProviderPath) }
    else
    {
        $secret = Read-Host 'InfluxDB token (it is not shown while you type or paste it)' -AsSecureString
        $text = (New-Object Management.Automation.PSCredential 'token', $secret).GetNetworkCredential().Password
    }
    $text = $text.Trim()
    if ($text -notmatch '^[\x21-\x7E]+$') { throw 'The token is empty, or contains spaces, line breaks or other characters that a token never has.' }
    return $text
}

function Assert-NotInstalled
{
    $advice = 'If it was installed with these scripts, uninstall it first. If it was installed in another way, this script can''t be used next to it.'
    if (Get-Service $serviceName -ErrorAction SilentlyContinue) { throw "This computer already has a Telegraf service. $advice" }
    if (Test-Path "HKLM:\$serviceKey") { throw "The registry still has the settings of a Telegraf service, in HKLM\$serviceKey. Restart the computer. If they are still there, delete that key." }
    #Telegraf can't install its service while this exists
    $telegrafSource = "SYSTEM\CurrentControlSet\Services\EventLog\Application\$serviceName"
    if (Test-Path "HKLM:\$telegrafSource") { throw "An earlier Telegraf left its event log registration behind, in HKLM\$telegrafSource. Delete that key first." }
    if (Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue) { throw "The scheduled task '$taskName' already exists. $advice" }
    if (Get-ScheduledTask -TaskPath '\Misc\' -TaskName 'Restart_Telegraf' -ErrorAction SilentlyContinue)
    {
        throw 'Version 1 of these scripts is installed. Remove it with its own uninstall_telegraf.cmd first.'
    }
    #An existing folder could be open to other users, or hold files that telegraf.exe would load
    if (Test-Path -LiteralPath $installDir) { throw "$installDir already exists. Rename or delete it first." }
    if ([Environment]::GetEnvironmentVariable('INFLUX_TOKEN', 'Machine'))
    {
        Write-Warning 'The machine-wide variable INFLUX_TOKEN is set, and every user of this computer can read it. This installation doesn''t need it.'
    }
}

$step = $null
$checking = $false
$token = $null
try
{
    #Everything is checked first, so that a mistake changes nothing
    $user = [Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
    {
        throw 'Administrator rights are needed. Double-click Install.cmd, or run this in a PowerShell window that was opened with "Run as administrator".'
    }
    if ([Environment]::OSVersion.Version.Major -lt 10 -or -not [Environment]::Is64BitOperatingSystem) { throw 'This needs 64-bit Windows 10, Windows Server 2016 or newer.' }
    if (-not [Environment]::Is64BitProcess) { throw 'This is the 32-bit version of PowerShell. Run this in the normal, 64-bit one.' }
    foreach ($name in $scripts)
    {
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $name))) { throw "$name is missing. Extract the whole zip file, and run this from there." }
    }
    . (Join-Path $PSScriptRoot 'Update-TelegrafConfig.ps1')

    $ConfigUrl = Assert-ConfigUrl $ConfigUrl
    if ($ConfigUrl -like 'http:*') { Write-Warning 'The config URL starts with http://, so the token crosses the network unencrypted. Use https:// if you can.' }
    Assert-NotInstalled

    if (-not (Test-Path -LiteralPath $TelegrafPath -PathType Leaf)) { throw "telegraf.exe was not found at $TelegrafPath. Copy it there, or say where it is with -TelegrafPath." }
    $TelegrafPath = (Resolve-Path -LiteralPath $TelegrafPath).ProviderPath
    $version = (Invoke-Program $TelegrafPath '--version').Output
    if ($version -notmatch 'Telegraf (\d+\.\d+\.\d+)') { throw "$TelegrafPath does not say which version of Telegraf it is." }
    if ([version] $Matches[1] -lt [version] '1.32.0') { throw "This needs Telegraf 1.32.0 or newer, and $TelegrafPath is $($Matches[1])." }

    $token = Read-Token
    Write-Host 'Downloading and checking the config...'
    $bytes = Get-RemoteConfig $ConfigUrl $token
    Assert-Plugin $bytes

    #Telegraf can only check a file, so this makes the folders now, and removes them again if the config isn't valid
    $checking = $true
    New-RestrictedFolder $installDir -UsersCanRead
    New-RestrictedFolder $configDir
    Write-ConfigFile $config $bytes
    Assert-ConfigLoad $TelegrafPath $config
    $checking = $false

    Write-Host "Installing in $installDir..."
    $step = 'copying the files'
    #The uninstaller recognises an installation by this file, so it comes first
    $settings = ConvertTo-Json ([ordered] @{ configUrl = $ConfigUrl; serviceName = $serviceName })
    [IO.File]::WriteAllText((Join-Path $installDir 'settings.json'), $settings)
    #Copies get the access rules of the folder they are copied to
    Copy-Item -LiteralPath $TelegrafPath -Destination $telegraf
    foreach ($name in $scripts) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $installDir }
    foreach ($file in [IO.Directory]::GetFiles($installDir))
    {
        #A copy stays read-only if the original was, and then it can't be deleted
        [IO.File]::SetAttributes($file, 'Normal')
        #Otherwise Windows can refuse to run it, because it came from the internet
        Unblock-File -LiteralPath $file
    }

    $step = 'registering the event log source'
    if (-not [Diagnostics.EventLog]::SourceExists($eventSource)) { [Diagnostics.EventLog]::CreateEventSource($eventSource, 'Application') }

    #The order matters: a restricted key, then the service in that key, and only then the token
    $step = 'installing the service'
    New-RestrictedKey $serviceKey
    $result = Invoke-Program $telegraf "--config `"$config`" service install --auto-restart"
    if ($result.ExitCode -ne 0) { throw "Telegraf reported: $($result.Output.Trim())" }
    $step = 'saving the token'
    Set-ServiceToken $token
    $step = 'starting Telegraf'
    Write-Host 'Starting Telegraf...'
    Restart-Telegraf $serviceName

    $step = 'creating the scheduled task'
    $refresh = Join-Path $installDir 'Update-TelegrafConfig.ps1'
    #These commands don't follow $ErrorActionPreference when this script is started from an open PowerShell window
    $stop = @{ ErrorAction = 'Stop' }
    $task = @{
        TaskPath    = '\'
        TaskName    = $taskName
        Description = 'Downloads the Telegraf config, and restarts Telegraf if the config has changed.'
        Action      = New-ScheduledTaskAction -Execute (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe') -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$refresh`"" @stop
        #The random delay keeps many computers from asking the server at the same moment
        Trigger     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes($RefreshMinutes) -RepetitionInterval (New-TimeSpan -Minutes $RefreshMinutes) -RandomDelay (New-TimeSpan -Minutes 5) @stop
        Principal   = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest @stop
        Settings    = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) @stop
    }
    $null = Register-ScheduledTask @task @stop

    Write-Host "Done. Telegraf is running, and its config is refreshed every $RefreshMinutes minutes."
    if ($TokenFile) { Write-Host "Delete $TokenFile now, or keep it somewhere safe. It is no longer needed here." }
    exit 0
}
catch
{
    $message = $_.Exception.GetBaseException().Message
    #No message should ever contain the token. This makes sure.
    if ($token) { $message = $message.Replace($token, '(token)') }
    if ($checking)
    {
        [IO.File]::Delete($config)
        foreach ($folder in $configDir, $installDir) { if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) } }
    }
    if ($step)
    {
        Write-Host "ERROR: The installation failed while $step.`n$message" -ForegroundColor Red
        Write-Host 'It is not complete. Run Uninstall-TelegrafAutoRefresh.ps1 to remove it, then try again.'
    }
    else { Write-Host "ERROR: $message`nNothing was installed." -ForegroundColor Red }
    exit 1
}
finally { $env:PSModulePath = $modulePath }
