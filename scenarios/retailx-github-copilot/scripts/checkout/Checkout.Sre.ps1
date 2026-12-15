#Requires -Version 7.2
function Get-CheckoutReadTools {
    <# Selectable built-in read tools; names verified against the SRE system-tool catalog. #>
    return @('GetArmResourceAsJson', 'GetAzCliHelp', 'GetMetricTimeSeriesElementsForAzureResource',
        'ListAvailableMetrics', 'RunAzCliReadCommands')
}

function Get-CheckoutReadInstruction {
    param([Parameter(Mandatory)][hashtable]$Outputs, [switch]$WithServiceLogs, [switch]$IncidentInvestigator)
    $text = Get-Content -LiteralPath (Join-Path $repository 'docs\agent-context\runbooks\checkout-investigation-reads.md') -Raw
    $text = $text.Replace("`r`n", "`n")
    $tables = @('AppRequests', 'AppDependencies', 'AppTraces')
    if ($WithServiceLogs) { $tables += 'Syslog' }
    $policy = if ($IncidentInvestigator) { 'checkout-incident-read-policy.md' } else { 'checkout-standard-read-policy.md' }
    $values = @{
        readPolicy = (Get-Content -LiteralPath (Join-Path $repository "docs\agent-context\runbooks\$policy") -Raw).Replace("`r`n", "`n").Trim()
        webAppId = "/subscriptions/$subscription/resourceGroups/$groupName/providers/Microsoft.Web/sites/$($Outputs.webAppName)"
        workspaceCustomerId = $Outputs.workspaceCustomerId
        schemaTables = ($tables | ForEach-Object { "``$_``" }) -join ', '
    }
    foreach ($key in $values.Keys) {
        if ([string]::IsNullOrWhiteSpace([string]$values[$key])) { throw "Read guidance is missing $key." }
        $text = $text.Replace("{{$key}}", [string]$values[$key])
    }
    if ($text -match '\{\{[a-zA-Z]+\}\}') { throw 'Read guidance has unresolved configuration.' }
    return $text.Trim()
}

function Resolve-CheckoutAlertsOnlyMode {
    param([hashtable]$Previous, [switch]$Requested, [switch]$WithArc)
    if ($Previous -and $Requested -and $Previous['alertsOnly'] -ne $true) {
        throw 'Alerts-only mode requires a fresh deployment. Run Down on the agent environment first; incremental deployment does not remove agents.'
    }
    $enabled = $Requested.IsPresent -or ($Previous -and $Previous['alertsOnly'] -eq $true)
    if ($enabled -and ($WithArc -or ($Previous -and $Previous.enableArc))) {
        throw 'Alerts-only mode supports the latency scenario without -WithArc.'
    }
    return [bool]$enabled
}

function Assert-CheckoutAgentMode {
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State['alertsOnly'] -eq $true) {
        throw 'SRE configuration and requests are disabled in alerts-only mode.'
    }
}

function Assert-CheckoutAlertsOnlyIsolation {
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State.enableArc -or $State.ownsMonitorSettings -or $State.outputs['agentId'] -or
        $State.outputs['observabilityAgentId'] -or $State.outputs['srePrincipalId']) {
        throw 'Alerts-only deployment has unexpected agent or Arc bindings.'
    }
    $resources = @(Invoke-Az @('resource', 'list', '--resource-group', $groupName))
    if (@($resources | Where-Object { $_.type -in @('Microsoft.App/agents', 'Microsoft.Monitor/observabilityAgents') }).Count) {
        throw 'An autonomous agent exists in the alerts-only resource group.'
    }
    $alert = Invoke-Az @('resource', 'show', '--ids', $State.outputs.alertRuleId)
    if ((@($alert.properties.scopes) -join ',') -ine $State.outputs.workspaceId -or
        (@($alert.properties.actions.actionGroups) -join ',') -ine $State.outputs.actionGroupId) {
        throw 'Alerts-only alert scope or action group drifted.'
    }
    $group = Invoke-Az @('resource', 'show', '--ids', $State.outputs.actionGroupId)
    if (-not $group.properties.enabled -or @($group.properties.emailReceivers).Count -eq 0) {
        throw 'Alerts-only email notifications are missing or disabled.'
    }
    foreach ($property in $group.properties.Keys) {
        if ($property -like '*Receivers' -and $property -cne 'emailReceivers' -and @($group.properties[$property]).Count) {
            throw 'Alerts-only action group has a non-email receiver.'
        }
    }
    if (-not $State.outputs['workbookId']) { throw 'Checkout workbook output is missing. Run Up to deploy it.' }
    $workbook = Invoke-Az @('resource', 'show', '--ids', $State.outputs.workbookId, '--api-version', '2023-06-01')
    if ($workbook.properties.sourceId -ine $State.outputs.workspaceId -or
        $workbook.tags.ownerToken -cne $State.ownerToken) {
        throw 'Checkout workbook workspace or ownership drifted.'
    }
}

function Get-CheckoutApprovalPolicy {
    param([Parameter(Mandatory)][string[]]$IssueTools)
    Assert-CheckoutIssueTools $IssueTools
    # Demo handoff: the issue tools run without a card; the human gate is assigning Copilot and merging its PR.
    return @{ permissions = @{ allow = @($IssueTools)
        ask = @()
        deny = @('RunAzCliWriteCommands', 'RunAzCliReadCommands(*run-command*)',
            'RunInTerminal', 'RunShellCommand', 'ExecutePythonCode') } }
}

function Assert-CheckoutApprovalPolicy {
    param([Parameter(Mandatory)][hashtable]$Settings, [string[]]$IssueTools = @())
    $expected = Get-CheckoutApprovalPolicy -IssueTools $IssueTools
    foreach ($kind in @('allow', 'ask', 'deny')) {
        $actual = $Settings['permissions'][$kind]
        if ($actual -isnot [array] -or
            (($actual | Sort-Object -CaseSensitive) -join "`n") -cne
            (($expected.permissions[$kind] | Sort-Object -CaseSensitive) -join "`n")) {
            throw 'SRE approval policy is missing or drifted; no fault admission.'
        }
    }
}

function Set-CheckoutApprovalPolicy {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Connection,
        [Parameter(Mandatory)][string[]]$IssueTools)
    $response = Invoke-SreRequest $Connection GET '/api/v2/agent/settings/global' -RawResponse
    $settings = $response.Content | ConvertFrom-Json -AsHashtable
    $expected = Get-CheckoutApprovalPolicy -IssueTools $IssueTools
    $matches = $true
    try { Assert-CheckoutApprovalPolicy $settings -IssueTools $IssueTools } catch { $matches = $false }
    if ($matches) { return }
    $etag = @($response.Headers['ETag'])[0]
    if (-not $etag) {
        if (-not $settings.ContainsKey('permissions') -or
            @($settings.permissions.allow).Count -or @($settings.permissions.ask).Count -or
            @($settings.permissions.deny).Count) {
            throw 'Nonempty SRE policy has no ETag; refusing an unconditional overwrite.'
        }
        $etag = '*'
    }
    $settings.permissions = $expected.permissions
    Invoke-CheckoutSreWrite -State $State -Connection $Connection -Path '/api/v2/agent/settings/global' -Payload $settings -IfMatch $etag
}

function Test-CheckoutSreMessageUnsettled {
    param($Message)
    ($Message['approval'] -and $Message.approval.status -cnotin @('Approved', 'Rejected', 'Expired')) -or
    ($Message['azCliExecution'] -and $Message.azCliExecution.status -cnotin @('Completed', 'Failed') -and
        -not ($Message.azCliExecution.status -ceq 'Cancelled' -and
            ($Message.azCliExecution['completedTimestamp'] -as [DateTimeOffset])))
}

function Assert-CheckoutIncidentsSettled {
    param([Parameter(Mandatory)][hashtable]$State,
        [hashtable]$Connection,
        [switch]$AllowFired)
    $target = [uri]::EscapeDataString($State.outputs.workspaceId)
    $uri = "https://management.azure.com/subscriptions/$subscription/providers/Microsoft.AlertsManagement/alerts" +
        "?api-version=2019-03-01&targetResource=$target&timeRange=30d&pageCount=100"
    $alerts = Invoke-TokenRequest -Resource 'https://management.azure.com/' -Uri $uri
    if (-not $alerts.ContainsKey('value') -or $alerts['nextLink']) {
        throw 'Checkout alert discovery is incomplete; incident admission is blocked.'
    }

    $rules = @($State.outputs.alertRuleId, $State.outputs['serviceAlertRuleId'])
    foreach ($alert in $alerts.value) {
        $essential = $alert.properties.essentials
        if ($essential.targetResource -ine $State.outputs.workspaceId -or
            $essential.alertRule -notin $rules) { continue }
        if ([DateTimeOffset]$essential.startDateTime -lt [DateTimeOffset]$State.createdAtUtc) { continue }
        if (-not $AllowFired -and $essential.monitorCondition -cne 'Resolved') {
            throw 'A checkout alert has not resolved. Wait for natural clearance before the next fault.'
        }
        if ($State['alertsOnly'] -eq $true) { continue }
        if (-not $Connection) { throw 'An SRE connection is required to check agent incidents.' }
        $id = [guid]::Parse(($alert.id -split '/')[-1]).ToString()
        $incident = Invoke-SreRequest $Connection GET "/api/v2/incidentManagement/incidents?incidentId=$id" -AllowMissing
        if (-not $incident) { continue }
        if ($incident.id -ine $id -or $incident.alertId -ine $alert.id -or
            $incident.targetResourceId -ine $State.outputs.workspaceId -or
            $incident.alertRuleResourceId -ine $essential.alertRule -or -not $incident['threadId']) {
            throw 'Checkout incident linkage is incomplete or inconsistent.'
        }
        $threadId = [guid]::Parse($incident.threadId).ToString()
        $thread = Invoke-SreRequest $Connection GET "/api/v1/threads/$threadId/messages"
        if ($thread.state -cne 'Idle' -or -not $thread.ContainsKey('value') -or
            @($thread.value | Where-Object { Test-CheckoutSreMessageUnsettled $_ }).Count) {
            throw 'SRE is investigating or has an unsettled action. Deny pending cards and wait before reset/reuse.'
        }
    }
}

function Assert-CheckoutIssueTools {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$IssueTools)
    if ($IssueTools.Count -ne 3 -or @($IssueTools | Select-Object -Unique).Count -ne 3) {
        throw 'Exactly list_issues, issue_read and issue_write are required.'
    }
    $prefixes = foreach ($operation in @('list_issues', 'issue_read', 'issue_write')) {
        $found = @($IssueTools | Where-Object { $_ -cmatch "^([A-Za-z0-9][A-Za-z0-9_.:-]{0,100}[_.:-])?$operation$" })
        if ($found.Count -ne 1) { throw "Missing exact issue operation $operation." }
        $found[0].Substring(0, $found[0].Length - $operation.Length)
    }
    if (@($prefixes | Select-Object -Unique).Count -ne 1) { throw 'Issue tools must use the same connector prefix.' }
}

function Get-CheckoutSreList {
    param($Response)
    if ($Response -is [System.Collections.IList]) { return , @($Response) }
    if ($Response -is [System.Collections.IDictionary] -and $Response['value'] -is [System.Collections.IList] -and
        -not $Response['nextLink'] -and -not $Response['continuationToken']) { return , @($Response['value']) }
    throw 'Incomplete SRE list; do not infer absence.'
}

function Assert-CheckoutMcpProfile {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string[]]$IssueTools)
    Assert-CheckoutIssueTools $IssueTools
    $agentId = [string]$State.outputs.agentId
    $connectors = Invoke-TokenRequest -Resource 'https://management.azure.com/' `
        -Uri "https://management.azure.com$agentId/connectors?api-version=2025-05-01-preview"
    $matches = @()
    foreach ($connector in (Get-CheckoutSreList $connectors)) {
        $properties = $connector['properties']
        if ($properties -isnot [System.Collections.IDictionary] -or $properties['dataConnectorType'] -cne 'Mcp' -or
            $properties['extendedProperties'] -isnot [System.Collections.IDictionary]) { continue }
        $visible = $properties.extendedProperties['toolsVisibleToMetaAgent']
        if ($visible -is [System.Collections.IList] -and $visible.Count -eq 3 -and
            (@($visible | Sort-Object -CaseSensitive) -join "`n") -ceq (@($IssueTools | Sort-Object -CaseSensitive) -join "`n")) {
            $matches += $connector
        }
    }
    if ($matches.Count -ne 1) { throw 'Expected one deployed MCP connector with the exact three issue-only operations.' }
}

function Test-CheckoutSreExpected {
    param($Actual, $Expected)
    if ($Expected -is [System.Collections.IDictionary]) {
        if ($Actual -isnot [System.Collections.IDictionary]) { return $false }
        foreach ($key in $Expected.Keys) {
            if (-not $Actual.Contains($key) -or -not (Test-CheckoutSreExpected $Actual[$key] $Expected[$key])) { return $false }
        }
        return $true
    }
    if ($Expected -is [System.Collections.IList]) {
        if ($Actual -isnot [System.Collections.IList] -or $Actual.Count -ne $Expected.Count) { return $false }
        for ($i = 0; $i -lt $Expected.Count; $i++) {
            if (-not (Test-CheckoutSreExpected $Actual[$i] $Expected[$i])) { return $false }
        }
        return $true
    }
    return $Actual -ceq $Expected
}

function Complete-CheckoutSreObservation {
    param([Parameter(Mandatory)][hashtable]$State)
    $pending = $State['pendingSre']
    if (-not $pending) { return [pscustomobject]@{ status = 'NoPendingSreOperation' } }
    $allowed = @('/api/v2/agent/settings/global', "/api/v2/extendedAgent/agents/$customAgentName",
        "/api/v2/incidentManagement/incidentFilters/$customAgentName")
    $readinessPaths = @{ agent = "/api/v2/extendedAgent/agents/$customAgentName-readiness"
        task = "/api/v2/extendedAgent/scheduledtasks/$customAgentName-readiness" }
    $valid = ($pending.kind -ceq 'configuration' -and $pending.path -cin $allowed) -or
        ($pending.kind -ceq 'readiness' -and $pending.component -cin @('agent', 'task') -and
            $pending.path -ceq $readinessPaths[$pending.component])
    if (-not $valid -or $pending.expected -isnot [System.Collections.IDictionary]) {
        throw 'Unexpected SRE journal entry; preserve it.'
    }
    $connection = Get-CheckoutSafeSreConnection $State
    $actual = Invoke-SreRequest $connection GET $pending.path -AllowMissing
    if (-not (Test-CheckoutSreExpected $actual $pending.expected)) {
        throw 'Pending SRE write not observed. Preserve state and inspect the original operation; do not replay.'
    }
    if ($pending.kind -ceq 'readiness') {
        if (-not $State['readinessOwned']) { $State.readinessOwned = @{} }
        $State.readinessOwned[$pending.component] = $true
    }
    $State.pendingSre = $null
    Save-RetailState $State $statePath
    return [pscustomobject]@{ status = 'Observed'; path = $pending.path }
}

function Invoke-CheckoutSreWrite {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Connection,
        [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$Payload, [string]$IfMatch)
    if ($State['pendingSre']) { throw 'An earlier SRE write is unresolved; observe it instead of replaying.' }
    $current = Invoke-SreRequest $Connection GET $Path -AllowMissing
    if (Test-CheckoutSreExpected $current $Payload) { return }
    $State.pendingSre = @{ kind = 'configuration'; path = $Path; expected = $Payload
        startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o') }
    Save-RetailState $State $statePath
    $null = Invoke-SreRequest $Connection PUT $Path $Payload -IfMatch $IfMatch
    $null = Complete-CheckoutSreObservation $State
}

function Get-CheckoutSafeSreConnection {
    param([Parameter(Mandatory)][hashtable]$State)
    $groupId = "/subscriptions/$subscription/resourceGroups/$groupName"
    if ($State.schemaVersion -ne 2 -or $State.subscriptionId -ine $subscription -or
        $State.scenario -cne 'retailx-github-copilot' -or
        $State.resourceGroupName -cne $groupName -or
        $groupName -cne "rg-retailxgh-checkout-$($State.environmentName)-$($State.location)" -or
        $State.outputs.resourceGroupId -ine $groupId -or
        $State.ownerToken -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$' -or
        $State.outputs.agentId -ine "$groupId/providers/Microsoft.App/agents/sre-retailxgh-checkout-$($State.environmentName)" -or
        $State.outputs.sreIdentityId -ine "$groupId/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-retailxgh-checkout-$($State.environmentName)-sre" -or
        $State.outputs.workspaceId -ine "$groupId/providers/Microsoft.OperationalInsights/workspaces/log-retailxgh-checkout-$($State.environmentName)" -or
        $State.outputs.alertRuleName -cne "alert-rxgh-checkout-latency-$($State.environmentName)" -or
        $State.outputs.alertRuleId -ine "$groupId/providers/Microsoft.Insights/scheduledQueryRules/$($State.outputs.alertRuleName)") {
        throw 'SRE generation or production resource bindings are invalid.'
    }
    $connection = Get-SreConnection $State
    $endpoint = [uri]$connection.endpoint
    if ($endpoint.Scheme -cne 'https' -or $endpoint.UserInfo -or -not $endpoint.IsDefaultPort -or
        -not $endpoint.Host.EndsWith('.azuresre.ai', [StringComparison]::OrdinalIgnoreCase) -or
        $endpoint.AbsolutePath -cne '/' -or $endpoint.Query -or $endpoint.Fragment) { throw 'Unsafe SRE endpoint.' }
    $agent = $connection.resource
    if ($agent.id -ine $State.outputs.agentId -or $agent.tags.ownerToken -cne $State.ownerToken -or
        $agent.tags.demo -cne 'retailx-github-copilot' -or
        $agent.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
        $agent.tags.environmentId -cne $State.environmentName -or
        $agent.properties.actionConfiguration.mode -cne 'Review' -or
        $agent.properties.actionConfiguration.accessLevel -cne 'Low' -or
        $agent.properties.actionConfiguration.identity -ine $State.outputs.sreIdentityId -or
        $agent.identity.principalId -ine $State.outputs.sreSystemPrincipalId -or
        @($agent.identity.userAssignedIdentities.Keys | Where-Object { $_ -ieq $State.outputs.sreIdentityId }).Count -ne 1 -or
        $agent.properties.knowledgeGraphConfiguration.identity -ine $State.outputs.sreIdentityId -or
        @($agent.properties.knowledgeGraphConfiguration.managedResources).Count -ne 1 -or
        $agent.properties.knowledgeGraphConfiguration.managedResources[0] -ine $groupId -or
        $agent.properties.runningState -cne 'Running') {
        throw 'SRE agent ownership, action identity or Review mode drifted.'
    }
    return $connection
}

function Assert-CheckoutSreRoles {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Connection)
    $readers = @('acdd72a7-3385-48ef-bd42-f606fba81ae7', '43d0d8ad-25c7-4714-9337-8ba259a9fe05',
        '73c42c96-874c-492b-b04d-ab87d138a893')
    $groupId = [string]$State.outputs.resourceGroupId
    foreach ($principal in @($State.outputs.srePrincipalId, $Connection.resource.identity.principalId)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$principal, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'SRE principal ID is unavailable.'
        }
        $roles = Invoke-Az @('role', 'assignment', 'list', '--assignee-object-id', $parsed.ToString(), '--all', '--include-inherited')
        if ($roles -isnot [System.Collections.IList]) { throw 'SRE role listing is incomplete.' }
        foreach ($assignment in $roles) {
            $scope = [string]$assignment.scope
            $definition = [string]$assignment.roleDefinitionId
            $roleId = ($definition -split '/')[-1]
            if ($roleId -iin $readers -and ($scope -ieq $groupId -or
                    $scope.StartsWith("$groupId/", [StringComparison]::OrdinalIgnoreCase))) { continue }
            # Azure SRE Agent may grant this default for alert lifecycle; accept it only at the owned subscription.
            if ($roleId -ieq '749f88d5-cbae-40b8-bcfc-e573ddc772fa' -and $scope -ieq "/subscriptions/$subscription") { continue }
            throw 'Unexpected SRE role or scope, including a possible repair grant; refuse configuration or verification.'
        }
        foreach ($reader in $readers) {
            $definition = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$reader"
            if (@($roles | Where-Object { $_.scope -ieq $groupId -and $_.roleDefinitionId -ieq $definition }).Count -ne 1) {
                throw 'Required production reader grant is missing or duplicated.'
            }
        }
    }
}

function Assert-CheckoutSreIdle {
    param([Parameter(Mandatory)][hashtable]$Connection)
    $hooks = Get-CheckoutSreList (Invoke-SreRequest $Connection GET '/api/v2/extendedAgent/hooks')
    if ($hooks.Count) { throw 'Unexpected SRE hooks may bypass approval.' }
    $threads = Get-CheckoutSreList (Invoke-SreRequest $Connection GET '/api/v1/threads')
    foreach ($thread in $threads) {
        $id = ([guid]$thread.id).ToString()
        $messages = Invoke-SreRequest $Connection GET "/api/v1/threads/$id/messages"
        if ($messages.state -cne 'Idle' -or $messages.value -isnot [System.Collections.IList] -or
            @($messages.value | Where-Object { Test-CheckoutSreMessageUnsettled $_ }).Count) {
            throw 'An SRE thread or approval is unsettled.'
        }
        $permissions = Invoke-SreRequest $Connection GET "/api/v2/threads/$id/permissions"
        if ($permissions -isnot [System.Collections.IDictionary] -or -not $permissions.Contains('allow') -or
            @($permissions.allow).Count) { throw 'Unsafe or unavailable thread permission overrides.' }
    }
}

function Get-CheckoutSreSpec {
    param([Parameter(Mandatory)][hashtable]$State)
    $followUp = $State['githubFollowUp']
    if (-not $followUp -or $followUp.repository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw 'ConfigureSre requires the exact GitHub repository.'
    }
    $tools = @($followUp.tools)
    Assert-CheckoutIssueTools $tools
    $instruction = Get-Content -LiteralPath (Join-Path $repository 'docs\agent-context\runbooks\checkout-copilot-investigator.md') -Raw
    $values = @{
        repository = $followUp.repository; owner = ($followUp.repository -split '/')[0]
        repo = ($followUp.repository -split '/')[1]; ownerToken = $State.ownerToken
        alertRuleId = $State.outputs.alertRuleId; workspaceCustomerId = $State.outputs.workspaceCustomerId
        readInvestigationGuidance = Get-CheckoutReadInstruction $State.outputs -IncidentInvestigator
        issueTools = ($tools -join ', ')
    }
    foreach ($key in $values.Keys) {
        if ([string]::IsNullOrWhiteSpace([string]$values[$key])) { throw "Missing investigator binding: $key." }
        $instruction = $instruction.Replace("{{$key}}", [string]$values[$key])
    }
    if ($instruction -match '\{\{[a-zA-Z]+\}\}') { throw 'Unresolved investigator binding.' }
    return @{
        investigator = @{ name = $customAgentName; properties = @{
                instructions = $instruction.Replace("`r`n", "`n")
                handoffDescription = 'Investigate the owned checkout latency alert; create one unassigned issue and stop for human review.'
                handoffs = @(); enableVanillaMode = $true; tools = @(Get-CheckoutReadTools); mcpTools = $tools
            } }
        plan = @{ name = $customAgentName; type = 'IncidentFilter'; properties = @{
                isEnabled = $true; agentMode = 'review'; handlingAgent = $customAgentName
                titleContains = $State.outputs.alertRuleName; mergeEnabled = $false
                azMonitorFilterSettings = @{ targetResourceType = 'Microsoft.OperationalInsights/workspaces'
                    targetResource = $State.outputs.workspaceId }
            } }
    }
}

function Assert-CheckoutSreAlert {
    param([Parameter(Mandatory)][hashtable]$State)
    $alert = Invoke-Az @('resource', 'show', '--ids', $State.outputs.alertRuleId, '--api-version', '2023-03-15-preview')
    if ($alert.id -ine $State.outputs.alertRuleId -or $alert.name -cne $State.outputs.alertRuleName -or
        $alert.tags.ownerToken -cne $State.ownerToken -or $alert.tags.demo -cne 'retailx-github-copilot' -or
        $alert.tags.managedBy -cne 'invoke-retailxgh-checkout' -or $alert.tags.environmentId -cne $State.environmentName -or
        @($alert.properties.scopes).Count -ne 1 -or $alert.properties.scopes[0] -ine $State.outputs.workspaceId) {
        throw 'Exact owned latency alert or workspace binding drifted.'
    }
    $workspace = Invoke-Az @('resource', 'show', '--ids', $State.outputs.workspaceId, '--api-version', '2023-09-01')
    if ($workspace.id -ine $State.outputs.workspaceId -or $workspace.tags.ownerToken -cne $State.ownerToken -or
        $workspace.tags.demo -cne 'retailx-github-copilot' -or
        $workspace.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
        $workspace.tags.environmentId -cne $State.environmentName -or
        $workspace.properties.customerId -ine $State.outputs.workspaceCustomerId) {
        throw 'Owned workspace or customer ID drifted.'
    }
}

function Assert-CheckoutSreReady {
    param([Parameter(Mandatory)][hashtable]$State, [switch]$DuringConfiguration)
    if ($State['pendingSre'] -or (-not $DuringConfiguration -and $State['sreConfigured'] -ne $true)) {
        throw 'SRE configuration is incomplete or has a pending write.'
    }
    $spec = Get-CheckoutSreSpec $State
    $connection = Get-CheckoutSafeSreConnection $State
    Assert-CheckoutSreRoles $State $connection
    Assert-CheckoutSreAlert $State
    Assert-CheckoutMcpProfile $State @($State.githubFollowUp.tools)
    Assert-CheckoutSreIdle $connection
    Assert-CheckoutApprovalPolicy (Invoke-SreRequest $connection GET '/api/v2/agent/settings/global') -IssueTools @($State.githubFollowUp.tools)
    $actual = Invoke-SreRequest $connection GET "/api/v2/extendedAgent/agents/$customAgentName"
    if (-not (Test-CheckoutSreExpected $actual $spec.investigator) -or
        ($actual.properties['hooks'] -and @($actual.properties['hooks']).Count) -or
        ($actual.properties['permissions'] -and @($actual.properties.permissions.allow).Count)) {
        throw 'Investigator instructions, issue tools, hooks or permissions drifted.'
    }
    $permissions = Invoke-SreRequest $connection GET "/api/v2/extendedAgent/$customAgentName/permissions"
    if ($permissions -isnot [System.Collections.IDictionary] -or -not $permissions.Contains('allow') -or
        @($permissions.allow).Count) { throw 'Investigator overrides are unsafe or unavailable.' }
    $plan = Invoke-SreRequest $connection GET "/api/v2/incidentManagement/incidentFilters/$customAgentName"
    if (-not (Test-CheckoutSreExpected $plan $spec.plan)) { throw 'Review-mode response plan drifted.' }
    $connectivity = Invoke-SreRequest $connection GET '/api/v2/incidentManagement/checkConnectivityDetailed'
    if ($connectivity.success -ne $true -or $connectivity.incidentType -cne 'AzMonitor') {
        throw 'Azure Monitor SRE intake is not connected.'
    }
    if (-not $State['readinessOwned'] -or $State.readinessOwned['agent'] -ne $true -or
        $State.readinessOwned['task'] -ne $true) {
        throw 'Daily readiness automation is not owned by this deployment; run ConfigureSre.'
    }
    $readinessDrift = Get-CheckoutReadinessDrift $State $connection
    if ($readinessDrift.Count) { throw "Daily readiness verification failed: $($readinessDrift -join ' ')" }
    return [pscustomobject]@{ Ready = $true; Agent = $customAgentName; AlertRuleId = $State.outputs.alertRuleId
        Status = 'Configuration verified; actual alert delivery and incident evidence require live rehearsal.' }
}

function Invoke-CheckoutConfigureSre {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string]$IssueRepository,
        [Parameter(Mandatory)][string[]]$IssueTools)
    if ($State['pendingSre']) { throw 'Observe the pending SRE operation; do not replay it.' }
    if ($State['activeFault'] -or $State['pendingArcCommand']) { throw 'Settle the active fault and guest operation first.' }
    Assert-CheckoutIssueTools $IssueTools
    if ($IssueRepository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw 'Repository must be owner/name.' }
    $connection = Get-CheckoutSafeSreConnection $State
    Assert-CheckoutSreRoles $State $connection
    Assert-CheckoutSreAlert $State
    Assert-CheckoutMcpProfile $State $IssueTools
    Assert-CheckoutSreIdle $connection
    Assert-CheckoutReadinessNoConflict -State $State -Connection $connection
    if ($State['readinessOwned'] -and $State.readinessOwned['agent'] -eq $true -and
        $State.readinessOwned['task'] -eq $true) {
        $readinessDrift = Get-CheckoutReadinessDrift $State $connection
        if ($readinessDrift.Count) {
            throw "Existing readiness automation needs reconciliation before SRE configuration; no configuration changed: $($readinessDrift -join ' ')"
        }
    }
    $State.githubFollowUp = @{ repository = $IssueRepository; tools = @($IssueTools) }
    $State.sreConfigured = $false
    Save-RetailState $State $statePath
    $spec = Get-CheckoutSreSpec $State
    Set-CheckoutApprovalPolicy -State $State -Connection $connection -IssueTools $IssueTools
    Invoke-CheckoutSreWrite $State $connection "/api/v2/extendedAgent/agents/$customAgentName" $spec.investigator
    Invoke-CheckoutSreWrite $State $connection "/api/v2/incidentManagement/incidentFilters/$customAgentName" $spec.plan
    Set-CheckoutReadinessAutomation -State $State -Connection $connection
    $null = Assert-CheckoutSreReady $State -DuringConfiguration
    $State.sreConfigured = $true
    Save-RetailState $State $statePath
    return [pscustomobject]@{ Status = 'SRE configuration verified'; Agent = $customAgentName
        Next = 'Keep the alert disabled until the separate readiness and routing gates pass.' }
}
