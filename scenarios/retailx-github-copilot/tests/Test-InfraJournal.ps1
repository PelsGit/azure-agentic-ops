#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\scripts\Infra.Journal.psm1') -Force

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Operation)
    $rejected = $false
    try { & $Operation } catch { $rejected = $true }
    if (-not $rejected) { throw 'Expected operation to fail closed.' }
}

$directory = Join-Path $PSScriptRoot ('.infra-journal-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $directory
try {
    $path = Join-Path $directory 'ownership.json'
    $plan = New-InfraPlan -EnvironmentName demo1 -SubscriptionId '11111111-1111-1111-1111-111111111111' `
        -Location westeurope -Image ('example.test/checkout@sha256:' + ('a' * 64)) `
        -RouteHash ('b' * 64) -TemplateHash ('c' * 64)
    Assert-True ($plan.groups.prod -cne $plan.groups.test) 'Stage groups must be distinct.'
    Assert-True ($plan.ownership -ceq 'planned-only') 'A plan must not claim ownership.'
    Write-InfraPlan -Plan $plan -Path $path
    $original = [IO.File]::ReadAllBytes($path)
    Assert-Throws { Write-InfraPlan -Plan $plan -Path $path }
    Assert-True ([Convert]::ToBase64String($original) -ceq [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))) 'Existing receipt changed.'
    $loaded = Read-InfraPlan -Path $path -EnvironmentName demo1
    Assert-True ($loaded.groups.prod -ceq $plan.groups.prod) 'Receipt did not round-trip.'
    Assert-Throws { Read-InfraPlan -Path $path -EnvironmentName other }
    $loaded.groups.prod = 'an-existing-group'
    Assert-Throws { Assert-InfraPlan -Plan $loaded -EnvironmentName demo1 }
    [IO.File]::WriteAllText($path, '{"schemaVersion":')
    Assert-Throws { Read-InfraPlan -Path $path -EnvironmentName demo1 }
    Assert-Throws { Write-InfraPlan -Plan $plan -Path $path }

    $module = Get-Module Infra.Journal
    & $module {
        $script:observedCommands = [System.Collections.Generic.List[string]]::new()
        function script:Invoke-RetailAzure {
            param([guid]$SubscriptionId, [string[]]$Arguments, [int]$TimeoutSeconds)
            $script:observedCommands.Add(($Arguments -join ' '))
            if ($Arguments[3] -like '*-prod-*') { return $true }
            return $false
        }
    }
    $observations = @(Get-InfraObservation -Plan $plan -EnvironmentName demo1)
    Assert-True ($observations.Count -eq 2) 'Expected two observations.'
    Assert-True ($observations[0].Observation -like '*no ownership claimed*') 'Occupied name was treated as owned.'
    Assert-True ($observations[1].Observation -like '*not reserved*') 'Absence was treated as ownership.'
    $commands = & $module { $script:observedCommands }
    Assert-True (@($commands | Where-Object { $_ -notmatch '^group exists --name ' }).Count -eq 0) 'Unexpected Azure operation.'
    & $module { function script:Invoke-RetailAzure { throw 'offline or denied' } }
    Assert-Throws { Get-InfraObservation -Plan $plan -EnvironmentName demo1 }
    & $module {
        $script:readCount = 0
        function script:Invoke-RetailAzure {
            $script:readCount++
            if ($script:readCount -eq 1) { return $false }
            throw 'second observation failed'
        }
    }
    $partial = @()
    try { Get-InfraObservation -Plan $plan -EnvironmentName demo1 | ForEach-Object { $partial += $_ } } catch {}
    Assert-True ($partial.Count -eq 0) 'Failed observation emitted a misleading partial result.'

    $environment = 'test' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $scenarioRoot = Split-Path -Parent $PSScriptRoot
    $repositoryRoot = Split-Path -Parent (Split-Path -Parent $scenarioRoot)
    $whatIfPath = Join-Path $repositoryRoot ".azure\retailx-github-copilot\$environment"
    & (Join-Path $scenarioRoot 'scripts\Invoke-InfraLifecycle.ps1') -Action Initialize `
        -EnvironmentName $environment -SubscriptionId '11111111-1111-1111-1111-111111111111' `
        -Location westeurope -Image ('example.test/checkout@sha256:' + ('a' * 64)) -WhatIf
    Assert-True (-not (Test-Path -LiteralPath $whatIfPath)) 'WhatIf created a state directory.'
    $createdPlan = $false
    try {
        & (Join-Path $scenarioRoot 'scripts\Invoke-InfraLifecycle.ps1') -Action Initialize `
            -EnvironmentName $environment -SubscriptionId '11111111-1111-1111-1111-111111111111' `
            -Location westeurope -Image ('example.test/checkout@sha256:' + ('a' * 64)) | Out-Null
        $createdPlan = $true
        $status = & (Join-Path $scenarioRoot 'scripts\Invoke-InfraLifecycle.ps1') -Action Status -EnvironmentName $environment
        Assert-True ($status.Ownership -like 'Planned only*') 'Status claims ownership.'
        Assert-True ($status.RouteStatus -eq 'Unchanged' -and $status.TemplateStatus -eq 'Unchanged') 'Unexpected input drift.'
        $receiptPath = Join-Path $whatIfPath 'ownership.json'
        $receipt = [IO.File]::ReadAllBytes($receiptPath)
        Assert-Throws {
            & (Join-Path $scenarioRoot 'scripts\Invoke-InfraLifecycle.ps1') -Action Initialize `
                -EnvironmentName $environment -SubscriptionId '11111111-1111-1111-1111-111111111111' `
                -Location westeurope -Image ('example.test/checkout@sha256:' + ('a' * 64))
        }
        Assert-True ([Convert]::ToBase64String($receipt) -ceq [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))) 'Initialize replaced the original receipt.'
    } finally {
        if ($createdPlan) { Remove-Item -LiteralPath $whatIfPath -Recurse -Force }
    }
} finally {
    Remove-Item -LiteralPath $directory -Recurse -Force
}
Write-Output 'Infrastructure journal tests passed.'
