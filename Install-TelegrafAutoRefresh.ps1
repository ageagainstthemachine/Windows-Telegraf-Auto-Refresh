#Requires -Version 5.1 -PSEdition Desktop
#Installs Telegraf as a Windows service with a config from InfluxDB 2, and a scheduled task that keeps the config up to date.
#Run it as administrator, or double-click Install.cmd. The exit code is 0 on success and 1 on failure.
#
#Run it again to change an installation. What isn't given as a parameter then stays as it is, also the token. Without any
#parameters, it replaces the installed scripts and telegraf.exe with the ones in its own folder, to move to newer versions.
#If anything fails, everything is put back as it was.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside functions, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
[CmdletBinding()]
param (
    #Address of the config, such as https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef
    #The first installation asks for it if it isn't given.
    [string] $ConfigUrl,
    #A file that holds only the InfluxDB token. Without it, the first installation asks for the token.
    [string] $TokenFile,
    #Asks for a new token, to change the one of an existing installation
    [switch] $ChangeToken,
    #The telegraf.exe to install. By default, the first installation uses the one in the same folder as this script.
    [string] $TelegrafPath,
    #60 if it was never given
    [ValidateRange(5, 1440)] [int] $RefreshMinutes
)
$ErrorActionPreference = 'Stop'
#As administrator, only load modules that belong to Windows. The user's own folder with modules comes first otherwise, and
#programs without administrator rights can change what is in it. This comes before anything that loads a module.
$modulePath = $env:PSModulePath
$env:PSModulePath = "$PSHOME\Modules"

$serviceName = 'telegraf'
$taskName = 'Telegraf Auto Refresh'
$eventSource = 'TelegrafAutoRefresh'
$serviceKey = "SYSTEM\CurrentControlSet\Services\$serviceName"
$installDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Telegraf'
$configDir = Join-Path $installDir 'config'
$config = Join-Path $configDir 'telegraf.conf'
$telegraf = Join-Path $installDir 'telegraf.exe'
$settingsFile = Join-Path $installDir 'settings.json'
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

#Copies only the content, so that the copy isn't read-only or marked as coming from the internet, which can keep Windows
#from running it. The target is replaced in one step.
function Copy-InstalledFile([string] $Source, [string] $Target)
{
    $partial = Join-Path (Split-Path $Target) 'telegraf.partial'
    $from = [IO.File]::OpenRead($Source)
    try
    {
        $to = [IO.File]::Create($partial)
        try
        {
            $from.CopyTo($to)
            $to.Flush($true)
        }
        finally { $to.Close() }
    }
    finally { $from.Close() }
    Move-File $partial $Target
}

function Write-SettingsFile([string] $Url)
{
    $text = ConvertTo-Json ([ordered] @{ configUrl = $Url; serviceName = $serviceName })
    Write-ConfigFile $settingsFile ([Text.Encoding]::UTF8.GetBytes($text))
}

function Register-RefreshTask([int] $Minutes, [switch] $Disabled)
{
    $refresh = Join-Path $installDir 'Update-TelegrafConfig.ps1'
    #These commands don't follow $ErrorActionPreference when this script is started from an open PowerShell window
    $stop = @{ ErrorAction = 'Stop' }
    $task = @{
        TaskPath    = '\'
        TaskName    = $taskName
        Description = 'Downloads the Telegraf config, and restarts Telegraf if the config has changed.'
        Action      = New-ScheduledTaskAction -Execute (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe') -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$refresh`"" @stop
        #The random delay keeps many computers from asking the server at the same moment
        Trigger     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes($Minutes) -RepetitionInterval (New-TimeSpan -Minutes $Minutes) -RandomDelay (New-TimeSpan -Minutes 5) @stop
        Principal   = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest @stop
        #A refresh can take 25 minutes if it has to wait for another one, finish an interrupted update, and then go back
        #from a new config, with Telegraf slow to stop each time
        Settings    = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -Disable:$Disabled @stop
    }
    $null = Register-ScheduledTask @task -Force @stop
}

#Returns the full path
function Assert-Telegraf([string] $Path)
{
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "telegraf.exe was not found at $Path. Copy it there, or say where it is with -TelegrafPath." }
    $Path = (Resolve-Path -LiteralPath $Path).ProviderPath
    $version = (Invoke-Program $Path '--version').Output
    if ($version -notmatch 'Telegraf (\d+\.\d+\.\d+)') { throw "$Path does not say which version of Telegraf it is." }
    if ([version] $Matches[1] -lt [version] '1.32.0') { throw "This needs Telegraf 1.32.0 or newer, and $Path is $($Matches[1])." }
    return $Path
}

#Says whether there is an installation of these scripts to change. Fails if there is anything else in the way.
function Test-Installation
{
    if (Test-Path -LiteralPath $settingsFile)
    {
        $service = Get-Service $serviceName -ErrorAction SilentlyContinue
        $ours = $service -and "$((Get-ItemProperty "HKLM:\$serviceKey").ImagePath)".StartsWith("`"$telegraf`" ", [StringComparison]::OrdinalIgnoreCase)
        $files = @($settingsFile, $telegraf, $config) + @($scripts | ForEach-Object { Join-Path $installDir $_ })
        $missing = @($files | Where-Object { -not (Test-Path -LiteralPath $_) })
        if ($ours -and -not $missing) { return $true }
        if ($ours -or -not $service) { throw "The installation in $installDir is not complete. Remove it with Uninstall-TelegrafAutoRefresh.ps1, then install it again." }
    }
    Assert-NotInstalled
    return $false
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
}

function New-Installation
{
    if ([Environment]::GetEnvironmentVariable('INFLUX_TOKEN', 'Machine'))
    {
        Write-Warning 'The machine-wide variable INFLUX_TOKEN is set, and every user of this computer can read it. This installation doesn''t need it.'
    }
    if (-not $ConfigUrl) { $ConfigUrl = Read-Host 'Address of the config, such as https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef' }
    $url = Assert-ConfigUrl $ConfigUrl
    if ($url -like 'http:*') { Write-Warning $httpWarning }
    $source = Assert-Telegraf $(if ($TelegrafPath) { $TelegrafPath } else { "$PSScriptRoot\telegraf.exe" })
    $script:token = Read-Token
    Write-Host 'Downloading and checking the config...'
    $bytes = Get-RemoteConfig $url $token
    Assert-Plugin $bytes

    #Again, because another installer can have finished while this one was waiting for the answers. This must stay outside
    #the "try", so that this one never removes what the other one has installed.
    Assert-NotInstalled
    $lock = $null
    $done = $false
    try
    {
        #Telegraf can only check a file, so this makes the folders now, and removes them again if the config isn't valid.
        #The uninstaller recognises an installation by its settings, so they come first.
        $script:step = 'checking the config'
        New-RestrictedFolder $installDir -UsersCanRead
        Write-SettingsFile $url
        New-RestrictedFolder $configDir
        #Makes an uninstaller that is started now wait until this is done
        $lock = Open-RefreshLock (Get-ConfigPath $installDir).Lock
        Write-ConfigFile $config $bytes
        Assert-ConfigLoad $source $config

        Write-Host "Installing in $installDir..."
        $script:step = 'copying the files'
        Copy-InstalledFile $source $telegraf
        foreach ($name in $scripts) { Copy-InstalledFile (Join-Path $PSScriptRoot $name) (Join-Path $installDir $name) }

        $script:step = 'registering the event log source'
        if (-not [Diagnostics.EventLog]::SourceExists($eventSource)) { [Diagnostics.EventLog]::CreateEventSource($eventSource, 'Application') }

        #The order matters: a restricted key, then the service in that key, and only then the token
        $script:step = 'installing the service'
        New-RestrictedKey $serviceKey
        $result = Invoke-Program $telegraf "--config `"$config`" service install --auto-restart"
        if ($result.ExitCode -ne 0) { throw "Telegraf reported: $($result.Output.Trim())" }
        $script:step = 'saving the token'
        Set-ServiceToken $token
        $script:step = 'starting Telegraf'
        Write-Host 'Starting Telegraf, and watching it for a minute...'
        Start-Telegraf $serviceName

        $script:step = 'creating the scheduled task'
        $minutes = if ($RefreshMinutes) { $RefreshMinutes } else { 60 }
        Register-RefreshTask $minutes
        $done = $true
    }
    #Not in a "catch", which Ctrl+C skips
    finally
    {
        if ($lock) { $lock.Close() }
        if (-not $done)
        {
            #Nothing of ours was here before, so the uninstaller removes exactly what this has added
            Write-Host "It failed while $step. Removing what was installed so far..."
            $script:outcome = "Not everything could be removed. See above for what is left, and look in $installDir. Run Uninstall-TelegrafAutoRefresh.ps1 to remove it, then try again."
            try
            {
                & (Join-Path $PSScriptRoot 'Uninstall-TelegrafAutoRefresh.ps1')
                $removed = $LASTEXITCODE -eq 0
                #Without the settings, the uninstaller leaves the folders alone. These only delete what is empty.
                if ([IO.Directory]::Exists($installDir)) { Remove-ConfigFile "$installDir\telegraf.partial" }
                foreach ($folder in $configDir, $installDir) { if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) } }
                if ($removed) { $script:outcome = 'Nothing was installed.' }
            }
            catch { Write-Host $_.Exception.GetBaseException().Message -ForegroundColor Red }
        }
    }
    Write-Host "Done. Telegraf is running, and its config is refreshed every $minutes minutes."
}

#Every step first says how to undo it. If one fails, that is done in the reverse order.
function Edit-Installation
{
    $paths = Get-ConfigPath $installDir
    $oldTelegraf = Join-Path $configDir 'telegraf.previous.exe'
    $undo = New-Object Collections.Stack
    $keep = $false
    $done = $false
    Write-Host "Changing the installation in $installDir..."
    #No refresh can run until this is done
    $lock = Open-RefreshLock $paths.Lock
    try
    {
        $settings = Get-Content -LiteralPath $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $url = Assert-ConfigUrl $(if ($ConfigUrl) { $ConfigUrl } else { $settings.configUrl })
        if ($ConfigUrl -and $url -like 'http:*') { Write-Warning $httpWarning }
        $disabled = (Get-TelegrafState $serviceName).StartMode -eq 'Disabled'

        #Only taken from this folder if nothing was asked for. Otherwise, changing the interval could bring back an old version.
        $source = $TelegrafPath
        $nothingAsked = -not ($ConfigUrl -or $TokenFile -or $ChangeToken -or $TelegrafPath -or $RefreshMinutes)
        if ($nothingAsked -and (Test-Path -LiteralPath "$PSScriptRoot\telegraf.exe")) { $source = "$PSScriptRoot\telegraf.exe" }
        if ($source) { $source = Assert-Telegraf $source }
        $newTelegraf = $source -and (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $telegraf).Hash

        $askedToken = $TokenFile -or $ChangeToken
        if ($askedToken) { $script:token = Read-Token }
        #The old token is only kept in memory. It can be missing, and then a new one repairs that.
        try { $script:oldToken = Get-ServiceToken $serviceName }
        catch { if (-not $askedToken) { throw "$($_.Exception.GetBaseException().Message) Add -ChangeToken to enter it again." } }
        if (-not $askedToken) { $script:token = $oldToken }
        $newToken = $token -cne $oldToken

        #Finishes a refresh that was interrupted, because the config in place may not be one that Telegraf runs on
        if (-not $disabled)
        {
            try { $null = Resume-Config $paths $serviceName }
            catch
            {
                if ($_.Exception.GetBaseException().Data['ExitCode'] -notin 4, 5) { throw }
                Write-Host "An interrupted update was undone. $($_.Exception.GetBaseException().Message)"
            }
        }

        $newConfig = $false
        $check = $paths.Current
        if ($ConfigUrl -or $askedToken)
        {
            Write-Host 'Downloading and checking the config...'
            $bytes = Get-RemoteConfig $url $token
            Assert-Plugin $bytes
            $newConfig = -not (Test-ContentHash $paths.Current (Get-ContentHash $bytes))
            Write-ConfigFile $paths.New $bytes
            $check = $paths.New
        }
        if ($newTelegraf -or $newConfig)
        {
            try { Assert-ConfigLoad $(if ($newTelegraf) { $source } else { $telegraf }) $check }
            catch
            {
                if ($check -eq $paths.New) { throw }
                throw "The installed config does not work with this telegraf.exe. If the server already has one that does, add -ConfigUrl to use it. $($_.Exception.GetBaseException().Message)"
            }
        }

        $restart = $newTelegraf -or $newConfig -or $newToken
        $state = (Get-TelegrafState $serviceName).State
        if ($restart -and $disabled -and $state -ne 'Stopped') { throw 'The Telegraf service is disabled, but still running. Stop it or enable it first.' }
        $stopped = $false

        $undo.Push({ if ($stopped -and $state -ne 'Stopped') { Restart-Telegraf $serviceName } })
        #The small files are kept in memory. The last one is what makes a refresh finish a change of the config.
        $files = @($settingsFile) + @($scripts | ForEach-Object { Join-Path $installDir $_ }) + $paths.Current, $paths.Previous, $paths.Rejected, $paths.Reason, $paths.Unproven
        $contents = @{}
        foreach ($file in $files) { if ([IO.File]::Exists($file)) { $contents[$file] = [IO.File]::ReadAllBytes($file) } }
        $undo.Push({
                $problem = $null
                foreach ($file in $files)
                {
                    #One file that can't be put back must not keep the others from it
                    try
                    {
                        if (-not $contents.ContainsKey($file)) { Remove-ConfigFile $file }
                        elseif (-not (Test-ContentHash $file (Get-ContentHash $contents[$file]))) { Write-ConfigFile $file $contents[$file] }
                    }
                    catch { $problem = $_ }
                }
                if ($problem) { throw $problem }
            })

        $script:step = 'changing the scheduled task'
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
        $minutes = 60
        if ($RefreshMinutes) { $minutes = $RefreshMinutes }
        elseif ($task -and ($interval = @($task.Triggers)[0].Repetition.Interval)) { $minutes = [int] [Xml.XmlConvert]::ToTimeSpan($interval).TotalMinutes }
        if ($task)
        {
            $oldTask = Export-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
            $undo.Push({ $null = Register-ScheduledTask -TaskPath '\' -TaskName $taskName -Xml $oldTask -Force -ErrorAction Stop })
        }
        else { $undo.Push({ Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction Stop }) }
        Register-RefreshTask $minutes -Disabled:($task -and -not $task.Settings.Enabled)

        $script:step = 'replacing the scripts and settings'
        foreach ($name in $scripts) { Copy-InstalledFile (Join-Path $PSScriptRoot $name) (Join-Path $installDir $name) }
        Write-SettingsFile $url
        #The reason for a rejected config may be gone now
        if ($newTelegraf -or $ConfigUrl -or $askedToken) { Remove-ConfigFile $paths.Reason, $paths.Rejected }

        if ($restart)
        {
            $script:step = 'stopping Telegraf'
            $stopped = $true
            Stop-Telegraf $serviceName
        }
        if ($newTelegraf)
        {
            $script:step = 'replacing telegraf.exe'
            Copy-InstalledFile $telegraf $oldTelegraf
            $undo.Push({
                    if ((Get-FileHash -LiteralPath $telegraf).Hash -ne (Get-FileHash -LiteralPath $oldTelegraf).Hash)
                    {
                        Stop-Telegraf $serviceName
                        Copy-InstalledFile $oldTelegraf $telegraf
                    }
                })
            Copy-InstalledFile $source $telegraf
        }
        if ($newToken)
        {
            $script:step = 'changing the token'
            $undo.Push({
                    $now = try { Get-ServiceToken $serviceName } catch { '' }
                    if ($now -cne $oldToken) { Set-ServiceToken $oldToken }
                })
            Set-ServiceToken $token
        }
        if ($newConfig)
        {
            $script:step = 'replacing the config'
            Set-NewConfig $paths $bytes
        }
        if ($restart -and -not $disabled)
        {
            $script:step = 'starting Telegraf'
            Write-Host 'Starting Telegraf, and watching it for a minute...'
            Start-Telegraf $serviceName
            #For a disabled service this stays, so that the first refresh after it is enabled watches the new config
            Remove-ConfigFile $paths.Unproven
        }
        $done = $true
    }
    #Not in a "catch", which Ctrl+C skips
    finally
    {
        if ($done) { $undo.Clear() }
        $undoing = $undo.Count -gt 0
        if ($undoing)
        {
            Write-Host "It failed while $step. Putting everything back..."
            #True until all of it is done, because Ctrl+C can also stop this
            $script:outcome = 'Not everything could be put back. Run this again with the settings you want, or uninstall and install again.'
        }
        while ($undo.Count)
        {
            $action = $undo.Pop()
            try { $null = & $action }
            catch
            {
                $keep = $true
                Write-Host "This could not be put back: $($_.Exception.GetBaseException().Message)" -ForegroundColor Red
            }
        }
        if ($undoing -and -not $keep) { $script:outcome = 'Everything was put back as it was.' }

        $leftovers = $paths.New, $paths.Partial, "$installDir\telegraf.partial"
        if (-not $keep) { $leftovers += $oldTelegraf }
        try { Remove-ConfigFile $leftovers }
        catch { Write-Host "A temporary file could not be removed: $($_.Exception.GetBaseException().Message)" }
        $lock.Close()
    }
    Write-Host "Done. The config is refreshed every $minutes minutes."
    if ($disabled) { Write-Host 'The Telegraf service is disabled, so it was not started.' }
    elseif (-not $restart) { Write-Host 'Telegraf did not have to be restarted.' }
}

$httpWarning = 'The config URL starts with http://, so the token crosses the network unencrypted. Use https:// if you can.'
$step = ''
$outcome = 'Nothing was changed.'
$token = ''
$oldToken = ''
$ended = $false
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

    if (Test-Installation) { Edit-Installation } else { New-Installation }
    if ($TokenFile) { Write-Host "Delete $TokenFile now, or keep it somewhere safe. It is no longer needed here." }
    $ended = $true
    exit 0
}
catch
{
    $message = $_.Exception.GetBaseException().Message
    #No message should ever contain a token. This makes sure.
    foreach ($secret in $token, $oldToken) { if ($secret) { $message = $message.Replace($secret, '(token)') } }
    if ($step) { $message = "It failed while $step.`n$message" }
    Write-Host "ERROR: $message`n$outcome" -ForegroundColor Red
    $ended = $true
    exit 1
}
finally
{
    $env:PSModulePath = $modulePath
    #Ctrl+C, after which the exit code would be 0
    if (-not $ended)
    {
        Write-Host "It was interrupted.`n$outcome" -ForegroundColor Red
        exit 1
    }
}
