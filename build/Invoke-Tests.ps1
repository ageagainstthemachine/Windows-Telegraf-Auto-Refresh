#Runs the Pester tests. Tests tagged Elevated change the system, so they only run elevated in CI.
param (
    [switch] $RequireElevated,
    #Which test files to run
    [string] $Filter = '*.Tests.ps1'
)
$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 6.0

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
$elevated = $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$allowed = $elevated -and $env:CI -eq 'true'
if ($RequireElevated -and -not $allowed)
{
    throw 'These tests must run elevated, in CI.'
}

$config = New-PesterConfiguration
$config.Run.Path = @(Get-ChildItem (Join-Path (Split-Path -Parent $PSScriptRoot) 'tests') -Filter $Filter | ForEach-Object { $_.FullName })
$config.Run.Throw = $true
$config.TestRegistry.Enabled = $false
$config.Output.Verbosity = 'Detailed'
if (-not $allowed)
{
    Write-Host 'Not elevated in CI: skipping the tests that install and remove things.'
    $config.Filter.ExcludeTag = 'Elevated'
}
Write-Host "PowerShell $($PSVersionTable.PSVersion)"
Invoke-Pester -Configuration $config
