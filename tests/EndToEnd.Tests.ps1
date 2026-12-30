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
    . (Join-Path $PSScriptRoot 'support\EndToEnd.ps1')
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
        Initialize-EndToEnd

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
    }
    AfterAll {
        Complete-EndToEnd
        if ($env:CI -eq 'true' -and $userSid)
        {
            Get-CimInstance Win32_UserProfile -Filter "SID='$userSid'" -OperationTimeoutSec 20 | Remove-CimInstance -OperationTimeoutSec 20 -ErrorAction SilentlyContinue
            Remove-LocalUser -SID $userSid
        }
        if ($shared) { Remove-Item -LiteralPath $shared -Recurse -Force -ErrorAction SilentlyContinue }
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
            #Longer than the slowest refresh
            $task.Task.Settings.ExecutionTimeLimit | Should -Be 'PT30M'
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

        It 'leaves everything as it is if it is installed again with the same settings' {
            $processId = (Get-ServiceInfo).ProcessId
            $installation = @(Get-Installation)
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match 'did not have to be restarted'
            (Get-ServiceInfo).ProcessId | Should -Be $processId
            Get-Installation | Should -Be $installation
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
            Wait-Until -Seconds 150 { (Get-RefreshTask).State -ne 'Running' } | Should -BeTrue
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
                Add-Route Secret 'read the rejected config' { [IO.File]::ReadAllText("$config\telegraf.rejected.conf") }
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
            @($list | Where-Object { $_.Kind -eq 'Secret' }).Count | Should -Be 20
            $list | Where-Object { $_.Kind -eq 'Secret' -and $_.Outcome -ne 'denied' } | ForEach-Object { "$($_.Route) => $($_.Text)" } | Should -BeNullOrEmpty
            $list | Where-Object { $_.Kind -eq 'Control' -and $_.Outcome -ne 'worked' } | ForEach-Object { "$($_.Route) => $($_.Text)" } | Should -BeNullOrEmpty
            #An administrator can read both, so they do contain the token and the config
            (Get-ItemProperty "HKLM:\$serviceKey").Environment | Should -Be "INFLUX_TOKEN=$token"
            Get-Content $currentConfig -Raw | Should -Match 'third'
            Test-Path (Join-Path $configDir 'telegraf.rejected.conf') | Should -BeTrue
            (Get-RefreshTask).State | Should -Be 'Ready'
            (Get-ServiceInfo).ProcessId | Should -Be $processId
        }

        #v2.0.0 acceptance criterion 8
        It 'never shows the token' {
            Assert-TokenHidden 'Install-TelegrafAutoRefresh', 'Update-TelegrafConfig' -KnownEvent 'The config was updated' -KnownOutput 'The config was updated'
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
