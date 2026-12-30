#Changes an existing installation, and makes the change fail at each step, on a real system.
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

Describe 'Changing an installation' -Tag 'Elevated' {
    BeforeAll {
        Initialize-EndToEnd
        Set-ServedConfig 'first'
        Start-ConfigServer
        $script:before = @(Get-Snapshot)
        (Invoke-Installer).ExitCode | Should -Be 0

        $script:installer = Join-Path $package 'Install-TelegrafAutoRefresh.ps1'
        $script:telegraf = Join-Path $installDir 'telegraf.exe'
        #Works the same, but is another file
        $script:otherTelegraf = Join-Path $work 'other telegraf.exe'
        Copy-Item -LiteralPath (Join-Path $package 'telegraf.exe') -Destination $otherTelegraf
        (Get-Item -LiteralPath $otherTelegraf).IsReadOnly = $false
        $stream = [IO.File]::Open($otherTelegraf, 'Append')
        $stream.WriteByte(0)
        $stream.Close()

        #The change must fail at this step, and leave everything as it was
        function Assert-FailedChange([string] $Arguments, [string] $Step)
        {
            $installation = @(Get-Installation)
            $run = Invoke-Script $installer $Arguments
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match "failed while $Step"
            $run.Output | Should -Match 'Everything was put back as it was'
            Get-Installation | Should -Be $installation
            (Get-ServiceInfo).State | Should -Be 'Running'
            Test-Metric 'first' | Should -BeTrue
        }
    }
    AfterAll { Complete-EndToEnd }

    It 'changes only the interval while the server is down, without a restart' {
        $processId = (Get-ServiceInfo).ProcessId
        Stop-ConfigServer
        try { $run = Invoke-Script $installer '-RefreshMinutes 30' }
        finally { Start-ConfigServer }
        $run.ExitCode | Should -Be 0
        (Get-RefreshTask).Triggers[0].Repetition.Interval | Should -Be 'PT30M'
        (Get-ServiceInfo).ProcessId | Should -Be $processId
    }

    It 'changes nothing if the server does not accept the new token' {
        $installation = @(Get-Installation)
        $processId = (Get-ServiceInfo).ProcessId
        $run = Invoke-Script $installer "-TokenFile `"$secondTokenFile`" -RefreshMinutes 45"
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'Nothing was changed'
        Get-Installation | Should -Be $installation
        (Get-ServiceInfo).ProcessId | Should -Be $processId
    }

    It 'puts everything back if a script cannot be replaced' {
        $processId = (Get-ServiceInfo).ProcessId
        Use-LockedFile (Join-Path $package 'Uninstall.cmd') 'None' { Assert-FailedChange '-RefreshMinutes 45' 'replacing the scripts' }
        (Get-ServiceInfo).ProcessId | Should -Be $processId
    }

    It 'puts everything back if telegraf.exe cannot be replaced' {
        Use-LockedFile $telegraf 'Read' { Assert-FailedChange "-TelegrafPath `"$otherTelegraf`" -RefreshMinutes 45" 'replacing telegraf.exe' }
    }

    It 'puts everything back if the token cannot be changed' {
        Start-ConfigServer -ServerToken $secondToken
        try { Use-DeniedKey $serviceKey { Assert-FailedChange "-TokenFile `"$secondTokenFile`" -TelegrafPath `"$otherTelegraf`"" 'changing the token' } }
        finally { Start-ConfigServer }
    }

    It 'puts everything back if the config cannot be replaced' {
        Start-ConfigServer -ServerToken $secondToken
        Set-ServedConfig 'second'
        try { Use-LockedFile $currentConfig 'Read' { Assert-FailedChange "-ConfigUrl `"$url-2`" -TokenFile `"$secondTokenFile`"" 'replacing the config' } }
        finally { Start-ConfigServer }
    }

    It 'puts everything back if Telegraf does not keep running with the new settings' {
        Start-ConfigServer -ServerToken $secondToken
        Set-ServedConfig 'dead' -DeadOutput
        try { Assert-FailedChange "-ConfigUrl `"$url-2`" -TokenFile `"$secondTokenFile`" -TelegrafPath `"$otherTelegraf`" -RefreshMinutes 45" 'starting Telegraf' }
        finally { Start-ConfigServer }
    }

    It 'changes the address, the token, telegraf.exe and the interval' {
        Set-ServedConfig 'second'
        Start-ConfigServer -ServerToken $secondToken
        (Invoke-Script $installer "-ConfigUrl `"$url-2`" -TokenFile `"$secondTokenFile`" -TelegrafPath `"$otherTelegraf`" -RefreshMinutes 45").ExitCode | Should -Be 0
        Test-Metric 'second' $secondToken | Should -BeTrue
        (Get-Content (Join-Path $installDir 'settings.json') -Raw | ConvertFrom-Json).configUrl | Should -Be "$url-2"
        (Get-ItemProperty "HKLM:\$serviceKey").Environment | Should -Be "INFLUX_TOKEN=$secondToken"
        (Get-FileHash $telegraf).Hash | Should -Be (Get-FileHash -LiteralPath $otherTelegraf).Hash
        (Get-RefreshTask).Triggers[0].Repetition.Interval | Should -Be 'PT45M'
        (Get-ChildItem $configDir).Name | Sort-Object | Should -Be 'telegraf.conf', 'telegraf.previous.conf'
    }

    It 'installs the scripts and telegraf.exe from its own folder without any parameters, and keeps the rest' {
        [IO.File]::AppendAllText((Join-Path $package 'Update-TelegrafConfig.ps1'), "`r`n#A newer version`r`n")
        $environment = (Get-ItemProperty "HKLM:\$serviceKey").Environment
        Stop-ConfigServer
        try { $run = Invoke-Script $installer }
        finally { Start-ConfigServer -ServerToken $secondToken }
        $run.ExitCode | Should -Be 0
        foreach ($file in 'telegraf.exe', 'Update-TelegrafConfig.ps1')
        {
            (Get-FileHash (Join-Path $installDir $file)).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $package $file)).Hash
        }
        (Get-ItemProperty "HKLM:\$serviceKey").Environment | Should -Be $environment
        (Get-RefreshTask).Triggers[0].Repetition.Interval | Should -Be 'PT45M'
        Test-Metric 'second' $secondToken | Should -BeTrue
        (Invoke-InstalledRefresh).ExitCode | Should -Be 0
    }

    It 'keeps the folder, the registry key and telegraf.exe restricted' {
        #telegraf.exe was replaced, so its access rules are new
        $sid = [Security.Principal.SecurityIdentifier]
        $write = [Security.AccessControl.FileSystemRights] 'Write, Delete, ChangePermissions, TakeOwnership'
        foreach ($item in Get-ChildItem -LiteralPath $installDir -Recurse -Force)
        {
            foreach ($rule in $item.GetAccessControl('Access').GetAccessRules($true, $true, $sid))
            {
                if ($rule.IdentityReference.Value -in 'S-1-5-18', 'S-1-5-32-544') { continue }
                [int] ($rule.FileSystemRights -band $write) | Should -Be 0 -Because "$($rule.IdentityReference) must not change $($item.FullName)"
                $item.FullName | Should -Not -BeLike "$configDir*"
            }
        }
        (Get-Acl "HKLM:\$serviceKey").GetAccessRules($true, $true, $sid) | ForEach-Object { $_.IdentityReference.Value } | Should -BeIn 'S-1-5-18', 'S-1-5-32-544'
    }

    It 'does not start a disabled Telegraf, and lets the next refresh prove the new config' {
        Stop-Service telegraf
        Set-Service telegraf -StartupType Disabled
        Set-ServedConfig 'third'
        try
        {
            (Invoke-Script $installer "-ConfigUrl `"$url`"").ExitCode | Should -Be 0
            (Get-ServiceInfo).State | Should -Be 'Stopped'
            (Get-ServiceInfo).StartMode | Should -Be 'Disabled'
            Get-Content $currentConfig -Raw | Should -Match 'third'
        }
        finally { Set-Service telegraf -StartupType Automatic }
        (Invoke-InstalledRefresh).ExitCode | Should -Be 0
        Test-Metric 'third' $secondToken | Should -BeTrue
    }

    It 'never shows the old or the new token' {
        Assert-TokenHidden 'Install-TelegrafAutoRefresh' -KnownEvent 'interrupted update was finished' -KnownOutput 'Changing the installation'
    }

    It 'can be uninstalled after a change was killed' {
        $script:oldTelegraf = Join-Path $configDir 'telegraf.previous.exe'
        Stop-ScriptWhen $installer "-TelegrafPath `"$otherTelegraf`"" { Test-Path $oldTelegraf }
        $oldTelegraf | Should -Exist
        (Invoke-Script (Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1')).ExitCode | Should -Be 0
        Compare-Snapshot $before | Should -BeNullOrEmpty
    }
}
