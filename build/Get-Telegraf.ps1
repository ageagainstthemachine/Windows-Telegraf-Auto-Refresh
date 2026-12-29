#Downloads a Telegraf release for Windows, checks it against the SHA256 stored here, and returns the path to telegraf.exe
param (
    [Parameter(Mandatory = $true)] [string] $Version,
    [string] $Destination = (Join-Path ([IO.Path]::GetTempPath()) 'telegraf-download')
)
$ErrorActionPreference = 'Stop'
#The progress bar makes downloads in Windows PowerShell many times slower
$ProgressPreference = 'SilentlyContinue'

#Copied from the release notes of each version at https://github.com/influxdata/telegraf/releases
$hashes = @{
    '1.27.4' = 'ab0fc8e490c834d1999f5fd266b0686e05d8d01a3f5bf9ed91152beb00716b14'
    '1.32.0' = '3138eddbe75b2ab77fbd5d0df2fb1a32d3d84626c25db281abf003fe2913e0e9'
    '1.41.0' = '600528319d754731998e665ffa2ba51d4e17a82e2f4824c3686dee3533ca0c32'
}
if (-not $hashes.ContainsKey($Version))
{
    throw "No checksum is stored for Telegraf $Version. Add it to $PSCommandPath."
}

$folder = Join-Path $Destination $Version
$null = New-Item -ItemType Directory -Path $folder -Force
$zip = Join-Path $folder "telegraf-${Version}_windows_amd64.zip"
if (-not (Test-Path $zip))
{
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri "https://dl.influxdata.com/telegraf/releases/telegraf-${Version}_windows_amd64.zip" -OutFile $zip -UseBasicParsing
}

#Checked before anything is extracted
$actual = (Get-FileHash $zip -Algorithm SHA256).Hash
if ($actual -ne $hashes[$Version])
{
    Remove-Item $zip
    throw "The checksum of Telegraf $Version is $actual, not $($hashes[$Version]). The download was deleted."
}
Expand-Archive -Path $zip -DestinationPath $folder -Force
Join-Path $folder "telegraf-$Version\telegraf.exe"
