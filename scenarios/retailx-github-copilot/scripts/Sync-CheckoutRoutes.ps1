#Requires -Version 7.2
<#
.SYNOPSIS
Validate or apply only this scenario's declared App Service route settings.
.DESCRIPTION
Environment variables must come from an independently verified lifecycle receipt.
Names and tags are additional checks, not proof of ownership. Never use the
original Retailx identity or resources. An uncertain update must be reconciled,
not replayed. Validate and ValidateTransition are offline. Apply is disabled until
the presenter-controlled write and durable attempt journal are implemented.
VerifyProvenance is disabled:
an Actions-created check and caller-supplied run URL do not authenticate the writer.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('Validate', 'ValidateTransition', 'Check', 'Apply', 'VerifyProvenance')][string]$Action,
    [guid]$SubscriptionId,
    [guid]$TenantId,
    [guid]$ClientId,
    [string]$ResourceGroup,
    [string]$WebAppName,
    [string]$ExpectedAppId,
    [string]$EnvironmentName,
    [string]$Location,
    [string]$OwnerToken,
    [string]$Repository,
    [string]$CommitSha,
    [ValidateRange(1, 1440)][int]$MaxAgeMinutes = 120,
    [switch]$Healthy,
    [ValidateSet('Fault', 'Fix')][string]$Transition,
    [string]$PreviousRoutesPath,
    [string]$RoutesPath = (Join-Path $PSScriptRoot '../infra/checkout/price-routes.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$keys = @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL', 'ROUTE_CHANGE_REF')

function ConvertFrom-DeclaredRoute {
    param([Parameter(Mandatory)][string]$Content, [switch]$RequireHealthy)
    if ([Text.Encoding]::UTF8.GetByteCount($Content) -gt 16384) { throw 'Route file exceeds size limit.' }
    $doc = [System.Text.Json.JsonDocument]::Parse($Content)
    try {
        if ($doc.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
            throw 'Routes must be an object.'
        }
        $routes = @{}
        foreach ($property in $doc.RootElement.EnumerateObject()) {
            if ($property.Name -cnotin $keys -or $routes.ContainsKey($property.Name) -or
                $property.Value.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                throw 'Duplicate, unknown, incorrectly cased or non-string route setting.'
            }
            $routes[$property.Name] = $property.Value.GetString()
        }
        if ($routes.Count -ne 3 -or $routes.PRICE_ROUTE_BE -cnotin @('primary', 'legacy') -or
            $routes.PRICE_ROUTE_NL -cne 'primary' -or
            $routes.ROUTE_CHANGE_REF -cnotmatch '^[A-Za-z0-9._-]{1,64}$') {
            throw 'Invalid checkout route configuration.'
        }
        if ($RequireHealthy -and $routes.PRICE_ROUTE_BE -cne 'primary') {
            throw 'Fix candidate must restore both routes to primary.'
        }
        return $routes
    } finally { $doc.Dispose() }
}

$declared = ConvertFrom-DeclaredRoute -Content ([IO.File]::ReadAllText($RoutesPath)) -RequireHealthy:$Healthy
if ($Action -eq 'Validate') { Write-Output 'Route configuration is valid.'; return }
if ($Action -eq 'ValidateTransition') {
    if (-not $Transition -or -not $PreviousRoutesPath) {
        throw 'ValidateTransition requires -Transition and -PreviousRoutesPath.'
    }
    $previous = ConvertFrom-DeclaredRoute -Content ([IO.File]::ReadAllText($PreviousRoutesPath))
    if ($Transition -ceq 'Fault') {
        if ($previous.PRICE_ROUTE_BE -cne 'primary' -or $declared.PRICE_ROUTE_BE -cne 'legacy' -or
            $declared.ROUTE_CHANGE_REF -ceq 'baseline' -or
            $declared.ROUTE_CHANGE_REF -ceq $previous.ROUTE_CHANGE_REF) {
            throw 'Fault must change Belgium from primary to legacy with a new non-baseline reference.'
        }
    } elseif ($previous.PRICE_ROUTE_BE -cne 'legacy' -or $declared.PRICE_ROUTE_BE -cne 'primary' -or
        $previous.ROUTE_CHANGE_REF -ceq 'baseline' -or
        $declared.ROUTE_CHANGE_REF -cne $previous.ROUTE_CHANGE_REF) {
        throw 'Fix must restore the same declared Belgian fault to primary.'
    }
    Write-Output "$Transition transition is valid."
    return
}
if ($Action -ceq 'Apply') {
    throw 'Shared demo route writes are blocked until a cross-runner lease and durable attempt journal exist.'
}
if ($Action -ceq 'VerifyProvenance') {
    throw 'Route proof is not admitted: an Actions check and caller-supplied run URL do not authenticate its writer.'
}
if ($SubscriptionId -eq [guid]::Empty -or $TenantId -eq [guid]::Empty -or
    ($Action -cne 'VerifyProvenance' -and $ClientId -eq [guid]::Empty) -or
    $EnvironmentName -cnotmatch '^[a-z][a-z0-9]{2,11}$' -or
    $Location -cnotmatch '^[a-z][a-z0-9]{1,39}$' -or
    $ResourceGroup -cne "rg-retailxgh-checkout-$EnvironmentName-$Location" -or
    $WebAppName -cnotmatch "^app-rxgh-checkout-$EnvironmentName-[a-z0-9]{6}$" -or
    $OwnerToken -cnotmatch '^[a-fA-F0-9-]{32,36}$') {
    throw 'Invalid scenario-specific resource coordinates.'
}
$appId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.Web/sites/$WebAppName"
if ($ExpectedAppId -ine $appId) { throw 'Unexpected expected App Service resource ID.' }
Import-Module (Join-Path $PSScriptRoot '..\..\..\scripts\Azure.Common.psm1') -Force

function Assert-ScenarioTarget {
    $account = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @('account', 'show')
    if ($account.id -ine $SubscriptionId.ToString() -or
        $account.tenantId -ine $TenantId.ToString() -or
        ($Action -ceq 'VerifyProvenance' -and $account.user.type -cne 'user') -or
        ($Action -cne 'VerifyProvenance' -and $account.user.name -ine $ClientId.ToString())) {
        throw 'Unexpected Azure identity, tenant or subscription.'
    }
    $group = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @('group', 'show', '--name', $ResourceGroup)
    $app = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
        'webapp', 'show', '--resource-group', $ResourceGroup, '--name', $WebAppName)
    foreach ($resource in @($group, $app)) {
        if ($resource.tags.demo -cne 'retailx-github-copilot' -or
            $resource.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $resource.tags.environmentId -cne $EnvironmentName -or
            $resource.tags.ownerToken -cne $OwnerToken) {
            throw 'Resource tags do not match the scenario ownership contract.'
        }
    }
    if ($group.name -cne $ResourceGroup -or $app.id -ine $appId -or
        $app.tags.component -cne 'checkout-web') { throw 'Unexpected scenario App Service.' }
}

function Get-LiveRoute {
    $query = "[?name=='PRICE_ROUTE_BE' || name=='PRICE_ROUTE_NL' || name=='ROUTE_CHANGE_REF'].{name:name,value:value}"
    $live = @{}
    foreach ($item in @(Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
        'webapp', 'config', 'appsettings', 'list', '--resource-group', $ResourceGroup,
        '--name', $WebAppName, '--query', $query))) {
        if ($item.name -cin $keys) { $live[$item.name] = [string]$item.value }
    }
    return $live
}

function Invoke-OneShotRouteUpdate {
    <#
    .SYNOPSIS
    Submit one App Service settings PUT without CLI/SDK retries.
    .NOTES
    This function is not an admission guard. The caller must hold the shared
    lease, journal RequestId and the exact route transition before calling,
    and retain the lease on any exception or unverified outcome. It preserves
    other settings in memory and never emits them. Privileged out-of-band
    writers can still race the read/PUT; the lease is cooperative only.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$ExpectedPrior,
        [Parameter(Mandatory)][hashtable]$Desired,
        [Parameter(Mandatory)][guid]$RequestId
    )
    if ($RequestId -eq [guid]::Empty) { throw 'A journaled request ID is required.' }
    foreach ($key in $keys) {
        if (-not $ExpectedPrior.ContainsKey($key) -or -not $Desired.ContainsKey($key) -or
            $ExpectedPrior[$key] -isnot [string] -or $Desired[$key] -isnot [string]) {
            throw 'The journaled route transition is incomplete.'
        }
    }
    $credentials = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
        'account', 'get-access-token', '--resource', 'https://management.azure.com/') -TimeoutSeconds 60
    if (-not $credentials.accessToken) { throw 'No Azure management token was returned.' }
    $token = ConvertTo-SecureString $credentials.accessToken -AsPlainText -Force
    $credentials = $null
    $uri = "https://management.azure.com$appId/config/appsettings"
    $request = @{
        Authentication = 'Bearer'; Token = $token; MaximumRedirection = 0
        MaximumRetryCount = 0; NoProxy = $true; TimeoutSec = 120; SkipHttpErrorCheck = $true
    }
    try {
        $read = Invoke-WebRequest @request -Method POST -Uri "${uri}/list?api-version=2024-11-01"
        if ($read.StatusCode -ne 200) { throw 'Could not read the current App Service settings.' }
        $settings = $read.Content | ConvertFrom-Json -AsHashtable
        if ($settings['id'] -ine "$appId/config/appsettings" -or
            $settings['properties'] -isnot [System.Collections.IDictionary]) {
            throw 'App Service returned an unexpected settings resource.'
        }
        foreach ($key in $keys) {
            if (-not $settings.properties.Contains($key) -or
                $settings.properties[$key] -cne $ExpectedPrior[$key]) {
                throw 'App Service routes drifted from the journaled prior state.'
            }
            $settings.properties[$key] = $Desired[$key]
        }
        # A PUT replaces the full dictionary. Do not write it to logs or the journal.
        $body = @{ properties = $settings.properties } | ConvertTo-Json -Depth 20 -Compress
        Assert-ScenarioTarget
        $response = Invoke-WebRequest @request -Method PUT -Uri "${uri}?api-version=2024-11-01" `
            -Headers @{ 'x-ms-client-request-id' = $RequestId.ToString() } `
            -ContentType 'application/json' -Body $body
        if ($response.StatusCode -ne 200) {
            throw 'Route PUT did not return terminal HTTP 200; retain the attempt and do not replay.'
        }
        $result = $response.Content | ConvertFrom-Json -AsHashtable
        if ($result['id'] -ine "$appId/config/appsettings" -or
            $result['properties'] -isnot [System.Collections.IDictionary]) {
            throw 'Route PUT receipt is malformed; retain the attempt and do not replay.'
        }
        foreach ($key in $keys) {
            if (-not $result.properties.Contains($key) -or $result.properties[$key] -cne $Desired[$key]) {
                throw 'Route PUT receipt does not match the journaled intent; do not replay.'
            }
        }
        return [pscustomobject]@{ clientRequestId = $RequestId.ToString(); httpStatus = 200 }
    } finally {
        $token = $null
        $request.Token = $null
        $body = $null
        $settings = $null
        $result = $null
    }
}

function Assert-ProvenanceLifecycle {
    param([string]$RepositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')))
    $path = Join-Path $RepositoryRoot ".azure/retailx-github-copilot/$EnvironmentName/checkout-state.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Missing checkout ownership receipt.' }
    $state = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    if ($state['schemaVersion'] -ne 2 -or $state['scenario'] -cne 'retailx-github-copilot' -or
        $state['environmentName'] -cne $EnvironmentName -or $state['location'] -cne $Location -or
        $state['subscriptionId'] -ine $SubscriptionId.ToString() -or
        $state['tenantId'] -ine $TenantId.ToString() -or $state['resourceGroupName'] -cne $ResourceGroup -or
        $state['ownerToken'] -cne $OwnerToken -or $state['phase'] -cne 'ready-pending-telemetry' -or
        $state['outputs']['webAppName'] -cne $WebAppName) {
        throw 'Checkout ownership receipt does not match the demo target.'
    }
    foreach ($key in @('pendingFrontend', 'pendingGroupDelete', 'pendingCleanup', 'pendingSre',
            'pendingArcCommand', 'pendingArcBootstrap', 'pendingArcMonitoring', 'pendingAlertEnable')) {
        $pending = $state[$key]
        if ($null -ne $pending -and ($pending -isnot [bool] -or $pending -ne $false)) {
            throw 'Checkout lifecycle has an unsettled or unrecognized mutation.'
        }
    }
    $deployment = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
        'deployment', 'sub', 'show', '--name', "retailxgh-checkout-$EnvironmentName") -TimeoutSeconds 60
    $groupId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"
    if ($deployment.properties.provisioningState -cne 'Succeeded' -or
        $deployment.properties.parameters.ownerToken.value -cne $OwnerToken -or
        $deployment.properties.parameters.environmentName.value -cne $EnvironmentName -or
        $deployment.properties.outputs.webAppName.value -cne $WebAppName -or
        $deployment.properties.outputs.resourceGroupId.value -ine $groupId) {
        throw 'Azure deployment receipt does not match the checkout ownership receipt.'
    }
}

function Invoke-GitHubJson {
    param([string]$Path, [switch]$Paginate)
    $info = [Diagnostics.ProcessStartInfo]::new((Get-Command gh -ErrorAction Stop).Source)
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($arg in @('api') + $(if ($Paginate) { @('--paginate', '--slurp') } else { @() }) + @("repos/$Repository/$Path")) {
        $info.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    try {
        $null = $process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction Stop
            throw 'GitHub read timed out.'
        }
        $text = $stdout.GetAwaiter().GetResult()
        $null = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw 'GitHub read failed; no provenance admitted.' }
        return (ConvertFrom-Json -InputObject $text -AsHashtable -NoEnumerate)
    } finally { $process.Dispose() }
}

function Assert-DemoRouteProvenance {
    if ($drift.Count) { throw 'Live routes differ from the declared file.' }
    if ($Repository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or
        $CommitSha -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid repository or commit.' }
    $main = Invoke-GitHubJson 'git/ref/heads/main'
    if ($main.object.sha -cne $CommitSha) { throw 'Demo proof is not for current main.' }
    $path = 'scenarios/retailx-github-copilot/infra/checkout/price-routes.json'
    $content = Invoke-GitHubJson "contents/${path}?ref=$CommitSha"
    if ($content.encoding -cne 'base64' -or $content.size -gt 16384) { throw 'Unexpected route content response.' }
    $online = ConvertFrom-DeclaredRoute ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($content.content)))
    if (@($keys | Where-Object { $online[$_] -cne $declared[$_] }).Count) {
        throw 'Local route file differs from the reviewed main commit.'
    }
    $pages = @(Invoke-GitHubJson "commits/$CommitSha/check-runs?check_name=retailx-copilot-demo-route-proof&filter=all&per_page=100" -Paginate)
    if (-not $pages.Count -or $pages[0].total_count -ge 1000) { throw 'Cannot establish complete proof history.' }
    $checks = @($pages | ForEach-Object { $_.check_runs })
    if ($checks.Count -ne $pages[0].total_count) { throw 'Incomplete proof history.' }
    $checks = @($checks | Where-Object { $_.name -ceq 'retailx-copilot-demo-route-proof' -and
        $_.app.slug -ceq 'github-actions' } | Sort-Object -Property id -Descending)
    if (-not $checks.Count) { throw 'No GitHub Actions demo proof exists.' }
    $check = $checks[0]
    $binding = @('retailx-demo-route-proof-v1', $Repository.ToLowerInvariant(), $CommitSha,
        $appId.ToLowerInvariant(), $OwnerToken.ToLowerInvariant(),
        $declared.PRICE_ROUTE_BE, $declared.PRICE_ROUTE_NL, $declared.ROUTE_CHANGE_REF) -join "`n"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($binding))).ToLowerInvariant()
    $prefix = "https://github.com/$Repository/actions/runs/"
    if ($check.status -cne 'completed' -or $check.conclusion -cne 'success' -or
        $check.head_sha -cne $CommitSha -or $check.external_id -cne $hash -or
        -not $check.details_url.StartsWith($prefix, [StringComparison]::Ordinal) -or
        $check.details_url.Substring($prefix.Length) -cnotmatch '^[1-9][0-9]*$') {
        throw 'Demo proof does not bind this commit and owned App Service.'
    }
    $completed = [DateTimeOffset]::Parse($check.completed_at)
    $age = ([DateTimeOffset]::UtcNow - $completed).TotalMinutes
    if ($age -lt 0 -or $age -gt $MaxAgeMinutes) { throw 'Demo proof is stale or future-dated.' }
    $run = Invoke-GitHubJson "actions/runs/$($check.details_url.Substring($prefix.Length))"
    if ($run.path.Split('@')[0] -cne '.github/workflows/retailx-github-copilot-release.yml' -or
        $run.event -cne 'push' -or $run.head_branch -cne 'main' -or $run.head_sha -cne $CommitSha -or
        $run.run_attempt -ne 1 -or $run.status -cne 'completed' -or $run.conclusion -cne 'success' -or
        $run.repository.full_name -cne $Repository) { throw 'Linked demo route sync did not succeed.' }
    Assert-ProvenanceLifecycle
    Assert-ScenarioTarget
    $live = Get-LiveRoute
    if (@($keys | Where-Object { -not $live.ContainsKey($_) -or $live[$_] -cne $declared[$_] }).Count -or
        (Invoke-GitHubJson 'git/ref/heads/main').object.sha -cne $CommitSha) {
        throw 'Main or live routes changed while verifying provenance.'
    }
    [pscustomobject]@{ verified = $true; commit = $CommitSha; appId = $appId
        routeBE = $declared.PRICE_ROUTE_BE; routeNL = $declared.PRICE_ROUTE_NL
        changeRef = $declared.ROUTE_CHANGE_REF; proofCompletedAt = $check.completed_at
        releaseRunId = $check.details_url.Substring($prefix.Length) }
    return
}
if ($Action -ceq 'VerifyProvenance') { Assert-ProvenanceLifecycle }
Assert-ScenarioTarget
$live = Get-LiveRoute
$drift = @($keys | Where-Object { -not $live.ContainsKey($_) -or $live[$_] -cne $declared[$_] })
if ($Action -eq 'VerifyProvenance') {
    Assert-DemoRouteProvenance
    return
}
if ($Action -eq 'Check') {
    if ($drift.Count) { throw 'Live routes differ from the declared file.' }
    Write-Output 'Declared routes match live settings.'
    return
}
if (-not $drift.Count) { Write-Output 'Routes already match; no mutation.'; return }
if ($PSCmdlet.ShouldProcess($WebAppName, 'Apply scenario route settings')) {
    Assert-ScenarioTarget
    # The unconditional guard above must not be removed until this request ID
    # and transition are persisted by the shared fence before the PUT.
    $receipt = Invoke-OneShotRouteUpdate -ExpectedPrior $live -Desired $declared -RequestId ([guid]::NewGuid())
    $after = Get-LiveRoute
    if (@($keys | Where-Object { -not $after.ContainsKey($_) -or $after[$_] -cne $declared[$_] }).Count) {
        throw 'Route update did not converge; reconcile before retrying.'
    }
    Write-Output 'Declared routes applied and read back.'
}
