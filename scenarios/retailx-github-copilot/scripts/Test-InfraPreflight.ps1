#Requires -Version 7.2
<#
.SYNOPSIS
Read-only local preflight; this script never creates or deletes Azure resources.
.DESCRIPTION
Reads only the declared route file. Its baseline expectation is an assertion, not
proof that the app is healthy. This is not a deployment or teardown command.
The deployment lifecycle and ownership reconciliation are not implemented.
.EXAMPLE
.\scenarios\retailx-github-copilot\scripts\Test-InfraPreflight.ps1 -EnvironmentName demo1 -Stage test -Image 'example.azurecr.io/checkout@sha256:<64 lowercase hex characters>'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9]{2,11}$')][string]$EnvironmentName,
    [Parameter(Mandatory)][ValidateSet('prod', 'test')][string]$Stage,
    [Parameter(Mandatory)][string]$Image,
    [switch]$InitialSetup
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Infra.Preflight.psm1') -Force
if ($Image -cnotmatch '^[a-z0-9][a-z0-9._:/-]*@sha256:[a-f0-9]{64}$') {
    throw 'Image must be a public, credential-free OCI reference pinned by lowercase sha256 digest.'
}
$scenarioRoot = Split-Path -Parent $PSScriptRoot
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $scenarioRoot)
$routesPath = Join-Path $scenarioRoot 'deploy\price-routes.json'
if (-not (Test-Path -LiteralPath $routesPath -PathType Leaf)) {
    throw 'The declared deploy\price-routes.json does not exist. No deployment was attempted.'
}
$bytes = [IO.File]::ReadAllBytes($routesPath)
$json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes).TrimStart([char]0xFEFF)
$routes = ConvertFrom-InfraRouteJson -Json $json
if ($InitialSetup -and ($routes.PRICE_ROUTE_BE -cne 'primary' -or $routes.PRICE_ROUTE_NL -cne 'primary')) {
    throw 'Initial setup requires primary routes for both countries; actual health must still be verified.'
}
[pscustomobject]@{
    EnvironmentName = $EnvironmentName
    Stage = $Stage
    Image = $Image
    RouteFile = $routesPath
    RouteFileSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    PriceRouteBE = $routes.PRICE_ROUTE_BE
    PriceRouteNL = $routes.PRICE_ROUTE_NL
    StateDirectory = Join-Path $repositoryRoot ".azure\retailx-github-copilot\$EnvironmentName"
    Status = 'Preflight only; no ownership, deployment, health or authorization verified.'
}
