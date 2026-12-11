#Requires -Version 7.2

function Get-CheckoutOwnedAlert {
    param([Parameter(Mandatory)][hashtable]$State)
    $base = "/subscriptions/$subscription/resourceGroups/$groupName"
    $expectedName = "alert-rxgh-checkout-latency-$($State.environmentName)"
    $expectedId = "$base/providers/Microsoft.Insights/scheduledQueryRules/$expectedName"
    $workspaceId = "$base/providers/Microsoft.OperationalInsights/workspaces/log-retailxgh-checkout-$($State.environmentName)"
    $actionGroupId = "$base/providers/Microsoft.Insights/actionGroups/ag-retailxgh-checkout-$($State.environmentName)"
    if ($State.outputs.alertRuleId -ine $expectedId -or $State.outputs.alertRuleName -cne $expectedName -or
        $State.outputs.workspaceId -ine $workspaceId -or $State.outputs.actionGroupId -ine $actionGroupId) {
        throw 'Alert generation or routing bindings are invalid.'
    }
    $response = Invoke-TokenRequest -Resource 'https://management.azure.com/' -RawResponse `
        -Uri "https://management.azure.com${expectedId}?api-version=2023-03-15-preview"
    $alert = $response.Content | ConvertFrom-Json -AsHashtable
    $headerTag = @($response.Headers['ETag']) -join ''
    $bodyTag = [string]$alert['etag']
    if ($bodyTag -and $headerTag -and $bodyTag -cne $headerTag) { throw 'Alert ETag response is inconsistent.' }
    $etag = if ($headerTag) { $headerTag } else { $bodyTag }
    if ([string]::IsNullOrWhiteSpace($etag) -or $etag -ceq '*' -or $etag -match '[\r\n]') {
        throw 'Alert has no usable ETag; conditional enablement is unavailable.'
    }
    $query = 'AppRequests | where TimeGenerated > ago(5m) and Name == "POST /checkout" and Success == true | extend country = tostring(Properties["retail.country"]) | where country in ("BE", "NL") | summarize p95 = percentile(DurationMs, 95), n = count() by country | where n >= 5 and p95 > 1000'
    $properties = $alert['properties']
    if ($alert['id'] -ine $expectedId -or $alert['name'] -cne $expectedName -or
        $alert.tags.ownerToken -cne $State.ownerToken -or $alert.tags.demo -cne 'retailx-github-copilot' -or
        $alert.tags.managedBy -cne 'invoke-retailxgh-checkout' -or $alert.tags.environmentId -cne $State.environmentName -or
        $properties['enabled'] -isnot [bool] -or $properties.severity -ne 2 -or
        $properties.evaluationFrequency -cne 'PT1M' -or $properties.windowSize -cne 'PT5M' -or
        $properties.autoMitigate -ne $true -or
        $properties['muteActionsDuration'] -or $properties['overrideQueryTimeRange'] -or
        ($properties['provisioningState'] -and $properties.provisioningState -cne 'Succeeded') -or
        ($properties.actions['customProperties'] -and $properties.actions.customProperties.Count) -or
        ($properties.actions['actionProperties'] -and $properties.actions.actionProperties.Count) -or
        @($properties.scopes).Count -ne 1 -or $properties.scopes[0] -ine $workspaceId -or
        @($properties.actions.actionGroups).Count -ne 1 -or $properties.actions.actionGroups[0] -ine $actionGroupId -or
        @($properties.criteria.allOf).Count -ne 1) {
        throw 'Owned alert definition, ownership, or routing drifted.'
    }
    $condition = $properties.criteria.allOf[0]
    if ($condition.query.Trim() -cne $query -or $condition.timeAggregation -cne 'Count' -or
        $condition.operator -cne 'GreaterThan' -or $condition.threshold -ne 0 -or
        $condition.failingPeriods.numberOfEvaluationPeriods -ne 1 -or
        $condition.failingPeriods.minFailingPeriodsToAlert -ne 1 -or @($condition.dimensions).Count -ne 1 -or
        $condition.dimensions[0].name -cne 'country' -or $condition.dimensions[0].operator -cne 'Include' -or
        @($condition.dimensions[0].values).Count -ne 1 -or $condition.dimensions[0].values[0] -cne '*') {
        throw 'Latency alert query or evaluation settings drifted.'
    }
    return @{ alert = $alert; etag = $etag; id = $expectedId }
}

function Assert-CheckoutAlertDependency {
    param([Parameter(Mandatory)][hashtable]$State)
    $base = "/subscriptions/$subscription/resourceGroups/$groupName"
    $appInsightsId = "$base/providers/Microsoft.Insights/components/appi-retailxgh-checkout-$($State.environmentName)"
    if ($State.outputs.appInsightsId -ine $appInsightsId -or
        $State.outputs.webAppName -cnotmatch "^app-rxgh-checkout-$([regex]::Escape($State.environmentName))-[a-z0-9]{6}$") {
        throw 'Checkout telemetry or web app binding is invalid.'
    }
    $resources = @(
        @{ id = $appInsightsId; api = '2020-02-02' },
        @{ id = "$base/providers/Microsoft.Web/sites/$($State.outputs.webAppName)"; api = '2024-04-01' },
        @{ id = $State.outputs.actionGroupId; api = '2023-01-01' }
    )
    $items = @()
    foreach ($item in $resources) {
        $resource = Invoke-TokenRequest -Resource 'https://management.azure.com/' `
            -Uri "https://management.azure.com$($item.id)?api-version=$($item.api)"
        if ($resource.id -ine $item.id -or $resource.tags.ownerToken -cne $State.ownerToken -or
            $resource.tags.demo -cne 'retailx-github-copilot' -or
            $resource.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $resource.tags.environmentId -cne $State.environmentName) {
            throw 'Checkout alert dependency ownership drifted.'
        }
        $items += $resource
    }
    if ($items[0].properties.WorkspaceResourceId -ine $State.outputs.workspaceId) {
        throw 'Application Insights is not connected to the owned workspace.'
    }
    $action = $items[2].properties
    if ($action.enabled -ne $true -or @($action.emailReceivers).Count -ne 1 -or
        $action.emailReceivers[0].name -cne 'presenter' -or
        $action.emailReceivers[0].useCommonAlertSchema -ne $true -or
        [string]::IsNullOrWhiteSpace([string]$action.emailReceivers[0].emailAddress)) {
        throw 'The owned presenter action group is not correctly configured.'
    }
    foreach ($key in $action.Keys) {
        if ($key -match 'Receivers$' -and $key -cne 'emailReceivers' -and @($action[$key]).Where({ $null -ne $_ }).Count) {
            throw 'Unexpected action group receivers may route alerts outside the presenter channel.'
        }
    }
    $settings = Get-CheckoutRouteSettings $State
    if ($settings['PRICE_ROUTE_BE'] -cne 'primary' -or $settings['PRICE_ROUTE_NL'] -cne 'primary') {
        throw 'Both live checkout route settings must be primary.'
    }
}

function Get-CheckoutAlertSample {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][DateTimeOffset]$After)
    $resource = $State.outputs.appInsightsId
    $timestamp = $After.UtcDateTime.ToString('o')
    $query = "AppRequests | where TimeGenerated > datetime($timestamp) and TimeGenerated > ago(5m) " +
        "| where _ResourceId =~ '$resource' and Name == 'POST /checkout' " +
        "| extend country = tostring(Properties['retail.country']), route = tostring(Properties['retail.price_route']) " +
        "| where country in ('BE', 'NL') " +
        "| summarize p95 = percentile(DurationMs, 95), n = count(), successes = countif(Success == true), " +
        "primaryCount = countif(route == 'primary'), newest = max(TimeGenerated) by country"
    $result = Invoke-TokenRequest -Resource 'https://api.loganalytics.io' -Method POST `
        -Uri "https://api.loganalytics.io/v1/workspaces/$($State.outputs.workspaceCustomerId)/query" -Body @{ query = $query }
    if ($result['error'] -or @($result.tables).Count -ne 1) { throw 'Telemetry query response is incomplete.' }
    $table = $result.tables[0]
    $names = @($table.columns | ForEach-Object { $_.name })
    foreach ($name in @('country', 'p95', 'n', 'successes', 'primaryCount', 'newest')) {
        if (@($names | Where-Object { $_ -ceq $name }).Count -ne 1) { throw 'Telemetry columns are incomplete or ambiguous.' }
    }
    $rows = @{}
    foreach ($row in $table.rows) {
        if ($row.Count -ne $names.Count) { throw 'Telemetry row is incomplete.' }
        $record = @{}
        for ($index = 0; $index -lt $names.Count; $index++) { $record[$names[$index]] = $row[$index] }
        if ($record.country -cnotin @('BE', 'NL') -or $rows.ContainsKey($record.country)) {
            throw 'Telemetry country is unexpected or duplicated.'
        }
        $rows[$record.country] = $record
    }
    return $rows
}

function Wait-CheckoutAlertSample {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][DateTimeOffset]$After, [switch]$Immediate)
    $limit = if ($Immediate) { 1 } else { 17 }
    for ($attempt = 1; $attempt -le $limit; $attempt++) {
        $rows = Get-CheckoutAlertSample -State $State -After $After
        $complete = $true
        foreach ($country in @('BE', 'NL')) {
            $row = $rows[$country]
            if (-not $row) { $complete = $false; continue }
            $count = 0
            $successes = 0
            $primary = 0
            $p95 = 0.0
            $newest = [DateTimeOffset]::MinValue
            if (-not [int]::TryParse([string]$row.n, [ref]$count) -or
                -not [int]::TryParse([string]$row.successes, [ref]$successes) -or
                -not [int]::TryParse([string]$row.primaryCount, [ref]$primary) -or
                -not [double]::TryParse([string]$row.p95, [Globalization.NumberStyles]::Float,
                    [Globalization.CultureInfo]::InvariantCulture, [ref]$p95) -or
                -not [DateTimeOffset]::TryParse([string]$row.newest, [ref]$newest) -or
                $count -le 0 -or $successes -ne $count -or $primary -ne $count -or
                [double]::IsNaN($p95) -or [double]::IsInfinity($p95) -or $p95 -lt 0 -or $p95 -ge 500 -or
                $newest -le $After -or $newest -lt [DateTimeOffset]::UtcNow.AddMinutes(-3) -or
                $newest -gt [DateTimeOffset]::UtcNow.AddSeconds(30)) {
                throw "$country same-run checkout telemetry is unhealthy or invalid."
            }
            if ($count -lt 5) { $complete = $false }
        }
        if ($complete) { return }
        if ($attempt -lt $limit) { Start-Sleep -Seconds 15 }
    }
    throw 'Insufficient fresh same-run BE/NL telemetry; no alert write was submitted.'
}

function Complete-CheckoutAlertObservation {
    param([Parameter(Mandatory)][hashtable]$State)
    $pending = $State['pendingAlertEnable']
    if (-not $pending) { return [pscustomobject]@{ status = 'NoPendingAlertOperation' } }
    if ($pending -isnot [System.Collections.IDictionary] -or $pending.kind -cne 'enable' -or
        $pending.alertId -ine $State.outputs.alertRuleId -or $pending.ownerToken -cne $State.ownerToken -or
        [string]::IsNullOrWhiteSpace([string]$pending.etag)) {
        throw 'Invalid alert operation journal; retain state.'
    }
    $current = Get-CheckoutOwnedAlert -State $State
    if ($current.alert.properties.enabled -ne $true) {
        throw 'Alert enablement is not observed. Preserve the journal and inspect the original operation; do not replay.'
    }
    if ($current.etag -ceq $pending.etag) {
        throw 'Alert ETag did not change; enablement cannot be attributed to the observed generation.'
    }
    $State.pendingAlertEnable = $null
    $State.alertEnableObservedUtc = [DateTimeOffset]::UtcNow.ToString('o')
    Save-RetailState $State $statePath
    return [pscustomobject]@{ status = 'EnabledObserved'; alertRuleId = $current.id
        routing = 'SRE configuration verified before submission; actual alert delivery requires live rehearsal.' }
}

function Invoke-CheckoutEnableAlert {
    param([Parameter(Mandatory)][hashtable]$State, [guid]$FenceAttemptId = [guid]::Empty)
    $started = [DateTimeOffset]::UtcNow
    if ($State['pendingAlertEnable']) { throw 'ObserveAlert must settle the prior alert write; do not replay.' }
    if ($null -ne $State['pendingFrontend'] -and
        ($State['pendingFrontend'] -isnot [bool] -or $State['pendingFrontend'])) {
        throw 'Cannot enable the alert while pendingFrontend is unsettled or unrecognized.'
    }

    foreach ($key in @('pendingSre', 'pendingArcCommand', 'pendingArcBootstrap', 'pendingArcMonitoring',
            'pendingFrontend', 'pendingGroupDelete', 'pendingCleanup', 'activeFault')) {
        if ($State[$key]) { throw "Cannot enable the alert while $key is unsettled." }
    }
    if ($State.phase -cne 'ready-pending-telemetry') { throw 'Checkout provisioning is not complete.' }
    $null = Assert-CheckoutSreReady -State $State
    Assert-CheckoutAlertDependency -State $State
    Wait-CheckoutAlertSample -State $State -After $started
    # Re-read the live profile and dependencies after telemetry ingestion, before the conditional write.
    $null = Assert-CheckoutSreReady -State $State
    Assert-CheckoutAlertDependency -State $State
    Wait-CheckoutAlertSample -State $State -After $started -Immediate
    $current = Get-CheckoutOwnedAlert -State $State
    if ($current.alert.properties.enabled -ne $false) {
        throw 'Alert is already enabled without a pending owned operation; refusing adoption.'
    }
    $State.pendingAlertEnable = @{ kind = 'enable'; alertId = $current.id; ownerToken = $State.ownerToken
        etag = $current.etag; startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o') }
    Save-RetailState $State $statePath
    $write = @{
        Resource = 'https://management.azure.com/'; Method = 'PATCH'; IfMatch = $current.etag
        Uri = "https://management.azure.com$($current.id)?api-version=2023-03-15-preview"
        Body = @{ properties = @{ enabled = $true } }
    }
    if ($FenceAttemptId -ne [guid]::Empty) {
        $write.RawResponse = $true
        $write.ClientRequestId = $FenceAttemptId
    }
    $response = Invoke-TokenRequest @write
    $receipt = $null
    if ($FenceAttemptId -ne [guid]::Empty) {
        $providerId = [guid]::Empty
        $echo = [string]$response.Headers['x-ms-client-request-id']
        $responseBody = $response.Content | ConvertFrom-Json -AsHashtable
        if ($response.StatusCode -ne 200 -or
            -not [guid]::TryParse([string]$response.Headers['x-ms-request-id'], [ref]$providerId) -or
            $providerId -eq [guid]::Empty -or ($echo -and $echo -ine $FenceAttemptId.ToString()) -or
            $responseBody.id -ine $current.id -or $responseBody.properties.enabled -ne $true) {
            throw 'Alert response lacks terminal same-attempt evidence; retain the alert and fence journals.'
        }
        $receipt = @{
            terminal = $true; attemptId = $FenceAttemptId.ToString()
            clientRequestId = $FenceAttemptId.ToString(); providerRequestId = $providerId.ToString()
            resourceId = $current.id
        }
    }
    $observed = Complete-CheckoutAlertObservation -State $State
    if ($receipt) { $observed | Add-Member -NotePropertyName fenceReceipt -NotePropertyValue $receipt }
    return $observed
}

function Invoke-CheckoutAlertAdmission {
    param([Parameter(Mandatory)][hashtable]$State)
    foreach ($key in @('pendingFrontend', 'pendingFence', 'pendingSre', 'pendingArcCommand',
            'pendingArcBootstrap', 'pendingArcMonitoring', 'pendingAlertEnable', 'pendingGroupDelete',
            'pendingCleanup', 'activeFault')) {
        $pending = $State[$key]
        if ($null -ne $pending -and ($pending -isnot [bool] -or $pending -ne $false)) {
            throw "Cannot admit alert enablement while $key is unsettled or unrecognized."
        }
    }
    if ($State['phase'] -cne 'ready-pending-telemetry' -or
        $State['fenceBinding'] -isnot [System.Collections.IDictionary]) {
        throw 'Alert admission requires a completed checkout and an owned fence binding.'
    }
    $binding = @{}
    foreach ($key in $State.fenceBinding.Keys) { $binding[$key] = $State.fenceBinding[$key] }
    if ($binding['storageCreatedAtUtc'] -is [datetime]) {
        if ($binding.storageCreatedAtUtc.Kind -ne [DateTimeKind]::Utc) {
            throw 'Fence storage creation time must be UTC.'
        }
        $binding.storageCreatedAtUtc = $binding.storageCreatedAtUtc.ToString('o')
    }
    $appId = "$($State.outputs.resourceGroupId)/providers/Microsoft.Web/sites/$($State.outputs.webAppName)"
    if ($binding['subscriptionId'] -ine $State.subscriptionId -or
        $binding['environmentName'] -cne $State.environmentName -or
        $binding['ownerToken'] -ine $State.ownerToken -or $binding['appId'] -ine $appId) {
        throw 'Fence binding does not match the owned checkout journal.'
    }
    Assert-CheckoutFenceBinding -Binding $binding
    $expected = Get-CheckoutFenceSnapshot -Binding $binding
    $attempt = [guid]::NewGuid()
    $State.pendingFence = @{ id = $attempt.ToString(); operation = 'EnableAlert'
        startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o') }
    Save-RetailState $State $statePath
    $handle = Start-CheckoutFenceAttempt -Binding $binding -Operation EnableAlert -SourceRevision lifecycle `
        -ExpectedRoutes $expected -DesiredRoutes $expected -AttemptId $attempt
    $observed = Invoke-CheckoutEnableAlert -State $State -FenceAttemptId $attempt
    if ($observed.status -cne 'EnabledObserved' -or -not $observed.fenceReceipt) {
        throw 'Alert enablement has no verified same-attempt receipt; retain the fence.'
    }
    $receipt = $observed.fenceReceipt
    $verify = { param($id) return $receipt }.GetNewClosure()
    $null = Complete-CheckoutFenceAttempt -Handle $handle -VerifyTerminal $verify
    $State.pendingFence = $null
    Save-RetailState $State $statePath
    return [pscustomobject]@{ status = $observed.status; alertRuleId = $observed.alertRuleId
        routing = $observed.routing; fence = 'Same-attempt terminal evidence verified.' }
}
