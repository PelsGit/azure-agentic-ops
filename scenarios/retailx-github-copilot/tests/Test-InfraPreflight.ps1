#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\scripts\Infra.Preflight.psm1') -Force

function Assert-Rejected {
    param([hashtable]$Routes)
    $rejected = $false
    try { Test-InfraRouteConfig -Routes $Routes } catch { $rejected = $true }
    if (-not $rejected) { throw 'Expected route configuration to be rejected.' }
}

Test-InfraRouteConfig -Routes @{ PRICE_ROUTE_BE = 'legacy'; PRICE_ROUTE_NL = 'primary' }
Assert-Rejected @{ PRICE_ROUTE_BE = 'primary' }
Assert-Rejected @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary'; EXTRA = 'value' }
Assert-Rejected @{ PRICE_ROUTE_BE = 'https://example.test/secret'; PRICE_ROUTE_NL = 'primary' }
Assert-Rejected @{ PRICE_ROUTE_BE = @('primary'); PRICE_ROUTE_NL = 'primary' }
Assert-Rejected @{ PRICE_ROUTE_BE = ''; PRICE_ROUTE_NL = 'primary' }
Assert-Rejected @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'legacy' }

$rejected = $false
try {
    ConvertFrom-InfraRouteJson -Json '{"PRICE_ROUTE_BE":"primary","PRICE_ROUTE_BE":"legacy","PRICE_ROUTE_NL":"primary"}'
} catch { $rejected = $true }
if (-not $rejected) { throw 'Duplicate route key was accepted.' }

$preflight = Join-Path $PSScriptRoot '..\scripts\Test-InfraPreflight.ps1'
$rejected = $false
try {
    & $preflight -EnvironmentName 'demo1' -Stage test -Image 'example.test/checkout:latest'
} catch { $rejected = $true }
if (-not $rejected) { throw 'Mutable image tag was accepted.' }
Write-Output 'Infrastructure preflight tests passed.'
