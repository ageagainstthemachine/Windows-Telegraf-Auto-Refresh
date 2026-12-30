#Unit tests of changing an installation. The service, the registry, the scheduled task and the downloads are faked, so these
#need no administrator rights and change nothing on the computer.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param ()

BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repo 'Update-TelegrafConfig.ps1')

    #Only the functions of the installer, in a folder like the one of a release, so nothing is installed
    $script:package = (New-Item -ItemType Directory (Join-Path $TestDrive 'package')).FullName
    $script:scripts = 'Update-TelegrafConfig.ps1', 'Uninstall-TelegrafAutoRefresh.ps1', 'Uninstall.cmd'
    $syntax = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'Install-TelegrafAutoRefresh.ps1'), [ref] $null, [ref] $null)
    $functions = $syntax.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object { $_.Extent.Text }
    [IO.File]::WriteAllText((Join-Path $package 'functions.ps1'), ($functions -join "`n"))
    . (Join-Path $package 'functions.ps1')

    $script:serviceName = 'telegraf'
    $script:taskName = 'Telegraf Auto Refresh'
    $script:oldUrl = 'https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef'
    $script:newUrl = 'https://influxdb.example.com/api/v2/telegrafs/fedcba9876543210'
    $script:good = "[[inputs.internal]]`n[[outputs.file]]`n"

    #The things that change something. A test can make one of them fail, and also everything after it, as if it was killed.
    $script:realMove = ${function:Move-File}
    $script:realRemove = ${function:Remove-ConfigFile}
    function Step-Change
    {
        $script:steps++
        if ($script:steps -eq $script:failAt -or ($script:kill -and $script:steps -gt $script:failAt)) { throw 'Not possible.' }
    }

    #Everything that a change can touch
    function Get-Everything
    {
        Get-ChildItem $installDir -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName.Substring($installDir.Length)): $([IO.File]::ReadAllText($_.FullName))" }
        "token: $registryToken"
        "task: $registeredTask"
        "state: $state with $running"
    }

    function New-FakeInstallation
    {
        if (Test-Path $installDir) { Remove-Item $installDir -Recurse }
        $null = New-Item -ItemType Directory $configDir
        foreach ($file in $scripts) { [IO.File]::WriteAllText((Join-Path $installDir $file), "old $file") }
        [IO.File]::WriteAllText($telegraf, 'old telegraf')
        [IO.File]::WriteAllText($settingsFile, (ConvertTo-Json @{ configUrl = $oldUrl; serviceName = 'telegraf' }))
        $paths = Get-ConfigPath $installDir
        [IO.File]::WriteAllText($paths.Current, $good)
        [IO.File]::WriteAllText($paths.Previous, 'older')
        Save-Rejection $paths (ConvertTo-Byte 'rejected') 4
        $script:registryToken = 'old-token'
        $script:registeredTask = '30 minutes'
        $script:state = 'Running'
        $script:running = "old telegraf, $good, old-token"
        $script:starts = 0
        $script:steps = 0
    }

    function ConvertTo-Byte([string] $Text) { , [Text.Encoding]::UTF8.GetBytes($Text) }

    #What the parameters of the installer are
    function Set-Parameter([string] $Url, [string] $File, [switch] $Change, [string] $Exe, [int] $Minutes)
    {
        $script:ConfigUrl = $Url; $script:TokenFile = $File; $script:ChangeToken = $Change; $script:TelegrafPath = $Exe; $script:RefreshMinutes = $Minutes
    }
}

Describe 'Edit-Installation' {
    BeforeEach {
        $script:installDir = Join-Path $TestDrive 'Telegraf'
        $script:configDir = Join-Path $installDir 'config'
        $script:config = Join-Path $configDir 'telegraf.conf'
        $script:telegraf = Join-Path $installDir 'telegraf.exe'
        $script:settingsFile = Join-Path $installDir 'settings.json'
        $script:paths = Get-ConfigPath $installDir
        foreach ($file in $scripts) { [IO.File]::WriteAllText((Join-Path $package $file), "new $file") }
        $script:newTelegraf = Join-Path $package 'telegraf.exe'
        [IO.File]::WriteAllText($newTelegraf, 'new telegraf')
        $script:newTokenFile = Join-Path $TestDrive 'token.txt'
        [IO.File]::WriteAllText($newTokenFile, "new-token`r`n")

        $script:startMode = 'Auto'
        $script:served = "$good#new"
        $script:serverDown = $false
        $script:unusable = @()
        $script:failAt = 0
        $script:kill = $false
        $script:step = ''
        $script:outcome = 'Nothing was changed.'

        Mock Get-RemoteConfig { if ($script:serverDown) { throw (New-Failure 2 'No answer.') }; , (ConvertTo-Byte $script:served) }
        Mock Assert-ConfigLoad {}
        Mock Assert-Telegraf { $Path }
        Mock Write-Host {}
        Mock Get-ServiceToken { if (-not $script:registryToken) { throw 'The service telegraf has no token.' }; $script:registryToken }
        Mock Set-ServiceToken { Step-Change; $script:registryToken = $Token }
        Mock Register-RefreshTask { Step-Change; $script:registeredTask = "$Minutes minutes$(if ($Disabled) { ', disabled' })" }
        Mock Get-ScheduledTask {
            if (-not $script:registeredTask) { return }
            $interval = "PT$([int] ($script:registeredTask -split ' ')[0])M"
            New-Object PSObject -Property @{ Triggers = @(@{ Repetition = @{ Interval = $interval } }); Settings = @{ Enabled = $script:registeredTask -notmatch 'disabled' } }
        }
        Mock Export-ScheduledTask { $script:registeredTask }
        Mock Register-ScheduledTask { $script:registeredTask = $Xml }
        Mock Unregister-ScheduledTask { $script:registeredTask = '' }
        Mock Get-TelegrafState { New-Object PSObject -Property @{ State = $script:state; StartMode = $script:startMode; ProcessId = 100 } }
        Mock Stop-Telegraf { Step-Change; $script:state = 'Stopped'; $script:running = 'nothing' }
        Mock Start-Telegraf {
            Step-Change
            $script:starts++
            $now = [IO.File]::ReadAllText($script:config)
            if ($now -cin $script:unusable) { throw (New-Failure 5 'Telegraf stopped again.') }
            $script:state = 'Running'
            $script:running = "$([IO.File]::ReadAllText($script:telegraf)), $now, $script:registryToken"
        }
        Mock Move-File { Step-Change; & $script:realMove $Path $Target }
        Mock Remove-ConfigFile { foreach ($file in $Path) { Step-Change; & $script:realRemove $file } }

        New-FakeInstallation
    }

    It 'replaces the scripts and telegraf.exe without any parameters, also if the server is down' {
        Set-Parameter
        $script:serverDown = $true
        Edit-Installation
        [IO.File]::ReadAllText($telegraf) | Should -Be 'new telegraf'
        foreach ($name in $scripts) { [IO.File]::ReadAllText((Join-Path $installDir $name)) | Should -Be "new $name" }
        $running | Should -Be "new telegraf, $good, old-token"
        $registeredTask | Should -Be '30 minutes'
        ([IO.File]::ReadAllText($settingsFile) | ConvertFrom-Json).configUrl | Should -Be $oldUrl
        #The previous telegraf.exe and the rejected config are gone
        (Get-ChildItem $configDir).Name | Sort-Object | Should -Be 'telegraf.conf', 'telegraf.previous.conf'
    }

    It 'changes only the interval, without a restart, also if the server is down' {
        Set-Parameter -Minutes 45
        $script:serverDown = $true
        Edit-Installation
        $registeredTask | Should -Be '45 minutes'
        $starts | Should -Be 0
        [IO.File]::ReadAllText($telegraf) | Should -Be 'old telegraf'
        Test-Path $paths.Rejected | Should -BeTrue
    }

    It 'changes the token and the address, and remembers the previous config' {
        Set-Parameter -Url $newUrl -File $newTokenFile
        Edit-Installation
        $running | Should -Be "old telegraf, $served, new-token"
        ([IO.File]::ReadAllText($settingsFile) | ConvertFrom-Json).configUrl | Should -Be $newUrl
        [IO.File]::ReadAllText($paths.Previous) | Should -Be $good
        Test-Path $paths.Unproven | Should -BeFalse
        Test-Path $paths.Rejected | Should -BeFalse
        Should -Invoke Get-RemoteConfig -Times 1 -Exactly -ParameterFilter { $Url -eq $script:newUrl -and $Token -ceq 'new-token' }
    }

    It 'does not restart Telegraf if nothing is different' {
        [IO.File]::WriteAllText($newTokenFile, 'old-token')
        $script:served = $good
        Set-Parameter -Url $oldUrl -File $newTokenFile -Exe $telegraf
        Edit-Installation
        $starts | Should -Be 0
        $state | Should -Be 'Running'
        #But the config that was rejected gets another chance
        Test-Path $paths.Rejected | Should -BeFalse
    }

    It 'creates a missing task again, and keeps a disabled one disabled' {
        Set-Parameter -Url $oldUrl
        $script:registeredTask = ''
        Edit-Installation
        $registeredTask | Should -Be '60 minutes'
        $script:registeredTask = '20 minutes, disabled'
        Edit-Installation
        $registeredTask | Should -Be '20 minutes, disabled'
    }

    It 'repairs a missing token, but only with a new one' {
        $script:registryToken = ''
        Set-Parameter -Minutes 45
        { Edit-Installation } | Should -Throw '*-ChangeToken*'
        Set-Parameter -File $newTokenFile
        Edit-Installation
        $registryToken | Should -Be 'new-token'
    }

    It 'does not start a disabled service, and leaves the new config to be proven later' {
        $script:startMode = 'Disabled'
        $script:state = 'Stopped'
        Set-Parameter -Url $newUrl
        Edit-Installation
        $starts | Should -Be 0
        [IO.File]::ReadAllText($paths.Current) | Should -Be $served
        Test-ContentHash $paths.Current ([IO.File]::ReadAllText($paths.Unproven)) | Should -BeTrue
        #Another change keeps the last config that was proven
        $script:served = "$good#newer"
        Edit-Installation
        [IO.File]::ReadAllText($paths.Previous) | Should -Be $good
    }

    It 'changes nothing if <Name>' -TestCases @(
        @{ Name = 'the server is down'; Setup = { $script:serverDown = $true } }
        @{ Name = 'the new config has no inputs'; Setup = { $script:served = '[[outputs.file]]' } }
        @{ Name = 'the new config does not load'; Setup = { Mock Assert-ConfigLoad { throw (New-Failure 3 'Not valid.') } } }
        @{ Name = 'the new telegraf.exe is not Telegraf'; Setup = { Mock Assert-Telegraf { throw 'Not Telegraf.' } } }
        @{ Name = 'a disabled service is still running'; Setup = { $script:startMode = 'Disabled' } }
        @{ Name = 'a refresh is running'; Setup = { Mock Open-RefreshLock { throw 'Another refresh is still running.' } } }
    ) {
        param ($Setup)
        $before = Get-Everything
        . $Setup
        Set-Parameter -Url $newUrl -File $newTokenFile -Exe $newTelegraf
        { Edit-Installation } | Should -Throw
        Get-Everything | Should -Be $before
        $starts | Should -Be 0
        $outcome | Should -Be 'Nothing was changed.'
    }

    It 'puts everything back if Telegraf does not run with the new settings' {
        $before = Get-Everything
        $script:unusable = @($served)
        Set-Parameter -Url $newUrl -File $newTokenFile -Exe $newTelegraf -Minutes 45
        { Edit-Installation } | Should -Throw '*stopped again*'
        Get-Everything | Should -Be $before
        $outcome | Should -Be 'Everything was put back as it was.'
    }

    #First with an error in the first thing it changes, then in the second, and so on
    It 'puts everything back after an error at every step' {
        Set-Parameter -Url $newUrl -File $newTokenFile -Exe $newTelegraf -Minutes 45
        $failed = @()
        for ($at = 1; $at -lt 60; $at++)
        {
            New-FakeInstallation
            $before = Get-Everything
            $script:step = ''
            $script:steps = 0
            $script:failAt = $at
            $problem = $null
            try { Edit-Installation } catch { $problem = $_ }
            if ($script:steps -lt $at) { break }
            #Removing a temporary file at the end may fail without harm
            if (-not $problem) { $running | Should -Be "new telegraf, $served, new-token" -Because "step $at"; continue }
            $failed += $step
            "$problem" | Should -Be 'Not possible.' -Because "the first error is the one to report, at step $at"
            Get-Everything | Should -Be $before -Because "of an error at step $at, while $step"
        }
        $at | Should -BeLessThan 60
        $failed | Select-Object -Unique | Should -Be '', 'changing the scheduled task', 'replacing the scripts and settings', 'stopping Telegraf',
        'replacing telegraf.exe', 'changing the token', 'replacing the config', 'starting Telegraf'
    }

    It 'can be run again after it was killed at any step' {
        Set-Parameter -Url $newUrl -File $newTokenFile -Exe $newTelegraf -Minutes 45
        for ($at = 1; $at -lt 60; $at++)
        {
            New-FakeInstallation
            $script:steps = 0
            $script:failAt = $at
            $script:kill = $true
            try { Edit-Installation } catch { $null = $_ }
            if ($script:steps -lt $at) { break }
            foreach ($file in $telegraf, $config, $settingsFile) { [IO.File]::Exists($file) | Should -BeTrue -Because "$file must always be there, step $at" }
            $script:kill = $false
            $script:failAt = 0
            #The restart of the computer
            $script:state = 'Running'
            $script:running = "$([IO.File]::ReadAllText($telegraf)), $([IO.File]::ReadAllText($config)), $registryToken"
            Edit-Installation
            $running | Should -Be "new telegraf, $served, new-token" -Because "step $at"
            $registeredTask | Should -Be '45 minutes'
            ([IO.File]::ReadAllText($settingsFile) | ConvertFrom-Json).configUrl | Should -Be $newUrl
            #No old telegraf.exe, temporary file or marker is left
            foreach ($name in (Get-ChildItem $configDir).Name) { $name | Should -BeIn 'telegraf.conf', 'telegraf.previous.conf' -Because "step $at" }
            @(Get-ChildItem $installDir -File).Count | Should -Be 5
        }
        $at | Should -BeLessThan 60
    }
}
