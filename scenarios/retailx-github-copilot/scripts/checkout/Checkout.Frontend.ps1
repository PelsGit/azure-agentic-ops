#Requires -Version 7.2

function Assert-CheckoutFrontendSettled {
    param([Parameter(Mandatory)][hashtable]$State)
    if ($null -ne $State['pendingFrontend'] -and
        ($State['pendingFrontend'] -isnot [bool] -or $State['pendingFrontend'])) {
        throw 'Frontend publication is unsettled. Run ObserveFrontend; preserve the journal and ZIP, and do not replay the upload.'
    }
    if ($State.ContainsKey('pendingFrontendRecreate')) {
        throw 'Frontend recreation is in progress. Run RecreateFrontend again to observe and finish it.'
    }
}

function Test-CheckoutFrontendTags {
    param([Parameter(Mandatory)][hashtable]$State, $Tags)
    return ($null -ne $Tags -and $Tags.ownerToken -ceq $State.ownerToken -and
        $Tags.demo -ceq 'retailx-github-copilot' -and $Tags.managedBy -ceq 'invoke-retailxgh-checkout' -and
        $Tags.environmentId -ceq $State.environmentName -and $Tags.component -ceq 'checkout-web')
}

function Invoke-CheckoutFrontendRecreate {
    <#
    .SYNOPSIS
    Replace only the owned checkout web app to retire an unsettled frontend upload.
    .DESCRIPTION
    Deleting the site removes its Kudu deployment storage, so the unconfirmed upload can no
    longer apply. The site is redeployed from infra/checkout/frontend-site.bicep with the same
    name, plan, subnet, settings and tags. The SRE agent, Arc host, alerts and workbook are not
    touched. The journal key pendingFrontendRecreate makes reruns observe and finish the
    original operation: an existing site is never deleted twice.
    .PARAMETER State
    The current scenario ownership journal.
    .PARAMETER ShouldProcess
    Returns $true when the caller approved the replacement.
    .OUTPUTS
    System.Management.Automation.PSCustomObject
    #>
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][scriptblock]$ShouldProcess)
    $resuming = $State.ContainsKey('pendingFrontendRecreate')
    if ($State['pendingFrontend'] -isnot [bool] -or (-not $State.pendingFrontend -and -not $resuming)) {
        throw 'RecreateFrontend only retires an unsettled frontend upload; none is journaled. Use PublishFrontend.'
    }
    foreach ($key in @('pendingSre', 'pendingArcCommand', 'pendingArcBootstrap', 'pendingArcMonitoring',
            'pendingAlertEnable', 'pendingGroupDelete', 'activeFault')) {
        if ($State[$key]) { throw "Another operation is active or unsettled ($key); reconcile it first." }
    }
    $base = "/subscriptions/$subscription/resourceGroups/$groupName"
    $appName = $State.outputs.webAppName
    if ($State.schemaVersion -ne 2 -or $State.scenario -cne 'retailx-github-copilot' -or
        $State.subscriptionId -ine $subscription -or $State.resourceGroupName -cne $groupName -or
        $State.outputs.resourceGroupId -ine $base -or $State.phase -cnotin @('deployed', 'ready-pending-telemetry') -or
        $appName -cnotmatch "^app-rxgh-checkout-$([regex]::Escape($State.environmentName))-[a-z0-9]{6}$") {
        throw 'Frontend ownership coordinates do not match the saved scenario; retain the journal.'
    }
    $group = Invoke-Az @('group', 'show', '--name', $groupName) -TimeoutSeconds 60
    if ($group.name -cne $groupName -or $group.tags.ownerToken -cne $State.ownerToken -or
        $group.tags.demo -cne 'retailx-github-copilot' -or $group.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
        $group.tags.environmentId -cne $State.environmentName) {
        throw 'Resource group is not owned by this lifecycle; refusing.'
    }
    $appId = "$base/providers/Microsoft.Web/sites/$appName"
    $findSite = { @(Invoke-Az @('webapp', 'list', '--resource-group', $groupName, '--query', "[?name=='$appName']") -TimeoutSeconds 60) }

    if ($resuming) {
        $journal = $State.pendingFrontendRecreate
        if ($journal -isnot [System.Collections.IDictionary] -or -not (Test-CheckoutFrontendTags $State $journal['tags']) -or
            $journal['deploymentName'] -cnotmatch "^rxgh-frontend-$([regex]::Escape($State.environmentName))-\d{14}$") {
            throw 'Unrecognized frontend recreation journal; preserve it and inspect manually.'
        }
        if (-not (& $ShouldProcess "Observe and finish recreating $appName")) { return }
    } else {
        $app = Invoke-Az @('webapp', 'show', '--resource-group', $groupName, '--name', $appName) -TimeoutSeconds 60
        if ($app.id -ine $appId -or -not (Test-CheckoutFrontendTags $State $app.tags)) {
            throw 'Frontend resource identity or ownership does not match the journal; refusing.'
        }
        if (-not (& $ShouldProcess "Delete and redeploy $appName to retire the unsettled upload")) { return }
        $tags = @{}
        foreach ($property in $app.tags.GetEnumerator()) { $tags[$property.Key] = [string]$property.Value }
        $started = [DateTimeOffset]::UtcNow
        $State.pendingFrontendRecreate = @{ tags = $tags; startedAtUtc = $started.ToString('o')
            deploymentName = "rxgh-frontend-$($State.environmentName)-$($started.ToString('yyyyMMddHHmmss'))" }
        Save-RetailState $State $statePath
    }
    $recreateName = $State.pendingFrontendRecreate.deploymentName
    $getRecord = { @(Invoke-Az @('deployment', 'group', 'list', '--resource-group', $groupName,
                '--query', "[?name=='$recreateName'].properties.provisioningState") -TimeoutSeconds 60) }

    $record = @(& $getRecord)
    $sites = @(& $findSite)
    if ($sites.Count -and -not $record.Count) {
        # No replacement was submitted for this attempt, so the remaining site is the original.
        if (-not (Test-CheckoutFrontendTags $State $sites[0].tags)) { throw 'The remaining site is not owned by this lifecycle; refusing.' }
        $null = Invoke-Az @('webapp', 'delete', '--resource-group', $groupName, '--name', $appName,
            '--keep-empty-plan') -TimeoutSeconds 300
        $sites = @(& $findSite)
        if ($sites.Count) { throw 'Deletion of the original site is not yet verified. Run RecreateFrontend again to observe.' }
    }
    if ($record.Count -and $record[0] -cin @('Accepted', 'Running', 'Deploying', 'Updating')) {
        throw 'The replacement deployment is still running. Run RecreateFrontend again to observe it.'
    }
    if ($sites.Count -and $record[0] -cne 'Succeeded') {
        throw "The replacement deployment ended as '$($record[0])' but left a site. Inspect it in the portal; the journal is retained."
    }
    if (-not $sites.Count) {
        $parameters = @{
            '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
            contentVersion = '1.0.0.0'
            parameters = @{
                name = @{ value = $appName }; location = @{ value = $Location }
                tags = @{ value = $State.pendingFrontendRecreate.tags }
                planName = @{ value = "asp-retailxgh-checkout-$($State.environmentName)" }
                vnetName = @{ value = "vnet-retailxgh-checkout-$($State.environmentName)-cloud" }
                appInsightsName = @{ value = "appi-retailxgh-checkout-$($State.environmentName)" }
                backendIp = @{ value = '10.61.0.10' }
            }
        }
        $parameterFile = Join-Path $stateDirectory 'frontend-recreate.parameters.json'
        Set-Content -LiteralPath $parameterFile -Value ($parameters | ConvertTo-Json -Depth 10) -Encoding utf8NoBOM
        try {
            $null = Invoke-Az @('deployment', 'group', 'create', '--resource-group', $groupName, '--name', $recreateName,
                '--template-file', (Join-Path $repository 'infra\checkout\frontend-site.bicep'),
                '--parameters', "@$parameterFile") -TimeoutSeconds 1200
        } finally { Remove-Item -LiteralPath $parameterFile -Force -ErrorAction SilentlyContinue }
    }

    $app = Invoke-Az @('webapp', 'show', '--resource-group', $groupName, '--name', $appName) -TimeoutSeconds 60
    $record = @(Invoke-Az @('deployment', 'group', 'list', '--resource-group', $groupName,
            '--query', "[?name=='$recreateName'].properties.provisioningState") -TimeoutSeconds 60)
    if ($app.id -ine $appId -or -not (Test-CheckoutFrontendTags $State $app.tags) -or
        -not ($record.Count -and $record[0] -ceq 'Succeeded')) {
        throw 'The replacement site is not verified. Run RecreateFrontend again to observe; do not replay manually.'
    }
    $State.Remove('pendingFrontendRecreate')
    $State.pendingFrontend = $false
    $State.phase = 'deployed'
    $State.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    Save-RetailState $State $statePath
    return [pscustomobject]@{
        status = 'Recreated'; webAppName = $appName
        next = 'Run PublishFrontend, then Invoke-CheckoutDeployIdentity.ps1 Grant and Check; the site-scoped deploy role was removed with the old site.'
    }
}

function Get-CheckoutFrontendObservation {
    <#
    .SYNOPSIS
    Observe an unresolved frontend publication without replaying it.
    .DESCRIPTION
    Checks the owned App Service and returns a bounded summary of deployment history.
    The legacy journal has no attempt ID or source digest, so this observation cannot
    attribute a deployment to the original upload or settle the ownership state.
    .PARAMETER State
    The current scenario ownership journal.
    .EXAMPLE
    Get-CheckoutFrontendObservation -State $state
    .OUTPUTS
    System.Management.Automation.PSCustomObject
    .NOTES
    Deployment status and application health alone do not prove source provenance.
    #>
    param([Parameter(Mandatory)][hashtable]$State)
    if ($null -eq $State['pendingFrontend'] -or
        ($State['pendingFrontend'] -is [bool] -and $State['pendingFrontend'] -eq $false)) {
        return [pscustomobject]@{ status = 'NoPendingFrontend'; stateChanged = $false }
    }
    if ($State.pendingFrontend -isnot [bool]) {
        throw 'Unrecognized frontend journal format; preserve it and use its matching observer. No state was changed.'
    }

    $base = "/subscriptions/$subscription/resourceGroups/$groupName"
    if ($State.schemaVersion -ne 2 -or $State.scenario -cne 'retailx-github-copilot' -or
        $State.subscriptionId -ine $subscription -or $State.resourceGroupName -cne $groupName -or
        $State.outputs.resourceGroupId -ine $base -or
        $State.outputs.webAppName -cnotmatch "^app-rxgh-checkout-$([regex]::Escape($State.environmentName))-[a-z0-9]{6}$") {
        throw 'Frontend ownership coordinates do not match the saved scenario; retain the journal.'
    }
    $appId = "$base/providers/Microsoft.Web/sites/$($State.outputs.webAppName)"
    $group = Invoke-Az @('group', 'show', '--name', $groupName) -TimeoutSeconds 60
    $app = Invoke-Az @('webapp', 'show', '--resource-group', $groupName, '--name', $State.outputs.webAppName) -TimeoutSeconds 60
    foreach ($resource in @($group, $app)) {
        if ($resource.tags.ownerToken -cne $State.ownerToken -or
            $resource.tags.demo -cne 'retailx-github-copilot' -or
            $resource.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $resource.tags.environmentId -cne $State.environmentName) {
            throw 'Frontend resource ownership does not match the journal; no observation was accepted.'
        }
    }
    if ($group.name -cne $groupName -or $app.id -ine $appId -or
        $app.tags['component'] -cne 'checkout-web') {
        throw 'Frontend resource identity does not match the journal.'
    }
    $reconciliation = 'This journal recorded no original deployment ID, submission time or package digest. Retain pendingFrontend and the ZIP; obtain a trustworthy original submission receipt binding the exact deployment to the ZIP digest, plus provider-side evidence of the deployed source. If unavailable, run RecreateFrontend to replace only the owned web app; do not replay Up or upload.'
    try {
        $deployments = @(Invoke-Az @('webapp', 'log', 'deployment', 'list', '--resource-group', $groupName,
                '--name', $State.outputs.webAppName) -TimeoutSeconds 60)
    } catch {
        return [pscustomobject]@{
            status = 'Blocked'; stateChanged = $false; phase = $State.phase
            history = 'Unavailable; check read access, DNS and connectivity before observing again.'
            reconciliation = $reconciliation
        }
    }
    $valid = @($deployments | Where-Object {
            $_ -is [System.Collections.IDictionary] -and $_.Contains('status') -and
            $_.Contains('active') -and ($_.status -is [int] -or $_.status -is [long]) -and $_.active -is [bool]
        })
    $activeSuccessful = @($valid | Where-Object { $_.status -eq 4 -and $_.active -eq $true }).Count
    $unsettled = @($valid | Where-Object { $_.status -in @(0, 1, 2) }).Count

    return [pscustomobject]@{
        status = 'Blocked'
        stateChanged = $false
        phase = $State.phase
        activeSuccessfulDeployments = $activeSuccessful
        nonterminalDeployments = $unsettled
        historyResponseMalformed = ($valid.Count -ne $deployments.Count)
        observation = 'Deployment history is diagnostic only; uniqueness, status and health do not prove this upload or its source.'
        reconciliation = $reconciliation
    }
}
