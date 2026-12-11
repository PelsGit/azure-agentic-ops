#Requires -Version 7.2
<#
.SYNOPSIS
Create a local-only plan or observe planned Azure resource group names.
.DESCRIPTION
This is a deliberately incomplete lifecycle. Initialize creates an exclusive
local receipt, not Azure resources. Status is local-only unless -Online is
specified; online status performs only Azure CLI group-existence reads.
Existing groups are never adopted, even if they carry matching tags.

There are no deploy or delete operations. The Azure resource-group API documents
create-or-update and unconditional delete; an atomic create-only/no-adoption and
ownership-bound delete contract is not established. Do not treat this plan as
authorization or instructions to deploy. Retain incomplete receipts.

The template's alert stays disabled. SRE issue publishing and trusted isolated
test/prod deployment with exact-PR-head evidence are not implemented.
.EXAMPLE
.\scenarios\retailx-github-copilot\scripts\Invoke-InfraLifecycle.ps1 -Action Initialize -EnvironmentName demo1 -SubscriptionId <guid> -Location westeurope -Image 'example.test/checkout@sha256:<digest>'
.EXAMPLE
.\scenarios\retailx-github-copilot\scripts\Invoke-InfraLifecycle.ps1 -Action Status -EnvironmentName demo1 -Online
.OUTPUTS
Local plan details and, optionally, non-binding resource-group observations.
.NOTES
Resource group API documentation:
https://learn.microsoft.com/en-us/rest/api/resources/resource-groups/create-or-update?view=rest-resources-2021-04-01
https://learn.microsoft.com/en-us/rest/api/resources/resource-groups/delete?view=rest-resources-2021-04-01
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Initialize', 'Status')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9]{2,11}$')][string]$EnvironmentName,
    [guid]$SubscriptionId = [guid]::Empty,
    [string]$Location,
    [string]$Image,
    [switch]$Online
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Infra.Journal.psm1') -Force
$scenarioRoot = Split-Path -Parent $PSScriptRoot
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $scenarioRoot)
$stateRoot = Join-Path $repositoryRoot '.azure'
$namespace = Join-Path $stateRoot 'retailx-github-copilot'
$directory = Join-Path $namespace $EnvironmentName
$path = Join-Path $directory 'ownership.json'

if ($Action -eq 'Initialize') {
    if ($Online) { throw '-Online is valid only with Status.' }
    if ($SubscriptionId -eq [guid]::Empty -or -not $Location -or -not $Image) {
        throw 'Initialize requires -SubscriptionId, -Location and -Image.'
    }
    $preflight = & (Join-Path $PSScriptRoot 'Test-InfraPreflight.ps1') `
        -EnvironmentName $EnvironmentName -Stage test -Image $Image -InitialSetup
    $template = Join-Path $scenarioRoot 'infra\main.bicep'
    $templateHash = (Get-FileHash -LiteralPath $template -Algorithm SHA256).Hash.ToLowerInvariant()
    $plan = New-InfraPlan -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId `
        -Location $Location -Image $Image -RouteHash $preflight.RouteFileSha256 -TemplateHash $templateHash
    if (-not $PSCmdlet.ShouldProcess($path, 'Create local plan only; do not create Azure resources')) { return }
    foreach ($part in @($stateRoot, $namespace, $directory)) {
        if (-not (Test-Path -LiteralPath $part)) { $null = New-Item -ItemType Directory -Path $part -ErrorAction Stop }
        $item = Get-Item -LiteralPath $part -Force -ErrorAction Stop
        if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'State path contains a non-directory or link; no receipt was written.'
        }
    }
    Write-InfraPlan -Plan $plan -Path $path
    Write-Output 'Local plan created. No Azure resources were created or adopted.'
} else {
    if ($SubscriptionId -ne [guid]::Empty -or $Location -or $Image) {
        throw 'Status uses the retained plan; do not supply subscription, location or image.'
    }
    foreach ($part in @($stateRoot, $namespace, $directory, $path)) {
        $item = Get-Item -LiteralPath $part -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'State path contains a link.' }
    }
    $plan = Read-InfraPlan -Path $path -EnvironmentName $EnvironmentName
    $routePath = Join-Path $scenarioRoot 'deploy\price-routes.json'
    $templatePath = Join-Path $scenarioRoot 'infra\main.bicep'
    $routeHash = if (Test-Path -LiteralPath $routePath -PathType Leaf) {
        (Get-FileHash -LiteralPath $routePath -Algorithm SHA256).Hash.ToLowerInvariant()
    } else { $null }
    $templateHash = if (Test-Path -LiteralPath $templatePath -PathType Leaf) {
        (Get-FileHash -LiteralPath $templatePath -Algorithm SHA256).Hash.ToLowerInvariant()
    } else { $null }
    [pscustomobject]@{
        EnvironmentName = $plan.environment
        SubscriptionId = $plan.subscriptionId
        Location = $plan.location
        Image = $plan.image
        RouteSha256 = $plan.routeSha256
        TemplateSha256 = $plan.templateSha256
        RouteStatus = if (-not $routeHash) { 'Missing' } elseif ($routeHash -ceq $plan.routeSha256) { 'Unchanged' } else { 'Changed' }
        TemplateStatus = if (-not $templateHash) { 'Missing' } elseif ($templateHash -ceq $plan.templateSha256) { 'Unchanged' } else { 'Changed' }
        Ownership = 'Planned only; no resources owned or deployed'
        ProdGroup = $plan.groups.prod
        TestGroup = $plan.groups.test
        StatePath = $path
    }
    if ($Online) { Get-InfraObservation -Plan $plan -EnvironmentName $EnvironmentName }
}
