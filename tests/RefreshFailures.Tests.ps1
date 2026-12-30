#What the refresh does when something goes wrong, on a real system, with real Telegraf and a real service.
#These tests change the system, so they only run elevated in CI, never on someone's own PC.
#The tests build on each other, in this order.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param ()

BeforeAll {
    . (Join-Path $PSScriptRoot 'support\EndToEnd.ps1')
}

Describe 'Refresh, when something goes wrong' -Tag 'Elevated' {
    BeforeAll {
        Initialize-EndToEnd
        Set-ServedConfig 'first'
        Start-ConfigServer
        (Invoke-Installer).ExitCode | Should -Be 0
        $script:refresh = Join-Path $installDir 'Update-TelegrafConfig.ps1'
        $script:rejected = Join-Path $configDir 'telegraf.rejected.conf'
        $script:unproven = Join-Path $configDir 'telegraf.unproven'

        #A moment after the marker file appears, the new config is in place. This doesn't look at the config itself, because
        #a file can't be replaced while the test reads it.
        $script:polls = 0
        $script:swapped = { (Test-Path $unproven) -and ($script:polls++) -gt 2 }

        #Telegraf runs on the config with this marker, and nothing is left unfinished
        function Assert-Running([string] $Marker)
        {
            (Get-ServiceInfo).State | Should -Be 'Running'
            Get-Content $currentConfig -Raw | Should -Match "marker = `"$Marker`""
            Test-Metric $Marker | Should -BeTrue
            foreach ($file in 'telegraf.unproven', 'telegraf.partial', 'telegraf.new.conf', 'refresh.lock') { Join-Path $configDir $file | Should -Not -Exist }
        }
    }
    AfterAll { Complete-EndToEnd }

    #v2.0.0 acceptance criterion 4
    It 'keeps Telegraf running on its config: <Name>' -TestCases @(
        @{ Name = 'server down'; Code = 2; Setup = { Stop-ConfigServer } }
        @{ Name = 'wrong token'; Code = 2; Setup = { Start-ConfigServer -ServerToken 'another-token' } }
        @{ Name = 'web page'; Code = 3; Setup = { [IO.File]::WriteAllText($served, '<!DOCTYPE html><html><body>Sign in</body></html>') } }
        @{ Name = 'invalid config'; Code = 3; Setup = { [IO.File]::WriteAllText($served, "[[inputs.no_such_plugin]]`n[[outputs.file]]") } }
        @{ Name = 'empty config'; Code = 3; Setup = { [IO.File]::WriteAllText($served, '') } }
        @{ Name = 'no inputs'; Code = 3; Setup = { Set-ServedConfig 'bad' -NoInput } }
        @{ Name = 'no outputs'; Code = 3; Setup = { Set-ServedConfig 'bad' -NoOutput } }
    ) {
        param ($Code, $Setup)
        $processId = (Get-ServiceInfo).ProcessId
        $hash = (Get-FileHash $currentConfig).Hash
        $events = (Get-RefreshEvent (1000 + $Code)).Count
        . $Setup
        try { $run = Invoke-InstalledRefresh }
        finally
        {
            Set-ServedConfig 'first'
            Start-ConfigServer
        }
        $run.ExitCode | Should -Be $Code
        (Get-ServiceInfo).ProcessId | Should -Be $processId
        (Get-FileHash $currentConfig).Hash | Should -Be $hash
        (Get-RefreshEvent (1000 + $Code)).Count | Should -Be ($events + 1)
    }

    #v2.0.0 acceptance criterion 5
    It 'goes back to the previous config if the new one passes the checks but its output cannot connect' {
        Set-ServedConfig 'dead' -DeadOutput
        (Invoke-InstalledRefresh).ExitCode | Should -Be 4
        Assert-Running 'first'
        (Get-RefreshEvent 1004).Count | Should -Be 1
        Get-Content $rejected -Raw | Should -Match 'marker = "dead"'
    }

    It 'then skips that config, without touching Telegraf or writing an event' {
        $processId = (Get-ServiceInfo).ProcessId
        (Invoke-InstalledRefresh).ExitCode | Should -Be 4
        (Get-ServiceInfo).ProcessId | Should -Be $processId
        (Get-RefreshEvent 1004).Count | Should -Be 1
    }

    It 'tries it again with -Force' {
        (Invoke-Script $refresh '-Force').ExitCode | Should -Be 4
        Assert-Running 'first'
        (Get-RefreshEvent 1004).Count | Should -Be 2
    }

    It 'finishes an update that was killed, also while the server is down' {
        Set-ServedConfig 'second'
        $script:polls = 0
        Stop-ScriptWhen $refresh '' $swapped
        $unproven | Should -Exist
        Get-Content $currentConfig -Raw | Should -Match 'second'
        Stop-ConfigServer
        try { $run = Invoke-InstalledRefresh }
        finally { Start-ConfigServer }
        $run.ExitCode | Should -Be 2
        $run.Output | Should -Match 'interrupted update was finished'
        Assert-Running 'second'
    }

    It 'goes back after it was killed while it tried a config that does not work' {
        Set-ServedConfig 'dead 2' -DeadOutput
        $script:polls = 0
        Stop-ScriptWhen $refresh '' $swapped
        Get-Content $currentConfig -Raw | Should -Match 'dead 2'
        (Invoke-InstalledRefresh).ExitCode | Should -Be 4
        Assert-Running 'second'
    }

    It 'goes back after it was killed while it was going back' {
        Set-ServedConfig 'dead 3' -DeadOutput
        #The rejected config of the test before is removed before the marker file appears
        Stop-ScriptWhen $refresh '' { (Test-Path $unproven) -and (Test-Path $rejected) }
        $unproven | Should -Exist
        Get-Content $rejected -Raw | Should -Match 'dead 3'
        (Invoke-InstalledRefresh).ExitCode | Should -Be 4
        Assert-Running 'second'
        #And the config is remembered, so this is quick
        $processId = (Get-ServiceInfo).ProcessId
        (Invoke-InstalledRefresh).ExitCode | Should -Be 4
        (Get-ServiceInfo).ProcessId | Should -Be $processId
    }

    It 'starts a stopped Telegraf, also while the server is down' {
        $events = (Get-RefreshEvent 1002).Count
        Stop-Service telegraf
        Stop-ConfigServer
        try { $run = Invoke-InstalledRefresh }
        finally { Start-ConfigServer }
        $run.ExitCode | Should -Be 2
        $run.Output | Should -Match 'was started'
        Assert-Running 'second'
        (Get-RefreshEvent 1002).Count | Should -Be ($events + 1)
    }

    It 'leaves a disabled Telegraf alone' {
        Stop-Service telegraf
        Set-Service telegraf -StartupType Disabled
        Set-ServedConfig 'third'
        $events = @(1000..1005 | ForEach-Object { Get-RefreshEvent $_ }).Count
        try
        {
            $run = Invoke-InstalledRefresh
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match 'disabled'
            (Get-ServiceInfo).State | Should -Be 'Stopped'
            Get-Content $currentConfig -Raw | Should -Match 'second'
            @(1000..1005 | ForEach-Object { Get-RefreshEvent $_ }).Count | Should -Be $events
        }
        finally { Set-Service telegraf -StartupType Automatic }
        #Enabled again, it gets the new config
        (Invoke-InstalledRefresh).ExitCode | Should -Be 0
        Assert-Running 'third'
    }

    It 'is not cut off by the uninstaller' {
        Set-ServedConfig 'fourth'
        $process = Start-Process $powershell "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$refresh`"" -WindowStyle Hidden -PassThru
        $null = $process.Handle
        Wait-Until -Seconds 60 { Test-Path $unproven } | Should -BeTrue
        $run = Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1')
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'Waiting for a refresh'
        $process.WaitForExit(10000) | Should -BeTrue
        #It could watch Telegraf for the whole minute
        $process.ExitCode | Should -Be 0
        $installDir | Should -Not -Exist
        Get-ServiceInfo | Should -BeNullOrEmpty
    }
}
