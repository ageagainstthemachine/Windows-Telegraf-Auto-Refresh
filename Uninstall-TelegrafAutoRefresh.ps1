#Requires -Version 5.1 -PSEdition Desktop
#Removes what Install-TelegrafAutoRefresh.ps1 installed, and nothing else. It doesn't matter if parts of it are missing.
#Run it as administrator, or double-click Uninstall.cmd. The exit code is 0 on success and 1 on failure.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param ()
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
$telegraf = Join-Path $installDir 'telegraf.exe'
$settings = Join-Path $installDir 'settings.json'
$sc = Join-Path ([Environment]::SystemDirectory) 'sc.exe'

function Wait-Until([scriptblock] $Condition, [int] $Seconds = 30)
{
    $limit = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition))
    {
        if ((Get-Date) -gt $limit) { return $false }
        Start-Sleep -Milliseconds 500
    }
    return $true
}

#Waits for a refresh that was started by hand, or an installer, so that it isn't cut off halfway. No other can start until
#the lock is closed. Returns nothing if there can't be one, such as when the folder is missing.
function Open-RefreshLock([string] $Path, [int] $Seconds = 600)
{
    $limit = (Get-Date).AddSeconds($Seconds)
    $waiting = $false
    while ($true)
    {
        try { return [IO.File]::Create($Path, 1, [IO.FileOptions]::DeleteOnClose) }
        catch
        {
            #32 is "in use by another process", and 5 is "access denied", which Windows also says while the other one is just
            #removing the file
            $reason = $_.Exception.GetBaseException().HResult -band 0xFFFF
            if ($reason -notin 5, 32) { return }
            if ((Get-Date) -gt $limit)
            {
                if ($reason -eq 32) { throw 'A refresh or an installation is still running. Wait until it is done, then run this again.' }
                return
            }
            if (-not $waiting) { Write-Host 'Waiting for a refresh or an installation that is still running...' }
            $waiting = $true
            Start-Sleep -Milliseconds 500
        }
    }
}

function Remove-RefreshTask
{
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
    if (-not $task) { return }
    Write-Host 'Removing the scheduled task...'
    #These commands don't follow $ErrorActionPreference when this script is started from an open PowerShell window
    $task | Stop-ScheduledTask -ErrorAction Stop
    if (-not (Wait-Until { (Get-ScheduledTask -TaskPath '\' -TaskName $taskName).State -ne 'Running' })) { throw 'The scheduled task does not stop.' }
    $task | Unregister-ScheduledTask -Confirm:$false -ErrorAction Stop
}

#Waits, because Telegraf's files can stay in use for a moment after it has stopped
function Remove-InstalledFile([string] $Path)
{
    if (-not [IO.File]::Exists($Path)) { return }
    $deleted = Wait-Until { try { [IO.File]::Delete($Path); $true } catch { $script:reason = $_.Exception.GetBaseException().Message; $false } }
    if (-not $deleted) { throw "$Path could not be deleted: $reason" }
}

#Never deletes what is in the folder. A folder that can't be deleted is no reason to fail, as all that was installed is gone.
function Remove-EmptyFolder([string] $Path)
{
    if (-not [IO.Directory]::Exists($Path)) { return }
    if (@([IO.Directory]::GetFileSystemEntries($Path)).Count)
    {
        Write-Host "$Path was kept, because it still contains something that the installer didn't put there."
        return
    }
    try { [IO.Directory]::Delete($Path) }
    catch
    {
        Write-Host "$Path is empty, but could not be deleted: $($_.Exception.GetBaseException().Message)"
        Write-Host 'Close any window that is open in that folder, then delete the folder yourself.'
    }
}

$lock = $null
try
{
    $user = [Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
    {
        throw 'Administrator rights are needed. Double-click Uninstall.cmd, or run this in a PowerShell window that was opened with "Run as administrator".'
    }
    #In 32-bit PowerShell, "Program Files" is another folder
    if (-not [Environment]::Is64BitProcess) { throw 'This is the 32-bit version of PowerShell. Run this in the normal, 64-bit one.' }

    #Never touch a Telegraf that was installed in another way. Ours runs our telegraf.exe with our config file.
    $service = Get-Service $serviceName -ErrorAction SilentlyContinue
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
    $command = if (Test-Path "HKLM:\$serviceKey") { "$((Get-ItemProperty "HKLM:\$serviceKey").ImagePath)" }
    $ignoreCase = [StringComparison]::OrdinalIgnoreCase
    $ours = $command -and $command.StartsWith("`"$telegraf`" ", $ignoreCase) -and $command.IndexOf("`"$configDir\telegraf.conf`"", $ignoreCase) -ge 0
    if (($service -or $command) -and -not $ours)
    {
        throw 'The Telegraf on this computer was not installed with this version of the scripts. Nothing was changed.'
    }
    $installed = $ours -or (Test-Path -LiteralPath $settings)
    if (-not $installed -and -not $task -and -not [Diagnostics.EventLog]::SourceExists($eventSource))
    {
        Write-Host 'There is nothing to uninstall.'
        exit 0
    }

    #The task goes first, so that a refresh can't start Telegraf again
    Remove-RefreshTask
    if ($installed) { $lock = Open-RefreshLock (Join-Path $configDir 'refresh.lock') }
    #An installer can have added these in the meantime
    Remove-RefreshTask
    $service = Get-Service $serviceName -ErrorAction SilentlyContinue

    #The token is in the registry key of the service, and goes with it
    if ($service)
    {
        Write-Host 'Removing the Telegraf service and the token...'
        #Windows refuses to stop a service that is still starting
        $null = Wait-Until { $service.Refresh(); $service.Status -ne 'StartPending' }
        if ($service.Status -ne 'Stopped')
        {
            if ($service.Status -ne 'StopPending') { $service.Stop() }
            #Telegraf first sends its last metrics, which takes a while if the server doesn't answer
            $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(120))
        }
        #Windows keeps a deleted service until nothing has it open anymore
        $service.Dispose()
        $output = & $sc delete $serviceName
        #1072 means that it was deleted before, and is waiting for that
        if ($LASTEXITCODE -notin 0, 1072) { throw "Windows could not delete the service: $output" }
        if (-not (Wait-Until { -not (Test-Path "HKLM:\$serviceKey") }))
        {
            throw 'Windows has not removed the service yet, because a program such as Services or Task Manager has it open. Close it, or restart the computer.'
        }
    }
    #The key without a service, which an installation leaves behind if it is interrupted before Telegraf adds the service
    elseif ($installed) { [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKeyTree($serviceKey, $false) }
    foreach ($source in $(if ($installed) { $serviceName }), $eventSource)
    {
        if ($source -and [Diagnostics.EventLog]::SourceExists($source)) { [Diagnostics.EventLog]::DeleteEventSource($source) }
    }

    if ($installed)
    {
        Write-Host 'Removing the installed files...'
        #The lock is one of them. Without the service, a refresh does nothing.
        if ($lock) { $lock.Close() }
        #Most of these are only there if a refresh or a change was interrupted, or a config was rejected
        foreach ($name in 'telegraf.conf', 'telegraf.previous.conf', 'telegraf.new.conf', 'telegraf.rejected.conf', 'telegraf.rejected.json',
            'telegraf.unproven', 'telegraf.partial', 'telegraf.previous.exe', 'refresh.lock')
        {
            Remove-InstalledFile (Join-Path $configDir $name)
        }
        #This script and settings.json go last, so that it can be run again if something fails before that
        foreach ($name in 'telegraf.partial', 'telegraf.exe', 'Update-TelegrafConfig.ps1', 'Uninstall.cmd', 'Uninstall-TelegrafAutoRefresh.ps1', 'settings.json')
        {
            Remove-InstalledFile (Join-Path $installDir $name)
        }
        #A folder can't be removed while it is the current one
        if ("$(Get-Location)\" -like "$installDir\*") { Set-Location ([Environment]::SystemDirectory) }
        [Environment]::CurrentDirectory = [Environment]::SystemDirectory
        Remove-EmptyFolder $configDir
        Remove-EmptyFolder $installDir
    }
    Write-Host 'Done. Telegraf was removed.'
    exit 0
}
catch
{
    Write-Host "ERROR: $($_.Exception.GetBaseException().Message)" -ForegroundColor Red
    exit 1
}
finally
{
    if ($lock) { $lock.Close() }
    $env:PSModulePath = $modulePath
}
