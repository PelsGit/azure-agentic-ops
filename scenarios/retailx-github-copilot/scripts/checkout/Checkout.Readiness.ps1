#Requires -Version 7.2
<# Read-only pre-peak readiness brief: an SRE custom agent run by a Review-mode scheduled task. #>

function Get-CheckoutReadinessSpec {
    param([Parameter(Mandatory)][hashtable]$State)
    $name = "$customAgentName-readiness"
    return @{
        agentName = $name; taskName = $name
        # Daily at 05:00 UTC (07:00 CEST, 06:00 CET), before stores open.
        schedule = '0 5 * * *'
        tools = @(Get-CheckoutReadTools)
        instruction = Get-CheckoutReadinessInstruction $State
        prompt = "Produce the checkout pre-peak readiness brief for environment $EnvironmentName now. " +
            'Follow your instructions exactly; observe and recommend only, never change anything.'
        description = "Daily read-only checkout readiness brief for $EnvironmentName."
    }
}

function Get-CheckoutReadinessInstruction {
    param([Parameter(Mandatory)][hashtable]$State)
    $groupId = "/subscriptions/$subscription/resourceGroups/$groupName"
    $workspaceGuid = [guid]::Empty
    if (-not [guid]::TryParse([string]$State.outputs.workspaceCustomerId, [ref]$workspaceGuid) -or
        $workspaceGuid -eq [guid]::Empty -or
        $State.outputs.webAppName -cnotmatch "^app-rxgh-checkout-$([regex]::Escape($EnvironmentName))-[a-z0-9]+$" -or
        $State.outputs.alertRuleId -ine "$groupId/providers/Microsoft.Insights/scheduledQueryRules/alert-rxgh-checkout-latency-$EnvironmentName") {
        throw 'Readiness workspace, app or alert binding is invalid.'
    }
    if ($State['enableArc'] -and
        ($State.outputs.arcMachineId -ine "$groupId/providers/Microsoft.HybridCompute/machines/arc-rxgh-erp-$EnvironmentName" -or
            $State.outputs.serviceAlertRuleId -ine "$groupId/providers/Microsoft.Insights/scheduledQueryRules/alert-rxgh-checkout-service-$EnvironmentName" -or
            $State.ownerToken -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$')) {
        throw 'Readiness Arc or service alert binding is invalid.'
    }
    $text = Get-Content -LiteralPath (Join-Path $repository 'docs\agent-context\runbooks\checkout-readiness.md') -Raw
    $text = $text.Replace("`r`n", "`n")
    $arc = [bool]($State['enableArc'])
    $text = if ($arc) { $text -replace '(?m)^<!-- arc:(start|end) -->\n', '' }
        else { $text -replace '(?s)<!-- arc:start -->\n.*?<!-- arc:end -->\n', '' }
    $values = @{
        environmentName = $EnvironmentName; subscriptionId = $subscription; resourceGroupName = $groupName
        webAppName = $State.outputs.webAppName; workspaceCustomerId = $State.outputs.workspaceCustomerId
        latencyAlertRuleId = $State.outputs.alertRuleId
        readInvestigationGuidance = (Get-CheckoutReadInstruction $State.outputs -WithServiceLogs:$arc) -replace
            'Only the exact\s+configured GitHub issue operations may write, and they run without a card\.',
            'No GitHub operations are authorized.'
    }
    if ($arc) {
        $values.arcMachineId = $State.outputs.arcMachineId
        $values.serviceAlertRuleId = $State.outputs.serviceAlertRuleId
        $values.ownerToken = $State.ownerToken
    }
    foreach ($key in $values.Keys) {
        if ([string]::IsNullOrWhiteSpace([string]$values[$key])) { throw "Readiness brief is missing $key." }
        $text = $text.Replace("{{$key}}", [string]$values[$key])
    }
    if ($text -match '\{\{[a-zA-Z]+\}\}' -or $text.Contains('<!-- arc:')) { throw 'Readiness brief has unresolved configuration.' }
    return $text.Trim()
}

function Get-CheckoutReadinessAgentDrift {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Connection)
    $spec = Get-CheckoutReadinessSpec $State
    $problems = [Collections.Generic.List[string]]::new()
    $agent = Invoke-SreRequest $Connection GET "/api/v2/extendedAgent/agents/$($spec.agentName)" -AllowMissing
    if (-not $agent -or -not $agent['properties']) {
        $problems.Add("Readiness agent $($spec.agentName) is missing. Run ConfigureSre.")
    } else {
        $tools = @($agent.properties['tools'] | Sort-Object -CaseSensitive) -join ','
        if ($agent.properties['tools'] -isnot [System.Collections.IList] -or
            -not $agent.properties.ContainsKey('mcpTools') -or
            -not $agent.properties.ContainsKey('connectors') -or
            -not $agent.properties.ContainsKey('agentsAsTools') -or
            -not $agent.properties.ContainsKey('commonTools') -or
            $tools -cne (($spec.tools | Sort-Object -CaseSensitive) -join ',') -or
            @($agent.properties['mcpTools'] | Where-Object { $null -ne $_ }).Count -or
            @($agent.properties['connectors'] | Where-Object { $null -ne $_ }).Count -or
            @($agent.properties['agentsAsTools'] | Where-Object { $null -ne $_ }).Count -or
            @($agent.properties['commonTools'] | Where-Object { $null -ne $_ }).Count -or
            @($agent.properties['handoffs'] | Where-Object { $null -ne $_ }).Count -or
            @($agent.properties['hooks'] | Where-Object { $null -ne $_ }).Count -or
            ($agent.properties['permissions'] -and @($agent.properties.permissions['allow']).Count) -or
            $agent.properties['enableSkills'] -ne $false) {
            $problems.Add("Readiness agent $($spec.agentName) must have only read-only tools.")
        }
        if ("$($agent.properties['instructions'])".Replace("`r`n", "`n").Trim() -cne $spec.instruction) {
            $problems.Add("Readiness agent $($spec.agentName) instructions drifted.")
        }
    }
    $permissions = Invoke-SreRequest $Connection GET "/api/v2/extendedAgent/$($spec.agentName)/permissions" -AllowMissing
    if ($permissions -isnot [System.Collections.IDictionary] -or -not $permissions.Contains('allow') -or
        @($permissions.allow).Count) { $problems.Add('Readiness agent permissions are unsafe or unavailable.') }
    return , $problems.ToArray()
}

function Get-CheckoutReadinessDrift {
    <# Returns the differences between the live readiness agent/task and the expected read-only Review-mode spec. #>
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Connection)
    $spec = Get-CheckoutReadinessSpec $State
    $problems = [Collections.Generic.List[string]]::new()
    foreach ($problem in (Get-CheckoutReadinessAgentDrift $State $Connection)) { $problems.Add($problem) }
    $task = Invoke-SreRequest $Connection GET "/api/v2/extendedAgent/scheduledtasks/$($spec.taskName)" -AllowMissing
    if (-not $task -or -not $task['properties']) {
        $problems.Add("Readiness scheduled task $($spec.taskName) is missing. Run ConfigureSre.")
    } else {
        $properties = $task.properties
        if ($properties['agent'] -cne $spec.agentName -or $properties['cronExpression'] -cne $spec.schedule -or
            $properties['agentPrompt'] -cne $spec.prompt) {
            $problems.Add("Readiness scheduled task $($spec.taskName) agent, schedule or prompt drifted.")
        }
        if ($properties['agentMode'] -ine 'Review') {
            $problems.Add("Readiness scheduled task $($spec.taskName) is not in Review mode.")
        }
        if ($properties['status'] -cne 'Active') {
            $problems.Add("Readiness scheduled task $($spec.taskName) is paused or disabled.")
        }
        if ($null -ne $properties['notificationChannel'] -or $null -ne $properties['endTime'] -or
            $null -ne $properties['maxExecutions'] -or $null -ne $properties['executionContext']) {
            $problems.Add("Readiness scheduled task $($spec.taskName) has unexpected delivery or execution settings.")
        }
        if ($properties['status'] -ceq 'Failed') {
            $problems.Add("Readiness scheduled task $($spec.taskName) failed repeatedly; inspect its runs.")
        }
    }
    return , $problems.ToArray()
}

function Set-CheckoutReadinessAutomation {
    param([Parameter(Mandatory)][hashtable]$Connection, [Parameter(Mandatory)][hashtable]$State)
    Assert-CheckoutAgentMode $State
    $spec = Get-CheckoutReadinessSpec $State
    $agentBody = @{ name = $spec.agentName; properties = @{
            instructions = $spec.instruction
            handoffDescription = 'Produce the read-only checkout readiness brief. Never changes anything.'
            handoffs = @(); enableVanillaMode = $true; enableSkills = $false
            tools = $spec.tools; mcpTools = @(); connectors = @(); agentsAsTools = @(); commonTools = @() } }
    $agentExpected = @{ name = $spec.agentName; properties = @{
            instructions = $spec.instruction; handoffDescription = $agentBody.properties.handoffDescription
            handoffs = @(); enableVanillaMode = $true; enableSkills = $false
            mcpTools = @(); connectors = @(); agentsAsTools = @(); commonTools = @() } }
    $taskBody = @{ name = $spec.taskName; type = 'ScheduledTask'; tags = @(); properties = @{
            description = $spec.description; cronExpression = $spec.schedule
            agentPrompt = $spec.prompt; agent = $spec.agentName; agentMode = 'review'; status = 'Active'
            notificationChannel = $null; endTime = $null; maxExecutions = $null; executionContext = $null } }
    $taskExpected = @{ name = $spec.taskName; type = 'ScheduledTask'; properties = @{
            description = $spec.description; cronExpression = $spec.schedule; agentPrompt = $spec.prompt
            agent = $spec.agentName; agentMode = 'review'; status = 'Active'
            notificationChannel = $null; endTime = $null; maxExecutions = $null; executionContext = $null } }
    Assert-CheckoutReadinessNoConflict -State $State -Connection $Connection
    Invoke-CheckoutReadinessWrite $State $Connection 'agent' "/api/v2/extendedAgent/agents/$($spec.agentName)" $agentBody $agentExpected
    $agentDrift = Get-CheckoutReadinessAgentDrift $State $Connection
    if ($agentDrift.Count) { throw "Readiness agent did not verify; task was not created: $($agentDrift -join ' ')" }
    Invoke-CheckoutReadinessWrite $State $Connection 'task' "/api/v2/extendedAgent/scheduledtasks/$($spec.taskName)" $taskBody $taskExpected
    $drift = Get-CheckoutReadinessDrift $State $Connection
    if ($drift.Count) { throw "Readiness automation was written but did not verify: $($drift -join ' ')" }
}

function Assert-CheckoutReadinessNoConflict {
    param([hashtable]$State, [hashtable]$Connection)
    $spec = Get-CheckoutReadinessSpec $State
    $tasks = Get-CheckoutSreList (Invoke-SreRequest $Connection GET '/api/v2/extendedAgent/scheduledtasks')
    if (@($tasks | Where-Object {
                $_.name -cne $spec.taskName -and
                ($_.name -ceq 'Retailx daily health check' -or
                    $_.properties.agent -ceq 'retailx-checkout-daily-health')
            }).Count) {
        throw 'A manually configured Retailx daily health check already exists. Reconcile it before configuring another; no task was changed.'
    }
    foreach ($entry in @(
            @{ kind = 'agent'; path = "/api/v2/extendedAgent/agents/$($spec.agentName)" },
            @{ kind = 'task'; path = "/api/v2/extendedAgent/scheduledtasks/$($spec.taskName)" })) {
        $current = Invoke-SreRequest $Connection GET $entry.path -AllowMissing
        $owned = $State['readinessOwned'] -and $State.readinessOwned[$entry.kind] -eq $true
        if ($current -and -not $owned) {
            throw "Readiness $($entry.kind) already exists without ownership evidence; refusing adoption."
        }
        if (-not $current -and $owned) {
            throw "Owned readiness $($entry.kind) is missing; inspect and reconcile it before creating another."
        }
    }
}

function Invoke-CheckoutReadinessWrite {
    param([hashtable]$State, [hashtable]$Connection, [string]$Kind, [string]$Path,
        [hashtable]$Payload, [hashtable]$Expected)
    if ($State['pendingSre']) { throw 'An earlier SRE write is unresolved; observe it instead of replaying.' }
    $current = Invoke-SreRequest $Connection GET $Path -AllowMissing
    $owned = $State['readinessOwned'] -and $State.readinessOwned[$Kind] -eq $true
    if ($current) {
        if (-not $owned) { throw "Readiness $Kind already exists without ownership evidence; refusing adoption." }
        if (-not (Test-CheckoutSreExpected $current $Expected)) {
            throw "Owned readiness $Kind drifted; inspect and reconcile it without overwriting."
        }
        return
    }
    if ($owned) { throw "Owned readiness $Kind is missing; inspect and reconcile it before creating another." }
    $State.pendingSre = @{ kind = 'readiness'; component = $Kind; path = $Path; expected = $Expected
        startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o') }
    Save-RetailState $State $statePath
    $null = Invoke-SreRequest $Connection PUT $Path $Payload -IfNoneMatch
    $null = Complete-CheckoutSreObservation $State
}
