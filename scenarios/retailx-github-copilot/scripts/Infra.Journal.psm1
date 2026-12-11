#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
Import-Module (Join-Path $repositoryRoot 'scripts\Azure.Common.psm1') -Force

function New-InfraPlan {
    <#
    .SYNOPSIS
    Construct an unowned deployment plan. No Azure resource is created or adopted.
    #>
    param(
        [Parameter(Mandatory)][string]$EnvironmentName,
        [Parameter(Mandatory)][guid]$SubscriptionId,
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][string]$Image,
        [Parameter(Mandatory)][string]$RouteHash,
        [Parameter(Mandatory)][string]$TemplateHash
    )
    Assert-RetailEnvironmentName $EnvironmentName
    if ($SubscriptionId -eq [guid]::Empty) { throw 'Subscription must not be empty.' }
    if ($Location -cnotmatch '^[a-z][a-z0-9]{1,39}$') { throw 'Use an Azure location short name.' }
    if ($Image -cnotmatch '^[a-z0-9][a-z0-9._:/-]*@sha256:[a-f0-9]{64}$') {
        throw 'Image must be an immutable credential-free digest reference.'
    }
    foreach ($hash in @($RouteHash, $TemplateHash)) {
        if ($hash -cnotmatch '^[a-f0-9]{64}$') { throw 'Expected a lowercase SHA-256 hash.' }
    }
    $token = [guid]::NewGuid().ToString('N')
    return @{
        schemaVersion = 1
        scenario = 'retailx-github-copilot'
        environment = $EnvironmentName
        subscriptionId = $SubscriptionId.ToString()
        location = $Location
        image = $Image
        routeSha256 = $RouteHash
        templateSha256 = $TemplateHash
        ownerToken = $token
        createdAt = [DateTimeOffset]::UtcNow.ToString('o')
        ownership = 'planned-only'
        groups = @{
            prod = "rg-rxgc-$EnvironmentName-prod-$token"
            test = "rg-rxgc-$EnvironmentName-test-$token"
        }
    }
}

function Assert-InfraPlan {
    <#
    .SYNOPSIS
    Fail closed on malformed or edited plan data.
    #>
    param([Parameter(Mandatory)][hashtable]$Plan, [Parameter(Mandatory)][string]$EnvironmentName)
    Assert-RetailEnvironmentName $EnvironmentName
    $expectedKeys = @('schemaVersion', 'scenario', 'environment', 'subscriptionId', 'location',
        'image', 'routeSha256', 'templateSha256', 'ownerToken', 'createdAt', 'ownership', 'groups')
    if ($Plan.Count -ne $expectedKeys.Count -or @($expectedKeys | Where-Object { -not $Plan.ContainsKey($_) }).Count -ne 0) {
        throw 'Unrecognized journal schema; preserve the file for inspection.'
    }
    $subscription = [guid]::Empty
    $created = [DateTimeOffset]::MinValue
    if ($Plan.schemaVersion -ne 1 -or $Plan.scenario -cne 'retailx-github-copilot' -or
        $Plan.environment -cne $EnvironmentName -or $Plan.ownership -cne 'planned-only' -or
        -not [guid]::TryParse([string]$Plan.subscriptionId, [ref]$subscription) -or $subscription -eq [guid]::Empty -or
        -not [DateTimeOffset]::TryParse([string]$Plan.createdAt, [ref]$created) -or
        $Plan.location -cnotmatch '^[a-z][a-z0-9]{1,39}$' -or
        $Plan.image -cnotmatch '^[a-z0-9][a-z0-9._:/-]*@sha256:[a-f0-9]{64}$' -or
        $Plan.ownerToken -cnotmatch '^[a-f0-9]{32}$' -or
        $Plan.routeSha256 -cnotmatch '^[a-f0-9]{64}$' -or $Plan.templateSha256 -cnotmatch '^[a-f0-9]{64}$') {
        throw 'Invalid journal; preserve the file for inspection.'
    }
    if ($Plan.groups -isnot [System.Collections.IDictionary] -or $Plan.groups.Count -ne 2 -or
        $Plan.groups.prod -cne "rg-rxgc-$EnvironmentName-prod-$($Plan.ownerToken)" -or
        $Plan.groups.test -cne "rg-rxgc-$EnvironmentName-test-$($Plan.ownerToken)") {
        throw 'Invalid resource group plan; no ownership is established.'
    }
}

function Write-InfraPlan {
    <#
    .SYNOPSIS
    Exclusively create a plan receipt. Never overwrite an existing or partial receipt.
    #>
    param([Parameter(Mandatory)][hashtable]$Plan, [Parameter(Mandatory)][string]$Path)
    Assert-InfraPlan -Plan $Plan -EnvironmentName $Plan.environment
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($Plan | ConvertTo-Json -Depth 10))
    $stream = [IO.FileStream]::new($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
}

function Read-InfraPlan {
    <#
    .SYNOPSIS
    Read a retained plan, rejecting empty, partial or incompatible receipts.
    #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$EnvironmentName)
    $plan = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($plan -isnot [hashtable]) { throw 'Invalid journal; preserve the file for inspection.' }
    Assert-InfraPlan -Plan $plan -EnvironmentName $EnvironmentName
    return $plan
}

function Get-InfraObservation {
    <#
    .SYNOPSIS
    Check whether planned group names currently exist without claiming ownership.
    #>
    param([Parameter(Mandatory)][hashtable]$Plan, [Parameter(Mandatory)][string]$EnvironmentName)
    Assert-InfraPlan -Plan $Plan -EnvironmentName $EnvironmentName
    $observations = [System.Collections.Generic.List[object]]::new()
    foreach ($stage in @('prod', 'test')) {
        $exists = Invoke-RetailAzure -SubscriptionId ([guid]$Plan.subscriptionId) `
            -Arguments @('group', 'exists', '--name', $Plan.groups[$stage]) -TimeoutSeconds 60
        if ($exists -isnot [bool]) { throw "Unexpected existence response for $stage; outcome is unknown." }
        $observations.Add([pscustomobject]@{
            Stage = $stage
            ResourceGroup = $Plan.groups[$stage]
            Observation = if ($exists) { 'Name occupied; no ownership claimed' } else { 'Name absent at observation time; not reserved' }
        })
    }
    return $observations.ToArray()
}

Export-ModuleMember -Function New-InfraPlan, Assert-InfraPlan, Write-InfraPlan, Read-InfraPlan, Get-InfraObservation
