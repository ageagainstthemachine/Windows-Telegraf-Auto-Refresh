#A stand-in for the InfluxDB 2 Telegraf config API, for tests. Runs until the process is stopped.
#It listens on 127.0.0.1 only, serves the config file as it is at the time of each request, and like InfluxDB 2 has no HEAD.
param (
    [Parameter(Mandatory = $true)] [int] $Port,
    [Parameter(Mandatory = $true)] [string] $Token,
    [Parameter(Mandatory = $true)] [string] $ConfigPath
)
$ErrorActionPreference = 'Stop'

#A plain TCP listener, because HttpListener needs administrator rights for an IP address
$listener = New-Object Net.Sockets.TcpListener -ArgumentList ([Net.IPAddress]::Loopback), $Port
$listener.Start()
Write-Host "Listening on http://127.0.0.1:$Port/"

while ($true)
{
    #Waiting inside AcceptTcpClient can't be interrupted, and stopping a job that does so takes two minutes
    while (-not $listener.Pending()) { Start-Sleep -Milliseconds 20 }
    $client = $listener.AcceptTcpClient()
    try
    {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $reader = New-Object IO.StreamReader -ArgumentList $stream, ([Text.Encoding]::ASCII)
        $method = "$($reader.ReadLine())".Split(' ')[0]
        $authorization = ''
        while ($line = $reader.ReadLine())
        {
            if ($line -match '^Authorization:\s*(.+)$') { $authorization = $Matches[1] }
        }

        $body = New-Object byte[] 0
        if ($method -ne 'GET') { $status = '405 Method Not Allowed' }
        elseif ($authorization -cne "Token $Token") { $status = '401 Unauthorized' }
        else
        {
            $status = '200 OK'
            $body = [IO.File]::ReadAllBytes($ConfigPath)
        }

        $head = "HTTP/1.1 $status`r`nContent-Type: application/toml`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Write($body, 0, $body.Length)
    }
    catch
    {
        #One broken connection must not stop the server
        Write-Host "Request failed: $_"
    }
    finally
    {
        $client.Close()
    }
}
