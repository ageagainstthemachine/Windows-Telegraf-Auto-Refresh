#Unit tests of the installer and the uninstaller. The service, the registry, the scheduled task and the downloads are faked, so these
#need no administrator rights and change nothing on the computer.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param ()

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repo 'Update-TelegrafConfig.ps1')

    #Only the functions of a script, so that loading them installs or removes nothing
    function Get-FunctionText([string] $File)
    {
        $syntax = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo $File), [ref] $null, [ref] $null)
        ($syntax.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object { $_.Extent.Text }) -join "`n"
    }

    #In a folder like the one of a release
    $script:package = (New-Item -ItemType Directory (Join-Path $TestDrive 'package')).FullName
    $script:scripts = 'Update-TelegrafConfig.ps1', 'Uninstall-TelegrafAutoRefresh.ps1', 'Uninstall.cmd'
    [IO.File]::WriteAllText((Join-Path $package 'functions.ps1'), (Get-FunctionText 'Install-TelegrafAutoRefresh.ps1'))
    . (Join-Path $package 'functions.ps1')

    $script:serviceName = 'telegraf'
    $script:taskName = 'Telegraf Auto Refresh'
    $script:oldUrl = 'https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef'
    $script:newUrl = 'https://influxdb.example.com/api/v2/telegrafs/fedcba9876543210'
    $script:good = "[[inputs.internal]]`n[[outputs.file]]`n"

    #The things that change something. A test can make one of them fail, and also everything after it, as if it was killed.
    $script:realMove = ${function:Move-File}
    $script:realRemove = ${function:Remove-ConfigFile}
    $script:realWrite = ${function:Write-ConfigFile}
    $script:realCopy = ${function:Copy-InstalledFile}
    function Step-Change
    {
        $script:steps++
        if ($script:steps -eq $script:failAt) { throw 'Not possible.' }
        Assert-Alive
    }
    function Assert-Alive { if ($script:kill -and $script:steps -ge $script:failAt) { throw 'Killed.' } }

    #What the computer does when it is switched on again
    function Start-ComputerAgain
    {
        $script:kill = $false
        $script:failAt = 0
        $now = [IO.File]::ReadAllText($config)
        $script:state = if ($now -cin $unusable) { 'Stopped' } else { 'Running' }
        $script:running = if ($now -cin $unusable) { 'nothing' } else { "$([IO.File]::ReadAllText($telegraf)), $now, $registryToken" }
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
        Mock Register-ScheduledTask { Step-Change; $script:registeredTask = $Xml }
        Mock Unregister-ScheduledTask { Step-Change; $script:registeredTask = '' }
        Mock Get-TelegrafState { New-Object PSObject -Property @{ State = $script:state; StartMode = $script:startMode; ProcessId = 100 } }
        Mock Stop-Telegraf { Step-Change; $script:state = 'Stopped'; $script:running = 'nothing' }
        Mock Start-Telegraf {
            Step-Change
            $script:starts++
            $script:outcomeAtStart = $script:outcome
            $now = [IO.File]::ReadAllText($script:config)
            if ($now -cin $script:unusable) { throw (New-Failure 5 'Telegraf stopped again.') }
            $script:state = 'Running'
            $script:running = "$([IO.File]::ReadAllText($script:telegraf)), $now, $script:registryToken"
        }
        #These create a file before the step that counts
        Mock Write-ConfigFile { Assert-Alive; & $script:realWrite $Path $Content }
        Mock Copy-InstalledFile { Assert-Alive; & $script:realCopy $Source $Target }
        Mock Write-RefreshEvent {}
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
        #Not before it is true, because Ctrl+C can stop it while it starts Telegraf again
        $starts | Should -Be 2
        $outcomeAtStart | Should -Match '^Not everything'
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
            Start-ComputerAgain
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

    #As after a power cut, when nobody runs the installer again. Also covers a kill while it puts everything back.
    It 'leaves Telegraf on a config that works after it was killed at any step and only a refresh runs, <Name>' -TestCases @(
        @{ Name = 'if the new config works'; NewWorks = $true }
        @{ Name = 'if the new config does not work'; NewWorks = $false }
    ) {
        param ($NewWorks)
        Set-Parameter -Url $newUrl -File $newTokenFile -Exe $newTelegraf -Minutes 45
        if (-not $NewWorks) { $script:unusable = @($served) }
        for ($at = 1; $at -lt 60; $at++)
        {
            New-FakeInstallation
            $script:failAt = $at
            $script:kill = $true
            $script:serverDown = $false
            try { Edit-Installation } catch { $null = $_ }
            if ($script:steps -lt $at) { break }
            Start-ComputerAgain
            #First without the server, then with it
            foreach ($down in $true, $false)
            {
                $script:serverDown = $down
                $null = Invoke-Refresh $installDir
                $now = [IO.File]::ReadAllText($config)
                $where = "step $at, server down: $down"
                $state | Should -Be 'Running' -Because $where
                $now | Should -BeIn $(if ($NewWorks) { $good, $served } else { $good }) -Because $where
                $running | Should -Be "$([IO.File]::ReadAllText($telegraf)), $now, $registryToken" -Because $where
                Test-Path $paths.Unproven | Should -BeFalse -Because $where
            }
            if ($NewWorks) { $now | Should -Be $served -Because "the server has it, step $at" }
        }
        $at | Should -BeGreaterThan 15
        $at | Should -BeLessThan 60
    }
}

Describe 'New-Installation' {
    BeforeEach {
        $script:installDir = Join-Path $TestDrive ([guid]::NewGuid())
        $script:configDir = Join-Path $installDir 'config'
        $script:config = Join-Path $configDir 'telegraf.conf'
        $script:settingsFile = Join-Path $installDir 'settings.json'
        #Names that no computer has
        $script:serviceName = 'telegraf-unit-test'
        $script:serviceKey = 'SYSTEM\CurrentControlSet\Services\telegraf-unit-test'
        $script:taskName = 'Telegraf unit test'
        $script:step = ''
        $script:outcome = 'Nothing was changed.'
        Set-Parameter -Url $oldUrl

        #Says that it ran, and removes what there is until the config is checked
        $script:uninstaller = Join-Path $package 'Uninstall-TelegrafAutoRefresh.ps1'
        [IO.File]::WriteAllText($uninstaller, "[IO.File]::WriteAllText('$package\ran.txt', '')`nRemove-Item -LiteralPath '$installDir' -Recurse`nexit 0")
        [IO.File]::Delete("$package\ran.txt")

        Mock Assert-Telegraf { $Path }
        Mock Read-Token { 'new-token' }
        Mock Get-RemoteConfig { , (ConvertTo-Byte $script:good) }
        Mock New-RestrictedFolder { $null = New-Item -ItemType Directory $Path }
        Mock Assert-ConfigLoad { throw (New-Failure 3 'Not valid.') }
        Mock Write-Host {}
    }

    It 'removes what it has added after an error' {
        { New-Installation } | Should -Throw 'Not valid.'
        "$package\ran.txt" | Should -Exist
        $installDir | Should -Not -Exist
        $outcome | Should -Be 'Nothing was installed.'
    }

    It 'leaves an installation alone that another installer finished during the questions' {
        Mock Read-Token {
            $null = New-Item -ItemType Directory $script:installDir
            [IO.File]::WriteAllText($script:settingsFile, 'of the other one')
            'new-token'
        }
        { New-Installation } | Should -Throw '*already exists*'
        "$package\ran.txt" | Should -Not -Exist
        [IO.File]::ReadAllText($settingsFile) | Should -Be 'of the other one'
        $outcome | Should -Be 'Nothing was changed.'
    }

    It 'says that something is left if the uninstaller cannot be run' {
        [IO.File]::WriteAllText($uninstaller, "throw 'Windows does not run this.'")
        { New-Installation } | Should -Throw 'Not valid.'
        $installDir | Should -Exist
        $outcome | Should -Match '^Not everything could be removed'
    }

    It 'holds the lock during the installation, but not while it removes everything' {
        Mock Assert-ConfigLoad {
            $script:during = try { (Open-RefreshLock (Join-Path $script:configDir 'refresh.lock') -Seconds 0).Close(); 'free' } catch { 'held' }
            throw 'Not valid.'
        }
        { New-Installation } | Should -Throw 'Not valid.'
        $during | Should -Be 'held'
        #The uninstaller could remove the folder with the lock file
        $installDir | Should -Not -Exist
    }
}

#Ctrl+C stops the pipeline. That skips every "catch", so an ordinary error in a test doesn't show what happens then.
Describe 'Ctrl+C' {
    BeforeAll {
        #Runs the function in a PowerShell of its own, and stops it at the place where a fake function waits
        function Stop-Function([string] $Name, [string] $Folder)
        {
            $text = @"
param (`$installDir, `$package, `$TokenFile)
. '$repo\Update-TelegrafConfig.ps1'
. '$package\functions.ps1'
`$serviceName = 'telegraf-unit-test'
`$taskName = 'Telegraf unit test'
`$serviceKey = 'SYSTEM\CurrentControlSet\Services\telegraf-unit-test'
`$configDir = "`$installDir\config"
`$config = "`$configDir\telegraf.conf"
`$telegraf = "`$installDir\telegraf.exe"
`$settingsFile = "`$installDir\settings.json"
`$scripts = 'Update-TelegrafConfig.ps1', 'Uninstall-TelegrafAutoRefresh.ps1', 'Uninstall.cmd'
`$ConfigUrl = 'https://influxdb.example.com/new'
`$TelegrafPath = "`$package\telegraf.exe"
`$RefreshMinutes = 45
function Wait-ForStop { [IO.File]::WriteAllText("`$package\waiting.txt", ''); Start-Sleep -Seconds 60 }
function Get-RemoteConfig { , [Text.Encoding]::UTF8.GetBytes("[[inputs.internal]]``n[[outputs.file]]``n#new") }
function Assert-Telegraf(`$Path) { `$Path }
function New-RestrictedFolder(`$Path) { `$null = [IO.Directory]::CreateDirectory(`$Path) }
function Assert-ConfigLoad { if ('$Name' -eq 'New-Installation') { Wait-ForStop } }
function Get-ServiceToken { [IO.File]::ReadAllText("`$package\registry.txt") }
function Set-ServiceToken(`$Token) { [IO.File]::WriteAllText("`$package\registry.txt", `$Token) }
function Get-ScheduledTask {}
function Register-RefreshTask {}
function Get-TelegrafState { New-Object PSObject -Property @{ State = 'Running'; StartMode = 'Auto'; ProcessId = 100 } }
function Stop-Telegraf {}
function Start-Telegraf { if (-not [IO.File]::Exists("`$package\waiting.txt")) { Wait-ForStop }; [IO.File]::WriteAllText("`$package\started.txt", '') }
$Name
"@
            foreach ($file in 'waiting.txt', 'started.txt', 'ran.txt') { [IO.File]::Delete("$package\$file") }
            $shell = [PowerShell]::Create().AddScript($text).AddArgument($Folder).AddArgument($package).AddArgument($newTokenFile)
            $null = $shell.BeginInvoke()
            $limit = (Get-Date).AddSeconds(30)
            while (-not (Test-Path "$package\waiting.txt") -and (Get-Date) -lt $limit) { Start-Sleep -Milliseconds 100 }
            #Returns when everything has ended
            $shell.Stop()
            "$package\waiting.txt" | Should -Exist -Because "it should get to the place where it is stopped: $($shell.Streams.Error)"
            $shell.Dispose()
        }

        $script:newTokenFile = Join-Path $TestDrive 'token.txt'
        [IO.File]::WriteAllText($newTokenFile, 'new-token')
        [IO.File]::WriteAllText("$package\telegraf.exe", 'new telegraf')
        foreach ($file in $scripts) { [IO.File]::WriteAllText("$package\$file", "#new $file") }
    }

    It 'puts everything back during a change' {
        $script:installDir = Join-Path $TestDrive 'stopped change'
        $script:configDir = Join-Path $installDir 'config'
        $script:telegraf = Join-Path $installDir 'telegraf.exe'
        $script:settingsFile = Join-Path $installDir 'settings.json'
        New-FakeInstallation
        [IO.File]::WriteAllText("$package\registry.txt", 'old-token')
        $before = Get-Everything
        Stop-Function 'Edit-Installation' $installDir
        Get-Everything | Should -Be $before
        [IO.File]::ReadAllText("$package\registry.txt") | Should -Be 'old-token'
        #Telegraf was started again
        "$package\started.txt" | Should -Exist
    }

    It 'removes a first installation' {
        $folder = Join-Path $TestDrive 'stopped installation'
        [IO.File]::WriteAllText("$package\Uninstall-TelegrafAutoRefresh.ps1", "[IO.File]::WriteAllText('$package\ran.txt', '')`nRemove-Item -LiteralPath '$folder' -Recurse`nexit 0")
        Stop-Function 'New-Installation' $folder
        "$package\ran.txt" | Should -Exist
        $folder | Should -Not -Exist
    }
}

Describe 'Open-RefreshLock of the uninstaller' {
    BeforeAll {
        . ([scriptblock]::Create((Get-FunctionText 'Uninstall-TelegrafAutoRefresh.ps1')))
        $script:lockFile = Join-Path $TestDrive 'refresh.lock'
    }
    BeforeEach { Mock Write-Host {} }

    It 'waits for the one that holds the lock' {
        $script:holder = [IO.File]::Create($lockFile, 1, [IO.FileOptions]::DeleteOnClose)
        $script:sleeps = 0
        Mock Start-Sleep { $script:sleeps++; if ($script:sleeps -eq 3) { $script:holder.Close() } }
        $lock = Open-RefreshLock $lockFile
        $sleeps | Should -Be 3
        $lock.Close()
        $lockFile | Should -Not -Exist
    }

    It 'does not wait forever' {
        $holder = [IO.File]::Create($lockFile, 1, [IO.FileOptions]::DeleteOnClose)
        try { { Open-RefreshLock $lockFile -Seconds 1 } | Should -Throw '*still running*' }
        finally { $holder.Close() }
    }

    It 'goes on without waiting if the folder is missing' {
        Mock Start-Sleep {}
        Open-RefreshLock (Join-Path $TestDrive 'missing\refresh.lock') -Seconds 1 | Should -BeNullOrEmpty
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }
}
