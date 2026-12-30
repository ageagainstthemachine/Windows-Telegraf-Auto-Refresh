#Unit tests of the refresh script. The service, the event log and most downloads are faked, so these need no
#administrator rights and change nothing on the computer.
#Set TELEGRAF_VERSION to test with another version of Telegraf.

#The helpers are not cmdlets, so they need no -WhatIf
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
#Used inside script blocks, where the rule doesn't look
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
param ()

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repo 'Update-TelegrafConfig.ps1')

    #The characters that InfluxDB tokens contain
    $script:token = 'Test-Token_0123456789abcdefABCDEF=='
    $script:good = "[[inputs.internal]]`n[[outputs.file]]`n  files = ['stdout']`n"

    function ConvertTo-Byte([string] $Text) { , [Text.Encoding]::UTF8.GetBytes($Text) }

    #Runs something that must fail, and returns its error
    function Get-Failure([scriptblock] $Script)
    {
        try { $null = & $Script }
        catch { return $_.Exception.GetBaseException() }
        throw 'This should have failed.'
    }

    #A web server on this computer that gives every request the same answer
    function Start-RawServer([byte[]] $Answer, [int] $PauseBetweenBytes = 0, $Certificate = $null)
    {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
        $listener.Start()
        $scheme = if ($Certificate) { 'https' } else { 'http' }
        $server = [hashtable]::Synchronized(@{
                Listener = $listener; Answer = $Answer; Pause = $PauseBetweenBytes; Certificate = $Certificate; Requests = @()
                Url = "${scheme}://127.0.0.1:$($listener.LocalEndpoint.Port)/api/v2/telegrafs/0123456789abcdef"
            })
        $shell = [PowerShell]::Create().AddScript({
                param ($server)
                $ErrorActionPreference = 'Stop'
                while ($true)
                {
                    #Fails, and so ends this, when the listener is stopped
                    $client = $server.Listener.AcceptTcpClient()
                    try
                    {
                        $stream = $client.GetStream()
                        if ($server.Certificate)
                        {
                            $stream = New-Object Net.Security.SslStream $stream
                            $stream.AuthenticateAsServer($server.Certificate, $false, 'Tls12', $false)
                        }
                        $reader = New-Object IO.StreamReader $stream
                        $request = while ($line = $reader.ReadLine()) { $line }
                        $server.Requests += ($request -join "`n")
                        if ($server.Pause)
                        {
                            foreach ($byte in $server.Answer) { $stream.WriteByte($byte); $stream.Flush(); Start-Sleep -Milliseconds $server.Pause }
                        }
                        else { $stream.Write($server.Answer, 0, $server.Answer.Length) }
                    }
                    catch { $server.Problem = "$_" }
                    finally { $client.Close() }
                }
            }).AddArgument($server)
        $null = $shell.BeginInvoke()
        $script:servers += $server
        return $server
    }

    function Get-Answer([string] $Status, [byte[]] $Body = @(), [string] $Headers = '')
    {
        $head = "HTTP/1.1 $Status`r`nContent-Length: $($Body.Length)`r`n${Headers}Connection: close`r`n`r`n"
        , ([Text.Encoding]::ASCII.GetBytes($head) + $Body)
    }
    $script:servers = @()
}

Describe 'Assert-ConfigUrl' {
    It 'accepts <Url>' -TestCases @(
        @{ Url = 'https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef' }
        @{ Url = 'http://192.0.2.1:8086/api/v2/telegrafs/0123456789abcdef' }
        @{ Url = 'https://[2001:db8::1]:8086/api/v2/telegrafs/0123456789abcdef' }
    ) {
        param ($Url)
        { Assert-ConfigUrl $Url } | Should -Not -Throw
    }

    It 'refuses <Url>' -TestCases @(
        @{ Url = '' }
        @{ Url = 'influxdb.example.com/api/v2/telegrafs/0123456789abcdef' }
        @{ Url = '/api/v2/telegrafs/0123456789abcdef' }
        @{ Url = 'file:///C:/telegraf.conf' }
        @{ Url = 'C:\telegraf.conf' }
        @{ Url = '\\server\share\telegraf.conf' }
        @{ Url = 'ftp://influxdb.example.com/telegraf.conf' }
        @{ Url = 'https://influxdb.example.com/config?token=secret-part' }
        @{ Url = 'https://influxdb.example.com/config#secret-part' }
        @{ Url = 'https://user:secret-part@influxdb.example.com/config' }
        @{ Url = 'https://secret-part@influxdb.example.com/config' }
    ) {
        param ($Url)
        (Get-Failure { Assert-ConfigUrl $Url }).Message | Should -Not -Match 'secret-part'
    }
}

Describe 'Get-RemoteConfig' {
    AfterEach {
        foreach ($server in $servers) { $server.Listener.Stop() }
        $script:servers = @()
    }

    It 'sends the token, and returns exactly the bytes that the server sent' {
        #A byte order mark, both kinds of line endings, and bytes that aren't valid text
        $body = [byte[]] (0xEF, 0xBB, 0xBF, 0x41, 0x0D, 0x0A, 0x42, 0x0A, 0x00, 0xFF, 0x80, 0xC3, 0xA9)
        $server = Start-RawServer (Get-Answer '200 OK' $body)
        $result = Get-RemoteConfig $server.Url $token
        , $result | Should -BeOfType [byte[]]
        [BitConverter]::ToString($result) | Should -Be ([BitConverter]::ToString($body))
        $server.Requests[0] | Should -Match "(?m)^Authorization: Token $token$"
        $server.Requests[0] | Should -Match '^GET /api/v2/telegrafs/0123456789abcdef '
    }

    It 'returns an empty config as an empty list of bytes' {
        $server = Start-RawServer (Get-Answer '200 OK')
        $result = Get-RemoteConfig $server.Url $token
        , $result | Should -BeOfType [byte[]]
        $result.Length | Should -Be 0
    }

    It 'does not follow a redirect with status <Status>' -TestCases @(@{ Status = 301 }, @{ Status = 302 }, @{ Status = 307 }, @{ Status = 308 }) {
        param ($Status)
        $other = Start-RawServer (Get-Answer '200 OK' (ConvertTo-Byte $good))
        $server = Start-RawServer (Get-Answer "$Status Moved" @() "Location: $($other.Url)`r`n")
        $failure = Get-Failure { Get-RemoteConfig $server.Url $token }
        $failure.Data['ExitCode'] | Should -Be 2
        $failure.Message | Should -Match 'redirect'
        $other.Requests.Count | Should -Be 0
    }

    It 'fails on status <Status>, without repeating what the server says' -TestCases @(@{ Status = 204 }, @{ Status = 401 }, @{ Status = 404 }, @{ Status = 500 }) {
        param ($Status)
        #A server could send the token back
        $server = Start-RawServer (Get-Answer "$Status $token" (ConvertTo-Byte $token))
        $failure = Get-Failure { Get-RemoteConfig $server.Url $token }
        $failure.Data['ExitCode'] | Should -Be 2
        $failure.Message | Should -Match $Status
        $failure.Message | Should -Not -Match $token
    }

    It 'fails if the server cannot be reached' {
        $server = Start-RawServer (Get-Answer '200 OK')
        $server.Listener.Stop()
        (Get-Failure { Get-RemoteConfig $server.Url $token }).Data['ExitCode'] | Should -Be 2
    }

    It 'fails if the answer is too large' {
        $server = Start-RawServer (Get-Answer '200 OK' (New-Object byte[] 2000))
        $failure = Get-Failure { Get-RemoteConfig $server.Url $token -MaxBytes 1000 }
        $failure.Data['ExitCode'] | Should -Be 2
        $failure.Message | Should -Match 'more than 1000 bytes'
    }

    It 'fails if the answer ends too early' {
        $server = Start-RawServer ([Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 100`r`nConnection: close`r`n`r`n[[inputs"))
        (Get-Failure { Get-RemoteConfig $server.Url $token }).Data['ExitCode'] | Should -Be 2
    }

    It 'gives up on a server that is too slow' {
        #A new byte every 50 ms, so it is the total time that has to stop this
        $server = Start-RawServer (Get-Answer '200 OK' (New-Object byte[] 2000)) -PauseBetweenBytes 50
        $clock = [Diagnostics.Stopwatch]::StartNew()
        (Get-Failure { Get-RemoteConfig $server.Url $token -Seconds 3 }).Data['ExitCode'] | Should -Be 2
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 20
    }

    It 'refuses a certificate that Windows does not trust, also if the check was turned off before' {
        $rsa = [Security.Cryptography.RSA]::Create()
        $request = New-Object Security.Cryptography.X509Certificates.CertificateRequest 'CN=127.0.0.1', $rsa, ([Security.Cryptography.HashAlgorithmName]::SHA256), ([Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $created = $request.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1), [DateTimeOffset]::Now.AddDays(1))
        #Windows can only use the key for a server after a round trip through this format
        $certificate = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (, $created.Export('Pfx'))
        try
        {
            $server = Start-RawServer (Get-Answer '200 OK' (ConvertTo-Byte $good)) -Certificate $certificate
            [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
            $failure = Get-Failure { Get-RemoteConfig $server.Url $token }
            $failure.Data['ExitCode'] | Should -Be 2
            $failure.Message | Should -Match 'certificate'
            #The connection ended before the token was sent
            -join $server.Requests | Should -BeNullOrEmpty
        }
        finally
        {
            [Net.ServicePointManager]::ServerCertificateValidationCallback = $null
            $certificate.Dispose()
        }
    }
}

Describe 'Assert-Plugin' {
    It 'accepts <Name>' -TestCases @(
        @{ Name = 'the usual form'; Config = "[[inputs.cpu]]`n[[outputs.file]]`n" }
        @{ Name = 'Windows line endings'; Config = "[agent]`r`n[[inputs.cpu]]`r`n[[outputs.file]]`r`n" }
        @{ Name = 'a byte order mark'; Config = "$([char] 0xFEFF)[[inputs.cpu]]`n[[outputs.file]]" }
        @{ Name = 'single brackets'; Config = "[inputs.cpu]`n[outputs.file]" }
        @{ Name = 'spaces and tabs'; Config = "  [[ inputs . cpu ]]`n`t[[`toutputs.file ]] # comment" }
        @{ Name = 'a quoted plugin name'; Config = "[[inputs.`"cpu`"]]`n[[outputs.'file']]" }
        @{ Name = 'the old name for inputs'; Config = "[[plugins.cpu]]`n[[outputs.file]]" }
        @{ Name = 'plugins after strings with quotes, brackets and number signs'; Config = @'
a = "a \" # [[ "
b = 'C:\path\'
c = """
text "quoted" \""" # text
"""
d = '''it's "text" # '''
e = ""
[[inputs.cpu]]
f = """"quoted""""
[[outputs.file]]
'@
        }
    ) {
        param ($Config)
        { Assert-Plugin (ConvertTo-Byte $Config) } | Should -Not -Throw
    }

    It 'rejects <Name>' -TestCases @(
        @{ Name = 'an empty file'; Config = ''; Missing = 'inputs' }
        @{ Name = 'a web page'; Config = '<html><body>[[inputs.cpu]] [[outputs.file]]</body></html>'; Missing = 'inputs' }
        @{ Name = 'no inputs'; Config = "[agent]`n[[outputs.file]]"; Missing = 'inputs' }
        @{ Name = 'no outputs'; Config = "[[inputs.cpu]]`n[[processors.rename]]"; Missing = 'outputs' }
        @{ Name = 'an empty inputs section'; Config = "[inputs]`n[[outputs.file]]"; Missing = 'inputs' }
        @{ Name = 'inputs in a comment'; Config = "#[[inputs.cpu]]`n  # [[inputs.mem]]`n[[outputs.file]]"; Missing = 'inputs' }
        @{ Name = 'outputs in a multi-line string'; Config = "[[inputs.cpu]]`nx = `"`"`"`n[[outputs.file]]`n`"`"`""; Missing = 'outputs' }
        @{ Name = 'outputs in a multi-line literal string'; Config = "[[inputs.cpu]]`nx = '''`n[[outputs.file]]`n'''"; Missing = 'outputs' }
        @{ Name = 'outputs in a list over several lines'; Config = "[[inputs.cpu]]`nx = [`n[`"outputs.file`"],`n['outputs.file']`n]"; Missing = 'outputs' }
        @{ Name = 'a similar name'; Config = "[[inputs.cpu]]`n[[my_outputs.file]]`n[[outputs_old.file]]"; Missing = 'outputs' }
    ) {
        param ($Config, $Missing)
        $failure = Get-Failure { Assert-Plugin (ConvertTo-Byte $Config) }
        $failure.Data['ExitCode'] | Should -Be 3
        $failure.Message | Should -Match "no $Missing"
    }
}

Describe 'Assert-ConfigLoad, with real Telegraf' {
    BeforeAll {
        $version = if ($env:TELEGRAF_VERSION) { $env:TELEGRAF_VERSION } else { '1.41.0' }
        $script:telegraf = & (Join-Path $repo 'build\Get-Telegraf.ps1') -Version $version
        #Spaces, as in the real path
        $script:file = Join-Path (New-Item -ItemType Directory (Join-Path $TestDrive 'a folder')).FullName 'telegraf.conf'
    }

    It 'accepts a valid config that uses the token, without having the token' {
        $env:INFLUX_TOKEN | Should -BeNullOrEmpty
        $output = "[[outputs.influxdb_v2]]`n  urls = ['http://127.0.0.1:1']`n  token = `"`$INFLUX_TOKEN`"`n  organization = 'o'`n  bucket = 'b'`n"
        Write-ConfigFile $file (ConvertTo-Byte "[[inputs.internal]]`n$output")
        { Assert-ConfigLoad $telegraf $file } | Should -Not -Throw
    }

    It 'rejects <Name>, without quoting it' -TestCases @(
        @{ Name = 'a web page'; Config = '<html><body>secret-part</body></html>' }
        @{ Name = 'a syntax error'; Config = "[[inputs.internal]]`nsecret-part`n[[outputs.file]]" }
        @{ Name = 'an unknown plugin'; Config = "[[inputs.secret-part]]`n[[outputs.file]]" }
        @{ Name = 'an unknown setting'; Config = "[[inputs.internal]]`n  secret_part = 1`n[[outputs.file]]" }
    ) {
        param ($Config)
        Write-ConfigFile $file (ConvertTo-Byte $Config)
        $failure = Get-Failure { Assert-ConfigLoad $telegraf $file }
        $failure.Data['ExitCode'] | Should -Be 3
        $failure.Message | Should -Not -Match 'secret.part'
    }
}

Describe 'Invoke-Program' {
    It 'stops a program that takes too long' {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        (Get-Failure { Invoke-Program "$env:SystemRoot\System32\ping.exe" '-n 30 127.0.0.1' -Seconds 1 }).Message | Should -Match 'did not finish'
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
}

Describe 'Open-RefreshLock' {
    It 'lets only one refresh in, and leaves nothing behind' {
        $path = Join-Path $TestDrive 'refresh.lock'
        $lock = Open-RefreshLock $path
        try { (Get-Failure { Open-RefreshLock $path -Seconds 1 }).Message | Should -Match 'still running' }
        finally { $lock.Close() }
        Test-Path $path | Should -BeFalse
        (Open-RefreshLock $path -Seconds 1).Close()
    }

    It 'does not wait if the folder is missing' {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $null = Get-Failure { Open-RefreshLock (Join-Path $TestDrive 'missing\refresh.lock') }
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 10
    }
}

Describe 'Write-ConfigFile' {
    It 'writes a new file, and replaces an existing one, without leaving anything else' {
        $folder = (New-Item -ItemType Directory (Join-Path $TestDrive 'write')).FullName
        $path = Join-Path $folder 'telegraf.conf'
        foreach ($text in 'first', 'second', '')
        {
            Write-ConfigFile $path (ConvertTo-Byte $text)
            [IO.File]::ReadAllText($path) | Should -BeExactly $text
            @(Get-ChildItem $folder).Count | Should -Be 1
        }
    }

    It 'keeps the old file until the new one is complete' {
        $path = Join-Path (New-Item -ItemType Directory (Join-Path $TestDrive 'keep')).FullName 'telegraf.conf'
        Write-ConfigFile $path (ConvertTo-Byte 'old')
        Mock Move-File { throw 'Power cut.' }
        $null = Get-Failure { Write-ConfigFile $path (ConvertTo-Byte 'new') }
        [IO.File]::ReadAllText($path) | Should -BeExactly 'old'
    }

    Context 'if another program has the <Name> open' -ForEach @(@{ Name = 'old file'; File = 'telegraf.conf' }, @{ Name = 'new file'; File = 'telegraf.partial' }) {
        BeforeEach {
            $script:locked = (New-Item -ItemType Directory (Join-Path $TestDrive ([guid]::NewGuid()))).FullName
            $script:path = Join-Path $locked 'telegraf.conf'
            [IO.File]::WriteAllText($path, 'old')
            [IO.File]::WriteAllText((Join-Path $locked 'telegraf.partial'), 'new')
            $script:handle = [IO.File]::Open((Join-Path $locked $File), 'Open', 'Read', 'Read')
            $script:sleeps = 0
        }
        AfterEach { $handle.Close() }

        It 'waits until it is closed' {
            Mock Start-Sleep { $script:sleeps++; if ($script:sleeps -eq 3) { $script:handle.Close() } }
            Move-File (Join-Path $locked 'telegraf.partial') $path
            [IO.File]::ReadAllText($path) | Should -BeExactly 'new'
            $sleeps | Should -Be 3
        }

        It 'gives up after a few seconds, and keeps the old file' {
            Mock Start-Sleep { $script:sleeps += $Milliseconds / 1000 }
            $null = Get-Failure { Move-File (Join-Path $locked 'telegraf.partial') $path }
            $sleeps | Should -Be 5
            $handle.Close()
            [IO.File]::ReadAllText($path) | Should -BeExactly 'old'
        }
    }

    It 'does not wait for a file that is missing' {
        Mock Start-Sleep {}
        $null = Get-Failure { Move-File (Join-Path $TestDrive 'missing') (Join-Path $TestDrive 'target') }
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }
}

Describe 'Start-Telegraf and Stop-Telegraf' {
    BeforeEach {
        $script:calls = @()
        $script:slept = 0
        #What Windows says about the service after so many seconds
        $script:timeline = { 'Running', 100 }
        $script:service = New-Object PSObject -Property @{ Status = 'Stopped' }
        $service | Add-Member ScriptMethod Start { $script:calls += 'start' }
        $service | Add-Member ScriptMethod Stop { $script:calls += 'stop' }
        $service | Add-Member ScriptMethod WaitForStatus { param ($Status, $Time) $script:calls += "wait for $Status, $($Time.TotalSeconds) s" }
        $service | Add-Member ScriptMethod Dispose {}
        Mock Get-Service { $script:service }
        Mock Start-Sleep { $script:slept += $Seconds }
        Mock Get-TelegrafState { $now = & $script:timeline; New-Object PSObject -Property @{ State = $now[0]; ProcessId = $now[1] } }
    }

    It 'watches Telegraf for 60 seconds' {
        Start-Telegraf 'telegraf'
        $slept | Should -Be 60
        $calls | Should -Be 'start'
    }

    It 'fails as soon as Telegraf stops, also in the last second' -TestCases @(@{ Second = 0 }, @{ Second = 16 }, @{ Second = 60 }) {
        param ($Second)
        $script:second = $Second
        $script:timeline = { if ($script:slept -lt $script:second) { 'Running', 100 } else { 'Stopped', 0 } }
        (Get-Failure { Start-Telegraf 'telegraf' }).Data['ExitCode'] | Should -Be 5
        $slept | Should -Be $Second
    }

    It 'fails if Windows has started Telegraf again in the meantime' {
        $script:timeline = { if ($script:slept -lt 20) { 'Running', 100 } else { 'Running', 200 } }
        (Get-Failure { Start-Telegraf 'telegraf' }).Data['ExitCode'] | Should -Be 5
        $slept | Should -Be 20
    }

    It 'does not count the time that Telegraf takes to start' {
        $script:timeline = { if ($script:slept -lt 5) { 'Start Pending', 100 } else { 'Running', 100 } }
        Start-Telegraf 'telegraf'
        $slept | Should -Be 65
    }

    It 'fails if Windows cannot start Telegraf' {
        $service | Add-Member ScriptMethod Start { throw 'Not possible.' } -Force
        (Get-Failure { Start-Telegraf 'telegraf' }).Data['ExitCode'] | Should -Be 5
    }

    It 'stops a service that is <Status>' -TestCases @(
        @{ Status = 'Running'; Calls = 'stop', 'wait for Stopped, 120 s' }
        @{ Status = 'StopPending'; Calls = , 'wait for Stopped, 120 s' }
        @{ Status = 'Stopped'; Calls = , 'wait for Stopped, 120 s' }
    ) {
        param ($Status, $Calls)
        $service.Status = $Status
        Stop-Telegraf 'telegraf'
        $script:calls | Should -Be $Calls
    }
}

Describe 'Get-Rejection' {
    BeforeEach {
        $script:paths = Get-ConfigPath (Join-Path $TestDrive ([guid]::NewGuid()))
        $null = New-Item -ItemType Directory (Split-Path $paths.Current)
        $script:config = ConvertTo-Byte $good

        function Set-RejectionTime([DateTime] $Time)
        {
            $reason = [IO.File]::ReadAllText($paths.Reason) | ConvertFrom-Json
            $reason.time = $Time.ToString('o')
            [IO.File]::WriteAllText($paths.Reason, (ConvertTo-Json $reason))
        }
    }

    It 'remembers a config with exit code <Code> that was rejected <Hours> hours ago: <Remembered>' -TestCases @(
        @{ Code = 3; Hours = 0; Remembered = $true }
        @{ Code = 3; Hours = 23.9; Remembered = $true }
        @{ Code = 3; Hours = 24.1; Remembered = $false }
        @{ Code = 4; Hours = 0; Remembered = $true }
        @{ Code = 4; Hours = 23.9; Remembered = $true }
        @{ Code = 4; Hours = 24.1; Remembered = $false }
        #The clock was set back
        @{ Code = 3; Hours = -1; Remembered = $false }
        @{ Code = 4; Hours = -1; Remembered = $false }
    ) {
        param ($Code, $Hours, $Remembered)
        Save-Rejection $paths $config $Code
        if ($Hours) { Set-RejectionTime ([DateTime]::UtcNow.AddHours(-$Hours)) }
        $rejection = Get-Rejection $paths $config
        [bool] $rejection | Should -Be $Remembered
        if ($Remembered) { $rejection.exitCode | Should -Be $Code }
    }

    It 'does not mistake another config for the rejected one' {
        Save-Rejection $paths $config 3
        Get-Rejection $paths (ConvertTo-Byte "$good ") | Should -BeNullOrEmpty
    }

    It 'tries the config again if the record is <Name>' -TestCases @(
        @{ Name = 'missing'; Text = $null }
        @{ Name = 'empty'; Text = '' }
        @{ Name = 'damaged'; Text = '{ "hash": ' }
        @{ Name = 'something else'; Text = '[1, 2]' }
        @{ Name = 'without a time'; Text = '{ "hash": "HASH", "exitCode": 3 }' }
        @{ Name = 'without a known reason'; Text = '{ "hash": "HASH", "exitCode": 0, "time": "2020-01-01T00:00:00Z" }' }
    ) {
        param ($Text)
        Save-Rejection $paths $config 3
        if ($null -eq $Text) { [IO.File]::Delete($paths.Reason) }
        else { [IO.File]::WriteAllText($paths.Reason, $Text.Replace('HASH', (Get-ContentHash $config))) }
        Get-Rejection $paths $config | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-Refresh' {
    BeforeAll {
        #The things that change something. The tests below can "kill" the refresh just before any of them.
        $script:realMove = ${function:Move-File}
        $script:realRemove = ${function:Remove-ConfigFile}
        function Step-Refresh
        {
            if ($script:killed) { throw 'Killed.' }
            $script:steps++
            if ($script:steps -eq $script:killAt) { $script:killed = $true; throw 'Killed.' }
        }

        function Get-Text([string] $Path) { if ([IO.File]::Exists($Path)) { [IO.File]::ReadAllText($Path) } }
    }

    BeforeEach {
        $script:root = (New-Item -ItemType Directory (Join-Path $TestDrive ([guid]::NewGuid()))).FullName
        $script:folder = (New-Item -ItemType Directory (Join-Path $root 'config')).FullName
        $script:paths = Get-ConfigPath $root
        [IO.File]::WriteAllText((Join-Path $root 'settings.json'), '{ "configUrl": "https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef", "serviceName": "telegraf" }')
        [IO.File]::WriteAllText($paths.Current, $good)
        $script:served = "$good#changed`r`n"
        $script:serverDown = $false

        #A Telegraf that runs on any config except the ones in $unusable
        $script:state = 'Running'
        $script:startMode = 'Auto'
        $script:unusable = @()
        $script:starts = @()
        $script:steps = 0
        $script:killAt = 0
        $script:killed = $false
        Mock Get-TelegrafState { New-Object PSObject -Property @{ State = $script:state; StartMode = $script:startMode; ProcessId = 100 } }
        Mock Stop-Telegraf { Step-Refresh; $script:state = 'Stopped' }
        Mock Start-Telegraf {
            Step-Refresh
            $config = [IO.File]::ReadAllText($script:paths.Current)
            $script:starts += $config
            if ($config -cin $script:unusable) { throw (New-Failure 5 'Telegraf stopped again.') }
            $script:state = 'Running'
        }
        Mock Move-File { Step-Refresh; & $script:realMove $Path $Target }
        Mock Remove-ConfigFile { foreach ($file in $Path) { Step-Refresh; & $script:realRemove $file } }

        Mock Get-ServiceToken { $script:token }
        Mock Get-RemoteConfig { if ($script:serverDown) { throw (New-Failure 2 'No answer.') }; , (ConvertTo-Byte $script:served) }
        Mock Assert-ConfigLoad {}
        Mock Write-RefreshEvent {}
        Mock Write-Host {}
    }

    It 'does nothing if the config is the same' {
        $script:served = $good
        Invoke-Refresh $root | Should -Be 0
        $starts.Count | Should -Be 0
        Should -Invoke Write-RefreshEvent -Times 0 -Exactly
        @(Get-ChildItem $folder).Count | Should -Be 1
    }

    It 'installs a changed config, keeps the previous one, and restarts Telegraf' {
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
        Get-Text $paths.Previous | Should -BeExactly $good
        @(Get-ChildItem $folder).Count | Should -Be 2
        $starts | Should -Be $served
        Should -Invoke Get-RemoteConfig -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef' -and $Token -eq $script:token }
        Should -Invoke Start-Telegraf -Times 1 -Exactly -ParameterFilter { $Name -eq 'telegraf' }
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 0 }
    }

    It 'reads a server name with letters from other languages correctly' {
        #Not typed here, because Windows PowerShell would misread it in this file, too
        $address = "https://b$([char] 0xFC)cher.example/api/v2/telegrafs/0123456789abcdef"
        #The same way as the installer writes it
        [IO.File]::WriteAllText((Join-Path $root 'settings.json'), (ConvertTo-Json @{ configUrl = $address; serviceName = 'telegraf' }))
        Invoke-Refresh $root | Should -Be 0
        Should -Invoke Get-RemoteConfig -Times 1 -Exactly -ParameterFilter { $Url -ceq $address }
    }

    It 'sees a difference in line endings only' {
        $script:served = $good -replace "`n", "`r`n"
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
        $starts.Count | Should -Be 1
    }

    It 'replaces an older previous config' {
        [IO.File]::WriteAllText($paths.Previous, 'older')
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Previous | Should -BeExactly $good
    }

    It 'installs the config if there was none' {
        Remove-Item $paths.Current
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
    }

    It 'goes back to the previous config also if the current one was missing' {
        Remove-Item $paths.Current
        [IO.File]::WriteAllText($paths.Previous, 'older')
        $script:unusable = @($served)
        Invoke-Refresh $root | Should -Be 4
        Get-Text $paths.Current | Should -BeExactly 'older'
        $state | Should -Be 'Running'
    }

    It 'leaves Telegraf and its config alone if <Name>' -TestCases @(
        @{ Name = 'the download fails'; Code = 2; Setup = { $script:serverDown = $true } }
        @{ Name = 'the config does not load'; Code = 3; Setup = { Mock Assert-ConfigLoad { throw (New-Failure 3 'Not valid.') } } }
        @{ Name = 'the config has no inputs'; Code = 3; Setup = { $script:served = '[[outputs.file]]' } }
        @{ Name = 'the config is empty'; Code = 3; Setup = { $script:served = '' } }
        @{ Name = 'the token is missing'; Code = 1; Setup = { Mock Get-ServiceToken { throw 'No token.' } } }
        @{ Name = 'the settings are damaged'; Code = 1; Setup = { [IO.File]::WriteAllText((Join-Path $root 'settings.json'), '{') } }
        @{ Name = 'the URL in the settings is not allowed'; Code = 1; Setup = { [IO.File]::WriteAllText((Join-Path $root 'settings.json'), '{ "configUrl": "file:///C:/x", "serviceName": "telegraf" }') } }
        @{ Name = 'another refresh is running'; Code = 1; Setup = { Mock Open-RefreshLock { throw 'Another refresh is still running.' } } }
    ) {
        param ($Code, $Setup)
        . $Setup
        Invoke-Refresh $root | Should -Be $Code
        Get-Text $paths.Current | Should -BeExactly $good
        $starts.Count | Should -Be 0
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq $Code }
        #Only a rejected config is kept, with the reason
        $kept = if ($Code -eq 3) { 'telegraf.conf', 'telegraf.rejected.conf', 'telegraf.rejected.json' } else { 'telegraf.conf' }
        (Get-ChildItem $folder).Name | Sort-Object | Should -Be $kept
        if ($Code -eq 3) { Get-Text $paths.Rejected | Should -BeExactly $served }
    }

    It 'skips a config that is not valid, until the server has another one' {
        $script:served = '[[outputs.file]]'
        Invoke-Refresh $root | Should -Be 3
        Invoke-Refresh $root | Should -Be 3
        #The second time, it was neither checked nor reported again
        Should -Invoke Assert-ConfigLoad -Times 1 -Exactly
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly
        $script:served = "$good#fixed"
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
        Test-Path $paths.Rejected | Should -BeFalse
        Test-Path $paths.Reason | Should -BeFalse
    }

    It 'tries a rejected config again with -Force' {
        Mock Assert-ConfigLoad { if ($script:invalid) { throw (New-Failure 3 'Not valid.') } }
        $script:invalid = $true
        Invoke-Refresh $root | Should -Be 3
        $script:invalid = $false
        Invoke-Refresh $root | Should -Be 3
        Invoke-Refresh $root -Force | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
    }

    It 'goes back to the previous config if Telegraf does not stay running on the new one' {
        $script:unusable = @($served)
        Invoke-Refresh $root | Should -Be 4
        Get-Text $paths.Current | Should -BeExactly $good
        Get-Text $paths.Rejected | Should -BeExactly $served
        Test-Path $paths.Unproven | Should -BeFalse
        $state | Should -Be 'Running'
        $starts | Should -Be $served, $good
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 4 }

        #Then it is skipped, without an event
        Invoke-Refresh $root | Should -Be 4
        $starts.Count | Should -Be 2
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly
    }

    It 'tries a config that was rolled back again after 24 hours' {
        $script:unusable = @($served)
        Invoke-Refresh $root | Should -Be 4
        $reason = Get-Text $paths.Reason | ConvertFrom-Json
        $reason.time = [DateTime]::UtcNow.AddHours(-24.1).ToString('o')
        [IO.File]::WriteAllText($paths.Reason, (ConvertTo-Json $reason))
        $script:unusable = @()
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
    }

    It 'forgets a rejected config when the server has the current one again' {
        $rejected = $served
        $script:unusable = @($rejected)
        Invoke-Refresh $root | Should -Be 4
        $script:served = $good
        Invoke-Refresh $root | Should -Be 0
        Test-Path $paths.Rejected | Should -BeFalse
        #So putting it back is a change
        $script:served = $rejected
        $script:unusable = @()
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $rejected
    }

    It 'does not blame the new config if Telegraf does not run on the previous one either' {
        $script:unusable = $good, $served
        Invoke-Refresh $root | Should -Be 5
        Get-Text $paths.Current | Should -BeExactly $good
        Test-Path $paths.Rejected | Should -BeFalse
        Test-Path $paths.Unproven | Should -BeFalse
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 5 }
        #The next refresh tries it again
        $script:unusable = @($good)
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
    }

    It 'does not blame the new config if Telegraf cannot be stopped' {
        Mock Stop-Telegraf { throw (New-Failure 5 'Telegraf could not be stopped.') }
        Invoke-Refresh $root | Should -Be 5
        Test-Path $paths.Rejected | Should -BeFalse
        #The next refresh goes on from there
        Mock Stop-Telegraf {}
        $script:serverDown = $true
        Invoke-Refresh $root | Should -Be 2
        Get-Text $paths.Current | Should -BeExactly $served
        Test-Path $paths.Unproven | Should -BeFalse
    }

    It 'starts a stopped Telegraf, and reports it, if <Name>' -TestCases @(
        @{ Name = 'the config is the same'; Code = 0; Setup = { $script:served = $good } }
        @{ Name = 'the server is down'; Code = 2; Setup = { $script:serverDown = $true } }
        @{ Name = 'the config was rejected before'; Code = 3; Setup = { Save-Rejection $paths (ConvertTo-Byte $served) 3 } }
    ) {
        param ($Code, $Setup)
        . $Setup
        $script:state = 'Stopped'
        Invoke-Refresh $root | Should -Be $Code
        $state | Should -Be 'Running'
        $starts | Should -Be $good
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq $Code -and $Message -match 'was started' }
    }

    It 'does not go back if Telegraf no longer runs on a config that has not changed' {
        [IO.File]::WriteAllText($paths.Previous, 'older')
        $script:served = $good
        $script:state = 'Stopped'
        $script:unusable = @($good)
        Invoke-Refresh $root | Should -Be 5
        Get-Text $paths.Current | Should -BeExactly $good
        Get-Text $paths.Previous | Should -BeExactly 'older'
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 5 }
    }

    It 'installs a new config that makes a stopped Telegraf run again' {
        $script:state = 'Stopped'
        $script:unusable = @($good)
        Invoke-Refresh $root | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $served
        $state | Should -Be 'Running'
    }

    It 'does nothing at all if the service is disabled' {
        $script:startMode = 'Disabled'
        $script:state = 'Stopped'
        Invoke-Refresh $root | Should -Be 0
        $starts.Count | Should -Be 0
        Get-Text $paths.Current | Should -BeExactly $good
        Should -Invoke Get-RemoteConfig -Times 0 -Exactly
        Should -Invoke Write-RefreshEvent -Times 0 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { "$Object" -match 'disabled' }
    }

    #Kills the refresh before the first thing it changes, then before the second, and so on until it is no longer reached
    It 'recovers from an interruption at every step, <Name>' -TestCases @(
        @{ Name = 'when the new config works'; NewWorks = $true; OldWorks = $true }
        @{ Name = 'when the new config does not work'; NewWorks = $false; OldWorks = $true }
        @{ Name = 'when neither config works'; NewWorks = $false; OldWorks = $false }
    ) {
        param ($NewWorks, $OldWorks)
        $new = $served
        $script:unusable = @(if (-not $NewWorks) { $new }; if (-not $OldWorks) { $good })
        for ($at = 1; $at -lt 50; $at++)
        {
            Get-ChildItem $folder | Remove-Item
            [IO.File]::WriteAllText($paths.Current, $good)
            $script:state = 'Running'
            $script:steps = 0
            $script:killAt = $at
            $script:killed = $false
            $null = Invoke-Refresh $root
            if (-not $killed) { break }
            $where = "after an interruption at step $at"
            $config = Get-Text $paths.Current
            $config | Should -BeIn $good, $new -Because "there must be a complete config $where"
            $script:killAt = 0
            $script:killed = $false
            $script:starts = @()

            #The server is down, so what was interrupted has to be finished without it
            $script:serverDown = $true
            $null = Invoke-Refresh $root
            Test-Path $paths.Unproven | Should -BeFalse -Because "nothing may stay unfinished $where"
            if ($config -ceq $new -and -not $NewWorks) { Get-Text $paths.Current | Should -BeExactly $good -Because "it must go back $where" }
            if ($config -ceq $new -and $NewWorks) { Get-Text $paths.Current | Should -BeExactly $new -Because "it must go on $where" }

            #The server is back, and everything ends as it would have without the interruption
            $script:serverDown = $false
            $code = Invoke-Refresh $root
            $code | Should -Be $(if ($NewWorks) { 0 } elseif ($OldWorks) { 4 } else { 5 }) -Because $where
            Get-Text $paths.Current | Should -BeExactly $(if ($NewWorks) { $new } else { $good }) -Because $where
            if ($NewWorks -or $OldWorks) { $state | Should -Be 'Running' -Because $where }
            @($starts -ceq $new).Count | Should -BeLessOrEqual 2 -Because "a config must not be tried over and over $where"
            foreach ($file in $paths.Unproven, $paths.New, $paths.Partial, $paths.Lock) { Test-Path $file | Should -BeFalse -Because $where }

            #Then it is quiet
            if ($NewWorks -or $OldWorks)
            {
                $count = $starts.Count
                $null = Invoke-Refresh $root
                $starts.Count | Should -Be $count -Because "the refresh after that has nothing to do $where"
            }
        }
        $at | Should -BeGreaterThan 9
        $at | Should -BeLessThan 50
    }

    It 'removes the token from every message' {
        Mock Get-RemoteConfig { throw "Something unexpected about $script:token." }
        Invoke-Refresh $root | Should -Be 1
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $Message -match '\(token\)' -and -not $Message.Contains($script:token) }
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { "$Object".Contains($script:token) }
    }

    It 'keeps its exit code if the event log cannot be written' {
        Mock Write-RefreshEvent { throw 'No event log.' }
        $script:serverDown = $true
        Invoke-Refresh $root | Should -Be 2
    }
}
