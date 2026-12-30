#First installations that fail at each step, and uninstalls with each part missing, on a real system.
#These tests change the system, so they only run elevated in CI, never on someone's own PC.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param ()

BeforeAll {
    . (Join-Path $PSScriptRoot 'support\EndToEnd.ps1')
}

Describe 'Installing and uninstalling, when something goes wrong' -Tag 'Elevated' {
    BeforeAll {
        Initialize-EndToEnd
        Set-ServedConfig 'first'
        Start-ConfigServer
        $script:before = @(Get-Snapshot)
        $script:uninstaller = Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1'

        #A program that passes for Telegraf until the service is installed. FAKE_TELEGRAF says what goes wrong then.
        $script:fake = Join-Path $work 'fake telegraf.exe'
        Add-Type -OutputAssembly $fake -OutputType ConsoleApplication -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'support\FakeTelegraf.cs') -Raw)

        #v2.0.0 acceptance criterion 10
        function Assert-FailedInstall([string] $Step, [string] $More = '')
        {
            $run = Invoke-Installer -More $More
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match "failed while $Step"
            $run.Output | Should -Match 'Nothing was installed'
            Compare-Snapshot $before | Should -BeNullOrEmpty
            Get-Process telegraf -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }
    }
    AfterAll { Complete-EndToEnd }

    Context 'A first installation leaves nothing behind' {
        AfterEach {
            $env:FAKE_TELEGRAF = ''
            Reset-Machine
        }

        It 'if a file cannot be copied' {
            Use-LockedFile (Join-Path $package 'Uninstall.cmd') 'None' { Assert-FailedInstall 'copying the files' }
        }

        It 'if the event log source cannot be registered' {
            Use-DeniedKey 'SYSTEM\CurrentControlSet\Services\EventLog\Application' { Assert-FailedInstall 'registering the event log source' }
        }

        It 'if the service cannot be installed' {
            $env:FAKE_TELEGRAF = 'refuse'
            Assert-FailedInstall 'installing the service' "-TelegrafPath `"$fake`""
        }

        It 'if the token cannot be saved' {
            $env:FAKE_TELEGRAF = 'lock'
            Assert-FailedInstall 'saving the token' "-TelegrafPath `"$fake`""
        }

        It 'if Telegraf does not keep running' {
            Set-ServedConfig 'dead' -DeadOutput
            try { Assert-FailedInstall 'starting Telegraf' }
            finally { Set-ServedConfig 'first' }
        }

        It 'if the scheduled task cannot be created' {
            #A folder with the name of the task is in the way
            $scheduler = New-Object -ComObject Schedule.Service
            $scheduler.Connect()
            $root = $scheduler.GetFolder('\')
            $null = $root.CreateFolder($taskName)
            try { Assert-FailedInstall 'creating the scheduled task' }
            finally { $root.DeleteFolder($taskName, 0) }
        }

        It 'or says so if it could not remove everything' {
            $env:FAKE_TELEGRAF = 'refuse'
            #The uninstaller can't delete the event log source then
            $null = [Diagnostics.EventLog]::CreateEventSource('TelegrafAutoRefresh', 'Application')
            Use-DeniedKey 'SYSTEM\CurrentControlSet\Services\EventLog\Application' { $script:run = Invoke-Installer -More "-TelegrafPath `"$fake`"" }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Not everything could be removed'
            #It can be finished later
            (Invoke-Script $uninstaller).ExitCode | Should -Be 0
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }
    }

    Context 'Uninstalling removes the rest' {
        AfterEach { Reset-Machine }

        It 'if <Name> is missing' -TestCases @(
            @{ Name = 'the service'; Setup = { Stop-Service telegraf; & sc.exe delete telegraf | Out-Null; Wait-Until { -not (Test-Path "HKLM:\$serviceKey") } | Should -BeTrue } }
            @{ Name = 'the scheduled task'; Setup = { Get-RefreshTask | Unregister-ScheduledTask -Confirm:$false } }
            @{ Name = 'settings.json'; Setup = { Remove-Item -LiteralPath (Join-Path $installDir 'settings.json') } }
            @{ Name = 'the whole folder'; Setup = { Stop-Service telegraf; Wait-Until { Remove-Item -LiteralPath $installDir -Recurse -Force -ErrorAction SilentlyContinue; -not (Test-Path $installDir) } | Should -BeTrue } }
            @{ Name = 'every event log source'; Setup = { foreach ($source in 'telegraf', 'TelegrafAutoRefresh') { [Diagnostics.EventLog]::DeleteEventSource($source) } } }
        ) {
            param ($Setup)
            (Invoke-Installer).ExitCode | Should -Be 0
            . $Setup
            (Invoke-Script $uninstaller).ExitCode | Should -Be 0
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'if the installation was interrupted before there was a service. It cannot be changed' {
            $null = New-Item -ItemType Directory -Path $configDir
            [IO.File]::WriteAllText((Join-Path $installDir 'settings.json'), "{ `"configUrl`": `"$url`", `"serviceName`": `"telegraf`" }")
            [IO.File]::WriteAllText((Join-Path $installDir 'telegraf.partial'), 'x')
            [IO.File]::WriteAllText($currentConfig, 'x')
            $null = New-Item "HKLM:\$serviceKey"
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'is not complete'
            (Invoke-Script $uninstaller).ExitCode | Should -Be 0
            Compare-Snapshot $before | Should -BeNullOrEmpty
        }

        It 'but never a Telegraf that was installed in another way, also not next to our settings' {
            $null = New-Item -ItemType Directory -Path $installDir
            [IO.File]::WriteAllText((Join-Path $installDir 'settings.json'), "{ `"configUrl`": `"$url`", `"serviceName`": `"telegraf`" }")
            & sc.exe create telegraf binPath= '"C:\other\telegraf.exe" --config "C:\other\telegraf.conf"' | Out-Null
            $with = @(Get-Snapshot)
            $run = Invoke-Installer
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'already has a Telegraf service'
            $run = Invoke-Script $uninstaller
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Nothing was changed'
            Compare-Snapshot $with | Should -BeNullOrEmpty
        }
    }
}
