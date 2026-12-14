#Requires -Version 7.2
<#
.SYNOPSIS
Lifecycle for the independent Retailx GitHub Copilot checkout scenario.
.DESCRIPTION
Up deploys the isolated checkout and publishes its front end; PublishFrontend publishes it
only when no earlier frontend publication is unsettled. SRE configuration is a separate
explicit operation. EnableAlert requires fresh telemetry and a verified SRE profile. This
lifecycle never changes price routes: the latency fault
and its fix are reviewed pull requests to infra/checkout/price-routes.json, applied by the
environment-gated route deploy workflow.
.PARAMETER Action
Preflight, Up, PublishFrontend, RecreateFrontend, Ready, Down, ProbeArc, PrepareArc, ObserveArc, ObserveFrontend, ConfigureSre, VerifySre, ObserveSre, UpdateAlert, EnableAlert or ObserveAlert.
UpdateAlert redeploys only the owned latency alert, disabled, while both live routes are primary.
.PARAMETER Location
Region for a fresh environment (default swedencentral). Later commands use the saved region.
An explicit different region is rejected until owned teardown completes.
.PARAMETER WithArc
Required for a fresh deployment; enables the evaluation-only Arc-on-Azure backend.
.PARAMETER AlertsOnly
Not supported by this scenario.

.PARAMETER AlertEmail
Alert recipient for Up. Defaults to RETAILTX_ALERT_EMAIL. Never committed.
.PARAMETER IssueRepository
ConfigureSre: owner/name repository for the sanitized RCA issue.
.PARAMETER SreIssueTools
ConfigureSre: exact SRE Agent GitHub connector issue tool names.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('Preflight', 'Up', 'PublishFrontend', 'RecreateFrontend', 'Ready', 'Down', 'ProbeArc', 'PrepareArc', 'ObserveArc', 'ObserveFrontend', 'ConfigureSre', 'VerifySre', 'ObserveSre', 'UpdateAlert', 'EnableAlert', 'ObserveAlert')][string]$Action,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [string]$EnvironmentName = 'checkout01',
    [ValidatePattern('^[a-z][a-z0-9]+$')][string]$Location,
    [string]$AlertEmail = $env:RETAILTX_ALERT_EMAIL,
    [switch]$WithArc,
    [switch]$AlertsOnly,
    [ValidateRange(1, 30)][int]$RetentionDays = 7,
    [ValidatePattern('^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$')][string]$IssueRepository,
    [ValidatePattern('^[A-Za-z0-9_.:-]+$')][string[]]$SreIssueTools = @()
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\..\scripts\Azure.Common.psm1') -Force
. (Join-Path $PSScriptRoot 'checkout\Checkout.Arc.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Service.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Faults.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Sre.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Readiness.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Cleanup.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Deployment.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Alert.ps1')
. (Join-Path $PSScriptRoot 'checkout\Checkout.Frontend.ps1')
Assert-RetailEnvironmentName $EnvironmentName
if ($AlertsOnly) { throw 'AlertsOnly is unsupported: this scenario requires the isolated SRE and Arc estate.' }
if ($Action -in @('Preflight', 'Up') -and -not $WithArc) {
    throw 'Preflight and Up require -WithArc for the independent checkout estate.'
}

$repository = Split-Path -Parent $PSScriptRoot
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $repository)
$subscription = $SubscriptionId.ToString()
$deploymentName = "retailxgh-checkout-$EnvironmentName"
$customAgentName = "retailxgh-checkout-$EnvironmentName"
$stateDirectory = Join-Path $repositoryRoot ".azure\retailx-github-copilot\$EnvironmentName"
$statePath = Join-Path $stateDirectory 'checkout-state.json'
$previousLocationState = if (Test-Path -LiteralPath $statePath) {
    Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
}
if ($previousLocationState -and ($previousLocationState['scenario'] -cne 'retailx-github-copilot' -or
    $previousLocationState.subscriptionId -ine $subscription -or $previousLocationState.environmentName -cne $EnvironmentName)) {
    throw 'Saved state belongs to another subscription or environment.'
}
$Location = Resolve-CheckoutLocation -Previous $previousLocationState -Requested $Location
$groupName = "rg-retailxgh-checkout-$EnvironmentName-$Location"
$monitorSettingsUri = "https://management.azure.com/subscriptions/$subscription/providers/Microsoft.Monitor/settings/default?api-version=2025-06-03-preview"

function Invoke-Az {
    param([Parameter(Mandatory)][string[]]$Arguments, [int]$TimeoutSeconds = 600)
    Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
}

function Invoke-TokenRequest {
    <# Bearer request to a fixed Azure endpoint without printing the token. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'The Azure CLI returns an ephemeral OAuth token; Invoke-WebRequest requires a SecureString.')]
    param(
        [Parameter(Mandatory)][string]$Resource,
        [Parameter(Mandatory)][string]$Uri,
        [ValidateSet('GET', 'PUT', 'POST', 'PATCH', 'DELETE')][string]$Method = 'GET',
        [object]$Body,
        [switch]$AllowMissing,
        [switch]$RawResponse,
        [string]$IfMatch,
        [guid]$ClientRequestId = [guid]::Empty
    )
    $credentials = Invoke-Az @('account', 'get-access-token', '--resource', $Resource)
    $token = ConvertTo-SecureString $credentials.accessToken -AsPlainText -Force
    $credentials = $null
    $request = @{ Uri = $Uri; Method = $Method; Authentication = 'Bearer'; Token = $token
        MaximumRedirection = 0; TimeoutSec = 120; SkipHttpErrorCheck = $true }
    if ($null -ne $Body) { $request.ContentType = 'application/json'; $request.Body = $Body | ConvertTo-Json -Depth 30 -Compress }
    if ($IfMatch -or $ClientRequestId -ne [guid]::Empty) {
        $request.Headers = @{}
        if ($IfMatch) { $request.Headers['If-Match'] = $IfMatch }
        if ($ClientRequestId -ne [guid]::Empty) {
            $request.Headers['x-ms-client-request-id'] = $ClientRequestId.ToString()
            $request.Headers['x-ms-return-client-request-id'] = 'true'
        }
    }
    try {
        for ($attempt = 1; ; $attempt++) {
            try { $response = Invoke-WebRequest @request; break }
            catch [System.Net.Http.HttpRequestException] {
                if ($Method -ne 'GET' -or $attempt -ge 3) { throw }
                Start-Sleep -Seconds (5 * $attempt)
            }
        }
    } finally { $token.Dispose(); $token = $null; $request.Token = $null }
    if ($AllowMissing -and $response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -lt 200 -or $response.StatusCode -ge 300) {
        $failure = [InvalidOperationException]::new("$Method $([uri]::new($Uri).AbsolutePath) failed with HTTP $($response.StatusCode).")
        $failure.Data['HttpStatusCode'] = [int]$response.StatusCode
        throw $failure
    }
    if ($RawResponse) { return $response }
    if ($response.Content) { return $response.Content | ConvertFrom-Json -AsHashtable }
}

function Get-CheckoutState {
    if (-not (Test-Path -LiteralPath $statePath)) { throw "No state for '$EnvironmentName'. Run Up first." }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
    if ($state['schemaVersion'] -ne 2 -or $state['scenario'] -cne 'retailx-github-copilot' -or
        $state.subscriptionId -ine $subscription -or $state.resourceGroupName -cne $groupName) {
        throw 'Saved state belongs to another subscription or environment.'
    }
    return $state
}

function Get-SreConnection {
    param([Parameter(Mandatory)][hashtable]$State)
    Assert-CheckoutAgentMode $State
    $agent = Invoke-Az @('resource', 'show', '--ids', $State.outputs.agentId, '--api-version', '2026-01-01')
    if ($State.schemaVersion -eq 2) {
        $identityId = "$($State.outputs.resourceGroupId)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-retailxgh-checkout-$EnvironmentName-sre"
        if ($agent.tags.ownerToken -cne $State.ownerToken -or
            $agent.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $agent.properties.actionConfiguration.identity -ine $identityId -or
            ($State.outputs['sreIdentityId'] -and $State.outputs.sreIdentityId -ine $identityId)) {
            throw 'SRE owner or action identity binding drifted.'
        }
        $identity = Invoke-Az @('resource', 'show', '--ids', $identityId, '--api-version', '2023-01-31')
        if ($identity.tags.ownerToken -cne $State.ownerToken -or
            $identity.properties.principalId -ine $State.outputs.srePrincipalId) {
            throw 'The live SRE action identity does not match its recorded principal.'
        }
        if (-not $State.outputs['sreIdentityId'] -or -not $State['createdAtUtc']) {
            throw 'SRE ownership state is incomplete; read-only verification cannot repair the manifest.'
        }
    }
    $uri = [uri]$agent.properties.agentEndpoint
    if ($uri.Scheme -cne 'https' -or -not $uri.Host.EndsWith('.azuresre.ai', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Unexpected SRE endpoint; refusing to send authentication.'
    }
    return @{ endpoint = $uri.AbsoluteUri.TrimEnd('/'); resource = $agent }
}

function Invoke-SreRequest {
    param([hashtable]$Connection, [string]$Method, [string]$Path, [hashtable]$Body,
        [switch]$AllowMissing, [switch]$RawResponse, [string]$IfMatch)
    if (-not $Path.StartsWith('/api/', [StringComparison]::Ordinal) -or $Path.Contains('..')) { throw 'Unexpected SRE API path.' }
    Invoke-TokenRequest -Resource 'https://azuresre.dev' -Uri "$($Connection.endpoint)$Path" -Method $Method `
        -Body $Body -AllowMissing:$AllowMissing -RawResponse:$RawResponse -IfMatch $IfMatch
}

function Publish-Frontend {
    param([Parameter(Mandatory)][hashtable]$State)
    Assert-CheckoutFrontendSettled -State $State
    $package = Join-Path $stateDirectory 'checkout-frontend.zip'
    $sources = @('app.py', 'requirements.txt', 'static') | ForEach-Object { Join-Path $repository "app\checkout\frontend\$_" }
    Compress-Archive -Path $sources -DestinationPath $package -Force
    $State.pendingFrontend = $true
    Save-RetailState $State $statePath
    $null = Invoke-Az @('webapp', 'deploy', '--resource-group', $groupName, '--name', $State.outputs.webAppName,
        '--src-path', $package, '--type', 'zip') -TimeoutSeconds 1200
    $State.pendingFrontend = $false
    Save-RetailState $State $statePath
}

function Get-CheckoutLatency {
    <# p95 and count per country for the last N minutes from the workspace. #>
    param([Parameter(Mandatory)][hashtable]$State, [int]$Minutes = 5,
        [Nullable[DateTimeOffset]]$After)
    $query = "AppRequests | where TimeGenerated > ago($($Minutes)m) and Name == 'POST /checkout' " +
    $(if ($null -ne $After) { "| where TimeGenerated > datetime($($After.UtcDateTime.ToString('o'))) " }) +
    "| extend country = tostring(Properties['retail.country']), route = tostring(Properties['retail.price_route']) " +
    "| summarize p95 = round(percentile(DurationMs, 95)), n = count(), failures = countif(Success == false), primaryCount = countif(route == 'primary'), newest = max(TimeGenerated) by country"
    $result = Invoke-TokenRequest -Resource 'https://api.loganalytics.io' -Method POST `
        -Uri "https://api.loganalytics.io/v1/workspaces/$($State.outputs.workspaceCustomerId)/query" -Body @{ query = $query }
    $table = $result.tables[0]
    $names = @($table.columns | ForEach-Object { $_.name })
    $rows = @{}
    foreach ($row in $table.rows) {
        $record = @{}
        for ($index = 0; $index -lt $names.Count; $index++) { $record[$names[$index]] = $row[$index] }
        $rows[$record.country] = $record
    }
    return $rows
}

function Invoke-Up {
    param([switch]$ValidateOnly)
    $previous = if (Test-Path -LiteralPath $statePath) { Get-CheckoutState } else { $null }
    if ($previous) { throw 'This generation already has a journal. Do not replay Up; retain state and reconcile the original operation before considering cleanup.' }
    if (-not $ValidateOnly -and -not $PSCmdlet.ShouldProcess($groupName, 'Deploy the checkout environment')) { return }
    if (-not $AlertEmail -or $AlertEmail -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
        throw 'Provide -AlertEmail or RETAILTX_ALERT_EMAIL for the alert action group.'
    }
    $account = Invoke-Az @('account', 'show')
    if ($account.user.type -cne 'user') { throw 'A signed-in human presenter is required for deployment.' }
    $credentials = Invoke-Az @('account', 'get-access-token', '--resource', 'https://management.azure.com/')
    try { $adminObjectId = Get-RetailTokenActor -AccessToken $credentials.accessToken -TenantId $account.tenantId }
    finally { $credentials = $null }
    $null = New-Item -ItemType Directory -Force -Path $stateDirectory
    $keyPath = Join-Path $stateDirectory 'dc1_ed25519'
    if (-not (Test-Path -LiteralPath "$keyPath.pub")) {
        & ssh-keygen -q -t ed25519 -N '' -C "retailtx-$EnvironmentName" -f $keyPath
        if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed.' }
    }
    $routePath = Join-Path $repository 'infra\checkout\price-routes.json'
    $routes = Get-Content -LiteralPath $routePath -Raw | ConvertFrom-Json -AsHashtable
    if ($routes.Count -ne 3 -or $routes['PRICE_ROUTE_BE'] -cne 'primary' -or
        $routes['PRICE_ROUTE_NL'] -cne 'primary' -or $routes['ROUTE_CHANGE_REF'] -cne 'baseline') {
        throw 'Initial setup requires the declared healthy BE/NL primary baseline.'
    }
    Assert-CheckoutFreshDeploymentHistory
    if (Invoke-Az @('group', 'exists', '--name', $groupName)) {
        $existingGroup = Invoke-Az @('group', 'show', '--name', $groupName)
        if (-not $previous -or $existingGroup.tags.ownerToken -cne $previous.ownerToken -or
            $existingGroup.tags.managedBy -cne 'invoke-retailxgh-checkout') {
            throw 'Existing resource group has no matching owned checkout manifest; refusing adoption.'
        }
    }
    if ($previous -and $previous.schemaVersion -ne 2) {
        throw 'This is a legacy checkout manifest. Use its Down operation before creating an Arc-capable deployment.'
    }
    if ($previous -and $previous.activeFault) { throw 'Reset the active fault before redeploying.' }
    if ($previous -and $previous.pendingArcCommand) { throw 'Observe the pending Arc command before redeploying.' }
    if ($previous) { Assert-CheckoutLatencyAlertSettled $previous }
    $alertsOnlyMode = Resolve-CheckoutAlertsOnlyMode -Previous $previous -Requested:$AlertsOnly -WithArc:$WithArc
    $enableArc = $WithArc.IsPresent -or ($previous -and $previous.enableArc)
    $bootstrapArc = $enableArc -and -not ($previous -and $previous.arcRegistered)
    $ownsSettings = $false
    $state = if ($previous) { $previous } else { @{
        schemaVersion = 2; scenario = 'retailx-github-copilot'; ownerToken = [guid]::NewGuid().ToString()
        createdAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
        enableArc = $enableArc; arcRegistered = $false; pendingArcCommand = $null
        arcRoleName = $null; arcAssignmentName = $null; arcRoleId = $null; arcAssignmentId = $null
        activeFault = $null; controllerInstalled = $false; outputs = @{}
        subscriptionId = $subscription; tenantId = $account.tenantId
        environmentName = $EnvironmentName; resourceGroupName = $groupName; location = $Location; ownsMonitorSettings = $ownsSettings
    } }
    if ($previous -and $enableArc -ne $previous.enableArc) {
        throw 'Arc is selected at fresh deployment. Do not change the guest control plane in place.'
    }
    $deploymentArguments = @('--name', $deploymentName, '--location', $Location,
        '--template-file', (Join-Path $repository 'infra\checkout\main.bicep'),
        '--parameters', "environmentName=$EnvironmentName", "location=$Location", "alertEmail=$AlertEmail",
        "adminObjectId=$adminObjectId", "adminPublicKey=$((Get-Content -LiteralPath "$keyPath.pub" -Raw).Trim())",
        "ownerToken=$($state.ownerToken)", "enableArc=$($enableArc.ToString().ToLowerInvariant())",
        "alertsOnly=$($alertsOnlyMode.ToString().ToLowerInvariant())",
        'deferLatencyAlert=true',
        "bootstrapArc=$($bootstrapArc.ToString().ToLowerInvariant())",
        "onboardingClientId=$($state.outputs['onboardingClientId'])",
        "createMonitorSettings=$($ownsSettings.ToString().ToLowerInvariant())",
        "expiresAt=$([DateTimeOffset]::UtcNow.AddDays($RetentionDays).ToString('yyyy-MM-dd'))")
    Write-Information "Checking provider eligibility in $Location (no resources deployed; capacity is not reserved)..." -InformationAction Continue
    $null = Invoke-Az (@('deployment', 'sub', 'validate', '--validation-level', 'Provider') + $deploymentArguments) -TimeoutSeconds 300
    if ($ValidateOnly) {
        return [pscustomobject]@{ location = $Location; validation = 'Passed'; capacity = 'Not reserved or guaranteed'
            next = 'Run Up with this Location and the same options. No environment ownership state was created.' }
    }
    $state.phase = 'deploying'
    $state.location = $Location
    $state.alertsOnly = $alertsOnlyMode
    $state.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    $state.ownsMonitorSettings = $ownsSettings
    Save-RetailState $state $statePath
    Write-Information 'Deploying Bicep (about 10-15 minutes)...' -InformationAction Continue
    $deployment = Invoke-Az (@('deployment', 'sub', 'create') + $deploymentArguments) -TimeoutSeconds 3000
    $outputs = @{}
    foreach ($key in $deployment.properties.outputs.Keys) { $outputs[$key] = $deployment.properties.outputs[$key].value }
    $state.outputs = $outputs
    $state.phase = 'deployed'
    Save-RetailState $state $statePath
    Write-Information 'Configuring the latency alert (waiting for Azure Monitor workspace propagation when needed)...' -InformationAction Continue
    Initialize-CheckoutLatencyAlert $state
    if ($enableArc) {
        Write-Information 'Waiting for Arc onboarding and configuring Arc-managed monitoring...' -InformationAction Continue
        Initialize-CheckoutArc $state
    }
    Write-Information 'Publishing the checkout front end...' -InformationAction Continue
    Publish-Frontend $state
    $state.phase = 'ready-pending-telemetry'
    $state.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    Save-RetailState $state $statePath
    [pscustomobject]@{ environment = $EnvironmentName; resourceGroup = $groupName; checkoutUrl = $outputs.webAppUrl
        sreAgent = $outputs.agentName; alertsOnly = $alertsOnlyMode; workbookId = $outputs.workbookId
        next = 'Configure the SRE connector, then run ConfigureSre and VerifySre. The latency alert remains disabled.' }
}

function Invoke-PrepareArc {
    $state = Get-CheckoutState
    if (-not $state.enableArc) { throw 'This deployment has no Arc host.' }
    if ($state.activeFault) { throw 'Cannot change preparation during an active fault.' }
    if ($state.pendingArcCommand) { throw 'An Arc command is unsettled. Use ObserveArc; do not submit another.' }
    if (-not $state['arcProbeVerified']) { throw 'Pass ProbeArc before installing the service controller.' }
    if ($PSCmdlet.ShouldProcess($state.outputs.arcMachineId, 'Ensure the guarded service controller is prepared')) {
        $alreadyPrepared = $state['controllerInstalled'] -eq $true
        if (-not $state['arcMonitoringConfigured']) { Initialize-CheckoutArc $state }
        $result = Install-CheckoutServiceController $state
        if ($state.pendingArcCommand) { return $result }
        New-CheckoutArcPreparationResult -State $state -Action PrepareArc -AlreadyPrepared:$alreadyPrepared
    }
}

function Invoke-Ready {
    $state = Get-CheckoutState
    $alertsOnlyMode = $state['alertsOnly'] -eq $true
    $blockers = [Collections.Generic.List[string]]::new()
    if ($null -ne $state['pendingFrontend'] -and
        ($state['pendingFrontend'] -isnot [bool] -or $state['pendingFrontend'])) {
        $blockers.Add('Frontend publication is unsettled; run ObserveFrontend and retain the original journal and ZIP. Do not replay the upload.')
    }

    $health = $null
    try {
        $health = Invoke-WebRequest -Uri "$($state.outputs.webAppUrl)/health" -TimeoutSec 30 -SkipHttpErrorCheck
    } catch [System.Net.Http.HttpRequestException] {
        if ($null -ne $_.Exception.StatusCode) { throw }
        $blockers.Add("Cannot reach checkout front end health endpoint from this machine: $($_.Exception.Message) Check DNS, network and TLS, then rerun Ready. No new fault was injected.")
    } catch [System.Threading.Tasks.TaskCanceledException] {
        $blockers.Add('Checkout front end health request timed out. Check connectivity, then rerun Ready. No new fault was injected.')
    }
    $routes = if ($health -and $health.StatusCode -eq 200) { ($health.Content | ConvertFrom-Json).routes } else { $null }
    if ($health -and -not $routes) { $blockers.Add("Checkout front end health returned HTTP $($health.StatusCode).") }
    elseif ($routes -and ($routes.BE -cne 'primary' -or $routes.NL -cne 'primary')) {
        $blockers.Add("The running app reports BE=$($routes.BE), NL=$($routes.NL). Restore primary through a human-reviewed fix PR to price-routes.json and its route deploy.")
    }
    $settings = Get-CheckoutRouteSettings $state
    if ($settings['PRICE_ROUTE_BE'] -cne 'primary' -or $settings['PRICE_ROUTE_NL'] -cne 'primary') {
        $blockers.Add('ARM app settings are not both primary; merge the reviewed route fix and let the route deploy finish.')
    }
    $service = $null
    if ($state.schemaVersion -eq 2 -and $state.enableArc) {
        $machine = Get-CheckoutArcMachine $state
        if (-not $machine -or $machine.properties['status'] -cne 'Connected') { $blockers.Add('Arc host is not Connected.') }
        $extensions = @(Invoke-Az @('vm', 'extension', 'list', '--resource-group', $groupName, '--vm-name', $state.outputs.vmName))
        if ($extensions.Count) { $blockers.Add('Native Azure VM extensions are present on the Arc evaluation host.') }
        if ($state.pendingArcCommand) { $blockers.Add('An Arc command is unsettled; use ObserveArc.') }
    }
    # Any legacy-route or failed sample in the window blocks readiness, so a pass is fresh recovery evidence.
    $latency = Get-CheckoutLatency $state
    foreach ($country in @('BE', 'NL')) {
        $row = $latency[$country]
        if (-not $row -or $row.n -lt 5) {
            $count = if ($row) { $row.n } else { 0 }
            $blockers.Add("Only $count fresh $country checkout samples (need 5 in 5 minutes). Wait for traffic and ingestion, then rerun Ready.")
        }
        else {
            if ($row.p95 -ge 500) { $blockers.Add("$country checkout p95 is $($row.p95) ms; baseline should be below 500 ms.") }
            if ($row.failures -gt 0 -or $row.primaryCount -ne $row.n) { $blockers.Add("$country still has failed or non-primary checkouts in the observation window.") }
            if ([DateTimeOffset]$row.newest -lt [DateTimeOffset]::UtcNow.AddMinutes(-3)) { $blockers.Add("$country checkout evidence is stale.") }
        }
    }
    $alert = Invoke-Az @('resource', 'show', '--ids', $state.outputs.alertRuleId)
    if (-not $alert.properties.enabled) { $blockers.Add('Latency alert rule is disabled.') }
    try { $null = Assert-CheckoutSreReady -State $state } catch { $blockers.Add($_.Exception.Message) }
    $others = @(Invoke-Az @('resource', 'list', '--resource-type', 'Microsoft.App/agents', '--query', '[].id') |
        Where-Object { $_ -ine $state.outputs.agentId })
    $running = @(foreach ($id in $others) {
            $other = Invoke-Az @('resource', 'show', '--ids', $id, '--api-version', '2026-01-01')
            if ($alertsOnlyMode) {
                if ($other.properties.runningState -cne 'Stopped') { $id }
            } elseif ($other.properties.runningState -ceq 'Running') { $other.name }
        })
    if ($running.Count) {
        if ($alertsOnlyMode) { $blockers.Add('Other SRE Agents are active or not confirmed stopped. Cannot guarantee alerts-only intake; stop or isolate them before this demo.') }
        else { Write-Warning "Other SRE Agents are running: $($running -join ', '). Overlapping subscription intake is possible; verify their response filters." }
    }
    [pscustomobject]@{
        ready = ($blockers.Count -eq 0); blockers = @($blockers); checkoutUrl = $state.outputs.webAppUrl
        routes = $routes
        latency = (@('BE', 'NL') | ForEach-Object { if ($latency[$_]) { "$_ p95 $($latency[$_].p95) ms (n=$($latency[$_].n))" } else { "$_ no data" } }) -join '; '
        sreAgent = $state.outputs.agentName; otherRunningAgents = $running
        alertsOnly = $alertsOnlyMode; workbookId = $state.outputs['workbookId']
        service = $service
    }
}

function Invoke-PublishFrontend {
    $state = Get-CheckoutState
    Assert-CheckoutFrontendSettled -State $state
    if ($state.phase -cnotin @('deployed', 'ready-pending-telemetry')) { throw "Unexpected phase '$($state.phase)'; run Up first." }
    $group = Invoke-Az @('group', 'show', '--name', $groupName)
    if ($group.tags.managedBy -cne 'invoke-retailxgh-checkout' -or $group.tags.demo -cne 'retailx-github-copilot' -or
        $group.tags.ownerToken -cne $state.ownerToken) { throw 'Resource group is not owned by this lifecycle; refusing.' }
    if (-not $PSCmdlet.ShouldProcess($state.outputs.webAppName, 'Publish the checkout front end')) { return }
    Publish-Frontend $state
    $deadline = [DateTimeOffset]::UtcNow.AddMinutes(6)
    $routes = $null
    do {
        try { $routes = (Invoke-RestMethod -Uri "$($state.outputs.webAppUrl)/health" -TimeoutSec 20).routes }
        catch { Start-Sleep -Seconds 15 }
    } while (-not $routes -and [DateTimeOffset]::UtcNow -lt $deadline)
    if (-not $routes) { throw 'Front end published but /health did not answer; inspect the deployment and health without replaying the upload.' }
    $state = Get-CheckoutState
    $state.phase = 'ready-pending-telemetry'
    $state.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    Save-RetailState $state $statePath
    [pscustomobject]@{ checkoutUrl = $state.outputs.webAppUrl; routes = $routes
        next = 'Generate traffic, run Ready, then ConfigureSre, VerifySre and EnableAlert.' }
}

function Invoke-Down {
    $state = Get-CheckoutState
    if ($state['pendingSre'] -or $state['pendingArcCommand'] -or $state['pendingArcBootstrap'] -or
        $state['pendingArcMonitoring'] -or $state['pendingAlertEnable'] -or $state['pendingFrontendRecreate'] -or
        ($null -ne $state['pendingFrontend'] -and $state['pendingFrontend'] -isnot [bool])) {
        throw 'An operation has an unknown or pending outcome. Observe and reconcile it before cleanup; retain state.'
    }
    # An unconfirmed upload can only change the owned web app, which this cleanup deletes with its group.
    if ($state['pendingFrontend']) {
        Write-Warning 'Frontend publication is unsettled; deleting the owned web app retires that upload.'
    }
    if ($state['activeFault']) { throw 'A fault is active or unsettled; reconcile it before cleanup.' }
    if (-not $PSCmdlet.ShouldProcess($groupName, 'Delete the checkout demo environment')) { return }
    if ($state['ownsMonitorSettings']) { throw 'Unexpected shared Monitor settings ownership; refusing automatic cleanup.' }
    $exists = Invoke-Az @('group', 'exists', '--name', $groupName)
    if ($exists) {
        $group = Invoke-Az @('group', 'show', '--name', $groupName)
        if ($group.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $group.tags.demo -cne 'retailx-github-copilot' -or
            $group.tags.environmentId -cne $EnvironmentName -or $group.tags.ownerToken -cne $state.ownerToken) {
            throw 'Resource group is not owned by this lifecycle; refusing cleanup.'
        }
        if ($state['pendingGroupDelete']) {
            throw 'Resource-group deletion outcome remains unknown; observe its original operation and do not replay.'
        }
    }
    if ($state.schemaVersion -eq 2) { Restore-CheckoutCleanupOutputs $state }
    if ($exists -and $state['sreConfigured']) {
        Assert-CheckoutIncidentsSettled $state -Connection (Get-CheckoutSafeSreConnection $state)
    }
    Assert-CheckoutSreSubscriptionIsolation $state
    if ($state.schemaVersion -eq 2 -and $state.enableArc) { Remove-CheckoutArcRole $state }
    if ($state.outputs.ContainsKey('sreMonitoringAssignmentId') -and $state.outputs.sreMonitoringAssignmentId) {
        Remove-CheckoutSubscriptionGrant -Id $state.outputs.sreMonitoringAssignmentId `
            -PrincipalId $state.outputs.srePrincipalId -RoleId '749f88d5-cbae-40b8-bcfc-e573ddc772fa'
    }
    if ($state.outputs['observabilityReaderAssignmentId']) {
        if ($state.schemaVersion -eq 2) {
            Remove-CheckoutSubscriptionGrant -Id $state.outputs.observabilityReaderAssignmentId `
                -PrincipalId $state.outputs.observabilityPrincipalId -RoleId '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
        } else {
            $null = Invoke-TokenRequest -Resource 'https://management.azure.com/' -Method DELETE -AllowMissing `
                -Uri "https://management.azure.com$($state.outputs.observabilityReaderAssignmentId)?api-version=2022-04-01"
        }
    }
    $exists = Invoke-Az @('group', 'exists', '--name', $groupName)
    if ($exists) {
        $group = Invoke-Az @('group', 'show', '--name', $groupName)
        if ($group.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $group.tags.demo -cne 'retailx-github-copilot' -or
            $group.tags.environmentId -cne $EnvironmentName -or $group.tags.ownerToken -cne $state.ownerToken) {
            throw 'Resource group is not owned by this lifecycle; refusing to delete.'
        }
        $state.pendingGroupDelete = $true
        Save-RetailState $state $statePath
        Write-Information "Deleting $groupName (about 10-20 minutes)..." -InformationAction Continue
        $null = Invoke-Az @('group', 'delete', '--name', $groupName, '--yes', '--no-wait') -TimeoutSeconds 120
    }
    if (Invoke-Az @('group', 'exists', '--name', $groupName)) {
        throw 'Resource-group deletion is not yet verified. Run Down again to observe, not replay.'
    }
    Assert-CheckoutSreSubscriptionIsolation $state
    if ($state.schemaVersion -eq 2 -and
        @(Invoke-Az @('resource', 'list', '--tag', "ownerToken=$($state.ownerToken)")).Count) {
        throw 'Owned active Azure resources remain; retain state and inspect residuals.'
    }
    foreach ($name in @($deploymentName, "rxgh-oba-reader-$EnvironmentName",
            "rxgh-monitor-settings-$EnvironmentName")) {
        Remove-CheckoutDeploymentRecord -Name $name
    }
    Remove-Item -LiteralPath $statePath -Force
    [pscustomobject]@{ environment = $EnvironmentName; removed = $groupName; monitorSettingsRemoved = [bool]$state.ownsMonitorSettings }
}

$operationLock = $null
try {
    $null = New-Item -ItemType Directory -Path $stateDirectory -Force
    $operationLock = [IO.File]::Open((Join-Path $stateDirectory 'checkout-operation.lock'),
        [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
switch ($Action) {
    'Preflight' { Invoke-Up -ValidateOnly }
    'Up' { Invoke-Up }
    'Ready' { Invoke-Ready }
    'PublishFrontend' { Invoke-PublishFrontend }
    'RecreateFrontend' {
        $lifecycle = $PSCmdlet
        $target = $groupName
        Invoke-CheckoutFrontendRecreate -State (Get-CheckoutState) -ShouldProcess {
            param($operation) $lifecycle.ShouldProcess($target, $operation)
        }.GetNewClosure()
    }
    'PrepareArc' { Invoke-PrepareArc }
    'Down' { Invoke-Down }
    'ProbeArc' {
        $state = Get-CheckoutState
        if (-not $state.enableArc) { throw 'This deployment has no Arc host.' }
        if ($PSCmdlet.ShouldProcess($state.outputs.arcMachineId, 'Run a read-only Arc delivery probe')) {
            $result = Invoke-CheckoutArcCommand $state -Operation 'probe' -Script @'
set -eu
test -f /var/lib/retailtx-checkout/arc-bootstrap-complete
! systemctl is-active --quiet walinuxagent
systemctl is-active retailtx-price-primary
curl --fail --silent --show-error --max-time 5 http://127.0.0.1:8080/health
printf '\ncheckout-arc-probe-ok\n'
'@
            if ($state.pendingArcCommand) { $result; break }
            New-CheckoutArcPreparationResult -State $state -Action ProbeArc
        }
    }
    'ObserveArc' {
        $state = Get-CheckoutState
        if (-not $state.pendingArcCommand) {
            [pscustomobject]@{ status = 'NoPendingCommand'; nextAction = 'Ready'
                next = 'No command was submitted. Run Ready to determine any remaining preparation or recovery blockers.' }
            break
        }
        $operation = if ($state.pendingArcCommand) { $state.pendingArcCommand.action } else { '' }
        $view = Wait-CheckoutArcCommand $state
        if ($state.pendingArcCommand) { $view }
        elseif ($operation -in @('probe', 'install-controller')) {
            $step = if ($operation -ceq 'probe') { 'ProbeArc' } else { 'PrepareArc' }
            New-CheckoutArcPreparationResult -State $state -Action $step
        } else { $view }
    }
    'ConfigureSre' {
        $state = Get-CheckoutState
        if ($state['pendingAlertEnable']) { throw 'Observe the pending alert operation before changing SRE configuration.' }
        if (-not $IssueRepository -or $SreIssueTools.Count -ne 3) {
            throw 'Provide -IssueRepository and the three exact issue-only connector tool names in -SreIssueTools.'
        }
        if ($state['activeFault']) { throw 'Cannot configure SRE while a fault is active.' }
        if ($PSCmdlet.ShouldProcess($state.outputs.agentId, 'Configure issue-only SRE investigation in Review mode')) {
            Invoke-CheckoutConfigureSre -State $state -IssueRepository $IssueRepository -IssueTools $SreIssueTools
        }
    }
    'VerifySre' { $state = Get-CheckoutState; Assert-CheckoutSreReady -State $state }
    'ObserveSre' { $state = Get-CheckoutState; Complete-CheckoutSreObservation -State $state }
    'ObserveFrontend' { $state = Get-CheckoutState; Get-CheckoutFrontendObservation -State $state }
    'EnableAlert' {
        $state = Get-CheckoutState
        if ($PSCmdlet.ShouldProcess($state.outputs.alertRuleId, 'Enable the owned checkout latency alert after fresh verification')) {
            Invoke-CheckoutEnableAlert -State $state
        }
    }
    'UpdateAlert' {
        $state = Get-CheckoutState
        if ($PSCmdlet.ShouldProcess($state.outputs.alertRuleId, 'Redeploy the owned latency alert disabled from the reviewed template')) {
            Invoke-CheckoutUpdateAlert -State $state
        }
    }
    'ObserveAlert' { $state = Get-CheckoutState; Complete-CheckoutAlertObservation -State $state }
}
} finally {
    if ($operationLock) { $operationLock.Dispose() }
}
