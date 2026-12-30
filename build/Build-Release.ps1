#Builds the release files into dist: the zip, its checksum, the release notes and the version.
#The version comes from VERSION, and CHANGELOG.md must have a section for it.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'

$version = "$(Get-Content (Join-Path $root 'VERSION') -Raw)".Trim()
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION must hold a version such as 1.2.3, not '$version'." }

#The notes are everything between this version's heading and the next one
$changelog = (Get-Content (Join-Path $root 'CHANGELOG.md')) -join "`n"
$section = [regex]::Match($changelog, "(?ms)^## \[$([regex]::Escape($version))\][^\n]*\n(.*?)(?=^## \[|\z)")
$notes = $section.Groups[1].Value.Trim()
if (-not $notes) { throw "CHANGELOG.md needs a section with notes for version $version." }

if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
$name = "Windows-Telegraf-Auto-Refresh-$version"
$staging = Join-Path $dist $name
$null = New-Item -ItemType Directory -Path $staging
#Listed one by one, so that nothing else, such as a local telegraf.exe, can end up in a release
foreach ($item in 'Install.cmd', 'Uninstall.cmd', 'Install-TelegrafAutoRefresh.ps1', 'Update-TelegrafConfig.ps1',
    'Uninstall-TelegrafAutoRefresh.ps1', 'README.md', 'CHANGELOG.md', 'LICENSE', 'docs/getting-started.md', 'docs/how-it-works.md',
    'docs/configuration.md', 'docs/unattended-install.md', 'docs/security.md', 'docs/troubleshooting.md', 'docs/uninstall.md', 'docs/glossary.md')
{
    $source = Join-Path $root $item
    if ($item -like '*.cmd' -and [IO.File]::ReadAllText($source) -match '(?<!\r)\n')
    {
        throw "$item does not have Windows line endings. See .gitattributes."
    }
    $target = Join-Path $staging $item
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force
    Copy-Item $source $target
}
$zip = Join-Path $dist "$name.zip"
Compress-Archive -Path $staging -DestinationPath $zip
Remove-Item $staging -Recurse -Force

$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content (Join-Path $dist 'SHA256SUMS.txt') "$hash  $name.zip"
Set-Content (Join-Path $dist 'notes.md') $notes
Set-Content (Join-Path $dist 'version.txt') $version
Write-Host "Built $name.zip ($hash)"
