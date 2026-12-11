#Requires -Version 7.2
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
. (Join-Path $repository 'scripts\checkout\Checkout.Deployment.ps1')
$groupName = 'rg-retailxgh-checkout-demo01-swedencentral'
$Location = 'swedencentral'
$statePath = 'mock-state-only'
$EnvironmentName = 'demo01'
$deploymentName = 'retailxgh-checkout-demo01'
$state = @{
    ownerToken = 'synthetic-owner'
    outputs = @{
        alertRuleName = 'alert-checkout-latency-demo01'
        workspaceId = '/synthetic/workspace'
        actionGroupId = '/synthetic/actiongroup'
    }
}
$script:checks = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}
function Reset-Test {
    $script:attempts = 0
    $script:inspections = 0
    $script:sleeps = 0
    $script:failures = 0
    $script:timeout = $false
    $script:inspectionFailure = $false
    $script:owner = $state.ownerToken
    $script:parentState = 'Failed'
    $script:missingReceipt = $false
    $script:receipts = @()
    $script:operations = @(@{
        properties = @{
            provisioningState = 'Failed'
            targetResource = @{
                resourceType = 'Microsoft.Insights/scheduledQueryRules'
                resourceName = $state.outputs.alertRuleName
            }
            statusMessage = @{ error = @{
                code = 'BadRequest'
                message = 'The workspace could not be found Activity ID: 11111111-1111-1111-1111-111111111111.'
            } }
        }
    })
}
function Invoke-Az {
    param([string[]]$Arguments, [int]$TimeoutSeconds)
    switch ($Arguments[0..2] -join ' ') {
        'group show --name' {
            return @{ tags = @{ ownerToken = $script:owner; managedBy = 'invoke-retailxgh-checkout'; demo = 'retailx-github-copilot' } }
        }
        'deployment group create' {
            $name = $Arguments[[array]::IndexOf($Arguments, '--name') + 1]
            Assert-Test ($name -cmatch '^checkout-latency-alert-[0-9a-f]{32}$' -and
                $name -ceq $script:savedReceipt -and $name -notin $script:receipts) `
                'Every attempt must persist a unique receipt before submission.'
            $script:receipts += $name
            Assert-Test ($TimeoutSeconds -eq 120 -and
                (Join-Path $repository 'infra\checkout\latency-alert.bicep') -in $Arguments -and
                "workspaceId=$($state.outputs.workspaceId)" -in $Arguments -and
                "actionGroupId=$($state.outputs.actionGroupId)" -in $Arguments) `
                'Only the owned alert template may be retried with a bounded timeout.'
            $script:attempts++
            if ($script:timeout) { throw [TimeoutException]::new('Azure outcome unknown.') }
            if ($script:attempts -le $script:failures) { throw 'CLI payload withheld: synthetic secret must stay hidden.' }
            return @{ properties = @{ provisioningState = 'Succeeded' } }
        }
        'deployment group show' {
            Assert-Test ($TimeoutSeconds -eq 30 -and $script:savedReceipt -in $Arguments) `
                'Parent status must be bounded and belong to this attempt, never an older failed receipt.'
            if ($script:missingReceipt) { throw 'Current deployment receipt not found.' }
            return @{ properties = @{ provisioningState = $script:parentState } }
        }
        'deployment operation group' {
            Assert-Test ($TimeoutSeconds -eq 30 -and $script:savedReceipt -in $Arguments) `
                'Failure inspection must be bounded and scoped to the alert deployment.'
            $script:inspections++
            if ($script:inspectionFailure) { throw 'Cannot read deployment operations.' }
            return $script:operations
        }
        default { throw "Unexpected Azure command: $($Arguments[0..2] -join ' ')" }
    }
}
function Save-RetailState {
    param($State, $Path)
    Assert-Test ($Path -ceq $statePath) 'Deployment admission must retain the owned manifest.'
    $script:savedReceipt = $State.latencyAlertDeploymentName
}
function Start-Sleep {
    param([int]$Seconds)
    Assert-Test ($Seconds -eq 15) 'Propagation retries must have a bounded interval.'
    $script:sleeps++
}
function Assert-Failure {
    param([string]$Message)
    $failure = $null
    try { Initialize-CheckoutLatencyAlert $state } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and $failure.Exception.Message.Contains($Message)) `
        "Expected failure containing '$Message'; got '$failure'."
    Assert-Test (-not $failure.Exception.Message.Contains('synthetic secret')) 'Top-level errors must not expose CLI payloads.'
}

Reset-Test
Initialize-CheckoutLatencyAlert $state
Assert-Test ($script:attempts -eq 1 -and $script:inspections -eq 0 -and $script:sleeps -eq 0) 'Immediate success must not wait.'

Reset-Test
$script:failures = 2
Initialize-CheckoutLatencyAlert $state
Assert-Test ($script:attempts -eq 3 -and $script:sleeps -eq 2) 'Propagation must recover within the same invocation.'

Reset-Test
$script:failures = 1
$script:operations[0].properties.statusMessage = $script:operations[0].properties.statusMessage | ConvertTo-Json -Depth 5 -Compress
Initialize-CheckoutLatencyAlert $state
Assert-Test ($script:attempts -eq 2) 'Azure operation statusMessage may be a JSON string.'

foreach ($kind in @('permission', 'query', 'wrong-resource', 'wrong-type', 'multiple', 'empty', 'missing-error', 'nested-error', 'running', 'mixed-running')) {
    Reset-Test
    $script:failures = 6
    switch ($kind) {
        'permission' { $script:operations[0].properties.statusMessage.error.code = 'AuthorizationFailed' }
        'query' { $script:operations[0].properties.statusMessage.error.message = 'Invalid query.' }
        'wrong-resource' { $script:operations[0].properties.targetResource.resourceName = 'another-alert' }
        'wrong-type' { $script:operations[0].properties.targetResource.resourceType = 'Microsoft.Compute/virtualMachines' }
        'multiple' { $script:operations += $script:operations[0] }
        'empty' { $script:operations = @() }
        'missing-error' { $script:operations[0].properties.statusMessage = $null }
        'nested-error' { $script:operations[0].properties.statusMessage.error.details = @(@{ code = 'InvalidQuery' }) }
        'running' { $script:operations[0].properties.provisioningState = 'Running' }
        'mixed-running' { $script:operations += @{ properties = @{ provisioningState = 'Running' } } }
    }
    Assert-Failure 'not a confirmed workspace propagation error'
    Assert-Test ($script:attempts -eq 1 -and $script:sleeps -eq 0) "$kind must not be retried."
}

Reset-Test
$script:failures = 6
Assert-Failure 'remained unavailable after six attempts'
Assert-Test ($script:attempts -eq 6 -and $script:sleeps -eq 5) 'Persistent propagation failures must exhaust the fixed budget.'

Reset-Test
$script:timeout = $true
Assert-Failure 'Azure outcome unknown'
Assert-Test ($script:attempts -eq 1 -and $script:inspections -eq 0 -and $script:sleeps -eq 0) `
    'Unknown Azure outcomes must never be replayed.'

foreach ($expectedParentState in @('Running', 'Accepted', 'Succeeded', 'Canceled')) {
    Reset-Test
    $script:failures = 1
    $script:parentState = $expectedParentState
    Assert-Failure 'outcome is not confirmed Failed'
    Assert-Test ($script:attempts -eq 1 -and $script:inspections -eq 0 -and $script:sleeps -eq 0) `
        'A matching failed child must not override an active or otherwise unconfirmed parent.'
}

Reset-Test
$script:failures = 1
$script:missingReceipt = $true
Assert-Failure 'Current deployment receipt not found'
Assert-Test ($script:attempts -eq 1 -and $script:inspections -eq 0 -and $script:sleeps -eq 0) `
    'Failure before admission must not reuse an earlier matching failed deployment.'

Reset-Test
$script:failures = 1
$script:inspectionFailure = $true
Assert-Failure 'Cannot read deployment operations'
Assert-Test ($script:attempts -eq 1 -and $script:sleeps -eq 0) 'Unavailable diagnostics must fail closed.'

Reset-Test
$script:owner = 'another-owner'
Assert-Failure 'ownership mismatch'
Assert-Test ($script:attempts -eq 0) 'Foreign ownership must fail before any deployment.'

$previous = @{ environmentName = 'demo01'; resourceGroupName = 'rg-retailxgh-checkout-demo01-italynorth' }
Assert-Test ((Resolve-CheckoutLocation -Previous $previous) -ceq 'italynorth') `
    'Legacy manifests must resolve their saved region without another location flag.'
Assert-Test ((Resolve-CheckoutLocation -Requested 'spaincentral') -ceq 'spaincentral') `
    'Fresh deployments must accept an explicitly selected region.'
$failure = $null
try { $null = Resolve-CheckoutLocation -Previous $previous -Requested 'swedencentral' } catch { $failure = $_ }
Assert-Test ($failure -and $failure.Exception.Message.Contains('before changing regions')) `
    'An explicit region conflict must fail before touching another resource group.'
$previous.location = 'francecentral'
$failure = $null
try { $null = Resolve-CheckoutLocation -Previous $previous } catch { $failure = $_ }
Assert-Test ($failure -and $failure.Exception.Message.Contains('inconsistent')) 'Conflicting saved regions must fail closed.'

function Invoke-Az { @(@{ name = 'rxgh-oba-reader-demo01' }) }
$failure = $null
try { Assert-CheckoutFreshDeploymentHistory } catch { $failure = $_ }
Assert-Test ($failure -and $failure.Exception.Message.Contains('without a matching ownership manifest')) `
    'Stale receipt collisions must be detected before provisioning, not first discovered during teardown.'

. (Join-Path $repository 'scripts\checkout\Checkout.Alert.ps1')
$subscription = '11111111-1111-1111-1111-111111111111'
$base = "/subscriptions/$subscription/resourceGroups/$groupName"
$state = @{
    environmentName = $EnvironmentName; ownerToken = 'synthetic-owner'; phase = 'ready-pending-telemetry'
    outputs = @{
        alertRuleName = 'alert-rxgh-checkout-latency-demo01'
        alertRuleId = "$base/providers/Microsoft.Insights/scheduledQueryRules/alert-rxgh-checkout-latency-demo01"
        workspaceId = "$base/providers/Microsoft.OperationalInsights/workspaces/log-retailxgh-checkout-demo01"
        actionGroupId = "$base/providers/Microsoft.Insights/actionGroups/ag-retailxgh-checkout-demo01"
        appInsightsId = "$base/providers/Microsoft.Insights/components/appi-retailxgh-checkout-demo01"
        workspaceCustomerId = '22222222-2222-2222-2222-222222222222'
        webAppName = 'app-rxgh-checkout-demo01-abc123'
    }
}
$tags = @{ ownerToken = $state.ownerToken; demo = 'retailx-github-copilot'
    managedBy = 'invoke-retailxgh-checkout'; environmentId = $EnvironmentName }
$alertQuery = 'AppRequests | where TimeGenerated > ago(5m) and Name == "POST /checkout" and Success == true | extend country = tostring(Properties["retail.country"]) | where country in ("BE", "NL") | summarize p95 = percentile(DurationMs, 95), n = count() by country | where n >= 5 and p95 > 1000'
Assert-Test ((Get-Content -Raw (Join-Path $repository 'infra\checkout\latency-alert.bicep')).Contains($alertQuery)) `
    'The admission check and deployed alert query must agree.'
function Reset-AlertTest {
    $state.Remove('pendingAlertEnable')
    $script:patches = 0
    $script:sreChecks = 0
    $script:savedPending = $false
    $script:patchTimeout = $false
    $script:invalidReceipt = $false
    $script:sreDrift = $false
    $script:sreDriftAfterSample = $false
    $script:extraReceiver = $false
    $script:foreignApp = $false
    $script:sampleMode = 'healthy'
    $script:etag = '"v1"'
    $script:alert = @{
        id = $state.outputs.alertRuleId; name = $state.outputs.alertRuleName; tags = $tags
        properties = @{
            enabled = $false; severity = 2; evaluationFrequency = 'PT1M'; windowSize = 'PT5M'; autoMitigate = $true
            scopes = @($state.outputs.workspaceId); actions = @{ actionGroups = @($state.outputs.actionGroupId) }
            criteria = @{ allOf = @(@{
                query = $alertQuery; timeAggregation = 'Count'; operator = 'GreaterThan'; threshold = 0
                failingPeriods = @{ numberOfEvaluationPeriods = 1; minFailingPeriodsToAlert = 1 }
                dimensions = @(@{ name = 'country'; operator = 'Include'; values = @('*') })
            }) }
        }
    }
}
function Assert-CheckoutSreReady {
    param($State)
    $script:sreChecks++
    if ($script:sreDrift -or ($script:sreDriftAfterSample -and $script:sreChecks -gt 1)) {
        throw 'Synthetic SRE routing drift.'
    }
    return @{ Ready = $true }
}
function Get-CheckoutRouteSettings {
    param($State)
    return @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary' }
}
function Save-RetailState {
    param($State, $Path)
    if ($State['pendingAlertEnable']) { $script:savedPending = $true }
}
function Start-Sleep { param([int]$Seconds) }
function Invoke-TokenRequest {
    param($Resource, $Uri, $Method = 'GET', $Body, [switch]$RawResponse, [string]$IfMatch,
        [guid]$ClientRequestId = [guid]::Empty)
    if ($Resource -ceq 'https://api.loganalytics.io') {
        Assert-Test ($Method -ceq 'POST' -and $Uri -like "*$($state.outputs.workspaceCustomerId)/query" -and
            $Body.query.Contains("_ResourceId =~ '$($state.outputs.appInsightsId)'") -and
            $Body.query.Contains('TimeGenerated > datetime(')) 'Telemetry must be same-run and scoped to the owned app.'
        $columns = @('country', 'p95', 'n', 'successes', 'primaryCount', 'newest') |
            ForEach-Object { @{ name = $_ } }
        $newest = if ($script:sampleMode -ceq 'stale') { [DateTimeOffset]::UtcNow.AddMinutes(-4) } else { [DateTimeOffset]::UtcNow.AddSeconds(1) }
        $count = if ($script:sampleMode -ceq 'few') { 4 } else { 5 }
        $successes = if ($script:sampleMode -ceq 'failed') { 4 } else { $count }
        $primary = if ($script:sampleMode -ceq 'wrong-route') { 4 } else { $count }
        $p95 = if ($script:sampleMode -ceq 'slow') { 501 } else { 100 }
        $result = @{ tables = @(@{ columns = @($columns); rows = @(
            , @('BE', $p95, $count, $successes, $primary, $newest.ToString('o'))
            , @('NL', 100, $count, $count, $count, $newest.ToString('o'))
        ) }) }
        if ($script:sampleMode -ceq 'partial') { $result.error = @{ code = 'PartialError' } }
        return $result
    }
    if ($Uri -like "*$($state.outputs.alertRuleId)*") {
        if ($Method -ceq 'PATCH') {
            $script:patches++
            Assert-Test ($script:savedPending -and $state.pendingAlertEnable.etag -ceq '"v1"' -and
                $IfMatch -ceq '"v1"' -and $Body.properties.enabled -eq $true -and $Body.properties.Count -eq 1) `
                'Exactly one conditional enable PATCH must follow the durable journal.'
            if ($script:patchTimeout) { throw [TimeoutException]::new('Synthetic uncertain write.') }
            $script:alert.properties.enabled = $true
            $script:etag = '"v2"'
            if ($RawResponse) {
                $echo = if ($script:invalidReceipt) { [guid]::NewGuid().ToString() } else { $ClientRequestId.ToString() }
                return @{ StatusCode = 200; Content = ($script:alert | ConvertTo-Json -Depth 20 -Compress)
                    Headers = @{ 'x-ms-client-request-id' = $echo
                        'x-ms-request-id' = '77777777-7777-4777-8777-777777777777' } }
            }
            return @{}
        }
        if (-not $RawResponse -or $Method -cne 'GET') { throw 'Unexpected alert request.' }
        return @{ Content = ($script:alert | ConvertTo-Json -Depth 20 -Compress); Headers = @{ ETag = $script:etag } }
    }
    if ($Uri -like "*$($state.outputs.appInsightsId)*") {
        $resourceTags = if ($script:foreignApp) { @{ ownerToken = 'foreign'; demo = 'retailx-github-copilot'
                managedBy = 'invoke-retailxgh-checkout'; environmentId = $EnvironmentName } } else { $tags }
        return @{ id = $state.outputs.appInsightsId; tags = $resourceTags; properties = @{ WorkspaceResourceId = $state.outputs.workspaceId } }
    }
    if ($Uri -like "*/Microsoft.Web/sites/$($state.outputs.webAppName)*") {
        return @{ id = "$base/providers/Microsoft.Web/sites/$($state.outputs.webAppName)"; tags = $tags; properties = @{} }
    }
    if ($Uri -like "*$($state.outputs.actionGroupId)*") {
        $properties = @{ enabled = $true
            emailReceivers = @(@{ name = 'presenter'; emailAddress = 'presenter@example.invalid'; useCommonAlertSchema = $true }) }
        if ($script:extraReceiver) { $properties.webhookReceivers = @(@{ name = 'other' }) }
        return @{ id = $state.outputs.actionGroupId; tags = $tags; properties = $properties }
    }
    throw "Unexpected request $Uri"
}
function Assert-AlertRejected {
    param([string]$Message)
    $failure = $null
    try { Invoke-CheckoutEnableAlert -State $state } catch { $failure = $_ }
    Assert-Test ($failure -and $failure.Exception.Message.Contains($Message)) "Expected '$Message'; got '$failure'."
}

Reset-AlertTest
$result = Invoke-CheckoutEnableAlert -State $state
Assert-Test ($result.status -ceq 'EnabledObserved' -and $script:patches -eq 1 -and $script:sreChecks -eq 2 -and
    -not $state['pendingAlertEnable']) 'Fresh verified evidence must result in one observed enablement.'

Reset-AlertTest
$attempt = [guid]'66666666-6666-4666-8666-666666666666'
$result = Invoke-CheckoutEnableAlert -State $state -FenceAttemptId $attempt
Assert-Test ($result.status -ceq 'EnabledObserved' -and $result.fenceReceipt.attemptId -ceq $attempt.ToString() -and
    $result.fenceReceipt.providerRequestId -ceq '77777777-7777-4777-8777-777777777777') `
    'A fenced alert write must retain a terminal receipt for the exact submitted attempt.'
Reset-AlertTest
$script:invalidReceipt = $true
$failure = $null
try { $null = Invoke-CheckoutEnableAlert -State $state -FenceAttemptId $attempt } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*same-attempt evidence*' -and $state.pendingAlertEnable -and
    $script:patches -eq 1) 'A mismatched provider receipt must retain the alert journal without replay.'

Reset-AlertTest
$state.pendingFrontend = @{}
Assert-AlertRejected 'pendingFrontend is unsettled or unrecognized'
Assert-Test ($script:patches -eq 0 -and $script:sreChecks -eq 0) `
    'An unfamiliar frontend journal must block alert writes before remote checks.'
$state.Remove('pendingFrontend')

foreach ($mode in @('failed', 'wrong-route', 'slow', 'stale', 'few')) {
    Reset-AlertTest
    $script:sampleMode = $mode
    $message = if ($mode -ceq 'few') { 'Insufficient fresh' } else { 'telemetry is unhealthy' }
    Assert-AlertRejected $message
    Assert-Test ($script:patches -eq 0 -and -not $state['pendingAlertEnable']) "$mode samples must not admit a write."
}
Reset-AlertTest
$script:sampleMode = 'partial'
Assert-AlertRejected 'Telemetry query response is incomplete'
Assert-Test ($script:patches -eq 0) 'Partial telemetry responses must fail closed.'
Reset-AlertTest
$script:sreDrift = $true
Assert-AlertRejected 'SRE routing drift'
Assert-Test ($script:patches -eq 0) 'SRE routing drift must block the write.'
Reset-AlertTest
$script:sreDriftAfterSample = $true
Assert-AlertRejected 'SRE routing drift'
Assert-Test ($script:patches -eq 0 -and $script:sreChecks -eq 2) 'SRE configuration must be checked again after telemetry.'
Reset-AlertTest
$script:foreignApp = $true
Assert-AlertRejected 'dependency ownership drifted'
Assert-Test ($script:patches -eq 0) 'Foreign telemetry must never admit alert enablement.'
Reset-AlertTest
$script:extraReceiver = $true
Assert-AlertRejected 'Unexpected action group receivers'
Assert-Test ($script:patches -eq 0) 'Additional alert receivers must block routing.'
Reset-AlertTest
$script:alert.properties.criteria.allOf[0].query = 'incorrect query'
Assert-AlertRejected 'query or evaluation settings drifted'
Assert-Test ($script:patches -eq 0) 'An unexpected alert query must block the write.'
Reset-AlertTest
$script:etag = ''
Assert-AlertRejected 'no usable ETag'
Assert-Test ($script:patches -eq 0) 'A missing ETag must block the write.'
Reset-AlertTest
$script:patchTimeout = $true
Assert-AlertRejected 'Synthetic uncertain write'
Assert-Test ($script:patches -eq 1 -and $state['pendingAlertEnable']) 'Uncertain writes must retain intent.'
Assert-AlertRejected 'ObserveAlert'
Assert-Test ($script:patches -eq 1) 'Enable must never replay an uncertain write.'
$failure = $null
try { Complete-CheckoutAlertObservation -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*not observed*' -and $state['pendingAlertEnable']) `
    'A disabled alert cannot settle an uncertain operation.'
$script:alert.properties.enabled = $true
$failure = $null
try { Complete-CheckoutAlertObservation -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*ETag did not change*' -and $state['pendingAlertEnable']) `
    'An unchanged generation cannot settle an uncertain operation.'
$script:etag = '"v2"'
$result = Complete-CheckoutAlertObservation -State $state
Assert-Test ($result.status -ceq 'EnabledObserved' -and $script:patches -eq 1 -and -not $state['pendingAlertEnable']) `
    'Read-only observation must settle the enabled generation without replay.'

$tokens = $null
$parseErrors = $null
$entryPoint = Join-Path $repository 'scripts\Invoke-CheckoutDemo.ps1'
$parsed = [System.Management.Automation.Language.Parser]::ParseFile($entryPoint, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors) { throw 'Cannot parse lifecycle entry point.' }
$definition = $parsed.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-SreConnection'
    }, $true)
Invoke-Expression $definition.Extent.Text
function Assert-CheckoutAgentMode { param($State) }
$identityId = "$base/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-retailxgh-checkout-demo01-sre"
$state.schemaVersion = 2
$state.outputs.resourceGroupId = $base
$state.outputs.agentId = "$base/providers/Microsoft.App/agents/sre-retailxgh-checkout-demo01"
$state.outputs.srePrincipalId = '33333333-3333-3333-3333-333333333333'
function Invoke-Az {
    param($Arguments)
    if ($Arguments -contains $state.outputs.agentId) {
        return @{ tags = $tags; properties = @{ actionConfiguration = @{ identity = $identityId }
                agentEndpoint = 'https://example.azuresre.ai/' } }
    }
    return @{ tags = $tags; properties = @{ principalId = $state.outputs.srePrincipalId } }
}
$script:legacyWrites = 0
function Save-RetailState { param($State, $Path) $script:legacyWrites++ }
$failure = $null
try { Get-SreConnection -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*ownership state is incomplete*' -and
    -not $state.outputs.ContainsKey('sreIdentityId') -and $script:legacyWrites -eq 0) `
    'SRE connection checks must not repair or persist legacy state.'
$state.outputs.sreIdentityId = $identityId
$failure = $null
try { Get-SreConnection -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*ownership state is incomplete*' -and
    -not $state.ContainsKey('createdAtUtc') -and $script:legacyWrites -eq 0) `
    'A missing generation timestamp must not be inferred or written.'

. (Join-Path $repository 'scripts\checkout\Checkout.Frontend.ps1')
$state = @{
    schemaVersion = 2; scenario = 'retailx-github-copilot'; environmentName = $EnvironmentName
    subscriptionId = $subscription; resourceGroupName = $groupName; ownerToken = 'synthetic-owner'
    phase = 'deployed'; pendingFrontend = $true
    outputs = @{ resourceGroupId = $base; webAppName = 'app-rxgh-checkout-demo01-abc123' }
}
$tags = @{ ownerToken = $state.ownerToken; demo = $state.scenario
    managedBy = 'invoke-retailxgh-checkout'; environmentId = $EnvironmentName }
$appTags = $tags.Clone()
$appTags.component = 'checkout-web'
$script:frontendCalls = @()
$script:frontendHistory = @(@{ id = 'deployment-1'; status = [long]4; active = $true })
$script:foreignFrontend = $false
$script:frontendHistoryUnavailable = $false
function Invoke-Az {
    param([string[]]$Arguments, [int]$TimeoutSeconds)
    Assert-Test ($TimeoutSeconds -eq 60) 'Frontend observation reads must be bounded.'
    $script:frontendCalls += , $Arguments
    switch ($Arguments[0..1] -join ' ') {
        'group show' { return @{ name = $groupName; tags = $tags } }
        'webapp show' {
            $liveTags = if ($script:foreignFrontend) { $tags } else { $appTags }
            return @{ id = "$base/providers/Microsoft.Web/sites/$($state.outputs.webAppName)"; tags = $liveTags }
        }
        'webapp log' {
            if ($script:frontendHistoryUnavailable) { throw 'Synthetic unavailable history.' }
            return $script:frontendHistory
        }
        default { throw 'Frontend observation attempted a write or an unexpected request.' }
    }
}
$script:legacyWrites = 0
$before = $state | ConvertTo-Json -Depth 20 -Compress
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'Blocked' -and $observation.activeSuccessfulDeployments -eq 1 -and
    -not $observation.historyResponseMalformed -and $script:frontendCalls.Count -eq 3 -and
    $script:legacyWrites -eq 0 -and ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
    'A single active successful deployment must not settle an uncorrelated upload or alter the journal.'
Assert-Test ($observation.reconciliation -like '*exact deployment to the ZIP digest*' -and
    $observation.reconciliation -like '*provider-side evidence of the deployed source*') `
    'The blocked result must state the missing attempt and source evidence.'
$script:frontendHistory += @{ id = 'deployment-2'; status = 2; active = $false }
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'Blocked' -and $observation.nonterminalDeployments -eq 1 -and
    $state.pendingFrontend -eq $true -and $state.phase -ceq 'deployed') `
    'A running competing deployment must remain blocked without advancing phase.'
$script:frontendHistory = @(@{ id = 'deployment-1'; status = '4'; active = $true })
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'Blocked' -and $observation.historyResponseMalformed) `
    'Malformed deployment metadata must not become success.'
$script:frontendHistory = @()
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'Blocked' -and $state.pendingFrontend -eq $true -and
    $state.phase -ceq 'deployed' -and $script:legacyWrites -eq 0) `
    'An empty history does not prove that the original upload did not occur.'
$script:frontendHistoryUnavailable = $true
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'Blocked' -and $observation.history -like 'Unavailable*' -and
    $observation.reconciliation -like '*ZIP digest*' -and $script:legacyWrites -eq 0) `
    'Unavailable history must retain the journal and state the reconciliation requirement.'
$script:foreignFrontend = $true
$failure = $null
try { Get-CheckoutFrontendObservation -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*resource identity*' -and $script:legacyWrites -eq 0) `
    'A mismatched App Service must fail before inspecting deployment history.'
$state.pendingFrontend = @{}
$callsBefore = $script:frontendCalls.Count
$failure = $null
try { Get-CheckoutFrontendObservation -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*Unrecognized frontend journal format*' -and
    $script:frontendCalls.Count -eq $callsBefore -and $script:legacyWrites -eq 0) `
    'An unfamiliar journal format must not be interpreted as no pending work.'
$state.pendingFrontend = $false
$callsBefore = $script:frontendCalls.Count
$observation = Get-CheckoutFrontendObservation -State $state
Assert-Test ($observation.status -ceq 'NoPendingFrontend' -and $script:frontendCalls.Count -eq $callsBefore -and
    $script:legacyWrites -eq 0) 'No pending publish requires no Azure request or state write.'

. (Join-Path $repository 'scripts\checkout\Checkout.Faults.ps1')
foreach ($name in @('Invoke-Up', 'Invoke-Down', 'Invoke-Ready')) {
    $definition = $parsed.Find({ param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
        }, $true)
    Invoke-Expression $definition.Extent.Text
}
function Get-CheckoutState { return $state }
$script:releaseRequests = 0
function Invoke-Az {
    param([string[]]$Arguments)
    $script:releaseRequests++
    throw 'Unexpected Azure request.'
}
foreach ($journal in @(
        @{ pendingFrontend = $true },
        @{ pendingFrontend = @{} },
        @{ pendingFrontend = $false; releaseProof = @{ verified = $true; head = 'stale' } },
        @{ pendingFrontend = $false; releaseProof = @{ verified = $true; head = 'current' } }
    )) {
    $state = $journal
    $before = $state | ConvertTo-Json -Depth 20 -Compress
    foreach ($action in @('Down', 'Undo')) {
        $failure = $null
        try {
            if ($action -ceq 'Down') { Invoke-Down } else { Invoke-CheckoutFault -Undo }
        } catch { $failure = $_ }
        Assert-Test ($null -ne $failure -and
            ($failure.Exception.Message -like '*outcome*' -or $failure.Exception.Message -like '*route-write safety*') -and
            $script:releaseRequests -eq 0 -and $script:legacyWrites -eq 0 -and
            ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
            "$action must block without requests or journal changes, even with cached proof."
    }
}
$failure = $null
try { Invoke-CheckoutAlertAdmission -State $state } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*owned fence binding*' -and
    $script:releaseRequests -eq 0 -and $script:legacyWrites -eq 0) `
    'Alert admission must not enable an alert while GitHub route writers cannot be fenced.'
$state = @{
    activeFault = @{ scenario = 'latency'; phase = 'verify-recovery'; changeRef = 'old-fault' }
    releaseProof = @{ verified = $true; head = 'current' }
}
$before = $state | ConvertTo-Json -Depth 20 -Compress
$failure = $null
try {
    $null = Get-CheckoutRecoveryBoundary -State $state `
        -Settings @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary'; ROUTE_CHANGE_REF = 'baseline' } `
        -Routes @{ BE = 'primary'; NL = 'primary' } -Service @{}
} catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*route-write safety*' -and $script:releaseRequests -eq 0 -and
    $script:legacyWrites -eq 0 -and ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
    'Observed primary routes and cached proof must not settle or modify a latency fault.'

function Test-Path { param([string]$LiteralPath) return $LiteralPath -ceq $statePath }
$state = @{ pendingFrontend = $true; phase = 'deployed' }
$before = $state | ConvertTo-Json -Depth 20 -Compress
$failure = $null
try { Invoke-Up } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*Do not replay Up*' -and $script:releaseRequests -eq 0 -and
    $script:legacyWrites -eq 0 -and ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
    'An existing frontend journal must block Up before any Azure request, key generation, or state write.'

function Get-CheckoutRouteSettings { return @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary' } }
function Invoke-WebRequest {
    return @{ StatusCode = 200; Content = '{"routes":{"BE":"primary","NL":"primary"}}' }
}
function Get-CheckoutLatency {
    $sample = @{ n = 5; p95 = 10; failures = 0; primaryCount = 5; newest = [DateTimeOffset]::UtcNow }
    return @{ BE = $sample; NL = $sample }
}
function Assert-CheckoutSreReady { param($State) }
function Invoke-Az {
    param([string[]]$Arguments)
    switch ($Arguments[0..1] -join ' ') {
        'resource show' { return @{ properties = @{ enabled = $true } } }
        'resource list' { return @() }
        default { throw 'Unexpected request during readiness inspection.' }
    }
}
foreach ($pending in @($true, @{}, $false)) {
    $state = @{
        schemaVersion = 2; alertsOnly = $false; enableArc = $false; activeFault = $null
        pendingFrontend = $pending; phase = 'deployed'
        outputs = @{ webAppUrl = 'https://example.invalid'; alertRuleId = '/mock/alert'
            agentId = '/mock/agent'; agentName = 'mock'; workbookId = '/mock/workbook' }
    }
    $before = $state | ConvertTo-Json -Depth 20 -Compress
    $ready = Invoke-Ready
    $expectedBlocker = if ($pending -is [bool] -and -not $pending) {
        '*route-write safety*'
    } else { '*Frontend publication is unsettled*' }
    Assert-Test (-not $ready.ready -and $ready.blockers -like $expectedBlocker -and
        $script:legacyWrites -eq 0 -and ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
        'Healthy endpoints must not turn an unresolved or unfamiliar frontend journal into readiness.'
}
$state.pendingFrontend = $false
$state.activeFault = @{ scenario = 'latency'; phase = 'verify-recovery'; changeRef = 'old-fault' }
$state.releaseProof = @{ verified = $true; head = 'current' }
$before = $state | ConvertTo-Json -Depth 20 -Compress
$ready = Invoke-Ready
Assert-Test (-not $ready.ready -and $ready.blockers -like '*route-write safety*' -and
    $script:legacyWrites -eq 0 -and ($state | ConvertTo-Json -Depth 20 -Compress) -ceq $before) `
    'Ready must not clear an active fault using primary routes or an unbound success proof.'

[pscustomobject]@{ checks = $script:checks; result = 'Passed (mocked Azure; no resource changes)' }
