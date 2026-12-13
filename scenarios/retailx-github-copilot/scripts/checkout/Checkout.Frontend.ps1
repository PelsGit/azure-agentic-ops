#Requires -Version 7.2

function Assert-CheckoutFrontendSettled {
    param([Parameter(Mandatory)][hashtable]$State)
    if ($null -ne $State['pendingFrontend'] -and
        ($State['pendingFrontend'] -isnot [bool] -or $State['pendingFrontend'])) {
        throw 'Frontend publication is unsettled. Run ObserveFrontend; preserve the journal and ZIP, and do not replay the upload.'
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
    $reconciliation = 'This journal recorded no original deployment ID, submission time or package digest. Retain pendingFrontend and the ZIP; obtain a trustworthy original submission receipt binding the exact deployment to the ZIP digest, plus provider-side evidence of the deployed source. If unavailable, arrange a separately reviewed reconciliation; do not replay Up or upload.'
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
