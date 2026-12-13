#Requires -Version 7.2
function Resolve-CheckoutAlertEmail {
    <#
    .SYNOPSIS
    Resolve the approved alert recipient for Preflight and Up without exposing it in errors.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Candidate)
    $resolved = if ($null -eq $Candidate) { '' } else { $Candidate.Trim() }
    if ($resolved -cnotmatch '^[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+$') {
        throw 'Provide the approved alert recipient privately in this provisioning session: set $env:RETAILTX_ALERT_EMAIL, or pass -AlertEmail for this invocation only. Do not commit, post, or save the address in a script, state file, or GitHub. The recipient is never inferred from the Azure sign-in.'
    }
    return $resolved
}

function Resolve-CheckoutLocation {
    param([hashtable]$Previous, [string]$Requested)
    if (-not $Previous) {
        if ($Requested) { return $Requested }
        return 'swedencentral'
    }
    $prefix = "rg-retailxgh-checkout-$($Previous.environmentName)-"
    if (-not $Previous.resourceGroupName.StartsWith($prefix, [StringComparison]::Ordinal)) {
        throw 'Saved resource group does not match the environment; retain state and reconcile.'
    }
    $saved = $Previous.resourceGroupName.Substring($prefix.Length)
    if ($saved -cnotmatch '^[a-z][a-z0-9]+$' -or
        ($Previous['location'] -and $Previous.location -cne $saved)) {
        throw 'Saved deployment location is inconsistent; retain state and reconcile.'
    }
    if ($Requested -and $Requested -cne $saved) {
        throw "This environment belongs to $saved, not $Requested. Run Down in the saved region before changing regions."
    }
    return $saved
}

function Assert-CheckoutFreshDeploymentHistory {
    $names = @($deploymentName, "rxgh-oba-reader-$EnvironmentName",
        "rxgh-monitor-settings-$EnvironmentName")
    $records = @(Invoke-Az @('deployment', 'sub', 'list') -TimeoutSeconds 60)
    if (@($records | Where-Object { $_.name -in $names }).Count) {
        throw 'Deployment history already exists for this environment without a matching ownership manifest. No deployment was submitted. Reconcile the old receipts with their owner, or use a new environment name. Never delete live resources or permissions just to bypass this check.'
    }
}

function Assert-CheckoutLatencyAlertSettled {
    <#
    .SYNOPSIS
    Block redeployment or cleanup while the last alert deployment is unsettled.
    #>
    param([Parameter(Mandatory)][hashtable]$State)
    if (-not $State['latencyAlertDeploymentName']) { return }
    if ($State.latencyAlertDeploymentName -cnotmatch '^checkout-latency-alert-[0-9a-f]{32}$') {
        throw 'Unexpected latency alert deployment receipt; retain state and reconcile.'
    }
    $deployment = Invoke-TokenRequest -Resource 'https://management.azure.com/' `
        -Uri "https://management.azure.com/subscriptions/$subscription/resourceGroups/$groupName/providers/Microsoft.Resources/deployments/$($State.latencyAlertDeploymentName)?api-version=2022-09-01" -AllowMissing
    if (-not $deployment) {
        throw 'Alert deployment receipt is missing; outcome is unknown. Retain state and do not replay.'
    }
    Assert-CheckoutDeploymentSettled $deployment
}

function Initialize-CheckoutLatencyAlert {
    <#
    .SYNOPSIS
    Deploy only the latency alert, retrying confirmed workspace propagation failures.
    #>
    param([Parameter(Mandatory)][hashtable]$State)
    $group = Invoke-Az @('group', 'show', '--name', $groupName)
    if ($group.tags.ownerToken -cne $State.ownerToken -or
        $group.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
        $group.tags.demo -cne 'retailx-github-copilot') {
        throw 'Latency alert deployment ownership mismatch.'
    }
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        $name = 'checkout-latency-alert-' + [guid]::NewGuid().ToString('N')
        $State.latencyAlertDeploymentName = $name
        Save-RetailState $State $statePath
        $arguments = @('deployment', 'group', 'create', '--resource-group', $groupName,
            '--name', $name, '--template-file', (Join-Path $repository 'infra\checkout\latency-alert.bicep'),
            '--parameters', "alertName=$($State.outputs.alertRuleName)", "location=$Location",
            "workspaceId=$($State.outputs.workspaceId)", "actionGroupId=$($State.outputs.actionGroupId)",
            "tags=$($group.tags | ConvertTo-Json -Compress)")
        $hint = "Inspect 'az deployment operation group list --resource-group $groupName --name $name'."
        try {
            $null = Invoke-Az $arguments -TimeoutSeconds 120
            return
        } catch {
            $failure = $_
            if ($failure.Exception -is [TimeoutException]) {
                throw [TimeoutException]::new("Latency alert deployment timed out; Azure outcome unknown. No retry was submitted. $hint", $failure.Exception)
            }
            # Each attempt has a fresh receipt; a CLI failure cannot reuse historical failed operations.
            $deployment = Invoke-Az @('deployment', 'group', 'show',
                '--resource-group', $groupName, '--name', $name) -TimeoutSeconds 30
            if ($deployment.properties.provisioningState -cne 'Failed') {
                throw [InvalidOperationException]::new("Latency alert deployment outcome is not confirmed Failed. No retry was submitted. $hint", $failure.Exception)
            }
            $operations = @(Invoke-Az @('deployment', 'operation', 'group', 'list',
                '--resource-group', $groupName, '--name', $name) -TimeoutSeconds 30)
            $failed = @($operations | Where-Object { $_.properties.provisioningState -ceq 'Failed' })
            $unsettled = @($operations | Where-Object { $_.properties.provisioningState -notin @('Succeeded', 'Failed', 'Canceled') })
            $retryable = $failed.Count -eq 1 -and $unsettled.Count -eq 0
            if ($retryable) {
                $operation = $failed[0].properties
                $errorDetails = $operation.statusMessage
                if ($errorDetails -is [string]) {
                    $errorDetails = $errorDetails | ConvertFrom-Json -AsHashtable
                }
                $errorDetails = if ($errorDetails -is [System.Collections.IDictionary]) { $errorDetails['error'] }
                $retryable = $operation.targetResource.resourceType -ceq 'Microsoft.Insights/scheduledQueryRules' -and
                    $operation.targetResource.resourceName -ceq $State.outputs.alertRuleName -and
                    $errorDetails -is [System.Collections.IDictionary] -and $errorDetails['code'] -ceq 'BadRequest' -and
                    $errorDetails['message'] -cmatch '^The workspace could not be found(?: Activity ID: [0-9a-fA-F-]+\.?)?$' -and
                    -not $errorDetails['details']
            }
            if (-not $retryable) {
                throw [InvalidOperationException]::new("Latency alert deployment failed; not a confirmed workspace propagation error. $hint", $failure.Exception)
            }
            if ($attempt -eq 6) {
                throw [InvalidOperationException]::new("Latency alert workspace remained unavailable after six attempts. Owned state is retained. $hint", $failure.Exception)
            }
            Write-Warning "Azure Monitor cannot yet find the provisioned workspace. Retrying only the latency alert in 15 seconds (attempt $attempt of 6)."
            Start-Sleep -Seconds 15
        }
    }
}
