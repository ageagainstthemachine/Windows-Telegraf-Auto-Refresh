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
        (Get-Failure { Get-RemoteConfig $server.Url $token -Seconds 8 }).Data['ExitCode'] | Should -Be 2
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

Describe 'Invoke-Refresh' {
    BeforeEach {
        $script:root = (New-Item -ItemType Directory (Join-Path $TestDrive ([guid]::NewGuid()))).FullName
        $script:folder = (New-Item -ItemType Directory (Join-Path $root 'config')).FullName
        $script:current = Join-Path $folder 'telegraf.conf'
        $script:previous = Join-Path $folder 'telegraf.previous.conf'
        [IO.File]::WriteAllText((Join-Path $root 'settings.json'), '{ "configUrl": "https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef", "serviceName": "telegraf" }')
        [IO.File]::WriteAllText($current, $good)
        $script:served = "$good#changed`r`n"

        Mock Get-ServiceToken { $script:token }
        Mock Get-RemoteConfig { , (ConvertTo-Byte $served) }
        Mock Assert-ConfigLoad {}
        Mock Test-TelegrafRunning { $true }
        Mock Restart-Telegraf {}
        Mock Write-RefreshEvent {}
        Mock Write-Host {}
    }

    It 'does nothing if the config is the same' {
        $script:served = $good
        Invoke-Refresh $root | Should -Be 0
        Should -Invoke Restart-Telegraf -Times 0 -Exactly
        Should -Invoke Write-RefreshEvent -Times 0 -Exactly
        Test-Path $previous | Should -BeFalse
    }

    It 'installs a changed config, keeps the previous one, and restarts Telegraf' {
        Invoke-Refresh $root | Should -Be 0
        [IO.File]::ReadAllText($current) | Should -BeExactly $served
        [IO.File]::ReadAllText($previous) | Should -BeExactly $good
        Should -Invoke Get-RemoteConfig -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://influxdb.example.com/api/v2/telegrafs/0123456789abcdef' -and $Token -eq $script:token }
        Should -Invoke Restart-Telegraf -Times 1 -Exactly -ParameterFilter { $Name -eq 'telegraf' }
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
        [IO.File]::ReadAllText($current) | Should -BeExactly $served
        Should -Invoke Restart-Telegraf -Times 1 -Exactly
    }

    It 'replaces an older previous config' {
        [IO.File]::WriteAllText($previous, 'older')
        Invoke-Refresh $root | Should -Be 0
        [IO.File]::ReadAllText($previous) | Should -BeExactly $good
    }

    It 'installs the config if there was none' {
        Remove-Item $current
        Invoke-Refresh $root | Should -Be 0
        [IO.File]::ReadAllText($current) | Should -BeExactly $served
    }

    It 'leaves Telegraf and its config alone if <Name>' -TestCases @(
        @{ Name = 'the download fails'; Code = 2; Setup = { Mock Get-RemoteConfig { throw (New-Failure 2 'No answer.') } } }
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
        [IO.File]::ReadAllText($current) | Should -BeExactly $good
        #Nothing else is left in the folder, such as the rejected config or the lock
        @(Get-ChildItem $folder).Count | Should -Be 1
        Should -Invoke Restart-Telegraf -Times 0 -Exactly
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq $Code }
    }

    It 'reports it if Telegraf does not come back, and says where the previous config is' {
        Mock Restart-Telegraf { throw (New-Failure 5 'Telegraf stopped again.') }
        Invoke-Refresh $root | Should -Be 5
        [IO.File]::ReadAllText($previous) | Should -BeExactly $good
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 5 -and $Message.Contains($previous) }
    }

    It 'updates the config of a stopped Telegraf, but does not start it' {
        Mock Test-TelegrafRunning { $false }
        Invoke-Refresh $root | Should -Be 5
        [IO.File]::ReadAllText($current) | Should -BeExactly $served
        Should -Invoke Restart-Telegraf -Times 0 -Exactly
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $ExitCode -eq 5 }
    }

    It 'removes the token from every message' {
        Mock Get-RemoteConfig { throw "Something unexpected about $script:token." }
        Invoke-Refresh $root | Should -Be 1
        Should -Invoke Write-RefreshEvent -Times 1 -Exactly -ParameterFilter { $Message -match '\(token\)' -and -not $Message.Contains($script:token) }
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { "$Object".Contains($script:token) }
    }

    It 'keeps its exit code if the event log cannot be written' {
        Mock Write-RefreshEvent { throw 'No event log.' }
        Mock Get-RemoteConfig { throw (New-Failure 2 'No answer.') }
        Invoke-Refresh $root | Should -Be 2
    }
}
