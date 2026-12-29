#Tests of the batch scripts, end to end, with real Telegraf, a real service and a fake config server.
#The tests tagged Elevated install and remove things, so they only run in CI, never on someone's own PC.
#Set BATCH_SCRIPT_DIR to test copies of the scripts from another folder, such as those of an older commit.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param ()

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    $script:scripts = if ($env:BATCH_SCRIPT_DIR) { $env:BATCH_SCRIPT_DIR } else { $repo }
    $temp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    #Spaces, brackets and an ampersand, to catch quoting mistakes
    $script:work = Join-Path $temp "batch tests (a & b) $PID"
    $null = New-Item -ItemType Directory -Path $work -Force

    $script:installDir = 'C:\Program Files\Telegraf'
    #The characters that InfluxDB tokens contain
    $script:token = 'Test-Token_0123456789abcdefABCDEF=='
    $script:port = 18086
    $script:url = "http://127.0.0.1:$port/api/v2/telegrafs/0123456789abcdef"
    $script:exampleToken = 'TOKEN_VALUE_HERE_BETWEEN_DOUBLE_QUOTES'
    $script:exampleUrl = 'http://endpoint-fqdn-or-ip-address-here:8086/api/v2/telegrafs/012345678abcdef'
    $script:served = Join-Path $work 'served.conf'
    $script:metrics = Join-Path $work 'metrics.out'
    $script:goodConfig = @"
[agent]
  interval = "2s"
  flush_interval = "2s"
[[inputs.mem]]
[[outputs.file]]
  files = ['$metrics']
"@
    $script:server = $null

    function Assert-CI
    {
        if ($env:CI -ne 'true')
        {
            throw 'These tests install a service, a scheduled task and a machine-wide variable. They only run in CI.'
        }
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

    function Stop-ConfigServer
    {
        if ($script:server -and -not $script:server.HasExited)
        {
            $script:server.Kill()
            $script:server.WaitForExit()
        }
        $script:server = $null
    }

    function Start-ConfigServer([string] $ServerToken = $token, [string] $Config = $goodConfig)
    {
        Stop-ConfigServer
        [IO.File]::WriteAllText($served, $Config)
        $file = Join-Path $PSScriptRoot 'support\FakeConfigServer.ps1'
        $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$file`" -Port $port -Token $ServerToken -ConfigPath `"$served`""
        $script:server = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden
        $listening = Wait-Until {
            $client = New-Object Net.Sockets.TcpClient
            try { $client.Connect('127.0.0.1', $port); $true } catch { $false } finally { $client.Close() }
        }
        if (-not $listening) { throw 'The fake config server did not start.' }
    }

    #Runs a batch file the way a double-click would, except that "pause" gets no input and returns at once.
    #A time limit, because a script that waits for an answer is a failure.
    function Invoke-Batch([string] $Path, [string] $Arguments = '', [int] $Seconds = 180)
    {
        Assert-CI
        $log = Join-Path $work 'output.log'
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = "$env:SystemRoot\System32\cmd.exe"
        $info.Arguments = "/d /s /c `"`"$Path`" $Arguments <nul >`"$log`" 2>&1`""
        $info.UseShellExecute = $false
        $info.WorkingDirectory = $work
        $process = [Diagnostics.Process]::Start($info)
        if (-not $process.WaitForExit($Seconds * 1000))
        {
            & taskkill.exe /T /F /PID $process.Id | Out-Null
            throw "$Path did not finish within $Seconds seconds. Output: $(Get-Content $log -Raw)"
        }
        $output = "$(Get-Content $log -Raw)"
        #Shown in the CI log, to explain a failure
        Write-Host "> $(Split-Path -Leaf $Path) => $($process.ExitCode)`n$output"
        New-Object PSObject -Property @{ ExitCode = $process.ExitCode; Output = $output }
    }

    #A folder holding what a user would have: the scripts, telegraf.exe, and the two values filled in
    function New-InstallFolder([string] $Token = $token, [string] $Url = $url)
    {
        $folder = Join-Path $work ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path $folder
        foreach ($name in 'install_telegraf.cmd', 'restart_telegraf.cmd', 'uninstall_telegraf.cmd')
        {
            Copy-Item -LiteralPath (Join-Path $scripts $name) -Destination $folder
        }
        Copy-Item -LiteralPath $telegraf -Destination $folder
        $installer = Join-Path $folder 'install_telegraf.cmd'
        $text = [IO.File]::ReadAllText($installer)
        foreach ($example in $exampleToken, $exampleUrl)
        {
            if (-not $text.Contains($example)) { throw "The installer no longer contains $example" }
        }
        [IO.File]::WriteAllText($installer, $text.Replace($exampleToken, $Token).Replace($exampleUrl, $Url))
        return $folder
    }

    function Install-UnderTest
    {
        Invoke-Batch (Join-Path (New-InstallFolder) 'install_telegraf.cmd')
    }

    #Removes everything an install can leave behind, so that tests don't depend on each other
    function Reset-Machine
    {
        if ($env:CI -ne 'true') { return }
        Get-ScheduledTask -TaskName 'Restart_Telegraf' -ErrorAction SilentlyContinue |
            Unregister-ScheduledTask -Confirm:$false
        if (Get-Service telegraf -ErrorAction SilentlyContinue)
        {
            Stop-Service telegraf -Force -ErrorAction SilentlyContinue
            & sc.exe delete telegraf | Out-Null
        }
        Get-Process telegraf -ErrorAction SilentlyContinue | Stop-Process -Force
        Remove-Item 'HKLM:\SYSTEM\CurrentControlSet\Services\EventLog\Application\telegraf' -Recurse -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', $null, 'Machine')
        $gone = Wait-Until {
            Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
            -not (Test-Path $installDir) -and -not (Get-Service telegraf -ErrorAction SilentlyContinue)
        }
        if (-not $gone) { throw 'Could not clean up the Telegraf installation.' }
    }

    function Get-RestartTask
    {
        Get-ScheduledTask -TaskPath '\Misc\' -TaskName 'Restart_Telegraf' -ErrorAction SilentlyContinue
    }

    function Get-ServicePid
    {
        (Get-CimInstance Win32_Service -Filter "Name='telegraf'").ProcessId
    }

    function Get-MetricsLength
    {
        if (-not (Test-Path -LiteralPath $metrics)) { return 0 }
        #Ask an open handle: the folder listing can show an old size while Telegraf is writing
        $stream = New-Object IO.FileStream -ArgumentList $metrics, 'Open', 'Read', 'ReadWrite'
        try { $stream.Length } finally { $stream.Close() }
    }

    #A running service is not proof: Telegraf can report "running" without having loaded a config
    function Test-Collecting
    {
        $before = Get-MetricsLength
        Wait-Until { (Get-MetricsLength) -gt $before }
    }

    function Assert-NothingInstalled
    {
        Get-Service telegraf -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-RestartTask | Should -BeNullOrEmpty
        [Environment]::GetEnvironmentVariable('INFLUX_TOKEN', 'Machine') | Should -BeNullOrEmpty
        Test-Path $installDir | Should -BeFalse
    }
}

AfterAll {
    Stop-ConfigServer
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Fake config server' {
    BeforeAll {
        Start-ConfigServer -Config 'first'

        function Get-Status([string] $Method, [hashtable] $Headers)
        {
            try
            {
                [int](Invoke-WebRequest -Uri $url -Method $Method -Headers $Headers -UseBasicParsing).StatusCode
            }
            catch
            {
                [int]$_.Exception.Response.StatusCode
            }
        }
    }
    AfterAll { Stop-ConfigServer }

    It 'returns the current file to a request with the token' {
        $headers = @{ Authorization = "Token $token" }
        $response = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing
        [Text.Encoding]::ASCII.GetString($response.RawContentStream.ToArray()) | Should -Be 'first'
        [IO.File]::WriteAllText($served, 'second')
        $response = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing
        [Text.Encoding]::ASCII.GetString($response.RawContentStream.ToArray()) | Should -Be 'second'
    }

    It 'returns 401 without the right token' {
        Get-Status 'GET' @{} | Should -Be 401
        Get-Status 'GET' @{ Authorization = 'Token wrong' } | Should -Be 401
    }

    It 'returns 405 for HEAD, like InfluxDB 2' {
        Get-Status 'HEAD' @{ Authorization = "Token $token" } | Should -Be 405
    }
}

Describe 'Batch scripts' -Tag 'Elevated' {
    BeforeAll {
        Assert-CI
        $script:telegraf = & (Join-Path $repo 'build\Get-Telegraf.ps1') -Version '1.27.4'
        Remove-Item Env:\INFLUX_TOKEN -ErrorAction SilentlyContinue
        Reset-Machine
    }
    AfterAll { Reset-Machine }

    Context 'The installer refuses to go on' {
        BeforeEach { Reset-Machine; Start-ConfigServer }
        AfterEach { Stop-ConfigServer }

        #v1.0.0 acceptance criterion 4
        It 'with the example token and URL' {
            $run = Invoke-Batch (Join-Path (New-InstallFolder -Token $exampleToken -Url $exampleUrl) 'install_telegraf.cmd')
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Set your InfluxDB token'
            Assert-NothingInstalled
        }

        It 'with only the example URL' {
            $run = Invoke-Batch (Join-Path (New-InstallFolder -Url $exampleUrl) 'install_telegraf.cmd')
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Set your InfluxDB Telegraf config URL'
            Assert-NothingInstalled
        }

        It 'with only the example token' {
            $run = Invoke-Batch (Join-Path (New-InstallFolder -Token $exampleToken) 'install_telegraf.cmd')
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Set your InfluxDB token'
            Assert-NothingInstalled
        }

        It 'when the config server cannot be reached' {
            $folder = New-InstallFolder
            Stop-ConfigServer
            $run = Invoke-Batch (Join-Path $folder 'install_telegraf.cmd')
            $run.ExitCode | Should -Be 1
            Assert-NothingInstalled
        }

        It 'when the token is rejected' {
            Start-ConfigServer -ServerToken 'another-token'
            $run = Invoke-Batch (Join-Path (New-InstallFolder) 'install_telegraf.cmd')
            $run.ExitCode | Should -Be 1
            Assert-NothingInstalled
        }
    }

    Context 'An installed Telegraf' {
        BeforeAll {
            Reset-Machine
            Start-ConfigServer
            $script:install = Install-UnderTest

            #The tests of the restart script need a working Telegraf to start from. A test that failed before
            #this one can have left it broken, and this keeps one failure from causing others.
            function Start-TelegrafIfNeeded
            {
                if (-not (Test-Collecting))
                {
                    Restart-Service telegraf -Force
                    Test-Collecting | Should -BeTrue
                }
            }

            function Invoke-Restart
            {
                Invoke-Batch (Join-Path $installDir 'restart_telegraf.cmd') "`"$url`""
            }
        }
        AfterAll { Stop-ConfigServer; Reset-Machine }

        It 'installs successfully without printing the token' {
            $install.ExitCode | Should -Be 0
            $install.Output | Should -Not -Match ([regex]::Escape($token))
        }

        It 'collects metrics without Windows being restarted' {
            (Get-Service telegraf).Status | Should -Be 'Running'
            Test-Collecting | Should -BeTrue
        }

        #v1.0.0 acceptance criterion 2
        It 'has a scheduled task that starts the restart script' {
            $before = Get-ServicePid
            $started = (Get-Date).AddSeconds(-2)
            Get-RestartTask | Start-ScheduledTask
            $finished = Wait-Until -Seconds 120 {
                $info = Get-RestartTask | Get-ScheduledTaskInfo
                #267009 means that the task is still running
                (Get-RestartTask).State -ne 'Running' -and $info.LastRunTime -gt $started -and $info.LastTaskResult -ne 267009
            }
            $finished | Should -BeTrue
            (Get-RestartTask | Get-ScheduledTaskInfo).LastTaskResult | Should -Be 0
            Get-ServicePid | Should -Not -Be $before
            Test-Collecting | Should -BeTrue
        }

        It 'has a scheduled task that runs within the next hour' {
            (Get-RestartTask | Get-ScheduledTaskInfo).NextRunTime | Should -BeLessThan (Get-Date).AddMinutes(61)
        }

        It 'refuses to install a second time' {
            $run = Install-UnderTest
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'already installed'
            (Get-Service telegraf).Status | Should -Be 'Running'
        }

        #v1.0.0 acceptance criterion 3
        It 'keeps Telegraf running when the config server is stopped' {
            Start-TelegrafIfNeeded
            $before = Get-ServicePid
            Stop-ConfigServer
            try
            {
                $run = Invoke-Restart
                $run.ExitCode | Should -Be 1
                #Long enough for a restarted Telegraf to give up and exit
                Start-Sleep -Seconds 5
                Get-ServicePid | Should -Be $before
                (Get-Service telegraf).Status | Should -Be 'Running'
            }
            finally { Start-ConfigServer }
        }

        It 'keeps Telegraf running when the token is rejected' {
            Start-TelegrafIfNeeded
            $before = Get-ServicePid
            Start-ConfigServer -ServerToken 'another-token'
            try
            {
                (Invoke-Restart).ExitCode | Should -Be 1
                Get-ServicePid | Should -Be $before
            }
            finally { Start-ConfigServer }
        }

        It 'keeps Telegraf running when the config does not load' {
            Start-TelegrafIfNeeded
            $before = Get-ServicePid
            [IO.File]::WriteAllText($served, '<html><body>Not a config</body></html>')
            try
            {
                (Invoke-Restart).ExitCode | Should -Be 1
                Get-ServicePid | Should -Be $before
            }
            finally { [IO.File]::WriteAllText($served, $goodConfig) }
        }

        It 'still restarts when one input fails to collect, <Name>' -TestCases @(
            @{ Name = 'with messages on the screen'; LogFile = $false }
            @{ Name = 'with messages in a log file'; LogFile = $true }
        ) {
            param ($LogFile)
            Start-TelegrafIfNeeded
            $before = Get-ServicePid
            $config = $goodConfig
            if ($LogFile) { $config = $config.Replace('[agent]', "[agent]`n  logfile = '$(Join-Path $work 'telegraf.log')'") }
            $failing = "$config`n[[inputs.exec]]`n  commands = ['cmd /c exit 3']`n  data_format = `"influx`""
            [IO.File]::WriteAllText($served, $failing)
            try
            {
                (Invoke-Restart).ExitCode | Should -Be 0
                Get-ServicePid | Should -Not -Be $before
                Test-Collecting | Should -BeTrue
            }
            finally { [IO.File]::WriteAllText($served, $goodConfig) }
        }

        It 'starts Telegraf again if it was stopped' {
            Stop-Service telegraf -Force
            (Invoke-Restart).ExitCode | Should -Be 0
            (Get-Service telegraf).Status | Should -Be 'Running'
            Test-Collecting | Should -BeTrue
        }

        It 'picks up a changed token at the next restart' {
            $newToken = 'Replaced-Token_9876543210=='
            [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', $newToken, 'Machine')
            Start-ConfigServer -ServerToken $newToken
            (Invoke-Restart).ExitCode | Should -Be 0
            Test-Collecting | Should -BeTrue
        }

        It 'is removed completely by the installed uninstaller' {
            $run = Invoke-Batch (Join-Path $installDir 'uninstall_telegraf.cmd')
            $run.ExitCode | Should -Be 0
            $null = Wait-Until { -not (Test-Path $installDir) }
            Assert-NothingInstalled
        }

        It 'can be uninstalled again when nothing is left' {
            $run = Invoke-Batch (Join-Path (New-InstallFolder) 'uninstall_telegraf.cmd')
            $run.ExitCode | Should -Be 0
            Assert-NothingInstalled
        }
    }

    Context 'The uninstaller' {
        BeforeEach { Reset-Machine; Start-ConfigServer }
        AfterEach { Stop-ConfigServer }

        #v1.0.0 acceptance criterion 1
        It 'leaves alone the folder it is run from' {
            $folder = Join-Path $work 'unrelated (files) & more'
            $null = New-Item -ItemType Directory -Path "$folder\sub" -Force
            Set-Content -LiteralPath "$folder\mine.txt" -Value 'keep'
            Set-Content -LiteralPath "$folder\sub\also mine.txt" -Value 'keep'
            #A copy, because the uninstaller under test may delete whatever is around it
            Copy-Item -LiteralPath (Join-Path $scripts 'uninstall_telegraf.cmd') -Destination $folder

            $run = Invoke-Batch "$folder\uninstall_telegraf.cmd"
            #The original deleted the folder from a second process, so give such a thing time to happen
            Start-Sleep -Seconds 5

            "$folder\mine.txt" | Should -Exist
            "$folder\sub\also mine.txt" | Should -Exist
            "$folder\uninstall_telegraf.cmd" | Should -Exist
            $run.ExitCode | Should -Be 0
        }

        It 'keeps a file that it did not install' {
            (Install-UnderTest).ExitCode | Should -Be 0
            Set-Content -LiteralPath "$installDir\my notes.txt" -Value 'keep'

            $run = Invoke-Batch (Join-Path $installDir 'uninstall_telegraf.cmd')
            $run.ExitCode | Should -Be 0
            Start-Sleep -Seconds 5
            @(Get-ChildItem $installDir).Name | Should -Be @('my notes.txt')
            Get-Service telegraf -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }

        It 'cleans up after an installation that failed halfway' {
            #A read-only telegraf.exe from an earlier installation can't be overwritten
            $null = New-Item -ItemType Directory -Path $installDir
            Set-Content "$installDir\restart_telegraf.cmd" 'old'
            Set-Content "$installDir\telegraf.exe" 'old'
            Set-ItemProperty "$installDir\telegraf.exe" -Name IsReadOnly -Value $true

            $run = Install-UnderTest
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'failed while copying files'
            Get-Service telegraf -ErrorAction SilentlyContinue | Should -BeNullOrEmpty

            (Invoke-Batch (Join-Path (New-InstallFolder) 'uninstall_telegraf.cmd')).ExitCode | Should -Be 0
            Assert-NothingInstalled
        }

        It 'finishes when telegraf.exe is already gone' {
            (Install-UnderTest).ExitCode | Should -Be 0
            Stop-Service telegraf -Force
            $deleted = Wait-Until {
                Remove-Item "$installDir\telegraf.exe" -ErrorAction SilentlyContinue
                -not (Test-Path "$installDir\telegraf.exe")
            }
            $deleted | Should -BeTrue

            $run = Invoke-Batch (Join-Path (New-InstallFolder) 'uninstall_telegraf.cmd')
            $run.ExitCode | Should -Be 0
            Assert-NothingInstalled
        }
    }

    Context 'A Telegraf that was installed in another way' {
        BeforeEach { Reset-Machine; Start-ConfigServer }
        AfterEach
        {
            Stop-ConfigServer
            Reset-Machine
            Remove-Item 'C:\Program Files\InfluxData' -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'is left alone by the installer and uninstaller, in <Folder>' -TestCases @(
            @{ Folder = 'C:\Program Files\InfluxData\telegraf' }
            #Telegraf's own instructions use the same folder as these scripts
            @{ Folder = 'C:\Program Files\Telegraf' }
        ) {
            param ($Folder)
            $null = New-Item -ItemType Directory -Path $Folder -Force
            Set-Content "$Folder\telegraf.exe" 'theirs'
            $null = New-Service -Name telegraf -BinaryPathName "`"$Folder\telegraf.exe`" --config `"$Folder\telegraf.conf`""
            [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', 'theirs', 'Machine')

            foreach ($script in 'install_telegraf.cmd', 'uninstall_telegraf.cmd')
            {
                $run = Invoke-Batch (Join-Path (New-InstallFolder) $script)
                $run.ExitCode | Should -Be 1
                $run.Output | Should -Match 'Nothing was changed'
                Get-Service telegraf -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
                Get-Content "$Folder\telegraf.exe" | Should -Be 'theirs'
                [Environment]::GetEnvironmentVariable('INFLUX_TOKEN', 'Machine') | Should -Be 'theirs'
            }
        }

        It 'is left alone when it has no service' {
            $null = New-Item -ItemType Directory -Path $installDir
            Set-Content "$installDir\telegraf.exe" 'theirs'
            foreach ($script in 'install_telegraf.cmd', 'uninstall_telegraf.cmd')
            {
                (Invoke-Batch (Join-Path (New-InstallFolder) $script)).ExitCode | Should -Be 1
                Get-Content "$installDir\telegraf.exe" | Should -Be 'theirs'
            }
        }
    }

    Context 'The scheduled task' {
        BeforeAll { Reset-Machine; Start-ConfigServer }
        AfterAll { Stop-ConfigServer; Reset-Machine }

        It 'replaces an existing task without asking' {
            $action = New-ScheduledTaskAction -Execute 'cmd.exe'
            $null = Register-ScheduledTask -TaskPath '\Misc\' -TaskName 'Restart_Telegraf' -Action $action -User 'SYSTEM'

            (Install-UnderTest).ExitCode | Should -Be 0

            $task = (Get-RestartTask).Actions[0]
            $task.Execute.Trim('"') | Should -Be "$installDir\restart_telegraf.cmd"
            $task.Arguments.Trim('"') | Should -Be $url
        }
    }
}
