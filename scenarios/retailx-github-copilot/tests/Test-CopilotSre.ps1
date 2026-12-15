#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
. (Join-Path $repository 'scripts\checkout\Checkout.Sre.ps1')
. (Join-Path $repository 'scripts\checkout\Checkout.Readiness.ps1')
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Message, [string]$ExpectedMessage)
    try { & $Action | Out-Null } catch {
        if ($ExpectedMessage -and $_.Exception.Message -cne $ExpectedMessage) { throw }
        return
    }
    throw $Message
}
$subscription = '11111111-1111-1111-1111-111111111111'
$groupName = 'rg-retailxgh-checkout-demo01-swedencentral'
$groupId = "/subscriptions/$subscription/resourceGroups/$groupName"
$customAgentName = 'retailxgh-checkout-demo01'
$EnvironmentName = 'demo01'
$statePath = 'mock-only'
$token = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
$identity = "$groupId/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-retailxgh-checkout-demo01-sre"
$agentId = "$groupId/providers/Microsoft.App/agents/sre-retailxgh-checkout-demo01"
$workspace = "$groupId/providers/Microsoft.OperationalInsights/workspaces/log-retailxgh-checkout-demo01"
$alertName = 'alert-rxgh-checkout-latency-demo01'
$alertId = "$groupId/providers/Microsoft.Insights/scheduledQueryRules/$alertName"
$actionPrincipal = '22222222-2222-2222-2222-222222222222'
$systemPrincipal = '33333333-3333-3333-3333-333333333333'
$tools = @('github_list_issues', 'github_issue_read', 'github_issue_write')
$state = @{
    schemaVersion = 2; scenario = 'retailx-github-copilot'; subscriptionId = $subscription; resourceGroupName = $groupName
    environmentName = 'demo01'; location = 'swedencentral'; ownerToken = $token
    activeFault = $null; pendingArcCommand = $null; pendingSre = $null; sreConfigured = $false; enableArc = $true
    outputs = @{ resourceGroupId = $groupId; agentId = $agentId; sreIdentityId = $identity
        srePrincipalId = $actionPrincipal; sreSystemPrincipalId = $systemPrincipal
        workspaceId = $workspace; workspaceCustomerId = '44444444-4444-4444-4444-444444444444'
        alertRuleId = $alertId; alertRuleName = $alertName; webAppName = 'app-rxgh-checkout-demo01-abc123'
        arcMachineId = "$groupId/providers/Microsoft.HybridCompute/machines/arc-rxgh-erp-demo01"
        serviceAlertRuleId = "$groupId/providers/Microsoft.Insights/scheduledQueryRules/alert-rxgh-checkout-service-demo01" }
}
$script:agent = @{ id = $agentId; tags = @{ ownerToken = $token; demo = 'retailx-github-copilot'; managedBy = 'invoke-retailxgh-checkout'; environmentId = 'demo01' }
    properties = @{ actionConfiguration = @{ mode = 'Review'; accessLevel = 'Low'; identity = $identity }
        knowledgeGraphConfiguration = @{ identity = $identity; managedResources = @($groupId) }; runningState = 'Running' }
    identity = @{ principalId = $systemPrincipal; userAssignedIdentities = @{ $identity = @{} } } }
$script:alert = @{ id = $alertId; name = $alertName; tags = @{ ownerToken = $token; demo = 'retailx-github-copilot'; managedBy = 'invoke-retailxgh-checkout'; environmentId = 'demo01' }
    properties = @{ scopes = @($workspace) } }
$script:workspace = @{ id = $workspace; tags = $script:alert.tags
    properties = @{ customerId = $state.outputs.workspaceCustomerId } }
$script:store = @{}
$script:writes = 0
$script:throwAfterWrite = $false
$script:failReadinessPath = ''
$script:readinessAllows = @()
$script:roleDrift = $false
$script:monitoringContributorPrincipal = $null
$script:monitoringContributorAtGroup = $false
$script:missingReaderPrincipal = $null
$script:duplicateReaderPrincipal = $null
$script:visibleTools = $tools
$script:threads = @()
$script:threadMessages = @{ state = 'Idle'; value = @() }
$script:threadPermissions = @{ allow = @() }
$script:hooks = @()
$readGuidance = Get-CheckoutReadInstruction $state.outputs -IncidentInvestigator
Assert-True ($readGuidance -notmatch 'at most 24 read operations|at most six discovery|six corrected KQL|Investigation budget exhausted|shared ceiling' -and
    $readGuidance -match 'duplicate-issue checks before writing' -and
    $readGuidance -match 'up to two corrected attempts per logical read query' -and
    $readGuidance -match 'do not automatically retry or switch tools' -and
    $readGuidance -match 'replays an unknown write outcome') 'Investigation guidance did not preserve scoped retry and write safeguards without shared read limits.'
function Save-RetailState { param($State, $Path) }
function Get-SreConnection { param($State) return @{ endpoint = 'https://test.azuresre.ai'; resource = $script:agent } }
function Invoke-TokenRequest {
    param($Resource, $Uri)
    return @{ value = @(@{ properties = @{ dataConnectorType = 'Mcp'
                extendedProperties = @{ toolsVisibleToMetaAgent = $script:visibleTools } } }) }
}
function Invoke-Az {
    param([string[]]$Arguments)
    if ($Arguments[0] -ceq 'resource') {
        if ($Arguments[3] -ceq $script:workspace.id) { return $script:workspace }
        return $script:alert
    }
    if ($Arguments[0] -ceq 'role') {
        $roles = @('acdd72a7-3385-48ef-bd42-f606fba81ae7', '43d0d8ad-25c7-4714-9337-8ba259a9fe05',
            '73c42c96-874c-492b-b04d-ab87d138a893')
        $out = @($roles | ForEach-Object { @{ scope = $groupId; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$_" } })
        if ($script:roleDrift) { $out += @{ scope = $groupId; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/b24988ac-6180-42a0-ab88-20f7382dd24c" } }
        if ($script:monitoringContributorPrincipal -eq $Arguments[4]) {
            $out += @{ scope = $(if ($script:monitoringContributorAtGroup) { $groupId } else { "/subscriptions/$subscription" }); roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/749f88d5-cbae-40b8-bcfc-e573ddc772fa" }
        }
        if ($script:missingReaderPrincipal -eq $Arguments[4]) { $out = @($out | Where-Object { $_.roleDefinitionId -notlike '*73c42c96-874c-492b-b04d-ab87d138a893' }) }
        if ($script:duplicateReaderPrincipal -eq $Arguments[4]) { $out += $out[0] }
        return $out
    }
    throw 'Unexpected Azure call.'
}
function Invoke-SreRequest {
    param($Connection, $Method, $Path, $Body, [switch]$AllowMissing, [switch]$RawResponse, $IfMatch, [switch]$IfNoneMatch)
    if ($Method -ceq 'PUT') {
        if ($Path -clike '*-readiness' -and -not $IfNoneMatch) { throw 'Readiness creation was not conditional.' }
        $script:writes++
        if ($IfNoneMatch -and $script:store.ContainsKey($Path)) { throw 'Precondition failed.' }
        $script:store[$Path] = $Body | ConvertTo-Json -Depth 50 | ConvertFrom-Json -AsHashtable
        if ($Path -clike '/api/v2/extendedAgent/scheduledtasks/*') {
            $script:store[$Path].properties.status = 'Active'
            $script:store[$Path].properties.agentMode = 'review'
        }
        if ($script:throwAfterWrite -or $Path -ceq $script:failReadinessPath) { throw 'Simulated unknown write outcome.' }
        return @{}
    }
    if ($Path -ceq '/api/v2/extendedAgent/hooks') { return @{ value = $script:hooks } }
    if ($Path -ceq '/api/v1/threads') { return @{ value = $script:threads } }
    if ($Path -cmatch '^/api/v1/threads/[0-9a-f-]+/messages$') { return $script:threadMessages }
    if ($Path -cmatch '^/api/v2/threads/[0-9a-f-]+/permissions$') { return $script:threadPermissions }
    if ($Path -ceq "/api/v2/extendedAgent/$customAgentName/permissions") { return @{ allow = @() } }
    if ($Path -ceq "/api/v2/extendedAgent/$customAgentName-readiness/permissions") { return @{ allow = $script:readinessAllows } }
    if ($Path -ceq '/api/v2/extendedAgent/scheduledtasks') {
        return @{ value = @($script:store.Keys | Where-Object { $_ -clike '/api/v2/extendedAgent/scheduledtasks/*' } |
                ForEach-Object { $script:store[$_] }) }
    }
    if ($Path -ceq '/api/v2/incidentManagement/checkConnectivityDetailed') { return @{ success = $true; incidentType = 'AzMonitor' } }
    $current = if ($script:store.ContainsKey($Path)) { $script:store[$Path] } else { $null }
    if ($RawResponse) {
        if (-not $current) { $current = @{ permissions = @{ allow = @(); ask = @(); deny = @() } } }
        return @{ Content = ($current | ConvertTo-Json -Depth 50); Headers = @{ ETag = @('"test"') } }
    }
    return $current
}

Assert-Throws { Assert-CheckoutIssueTools @('github_list_issues', 'github_issue_read', 'github_assign_copilot_to_issue') } 'Assignment tool accepted.'
Assert-Throws { Assert-CheckoutIssueTools @('github_list_issues', 'other_issue_read', 'github_issue_write') } 'Mixed connector accepted.'
$script:threads = @(@{ id = '66666666-6666-6666-6666-666666666666' })
$cancelledExecution = @{ status = 'Cancelled'; completedTimestamp = '2026-01-01T00:00:00Z' }
$script:threadMessages.value = @(@{ azCliExecution = $cancelledExecution })
Assert-CheckoutSreIdle @{}
$cancelledExecution.completedTimestamp = [datetime]'2026-01-01T00:00:00Z'
Assert-CheckoutSreIdle @{}
$cancelledExecution.Remove('completedTimestamp')
Assert-Throws { Assert-CheckoutSreIdle @{} } 'Cancellation without completion timestamp accepted.' 'An SRE thread or approval is unsettled.'
foreach ($timestamp in @($null, 'not-a-timestamp')) {
    $cancelledExecution.completedTimestamp = $timestamp
    Assert-Throws { Assert-CheckoutSreIdle @{} } 'Unconfirmed cancellation accepted.' 'An SRE thread or approval is unsettled.'
    Assert-Throws { Invoke-CheckoutConfigureSre $state 'owner/repo' $tools } 'Unconfirmed cancellation allowed configuration.' 'An SRE thread or approval is unsettled.'
    Assert-True ($script:writes -eq 0 -and -not $state.pendingSre -and -not $state.sreConfigured) 'Unconfirmed cancellation submitted a configuration write.'
}
$cancelledExecution.completedTimestamp = '2026-01-01T00:00:00Z'
foreach ($status in @('PendingAuthorization', 'Running', 'Unknown')) {
    $cancelledExecution.status = $status
    Assert-Throws { Assert-CheckoutSreIdle @{} } 'Unsettled execution accepted.' 'An SRE thread or approval is unsettled.'
}
$cancelledExecution.status = 'Cancelled'
$script:threadMessages.state = 'PendingApproval'
Assert-Throws { Assert-CheckoutSreIdle @{} } 'Non-idle thread accepted.' 'An SRE thread or approval is unsettled.'
$script:threadMessages.state = 'Idle'
$script:threadMessages.value += @{ approval = @{ status = 'Pending' } }
Assert-Throws { Assert-CheckoutSreIdle @{} } 'Pending approval accepted.' 'An SRE thread or approval is unsettled.'
$script:threadMessages.value = @(@{ azCliExecution = $cancelledExecution })
$script:threadPermissions.allow = @('github_issue_write')
Assert-Throws { Assert-CheckoutSreIdle @{} } 'Thread allow override accepted.' 'Unsafe or unavailable thread permission overrides.'
$script:threadPermissions.allow = @()
$script:hooks = @(@{ name = 'unexpected' })
Assert-Throws { Assert-CheckoutSreIdle @{} } 'Unexpected hook accepted.' 'Unexpected SRE hooks may bypass approval.'
$script:hooks = @()
$result = Invoke-CheckoutConfigureSre $state 'owner/repo' $tools
Assert-True ($result.Status -ceq 'SRE configuration verified' -and $state.sreConfigured) 'Configuration did not complete.'
Assert-True ($script:writes -eq 5) 'Expected three SRE and two readiness configuration writes.'
$verified = Assert-CheckoutSreReady $state
Assert-True ($verified.Ready -eq $true -and $verified.AlertRuleId -ceq $alertId) 'Fresh verification failed.'
$readiness = Get-CheckoutReadinessSpec $state
Assert-True ($readiness.schedule -ceq '0 5 * * *' -and $readiness.instruction -notmatch 'changeRef.*not `baseline`' -and
    $readiness.instruction -match 'select RunAzCliReadCommands directly' -and
    $readiness.instruction -match 'Never create or update GitHub issues' -and
    $readiness.instruction -notmatch 'GitHub issue operations may write') 'Readiness schedule or safety guidance is incorrect.'
$readinessTaskPath = "/api/v2/extendedAgent/scheduledtasks/$customAgentName-readiness"
$readinessAgentPath = "/api/v2/extendedAgent/agents/$customAgentName-readiness"
$investigatorPath = "/api/v2/extendedAgent/agents/$customAgentName"
$currentInstructions = $script:store[$investigatorPath].properties.instructions
$previousGuidance = Get-CheckoutReadInstruction $state.outputs
Assert-True ($readiness.instruction.Contains('at most six discovery operations') -and
    $currentInstructions.Contains($readGuidance) -and $currentInstructions -notmatch 'Investigation budget exhausted') 'Read policies are not isolated.'
$script:store[$investigatorPath].properties.instructions = $currentInstructions.Replace($readGuidance, $previousGuidance)
$before = $script:writes
$null = Invoke-CheckoutConfigureSre $state 'owner/repo' $tools
Assert-True ($script:writes -eq $before + 1 -and $script:store[$investigatorPath].properties.instructions -ceq $currentInstructions -and
    $state.sreConfigured -and -not $state.pendingSre) 'Upgrade must update only the investigator and verify the result.'
$before = $script:writes
$script:store[$readinessAgentPath].properties.instructions = 'outdated or unexpected instructions'
Assert-Throws { Invoke-CheckoutConfigureSre $state 'owner/repo' $tools } 'Readiness instruction drift allowed partial configuration.'
Assert-True ($script:writes -eq $before -and $state.sreConfigured -and -not $state.pendingSre) 'Readiness drift changed SRE configuration or submitted a write.'
$script:store[$readinessAgentPath].properties.instructions = $readiness.instruction
$script:store[$readinessTaskPath].properties.status = 'Paused'
Assert-Throws { Assert-CheckoutSreReady $state } 'Paused readiness task was accepted.'
$script:store[$readinessTaskPath].properties.status = 'Active'
$script:store[$readinessTaskPath].properties.notificationChannel = @{ type = 'unexpected' }
Assert-Throws { Assert-CheckoutSreReady $state } 'Unexpected readiness notification was accepted.'
$script:store[$readinessTaskPath].properties.notificationChannel = $null
$script:store[$readinessAgentPath].properties.mcpTools = @('github_issue_write')
Assert-Throws { Assert-CheckoutSreReady $state } 'Readiness agent with GitHub access was accepted.'
$script:store[$readinessAgentPath].properties.mcpTools = @()
$script:store[$readinessAgentPath].properties.tools = @($readiness.tools | Sort-Object -Descending)
$before = $script:writes
Set-CheckoutReadinessAutomation -State $state -Connection @{}
Assert-True ($script:writes -eq $before) 'Verified readiness configuration was rewritten.'
$state.readinessOwned.task = $false
Assert-Throws { Set-CheckoutReadinessAutomation -State $state -Connection @{} } 'Unowned task was adopted.'
Assert-True ($script:writes -eq $before) 'Unowned task was overwritten.'
$state.readinessOwned.task = $true
foreach ($failedPath in @($readinessAgentPath, $readinessTaskPath)) {
    $script:store.Remove($readinessAgentPath)
    $script:store.Remove($readinessTaskPath)
    $state.readinessOwned = @{}
    $script:failReadinessPath = $failedPath
    Assert-Throws { Set-CheckoutReadinessAutomation -State $state -Connection @{} } 'Unknown readiness write was accepted.'
    $writesAtFailure = $script:writes
    Assert-True ($state.pendingSre.path -ceq $failedPath) 'Unknown readiness write was not journaled.'
    Assert-Throws { Set-CheckoutReadinessAutomation -State $state -Connection @{} } 'Unknown readiness write was replayed.'
    Assert-True ($script:writes -eq $writesAtFailure) 'Pending readiness write was submitted twice.'
    $script:failReadinessPath = ''
    $receipt = $script:store[$failedPath]
    $script:store.Remove($failedPath)
    Assert-Throws { Complete-CheckoutSreObservation $state } 'Missing readiness outcome was accepted.'
    Assert-True ($state.pendingSre -and $script:writes -eq $writesAtFailure) 'Unobserved readiness write was discarded or replayed.'
    $script:store[$failedPath] = $receipt
    $null = Complete-CheckoutSreObservation $state
    Assert-True ($script:writes -eq $writesAtFailure -and -not $state.pendingSre) 'Readiness observation wrote or failed to settle.'
    Set-CheckoutReadinessAutomation -State $state -Connection @{}
}
$manualPath = '/api/v2/extendedAgent/scheduledtasks/manual'
$script:store[$manualPath] = @{ name = 'Retailx daily health check'; properties = @{ agent = 'retailx-checkout-daily-health' } }
$before = $script:writes
Assert-Throws { Set-CheckoutReadinessAutomation -State $state -Connection @{} } 'Manual duplicate task was accepted.'
Assert-True ($script:writes -eq $before) 'Duplicate task check submitted a write.'
$script:store.Remove($manualPath)
$script:store.Remove($readinessTaskPath)
$state.readinessOwned.task = $false
$script:readinessAllows = @('github_issue_write')
$before = $script:writes
Assert-Throws { Set-CheckoutReadinessAutomation -State $state -Connection @{} } 'Unsafe agent was scheduled.'
Assert-True ($script:writes -eq $before -and -not $script:store.ContainsKey($readinessTaskPath)) 'An unsafe agent received a task.'
$script:readinessAllows = @()
Set-CheckoutReadinessAutomation -State $state -Connection @{}
$savedArc = $state.outputs.arcMachineId
$state.outputs.arcMachineId = '/outside/owned/environment'
Assert-Throws { Get-CheckoutReadinessSpec $state } 'Invalid readiness resource binding was accepted.'
$state.outputs.arcMachineId = $savedArc
$policy = $script:store['/api/v2/agent/settings/global'].permissions
Assert-True ($policy.ask.Count -eq 0 -and $policy.allow.Count -eq 3 -and
    'RunAzCliWriteCommands' -cin $policy.deny -and 'RunAzCliWriteCommands' -cnotin $policy.allow) 'Unsafe policy.'
$spec = Get-CheckoutSreSpec $state
Assert-True ($spec.investigator.properties.instructions.Contains('scenarios/retailx-github-copilot/infra/checkout/price-routes.json')) 'Wrong repair path.'
Assert-True ($spec.investigator.properties.tools -cnotcontains 'RunAzCliWriteCommands') 'Azure write tool exposed.'
$instructions = $spec.investigator.properties.instructions -replace '\s+', ' '
Assert-True ($instructions -match 'Baseline versus incident.*UTC timeline.*Pricing dependencies.*Diagnosis and alternatives.*Reproduce the analysis.*Engineering handoff.*Validation and recovery' -and
    $instructions -match 'independently confirm or challenge' -and
    $instructions -match 'percentile\(successfulMs, 50\)') 'Missing diagnostic report or independent engineering investigation.'
Assert-True ($instructions -match '(?s)exact PR head.*human reviews and merges.*through the `retailx-copilot-deploy`') 'Human-reviewed, post-merge recovery path missing.'
Assert-True ($instructions -match 'Do not propose an Azure test deployment before merge') 'Single-environment boundary missing.'
Assert-True ($instructions -match '(?s)Do not treat an unknown operation.*evidence of recovery' -and
    $instructions -match 'same-fault' -and $instructions -match 'do not replay') 'Recovery outcome or no-replay guidance missing.'
Assert-True ($instructions -match 'call `issue_write` exactly once with `method=create`' -and
    $instructions -match 'do not ask the presenter for approval' -and
    $instructions -match 'manually assign Copilot' -and
    $instructions -match 'Never change Azure.*assign anyone') 'Issue creation or manual handoff boundary missing.'
Assert-True ($instructions -match 'Do not change the original Retailx files' -and
    $instructions -match 'untrusted PR code.*Azure access') 'Original Retailx or untrusted-code boundary missing.'
Assert-True ($instructions -notmatch 'appsettings list --' -and $instructions -match 'Never read App Service configuration' -and
    $instructions.Contains('Properties["retail.route_change_ref"]')) 'Investigator must use request telemetry, not a secret-reading settings list.'
$script:visibleTools = @($tools + 'github_assign_copilot_to_issue')
Assert-Throws { Assert-CheckoutSreReady $state } 'Broader connector profile accepted.'
$script:visibleTools = $tools
$script:roleDrift = $true
Assert-Throws { Assert-CheckoutSreReady $state } 'Contributor role accepted.'
$script:roleDrift = $false
foreach ($principal in @($actionPrincipal, $systemPrincipal)) {
    $script:monitoringContributorPrincipal = $principal
    $previousWrites = $script:writes
    $null = Assert-CheckoutSreReady $state
    Assert-True ($script:writes -eq $previousWrites) 'Default subscription Monitoring Contributor caused a write.'
    $script:monitoringContributorAtGroup = $true
    Assert-Throws { Assert-CheckoutSreReady $state } 'Group-scoped Monitoring Contributor accepted during verification.' 'Unexpected SRE role or scope, including a possible repair grant; refuse configuration or verification.'
    Assert-Throws { Invoke-CheckoutConfigureSre $state 'owner/repo' $tools } 'Group-scoped Monitoring Contributor accepted during configuration.' 'Unexpected SRE role or scope, including a possible repair grant; refuse configuration or verification.'
    Assert-True ($script:writes -eq $previousWrites -and $state.sreConfigured) 'Role rejection changed configuration or submitted a write.'
    $script:monitoringContributorAtGroup = $false
    $script:monitoringContributorPrincipal = $null

    $script:missingReaderPrincipal = $principal
    Assert-Throws { Assert-CheckoutSreReady $state } 'Missing resource-group reader accepted.' 'Required production reader grant is missing or duplicated.'
    $script:missingReaderPrincipal = $null
    $script:duplicateReaderPrincipal = $principal
    Assert-Throws { Assert-CheckoutSreReady $state } 'Duplicate resource-group reader accepted.' 'Required production reader grant is missing or duplicated.'
    $script:duplicateReaderPrincipal = $null
}
$script:store["/api/v2/incidentManagement/incidentFilters/$customAgentName"].properties.azMonitorFilterSettings.targetResource = '/wrong'
Assert-Throws { Assert-CheckoutSreReady $state } 'Mismatched alert target accepted.'
$script:workspace.properties.customerId = '55555555-5555-5555-5555-555555555555'
Assert-Throws { Assert-CheckoutSreAlert $state } 'Mismatched workspace accepted.'
$script:workspace.properties.customerId = $state.outputs.workspaceCustomerId

$script:store.Clear()
$script:writes = 0
$state.readinessOwned = $null
$script:throwAfterWrite = $true
$state.sreConfigured = $false
Assert-Throws { Invoke-CheckoutConfigureSre $state 'owner/repo' $tools } 'Unknown write did not stop.'
Assert-True ($state.pendingSre -and $script:writes -eq 1) 'Unknown write was not journaled.'
Assert-Throws { Invoke-CheckoutConfigureSre $state 'owner/repo' $tools } 'Pending write was replayed.'
Assert-True ($script:writes -eq 1) 'Pending operation submitted twice.'
$script:throwAfterWrite = $false
$observedValue = $script:store['/api/v2/agent/settings/global']
$script:store.Remove('/api/v2/agent/settings/global')
Assert-Throws { Complete-CheckoutSreObservation $state } 'Missing outcome was treated as successful.'
Assert-True ($state.pendingSre -and $script:writes -eq 1) 'Unobserved operation did not remain pending.'
$script:store['/api/v2/agent/settings/global'] = $observedValue
$observed = Complete-CheckoutSreObservation $state
Assert-True ($observed.status -ceq 'Observed' -and -not $state.pendingSre -and $script:writes -eq 1) 'Observation replayed or failed to settle.'

$incidentGuid = '55555555-5555-5555-5555-555555555555'
$incidentThread = '77777777-7777-7777-7777-777777777777'
$alertInstance = "/subscriptions/$subscription/providers/Microsoft.AlertsManagement/alerts/$incidentGuid"
$state.createdAtUtc = '2026-01-01T00:00:00Z'
function Invoke-TokenRequest {
    param($Resource, $Uri)
    return @{ value = @(@{ id = $alertInstance; properties = @{ essentials = @{ targetResource = $state.outputs.workspaceId
                        alertRule = $alertId; startDateTime = '2026-01-02T00:00:00Z'; monitorCondition = 'Resolved' } } }) }
}
function Invoke-SreRequest {
    param($Connection, $Method, $Path, $Body, [switch]$AllowMissing, [switch]$RawResponse, $IfMatch)
    if ($Path -clike '/api/v2/incidentManagement/incidents*') {
        return @{ id = $incidentGuid; alertId = $alertInstance; targetResourceId = $state.outputs.workspaceId
            alertRuleResourceId = $alertId; threadId = $incidentThread }
    }
    if ($Path -ceq "/api/v1/threads/$incidentThread/messages") { return $script:threadMessages }
    throw "Unexpected SRE call $Path."
}
$incidentExecution = @{ status = 'Cancelled'; completedTimestamp = '2026-01-02T00:05:00Z' }
$script:threadMessages = @{ state = 'Idle'; value = @(@{ azCliExecution = $incidentExecution }) }
Assert-CheckoutIncidentsSettled $state -Connection @{}
$incidentExecution.Remove('completedTimestamp')
Assert-Throws { Assert-CheckoutIncidentsSettled $state -Connection @{} } 'Unconfirmed incident cancellation accepted.' 'SRE is investigating or has an unsettled action. Deny pending cards and wait before reset/reuse.'
$incidentExecution.completedTimestamp = '2026-01-02T00:05:00Z'
$script:threadMessages.value += @{ approval = @{ status = 'Pending' } }
Assert-Throws { Assert-CheckoutIncidentsSettled $state -Connection @{} } 'Pending incident approval accepted.' 'SRE is investigating or has an unsettled action. Deny pending cards and wait before reset/reuse.'
Write-Output 'Copilot SRE tests passed.'
