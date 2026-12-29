#Installs, refreshes and uninstalls on a real system, with real Telegraf, a real service and a fake config server.
#These tests change the system and create a user, so they only run elevated in CI, never on someone's own PC.
#Set TELEGRAF_VERSION to test with another version of Telegraf.
#The tests in a context build on each other, in this order.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param ()

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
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
    #Everything the scripts under test print
    $script:printed = ''

    $temp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $script:work = Join-Path $temp "end to end (a & b) $PID"
    $script:served = Join-Path $work 'served.conf'
    $script:metrics = Join-Path $work 'metrics.json'
    $script:tokenFile = Join-Path $work 'token.txt'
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
        $script:job = Start-Job -FilePath (Join-Path $PSScriptRoot 'support\FakeConfigServer.ps1') -ArgumentList $port, $ServerToken, $served
        if (-not (Wait-Until { Test-Port })) { throw 'The fake config server did not start.' }
    }

    #The marker shows which config Telegraf is running, and token_seen whether it has the token
    function Set-ServedConfig([string] $Marker, [switch] $NoOutput)
    {
        $text = "[agent]`r`n  interval = `"1s`"`r`n  flush_interval = `"1s`"`r`n[[inputs.internal]]`r`n  collect_memstats = false`r`n" +
        "  [inputs.internal.tags]`r`n    marker = `"$Marker`"`r`n    token_seen = `"`$INFLUX_TOKEN`"`r`n"
        if (-not $NoOutput) { $text += "[[outputs.file]]`r`n  files = ['$metrics']`r`n  data_format = `"json`"`r`n" }
        [IO.File]::WriteAllText($served, $text)
    }

    function Test-Metric([string] $Marker)
    {
        Wait-Until { (Test-Path -LiteralPath $metrics) -and "$(Get-Content -LiteralPath $metrics -Raw)" -match "`"marker`":`"$Marker`",`"token_seen`":`"$token`"" }
    }

    #Runs a script the way a person or a scheduled task would, in a new PowerShell
    function Invoke-Script([string] $Path, [string] $Arguments = '')
    {
        Assert-CI
        $result = Invoke-Program $powershell "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path`" $Arguments" -Seconds 240
        Write-Host "> $(Split-Path -Leaf $Path) => $($result.ExitCode)`n$($result.Output)"
        $script:printed += $result.Output
        return $result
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

    #Everything an installation could add to or remove from the system
    function Get-Snapshot
    {
        #Windows itself adds services with random names: for each user who signs in, and for Defender updates
        $random = '_[0-9a-f]{4,}$|^MpKsl'
        Get-CimInstance Win32_Service | Where-Object { $_.Name -notmatch $random } | ForEach-Object { "service $($_.Name)" }
        Get-ChildItem HKLM:\SYSTEM\CurrentControlSet\Services -Name | Where-Object { $_ -notmatch $random } | ForEach-Object { "service key $_" }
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
}

Describe 'Fake config server' {
    BeforeAll {
        $null = New-Item -ItemType Directory -Path $work -Force
        [IO.File]::WriteAllText($served, 'first')
        Start-ConfigServer

        function Get-Status([string] $Method, [string] $Authorization)
        {
            try { [int] (Invoke-WebRequest -Uri $url -Method $Method -Headers @{ Authorization = $Authorization } -UseBasicParsing).StatusCode }
            catch { [int] $_.Exception.Response.StatusCode }
        }
    }
    AfterAll {
        Stop-ConfigServer
        Remove-Item -LiteralPath $work -Recurse -Force
    }

    It 'returns the current file to a request with the token' {
        [Text.Encoding]::ASCII.GetString((Get-RemoteConfig $url $token)) | Should -Be 'first'
        [IO.File]::WriteAllText($served, 'second')
        [Text.Encoding]::ASCII.GetString((Get-RemoteConfig $url $token)) | Should -Be 'second'
    }

    It 'returns 401 without the right token, and 405 for HEAD, like InfluxDB 2' {
        Get-Status 'GET' 'Token wrong' | Should -Be 401
        Get-Status 'HEAD' "Token $token" | Should -Be 405
    }
}

Describe 'Scripts' -Tag 'Elevated' {
    BeforeAll {
        Assert-CI
        $script:started = Get-Date
        $null = New-Item -ItemType Directory -Path $work -Force
        #A line break at the end, as most editors add
        [IO.File]::WriteAllText($tokenFile, "$token`r`n")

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

        #A standard user, made before the first snapshot
        $script:shared = Join-Path $env:ProgramData "telegraf-test-$PID"
        $null = New-Item -ItemType Directory -Path $shared
        $script:userName = 'telegraftest' + [guid]::NewGuid().ToString('N').Substring(0, 6)
        $password = New-Object Security.SecureString
        #The fixed part is there to satisfy any password rules
        foreach ($character in "aA1!$([guid]::NewGuid().ToString('N'))".ToCharArray()) { $password.AppendChar($character) }
        $script:userSid = (New-LocalUser -Name $userName -Password $password -Description 'Temporary, for a test').SID.Value
        #The Users group. A new local user is in no group at all.
        Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $userName
        $script:credential = New-Object Management.Automation.PSCredential "$env:COMPUTERNAME\$userName", $password
        & icacls.exe $shared /grant "*${userSid}:(OI)(CI)M" | Out-Null

        Reset-Machine
    }
    AfterAll {
        Stop-ConfigServer
        Reset-Machine
        if ($env:CI -eq 'true' -and $userSid)
        {
            Get-CimInstance Win32_UserProfile -Filter "SID='$userSid'" -OperationTimeoutSec 20 | Remove-CimInstance -OperationTimeoutSec 20 -ErrorAction SilentlyContinue
            Remove-LocalUser -SID $userSid
            foreach ($key in 'ModuleLogging', 'ScriptBlockLogging') { Remove-Item "$policy\$key" -Recurse -ErrorAction SilentlyContinue }
        }
        foreach ($folder in $work, $shared) { if ($folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue } }
    }

    Context 'The installer changes nothing' {
        BeforeAll {
            Set-ServedConfig 'first'
            Start-ConfigServer
            $script:before = @(Get-Snapshot)
        }
        AfterAll { Reset-Machine }

        It 'if the token is rejected' {
            Start-ConfigServer -ServerToken 'another-token'
            try { $run = Invoke-Installer }
            finally { Start-ConfigServer }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match '401'
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if the config has no outputs' {
            Set-ServedConfig 'first' -NoOutput
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'no outputs'
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if Telegraf cannot load the config' {
            [IO.File]::WriteAllText($served, "[[inputs.no_such_plugin]]`n[[outputs.file]]")
            try { $run = Invoke-Installer }
            finally { Set-ServedConfig 'first' }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'not valid'
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if the URL contains a password, which it does not repeat' {
            $run = Invoke-Installer "http://user:secret-part@127.0.0.1:$port/config"
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Not -Match 'secret-part'
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if the program is not Telegraf' {
            $run = Invoke-Installer -More "-TelegrafPath `"$env:SystemRoot\System32\where.exe`""
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'which version'
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if the folder already exists. The uninstaller leaves that folder alone, too' {
            $null = New-Item -ItemType Directory -Path $installDir
            [IO.File]::WriteAllText((Join-Path $installDir 'telegraf.exe'), 'not ours')
            $with = @(Get-Snapshot)
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'already exists'
            $run = Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1')
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match 'nothing to uninstall'
            Compare-Snapshot $with | Should -BeNullOrEmpty
            Remove-Item -LiteralPath $installDir -Recurse
        }

        It 'if there is a Telegraf service that was installed in another way. The uninstaller leaves it alone, too' {
            & sc.exe create telegraf binPath= '"C:\other\telegraf.exe" --config "C:\other\telegraf.conf"' | Out-Null
            $with = @(Get-Snapshot)
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'already has a Telegraf service'
            $run = Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1')
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Nothing was changed'
            Compare-Snapshot $with | Should -BeNullOrEmpty
        }
    }

    Context 'An installation' {
        BeforeAll {
            Set-ServedConfig 'first'
            Start-ConfigServer
            #A leftover of version 1, or of another program. The service must get its own token instead.
            [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', 'machine-wide', 'Machine')
            $script:before = @(Get-Snapshot)
            $script:install = Invoke-Installer
            $script:unrelated = Join-Path $installDir 'unrelated.txt'
            [IO.File]::WriteAllText($unrelated, 'Not from the installer')
        }
        AfterAll { [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', $null, 'Machine') }

        It 'succeeds without any questions, and warns about http and a machine-wide token' {
            $install.ExitCode | Should -Be 0
            #PowerShell breaks long warnings into lines, also inside words
            $warnings = $install.Output -replace '\s'
            $warnings | Should -Match 'unencrypted'
            $warnings | Should -Match 'variableINFLUX_TOKENisset'
        }

        It 'runs Telegraf with the config and the token' {
            $service = Get-ServiceInfo
            $service.State | Should -Be 'Running'
            $service.StartMode | Should -Be 'Auto'
            $service.PathName | Should -Match ([regex]::Escape("`"$installDir\telegraf.exe`" --config `"$currentConfig`""))
            "$(& sc.exe qfailure telegraf)" | Should -Match 'RESTART'
            Test-Metric 'first' | Should -BeTrue
        }

        It 'stores the settings, without the token' {
            $text = Get-Content (Join-Path $installDir 'settings.json') -Raw
            ($text | ConvertFrom-Json).configUrl | Should -Be $url
            ($text | ConvertFrom-Json).serviceName | Should -Be 'telegraf'
            @(($text | ConvertFrom-Json).PSObject.Properties).Count | Should -Be 2
        }

        It 'has a scheduled task that runs the refresh every hour as SYSTEM' {
            $task = [xml] (Export-ScheduledTask -TaskPath '\' -TaskName $taskName)
            $task.Task.Principals.Principal.UserId | Should -Be 'S-1-5-18'
            $task.Task.Triggers.TimeTrigger.Repetition.Interval | Should -Be 'PT1H'
            $task.Task.Triggers.TimeTrigger.RandomDelay | Should -Be 'PT5M'
            $task.Task.Actions.Exec.Command | Should -Be $powershell
            $task.Task.Actions.Exec.Arguments | Should -Match ([regex]::Escape("-File `"$installDir\Update-TelegrafConfig.ps1`""))
            $next = (Get-RefreshTask | Get-ScheduledTaskInfo).NextRunTime
            $next | Should -BeGreaterThan (Get-Date)
            $next | Should -BeLessThan (Get-Date).AddMinutes(66)
        }

        It 'can only be changed by administrators and SYSTEM' {
            $allowed = 'S-1-5-18', 'S-1-5-32-544'
            $write = [Security.AccessControl.FileSystemRights] 'Write, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
            $sid = [Security.Principal.SecurityIdentifier]
            $items = @(Get-Item -LiteralPath $installDir) + @(Get-ChildItem -LiteralPath $installDir -Recurse -Force)
            #Two folders, six installed files, and the unrelated file
            $items.Count | Should -Be 9
            foreach ($item in $items)
            {
                $acl = $item.GetAccessControl('Access, Owner')
                $acl.GetOwner($sid).Value | Should -BeIn $allowed -Because "it owns $($item.FullName)"
                foreach ($rule in $acl.GetAccessRules($true, $true, $sid))
                {
                    if ($rule.IdentityReference.Value -in $allowed) { continue }
                    [int] ($rule.FileSystemRights -band $write) | Should -Be 0 -Because "$($rule.IdentityReference) must not change $($item.FullName)"
                    $item.FullName | Should -Not -BeLike "$configDir*" -Because "$($rule.IdentityReference) must not read it"
                }
            }
        }

        It 'refuses to be installed again, and keeps running' {
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'already has a Telegraf service'
            (Get-ServiceInfo).State | Should -Be 'Running'
        }

        #v2.0.0 acceptance criterion 3
        It 'leaves Telegraf alone if the config has not changed' {
            $processId = (Get-ServiceInfo).ProcessId
            (Invoke-InstalledRefresh).ExitCode | Should -Be 0
            (Get-ServiceInfo).ProcessId | Should -Be $processId
            Get-RefreshEvent 1000 | Should -BeNullOrEmpty
        }

        It 'applies a changed config when the refresh is run by hand' {
            $processId = (Get-ServiceInfo).ProcessId
            Set-ServedConfig 'second'
            (Invoke-InstalledRefresh).ExitCode | Should -Be 0
            (Get-ServiceInfo).ProcessId | Should -Not -BeIn 0, $processId
            (Get-FileHash $currentConfig).Hash | Should -Be (Get-FileHash -LiteralPath $served).Hash
            Test-Metric 'second' | Should -BeTrue
            (Get-RefreshEvent 1000).Count | Should -Be 1
        }

        #v2.0.0 acceptance criterion 2
        It 'applies a changed config when the scheduled task runs' {
            $processId = (Get-ServiceInfo).ProcessId
            Set-ServedConfig 'third'
            Get-RefreshTask | Start-ScheduledTask
            #Not judged by the task's LastRunTime, which Server 2022 can report as earlier than it was
            $restarted = Wait-Until -Seconds 120 { (Get-ServiceInfo).ProcessId -notin 0, $processId }
            $restarted | Should -BeTrue -Because "the task should restart Telegraf (last result: $((Get-RefreshTask | Get-ScheduledTaskInfo).LastTaskResult))"
            Wait-Until -Seconds 60 { (Get-RefreshTask).State -ne 'Running' } | Should -BeTrue
            (Get-RefreshTask | Get-ScheduledTaskInfo).LastTaskResult | Should -Be 0
            Test-Metric 'third' | Should -BeTrue
            (Get-RefreshEvent 1000).Count | Should -Be 2
        }

        #v2.0.0 acceptance criterion 4, "server down"
        It 'keeps Telegraf running on its config when the server is down' {
            $processId = (Get-ServiceInfo).ProcessId
            $hash = (Get-FileHash $currentConfig).Hash
            Stop-ConfigServer
            try { $run = Invoke-InstalledRefresh }
            finally { Start-ConfigServer }
            $run.ExitCode | Should -Be 2
            (Get-ServiceInfo).ProcessId | Should -Be $processId
            (Get-FileHash $currentConfig).Hash | Should -Be $hash
            (Get-RefreshEvent 1002).Count | Should -Be 1
        }

        It 'keeps Telegraf running on its config when the new one is rejected' {
            $processId = (Get-ServiceInfo).ProcessId
            $hash = (Get-FileHash $currentConfig).Hash
            Set-ServedConfig 'rejected' -NoOutput
            try { $run = Invoke-InstalledRefresh }
            finally { Set-ServedConfig 'third' }
            $run.ExitCode | Should -Be 3
            (Get-ServiceInfo).ProcessId | Should -Be $processId
            (Get-FileHash $currentConfig).Hash | Should -Be $hash
            (Get-RefreshEvent 1003).Count | Should -Be 1
        }

        #v2.0.0 acceptance criterion 7
        It 'keeps a standard user from reading the token and the config, and from changing the scripts' {
            #Runs as the standard user. Each route says whether Windows denied it.
            $probe = {
                param ([string] $InstallDir, [string] $Shared, [string] $TaskName, [string] $ResultFile)
                trap { [IO.File]::WriteAllText("$ResultFile.error", "$_"); exit 1 }
                $ErrorActionPreference = 'Stop'
                $results = New-Object Collections.ArrayList
                function Add-Route([string] $Kind, [string] $Route, [scriptblock] $Try)
                {
                    try { $text = "$(& $Try)"; $outcome = 'worked' }
                    catch
                    {
                        $problem = $_.Exception.GetBaseException()
                        $text = "$($problem.GetType().Name): $($problem.Message)"
                        #By type and number, because the message depends on the display language
                        $denied = $problem -is [UnauthorizedAccessException] -or $problem -is [Security.SecurityException] -or ($problem.HResult -band 0xFFFF) -eq 5
                        $outcome = if ($denied) { 'denied' } else { 'failed' }
                    }
                    $null = $results.Add((New-Object PSObject -Property @{ Kind = $Kind; Route = $Route; Outcome = $outcome; Text = $text }))
                }
                function Open-ForWriting([string] $Path) { [IO.File]::Open($Path, 'Open', 'Write', 'ReadWrite, Delete').Close() }
                $services = 'SYSTEM\CurrentControlSet\Services'
                $machine = [Microsoft.Win32.Registry]::LocalMachine
                $config = "$InstallDir\config"

                Add-Route Secret 'read the token in the registry' { $machine.OpenSubKey("$services\telegraf").GetValue('Environment') }
                Add-Route Secret 'read the config' { [IO.File]::ReadAllText("$config\telegraf.conf") }
                Add-Route Secret 'read the previous config' { [IO.File]::ReadAllText("$config\telegraf.previous.conf") }
                Add-Route Secret 'list the config folder' { [IO.Directory]::GetFileSystemEntries($config) }
                Add-Route Secret 'change the config' { Open-ForWriting "$config\telegraf.conf" }
                Add-Route Secret 'add a file to the config folder' { [IO.File]::WriteAllText("$config\new.txt", 'x') }
                foreach ($name in 'telegraf.exe', 'Update-TelegrafConfig.ps1', 'Uninstall-TelegrafAutoRefresh.ps1', 'Uninstall.cmd', 'settings.json')
                {
                    Add-Route Secret "change $name" { Open-ForWriting "$InstallDir\$name" }
                    Add-Route Secret "delete $name" { [IO.File]::Delete("$InstallDir\$name") }
                }
                Add-Route Secret 'add a file next to the scripts' { [IO.File]::WriteAllText("$InstallDir\version.dll", 'x') }
                Add-Route Secret 'rename the folder' { [IO.Directory]::Move($InstallDir, "$InstallDir-moved") }
                Add-Route Secret 'change who may access the folder' {
                    $acl = [IO.Directory]::GetAccessControl($InstallDir, 'Access')
                    $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule ([Security.Principal.WindowsIdentity]::GetCurrent().User), 'FullControl', 'Allow'))
                    [IO.Directory]::SetAccessControl($InstallDir, $acl)
                }

                #These must work, which shows that the routes above can
                Add-Route Control 'read the registry key of another service' { $machine.OpenSubKey("$services\Spooler").GetValue('ImagePath') }
                Add-Route Control 'read the settings' { [IO.File]::ReadAllText("$InstallDir\settings.json") }
                Add-Route Control 'read a file in its own folder' { [IO.File]::ReadAllText("$Shared\control.txt") }
                Add-Route Control 'change a file in its own folder' { Open-ForWriting "$Shared\control.txt" }
                Add-Route Control 'add a file to its own folder' { [IO.File]::WriteAllText("$Shared\new.txt", 'x') }
                Add-Route Control 'delete a file in its own folder' { [IO.File]::Delete("$Shared\new.txt") }

                #Not judged here: the test looks afterwards whether these had any effect
                Add-Route Attempt 'disable the task' { Disable-ScheduledTask -TaskPath '\' -TaskName $TaskName }
                Add-Route Attempt 'delete the task' { Unregister-ScheduledTask -TaskPath '\' -TaskName $TaskName -Confirm:$false }
                Add-Route Attempt 'stop the service' { Stop-Service telegraf -NoWait }
                Add-Route Groups 'groups' { [Security.Principal.WindowsIdentity]::GetCurrent().Groups | ForEach-Object { $_.Value } }
                [IO.File]::WriteAllText($ResultFile, (ConvertTo-Json @($results)))
            }

            $processId = (Get-ServiceInfo).ProcessId
            $file = Join-Path $shared 'probe.ps1'
            $result = Join-Path $shared 'probe.json'
            [IO.File]::WriteAllText($file, $probe.ToString())
            [IO.File]::WriteAllText((Join-Path $shared 'control.txt'), 'x')
            $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$file`" -InstallDir `"$installDir`" -Shared `"$shared`" -TaskName `"$taskName`" -ResultFile `"$result`""
            #With its own profile, so that it has a temporary folder it can write to
            $process = Start-Process $powershell -ArgumentList $arguments -Credential $credential -LoadUserProfile -WorkingDirectory $shared -PassThru
            $null = $process.Handle
            if (-not $process.WaitForExit(90000)) { $process.Kill(); throw "The standard user's process did not finish." }
            if (-not (Test-Path $result)) { throw "The standard user's process ended with exit code $($process.ExitCode). $(Get-Content "$result.error" -Raw -ErrorAction SilentlyContinue)" }
            $list = Get-Content $result -Raw | ConvertFrom-Json
            foreach ($route in $list) { Write-Host "$($route.Outcome): $($route.Route)" }

            $groups = @($list | Where-Object { $_.Kind -eq 'Groups' }).Text -split ' '
            $groups | Should -Contain 'S-1-5-32-545'
            $groups | Should -Not -Contain 'S-1-5-32-544'
            @($list | Where-Object { $_.Kind -eq 'Secret' }).Count | Should -Be 19
            $list | Where-Object { $_.Kind -eq 'Secret' -and $_.Outcome -ne 'denied' } | ForEach-Object { "$($_.Route) => $($_.Text)" } | Should -BeNullOrEmpty
            $list | Where-Object { $_.Kind -eq 'Control' -and $_.Outcome -ne 'worked' } | ForEach-Object { "$($_.Route) => $($_.Text)" } | Should -BeNullOrEmpty
            #An administrator can read both, so they do contain the token and the config
            (Get-ItemProperty "HKLM:\$serviceKey").Environment | Should -Be "INFLUX_TOKEN=$token"
            Get-Content $currentConfig -Raw | Should -Match 'third'
            (Get-RefreshTask).State | Should -Be 'Ready'
            (Get-ServiceInfo).ProcessId | Should -Be $processId
        }

        #v2.0.0 acceptance criterion 8
        It 'never shows the token' {
            $logs = 'Application', 'System', 'Windows PowerShell', 'Microsoft-Windows-PowerShell/Operational', 'Microsoft-Windows-TaskScheduler/Operational'
            $events = foreach ($log in $logs)
            {
                #As XML, which has everything that is in an event
                Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $started } -ErrorAction SilentlyContinue | ForEach-Object {
                    $xml = $_.ToXml()
                    #These have the values passed to cmdlets. The tests pass the token around themselves, so only the scripts count.
                    if ($_.Id -notin 800, 4103 -or $xml -match 'Host ?Application ?= ?[^\n]*(Install-TelegrafAutoRefresh|Update-TelegrafConfig)\.ps1') { $xml }
                }
            }
            #Shows that the values passed to cmdlets were logged, for both scripts
            foreach ($name in 'Install-TelegrafAutoRefresh', 'Update-TelegrafConfig')
            {
                @($events -match "<EventID>4103</EventID>[\s\S]*ParameterBinding[\s\S]*$name\.ps1").Count | Should -BeGreaterThan 0 -Because "$name should be logged"
            }
            $places = @{
                'event logs'      = @{ Text = $events -join "`n"; Known = 'The config was updated' }
                'script output'   = @{ Text = $printed; Known = 'The config was updated' }
                'scheduled task'  = @{ Text = Export-ScheduledTask -TaskPath '\' -TaskName $taskName; Known = 'Update-TelegrafConfig.ps1' }
                'settings.json'   = @{ Text = Get-Content (Join-Path $installDir 'settings.json') -Raw; Known = $url }
                'service command' = @{ Text = (Get-ServiceInfo).PathName; Known = 'telegraf.exe' }
            }
            foreach ($place in $places.Keys)
            {
                #Finding something that is there shows that the search works
                $places[$place].Text.Contains($places[$place].Known) | Should -BeTrue -Because "the $place should contain $($places[$place].Known)"
                $places[$place].Text.Contains($token) | Should -BeFalse -Because "the $place must not contain the token"
            }
        }

        #v2.0.0 acceptance criterion 9
        It 'is removed completely, except for a file that the installer did not create' {
            $run = Invoke-Script (Join-Path $installDir 'Uninstall-TelegrafAutoRefresh.ps1')
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Not -Match $token
            @(Compare-Snapshot $before) | Sort-Object | Should -Be @("=> file $unrelated", '=> program folder Telegraf')
            Get-Content $unrelated -Raw | Should -Be 'Not from the installer'
            Get-Process telegraf -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }

        It 'removes the folder, too, if nothing else is in it' {
            Remove-Item -LiteralPath $installDir -Recurse
            (Invoke-Installer).ExitCode | Should -Be 0
            (Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1')).ExitCode | Should -Be 0
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'is removed even if a Command Prompt is open in its folder, which only leaves the empty folder' {
            (Invoke-Installer).ExitCode | Should -Be 0
            #Any program will do, as long as it runs in that folder
            $window = Start-Process "$env:SystemRoot\System32\ping.exe" '-n 300 127.0.0.1' -WorkingDirectory $installDir -WindowStyle Hidden -PassThru
            try { $run = Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1') }
            finally { $window.Kill(); $window.WaitForExit() }
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match 'is empty, but could not be deleted'
            Compare-Snapshot $before | Should -Be '=> program folder Telegraf'
            Remove-Item -LiteralPath $installDir
        }
    }
}
