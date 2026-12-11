#Requires -Version 7.2
<#
.SYNOPSIS
Provision a scenario-owned, environment-bound GitHub deployment identity.
.DESCRIPTION
Requires the separately owned scenario checkout lifecycle receipt. Never changes GitHub.
Provision journals each Azure write before submitting it once. Remove journals
each owned deletion and reverses the completed provisioning steps. Observe only
reads Azure; resource visibility or absence alone does not settle an unknown
provider operation. An unknown outcome is never resubmitted.
Check verifies the identity, federation and grants and emits environment variables.
Remove both stage identities before checkout teardown. Preserve the checkout
receipt and completed identity journals. Provision and Remove are blocked
until the shared target fencing and write-ahead protocol is implemented.
Exact-head tests target the demo app before merge, not a production release.
.NOTES
Cleanup deletes only completed owned steps, in reverse order. Observe does not
clear a pending operation, even when the expected resource is visible or absent.
Foreign grants, identity,
federation or role drift block cleanup. The lifecycle must retain these journals
and refuse estate teardown until cleanup and the shared target journal settle.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('Provision', 'Observe', 'Check', 'Remove')][string]$Action,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][ValidateSet('test', 'prod')][string]$Stage,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9]{2,11}$')][string]$EnvironmentName,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')][string]$Repository
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($Action -cin @('Provision', 'Remove')) {
    throw 'Identity writes are blocked until the shared demo target lease and durable attempt journal exist.'
}
Import-Module (Join-Path $PSScriptRoot '..\..\..\scripts\Azure.Common.psm1') -Force
if ($SubscriptionId -eq [guid]::Empty) { throw 'A subscription is required.' }
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$issuer = 'https://token.actions.githubusercontent.com'
$audience = 'api://AzureADTokenExchange'
$ghEnvironment = "retailx-copilot-$Stage"
$subject = "repo:${Repository}:environment:$ghEnvironment"
$stageName = $EnvironmentName
$directory = Join-Path $root ".azure/retailx-github-copilot/$stageName"
$journalPath = Join-Path $directory "github-$Stage-identity.json"
$legacyPath = Join-Path $directory 'github-deploy-identity.json'
$lockPath = Join-Path $directory "github-$Stage-identity.lock"
$webActions = @('Microsoft.Web/sites/read', 'Microsoft.Web/sites/config/read',
    'Microsoft.Web/sites/config/write', 'Microsoft.Web/sites/config/list/action')
$groupActions = @('Microsoft.Resources/subscriptions/resourceGroups/read')
$steps = @('identity', 'federation', 'webRole', 'groupRole', 'webGrant', 'groupGrant')

function Invoke-Az {
    param([Parameter(Mandatory)][string[]]$Arguments)
    Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments $Arguments -TimeoutSeconds 120
}

function Assert-LifecycleEstate {
    param([Parameter(Mandatory)][string]$Name)
    $path = Join-Path $root ".azure/retailx-github-copilot/$Name/checkout-state.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing $Name checkout lifecycle receipt." }
    $state = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    if ($state['schemaVersion'] -ne 2 -or $state['scenario'] -cne 'retailx-github-copilot' -or
        $state['environmentName'] -cne $Name -or $state['subscriptionId'] -ine $SubscriptionId.ToString() -or
        $state['phase'] -cne 'ready-pending-telemetry' -or
        $state['location'] -cnotmatch '^[a-z][a-z0-9]{1,39}$' -or
        $state['ownerToken'] -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$' -or
        $state['resourceGroupName'] -cne "rg-retailxgh-checkout-$Name-$($state.location)" -or
        $state['outputs']['webAppName'] -cnotmatch "^app-rxgh-checkout-$Name-[a-z0-9]{6}$") {
        throw 'Checkout lifecycle receipt is incomplete or inconsistent.'
    }
    foreach ($key in @('pendingFrontend', 'pendingGroupDelete', 'pendingCleanup', 'pendingSre',
            'pendingArcCommand', 'pendingArcBootstrap', 'pendingArcMonitoring', 'pendingAlertEnable')) {
        $pending = $state[$key]
        if ($null -ne $pending -and ($pending -isnot [bool] -or $pending -ne $false)) {
            throw 'Checkout lifecycle has an unsettled or unrecognized mutation.'
        }
    }
    $groupId = "/subscriptions/$SubscriptionId/resourceGroups/$($state.resourceGroupName)"
    $appId = "$groupId/providers/Microsoft.Web/sites/$($state.outputs.webAppName)"
    $deployment = Invoke-Az @('deployment', 'sub', 'show', '--name', "retailxgh-checkout-$Name")
    if ($deployment.properties.provisioningState -cne 'Succeeded' -or
        $deployment.properties.parameters.ownerToken.value -cne $state.ownerToken -or
        $deployment.properties.parameters.environmentName.value -cne $Name -or
        $deployment.properties.outputs.webAppName.value -cne $state.outputs.webAppName -or
        $deployment.properties.outputs.resourceGroupId.value -ine $groupId) {
        throw 'Azure deployment receipt does not match the retained lifecycle receipt.'
    }
    $group = Invoke-Az @('group', 'show', '--name', $state.resourceGroupName)
    $app = Invoke-Az @('webapp', 'show', '--resource-group', $state.resourceGroupName,
        '--name', $state.outputs.webAppName)
    foreach ($resource in @($group, $app)) {
        if ($resource.tags.demo -cne 'retailx-github-copilot' -or
            $resource.tags.managedBy -cne 'invoke-retailxgh-checkout' -or
            $resource.tags.environmentId -cne $Name -or $resource.tags.ownerToken -cne $state.ownerToken) {
            throw 'Live resource tags do not match the lifecycle receipt.'
        }
    }
    if ($group.id -ine $groupId -or $app.id -ine $appId -or $app.tags.component -cne 'checkout-web') {
        throw 'Live group or checkout App Service does not match the receipt.'
    }
    return @{ name = $Name; state = $state; groupId = $groupId; appId = $appId }
}

function Assert-IdentityReceipt {
    param([Parameter(Mandatory)][hashtable]$Journal, [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][string]$TenantId)
    if ($Journal['schemaVersion'] -ne 1 -or $Journal['scenario'] -cne 'retailx-github-copilot' -or
        $Journal['stage'] -cne $Stage -or $Journal['repository'] -cne $Repository -or
        $Journal['subject'] -cne $subject -or $Journal['subscriptionId'] -ine $SubscriptionId.ToString() -or
        $Journal['tenantId'] -ine $TenantId -or $Journal['groupId'] -ine $Target.groupId -or
        $Journal['groupName'] -cne $Target.state.resourceGroupName -or
        $Journal['location'] -cne $Target.state.location -or
        $Journal['appId'] -ine $Target.appId -or $Journal['ownerToken'] -cne $Target.state.ownerToken -or
        $Journal['identityName'] -cnotmatch "^id-rxgh-$Stage-[0-9a-f]{32}$") {
        throw 'Identity journal does not match the current scenario lifecycle receipt.'
    }
    foreach ($key in @('webRoleId', 'groupRoleId', 'webGrantId', 'groupGrantId')) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$Journal[$key], [ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'Invalid identity journal identifier.'
        }
    }
    if (@($Journal.webRoleId, $Journal.groupRoleId, $Journal.webGrantId, $Journal.groupGrantId |
        Sort-Object -Unique).Count -ne 4) { throw 'Identity journal IDs must be distinct.' }
    $completed = @($Journal.completed)
    if ($completed.Count -gt $steps.Count) { throw 'Invalid completed-operation journal.' }
    for ($i = 0; $i -lt $completed.Count; $i++) {
        if ($completed[$i] -cne $steps[$i]) { throw 'Identity operations are out of order.' }
    }
    $removed = @()
    if ($Journal.ContainsKey('removed')) { $removed = @($Journal.removed) }
    $reverse = @($completed)
    [array]::Reverse($reverse)
    if ($Journal['removalStarted'] -eq $true) {
        if ($removed.Count -gt $reverse.Count) { throw 'Invalid removal-operation journal.' }
        for ($i = 0; $i -lt $removed.Count; $i++) {
            if ($removed[$i] -cne $reverse[$i]) { throw 'Identity removals are out of order.' }
        }
        if ($Journal.pending -and ($removed.Count -ge $reverse.Count -or
            $Journal.pending -cne "remove:$($reverse[$removed.Count])")) {
            throw 'Invalid pending removal.'
        }
        if ($Journal['removalCompleted'] -eq $true -and
            ($Journal.pending -or $removed.Count -ne $reverse.Count)) {
            throw 'Removal completion does not match the journal.'
        }
    } elseif ($removed.Count -or $Journal['removalCompleted'] -or
        ($Journal.pending -and ($completed.Count -ge $steps.Count -or
            $Journal.pending -cne $steps[$completed.Count]))) {
        throw 'Invalid pending-operation journal.'
    }
}

function Get-ExactIdentity {
    param([hashtable]$Journal)
    $found = @(Invoke-Az @('identity', 'list', '--resource-group', $Journal.groupName) |
        Where-Object { $_.name -ceq $Journal.identityName })
    if (-not $found.Count) { return $null }
    if ($found.Count -ne 1) { throw 'Ambiguous identity listing.' }
    $identity = $found[0]
    if ($identity.id -ine "$($Journal.groupId)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($Journal.identityName)" -or
        $identity.tags.demo -cne 'retailx-github-copilot' -or
        $identity.tags.managedBy -cne 'retailxgh-github-identity' -or
        $identity.tags.ownerToken -cne $Journal.ownerToken -or $identity.tags.stage -cne $Stage) {
        throw 'Identity exists but is not the recorded owned identity.'
    }
    $client = [guid]::Empty; $principal = [guid]::Empty
    if (-not [guid]::TryParse([string]$identity.clientId, [ref]$client) -or $client -eq [guid]::Empty -or
        -not [guid]::TryParse([string]$identity.principalId, [ref]$principal) -or $principal -eq [guid]::Empty) {
        throw 'Identity client or principal ID is unavailable.'
    }
    if (($Journal['clientId'] -and $Journal.clientId -ine $client.ToString()) -or
        ($Journal['principalId'] -and $Journal.principalId -ine $principal.ToString())) {
        throw 'Identity principal or client ID changed.'
    }
    return $identity
}

function Get-RoleResource {
    param([hashtable]$Journal, [string]$Id)
    # GET the exact ARM resource: a scope-filtered role list can hide a drifted role.
    $uri = "https://management.azure.com$($Journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/${Id}?api-version=2022-04-01"
    $credential = Invoke-Az @('account', 'get-access-token', '--resource', 'https://management.azure.com/')
    $token = ConvertTo-SecureString $credential.accessToken -AsPlainText -Force
    $credential = $null
    try {
        $response = Invoke-WebRequest -Uri $uri -Method GET -Authentication Bearer -Token $token `
            -MaximumRedirection 0 -TimeoutSec 60 -SkipHttpErrorCheck
    } finally { $token = $null }
    if ($response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -ne 200) { throw 'Unable to verify the exact role definition.' }
    return ($response.Content | ConvertFrom-Json -AsHashtable)
}

function Test-Role {
    param([hashtable]$Journal, [string]$Id, [string[]]$Actions, [string]$Step)
    $role = Get-RoleResource $Journal $Id
    if (-not $role) { return $false }
    $properties = $role.properties
    if ($role.id -ine "$($Journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/$Id" -or
        $role.name -ine $Id -or $properties.type -cne 'CustomRole' -or
        $properties.roleName -cne "retailxgh-$Stage-$Step-$Id" -or
        @($properties.assignableScopes).Count -ne 1 -or $properties.assignableScopes[0] -ine $Journal.groupId -or
        @($properties.permissions).Count -ne 1 -or
        (@($properties.permissions[0].actions | Sort-Object) -join ',') -cne (@($Actions | Sort-Object) -join ',') -or
        @($properties.permissions[0].notActions).Count -or @($properties.permissions[0].dataActions).Count -or
        @($properties.permissions[0].notDataActions).Count) {
        throw 'Custom role definition differs from its intended identity, scope or permissions.'
    }
    return $true
}

function Test-ObservedStep {
    param([hashtable]$Journal, [string]$Step)
    switch ($Step) {
        'identity' {
            $identity = Get-ExactIdentity $Journal
            if (-not $identity) { return $false }
            $Journal.clientId = $identity.clientId
            $Journal.principalId = $identity.principalId
            return $true
        }
        'federation' {
            $all = @(Invoke-Az @('identity', 'federated-credential', 'list',
                '--resource-group', $Journal.groupName, '--identity-name', $Journal.identityName))
            if (-not $all.Count) { return $false }
            if ($all.Count -ne 1 -or $all[0].name -cne 'github-environment' -or
                $all[0].issuer -cne $issuer -or $all[0].subject -cne $subject -or
                @($all[0].audiences).Count -ne 1 -or $all[0].audiences[0] -cne $audience) {
                throw 'Identity federation is not restricted to the intended GitHub environment.'
            }
            return $true
        }
        'webRole' { return (Test-Role $Journal $Journal.webRoleId $webActions 'webRole') }
        'groupRole' { return (Test-Role $Journal $Journal.groupRoleId $groupActions 'groupRole') }
        { $_ -in @('webGrant', 'groupGrant') } {
            $id = if ($Step -ceq 'webGrant') { $Journal.webGrantId } else { $Journal.groupGrantId }
            $role = if ($Step -ceq 'webGrant') { $Journal.webRoleId } else { $Journal.groupRoleId }
            $scope = if ($Step -ceq 'webGrant') { $Journal.appId } else { $Journal.groupId }
            $grants = @(Invoke-Az @('role', 'assignment', 'list', '--assignee-object-id', $Journal.principalId, '--all') |
                Where-Object { $_.name -ieq $id })
            if (-not $grants.Count) { return $false }
            if ($grants.Count -ne 1 -or $grants[0].scope -ine $scope -or
                $grants[0].principalId -ine $Journal.principalId -or
                $grants[0].roleDefinitionId -inotmatch "/roleDefinitions/$role$") {
                throw 'Role assignment differs from the intended principal, role or scope.'
            }
            return $true
        }
        default { throw 'Unexpected pending identity operation.' }
    }
}

function Complete-ObservedStep {
    param([hashtable]$Journal)
    $step = $Journal['pending']
    if ($step -cnotin $steps -or $step -cin @($Journal.completed)) { throw 'Invalid pending identity operation.' }
    if (-not (Test-ObservedStep $Journal $step)) {
        throw "The $step outcome is not observed. Retain the journal; do not replay."
    }
    $Journal.completed = @($Journal.completed) + @($step)
    $Journal.pending = $null
    Save-RetailState -State $Journal -Path $journalPath
}

function Submit-IdentityStep {
    param([hashtable]$Journal, [string]$Step)
    $Journal.pending = $Step
    Save-RetailState -State $Journal -Path $journalPath
    switch ($Step) {
        'identity' {
            $null = Invoke-Az @('identity', 'create', '--resource-group', $Journal.groupName,
                '--name', $Journal.identityName, '--location', $Journal.location, '--tags',
                'demo=retailx-github-copilot', 'managedBy=retailxgh-github-identity',
                "ownerToken=$($Journal.ownerToken)", "stage=$Stage")
        }
        'federation' {
            $null = Invoke-Az @('identity', 'federated-credential', 'create', '--resource-group', $Journal.groupName,
                '--identity-name', $Journal.identityName, '--name', 'github-environment',
                '--issuer', $issuer, '--subject', $subject, '--audiences', $audience)
        }
        { $_ -in @('webRole', 'groupRole') } {
            $id = if ($Step -ceq 'webRole') { $Journal.webRoleId } else { $Journal.groupRoleId }
            $actions = if ($Step -ceq 'webRole') { $webActions } else { $groupActions }
            # `az role definition create` generates a new GUID, even if an ID is supplied.
            # Use an explicit ARM resource ID so an unknown outcome is observable, not replayed.
            $definition = @{ properties = @{
                roleName = "retailxgh-$Stage-$Step-$id"; type = 'CustomRole'
                description = 'Scenario-owned GitHub environment deployment role.'
                permissions = @(@{ actions = @($actions); notActions = @(); dataActions = @(); notDataActions = @() })
                assignableScopes = @($Journal.groupId) } } | ConvertTo-Json -Depth 10 -Compress
            $uri = "https://management.azure.com$($Journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/${id}?api-version=2022-04-01"
            $null = Invoke-Az @('rest', '--method', 'put', '--uri', $uri,
                '--headers', 'If-None-Match=*', '--body', $definition)
        }
        { $_ -in @('webGrant', 'groupGrant') } {
            $id = if ($Step -ceq 'webGrant') { $Journal.webGrantId } else { $Journal.groupGrantId }
            $role = if ($Step -ceq 'webGrant') { $Journal.webRoleId } else { $Journal.groupRoleId }
            $scope = if ($Step -ceq 'webGrant') { $Journal.appId } else { $Journal.groupId }
            $null = Invoke-Az @('role', 'assignment', 'create', '--name', $id, '--assignee-object-id',
                $Journal.principalId, '--assignee-principal-type', 'ServicePrincipal', '--role', $role, '--scope', $scope)
        }
        default { throw 'Unknown identity operation.' }
    }
    Complete-ObservedStep $Journal
}

function Assert-CleanupSnapshot {
    param([hashtable]$Journal)
    $completed = @($Journal.completed)
    $removed = @()
    if ($Journal.ContainsKey('removed')) { $removed = @($Journal.removed) }
    $pending = if ($Journal.pending -and $Journal.pending.StartsWith('remove:')) {
        $Journal.pending.Substring(7)
    } else { '' }
    $identity = Get-ExactIdentity $Journal
    if ($identity -and ('identity' -cnotin $completed -or 'identity' -cin $removed)) {
        throw 'An unexpected or previously removed identity exists.'
    }
    if (-not $identity -and 'identity' -cin $completed -and 'identity' -cnotin $removed -and
        $pending -cne 'identity') { throw 'Recorded identity is unexpectedly missing.' }
    foreach ($step in @('federation', 'webRole', 'groupRole', 'webGrant', 'groupGrant')) {
        if ($step -ceq 'federation' -and -not $identity) { continue }
        if ($step -in @('webGrant', 'groupGrant') -and -not $Journal['principalId']) { continue }
        $exists = Test-ObservedStep $Journal $step
        if ($exists -and ($step -cnotin $completed -or $step -cin $removed)) {
            throw "Unexpected or previously removed $step exists."
        }
        if (-not $exists -and $step -cin $completed -and $step -cnotin $removed -and
            $step -cne $pending) { throw "Recorded $step is unexpectedly missing." }
    }
    # Discover uses by all principals, not just this identity. Role definitions
    # must not be deleted while anybody else is assigned one of them.
    $assignments = @(Invoke-Az @('role', 'assignment', 'list', '--all'))
    $allowed = @()
    foreach ($step in @('webGrant', 'groupGrant')) {
        if ($step -cin $completed -and $step -cnotin $removed) {
            $allowed += if ($step -ceq 'webGrant') { $Journal.webGrantId } else { $Journal.groupGrantId }
        }
    }
    foreach ($assignment in $assignments) {
        $roleId = ($assignment.roleDefinitionId -split '/')[-1]
        $related = $roleId -iin @($Journal.webRoleId, $Journal.groupRoleId) -or
            ($Journal['principalId'] -and $assignment.principalId -ieq $Journal.principalId)
        if ($related -and ($assignment.name -inotIn $allowed -or
            $assignment.principalId -ine $Journal.principalId)) {
            throw 'Unexpected assignment to the identity or its custom roles; refusing cleanup.'
        }
    }
    if ($identity -and $Journal['principalId']) {
        $effective = @(Invoke-Az @('role', 'assignment', 'list', '--assignee-object-id', $Journal.principalId,
            '--scope', $Journal.appId, '--include-inherited', '--include-groups'))
        if (@($effective | Where-Object { $_.name -inotIn $allowed -or
            $_.principalId -ine $Journal.principalId }).Count) {
            throw 'Unexpected inherited or group assignment; refusing cleanup.'
        }
    }
}

function Complete-ObservedRemoval {
    param([hashtable]$Journal)
    if (-not $Journal.pending -or -not $Journal.pending.StartsWith('remove:')) {
        throw 'No pending identity removal.'
    }
    $step = $Journal.pending.Substring(7)
    if ($step -cnotin @($Journal.completed) -or $step -cin @($Journal.removed)) {
        throw 'Invalid pending identity removal.'
    }
    Assert-CleanupSnapshot $Journal
    if (Test-ObservedStep $Journal $step) {
        throw "The $step deletion is not yet observed. Retain the journal; do not replay."
    }
    $Journal.removed = @($Journal.removed) + @($step)
    $Journal.pending = $null
    Save-RetailState -State $Journal -Path $journalPath
}

function Submit-IdentityRemoval {
    param([hashtable]$Journal, [string]$Step)
    if ($Journal.pending -or $Step -cnotin @($Journal.completed) -or
        $Step -cin @($Journal.removed)) { throw 'Invalid identity removal request.' }
    Assert-CleanupSnapshot $Journal
    $Journal.pending = "remove:$Step"
    Save-RetailState -State $Journal -Path $journalPath
    switch ($Step) {
        { $_ -in @('webGrant', 'groupGrant') } {
            $id = if ($Step -ceq 'webGrant') { $Journal.webGrantId } else { $Journal.groupGrantId }
            $scope = if ($Step -ceq 'webGrant') { $Journal.appId } else { $Journal.groupId }
            $null = Invoke-Az @('role', 'assignment', 'delete', '--ids',
                "$scope/providers/Microsoft.Authorization/roleAssignments/$id")
        }
        { $_ -in @('webRole', 'groupRole') } {
            $id = if ($Step -ceq 'webRole') { $Journal.webRoleId } else { $Journal.groupRoleId }
            $uri = "https://management.azure.com$($Journal.groupId)/providers/Microsoft.Authorization/roleDefinitions/${id}?api-version=2022-04-01"
            $null = Invoke-Az @('rest', '--method', 'delete', '--uri', $uri)
        }
        'federation' {
            $null = Invoke-Az @('identity', 'federated-credential', 'delete', '--resource-group', $Journal.groupName,
                '--identity-name', $Journal.identityName, '--name', 'github-environment', '--yes')
        }
        'identity' {
            $null = Invoke-Az @('identity', 'delete', '--ids',
                "$($Journal.groupId)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($Journal.identityName)")
        }
        default { throw 'Unknown identity removal.' }
    }
    Complete-ObservedRemoval $Journal
}

function Get-PendingIdentityObservation {
    <# Diagnostic only: a readback does not establish that the original request is terminal. #>
    param([Parameter(Mandatory)][hashtable]$Journal)
    if (-not $Journal['pending']) { throw 'No pending identity write to observe.' }
    # Test-ObservedStep may populate identity fields; never change the retained journal.
    $snapshot = $Journal | ConvertTo-Json -Depth 30 | ConvertFrom-Json -AsHashtable
    $step = [string]$snapshot.pending
    if ($snapshot['removalStarted']) {
        if (-not $step.StartsWith('remove:')) { throw 'Unrecognized pending removal.' }
        $step = $step.Substring(7)
        Assert-CleanupSnapshot $snapshot
    } elseif ($step.StartsWith('remove:')) {
        throw 'Unrecognized pending creation.'
    }
    if ($step -cnotin $steps) { throw 'Unrecognized pending identity operation.' }
    $visible = [bool](Test-ObservedStep $snapshot $step)
    [pscustomobject]@{
        status = 'Blocked'
        pending = $Journal.pending
        resourceVisible = $visible
        stateChanged = $false
        next = 'Retain the journal and reconcile the original provider operation; do not replay or infer termination from readback.'
    }
}

$estateLock = $null
$lock = $null
try {
if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
    throw 'Missing checkout lifecycle directory.'
}
$estateLock = [IO.File]::Open((Join-Path $directory 'checkout-operation.lock'),
    [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$account = Invoke-Az @('account', 'show')
if ($account.id -ine $SubscriptionId.ToString() -or $account.user.type -cne 'user') {
    throw 'A signed-in human in the selected subscription is required.'
}
$target = Assert-LifecycleEstate $stageName
if ($target.state.tenantId -ine $account.tenantId) {
    throw 'The scenario lifecycle receipt belongs to a different tenant.'
}
if (Test-Path -LiteralPath $legacyPath) {
    $legacy = Get-Content -LiteralPath $legacyPath -Raw | ConvertFrom-Json -AsHashtable
    if ($legacy['stage'] -cne $Stage -or $Action -cnotin @('Remove', 'Observe') -or
        (Test-Path -LiteralPath $journalPath)) {
        throw 'A legacy identity journal requires same-stage Remove/Observe before it can be archived.'
    }
    $journalPath = $legacyPath
}
if (Test-Path -LiteralPath $journalPath) {
    $journal = Get-Content -LiteralPath $journalPath -Raw | ConvertFrom-Json -AsHashtable
    Assert-IdentityReceipt $journal $target $account.tenantId
} elseif ($Action -cne 'Provision') {
    throw 'No identity journal. Provision a fresh identity first.'
} else {
    $journal = $null
}
if ($Action -ceq 'Provision') {
    if ($journal -and $journal.pending) { throw 'An identity write is unsettled. Observe; do not replay.' }
    if ($journal -and $journal['removalStarted']) { throw 'Identity removal has begun; provisioning cannot resume.' }
    if (-not $PSCmdlet.ShouldProcess("$Stage $($target.appId)", 'Provision scoped GitHub identity')) { return }
    if (-not $journal) {
        $journal = @{ schemaVersion = 1; scenario = 'retailx-github-copilot'; stage = $Stage
            repository = $Repository; subject = $subject; subscriptionId = $SubscriptionId.ToString()
            tenantId = $account.tenantId; groupName = $target.state.resourceGroupName
            groupId = $target.groupId; appId = $target.appId
            location = $target.state.location; ownerToken = $target.state.ownerToken
            identityName = "id-rxgh-$Stage-$([guid]::NewGuid().ToString('N'))"
            webRoleId = [guid]::NewGuid().ToString(); groupRoleId = [guid]::NewGuid().ToString()
            webGrantId = [guid]::NewGuid().ToString(); groupGrantId = [guid]::NewGuid().ToString()
            clientId = $null; principalId = $null; pending = $null; completed = @() }
        $json = $journal | ConvertTo-Json -Depth 20
        $stream = [IO.File]::Open($journalPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
    }
    foreach ($step in $steps) {
        if ($step -cin @($journal.completed)) {
            if (-not (Test-ObservedStep $journal $step)) { throw "Recorded $step is missing; reconcile manually." }
            continue
        }
        if (Test-ObservedStep $journal $step) {
            throw "Unexpected preexisting $step. No adoption or overwrite is allowed."
        }
        $target = Assert-LifecycleEstate $stageName
        Assert-IdentityReceipt $journal $target $account.tenantId
        foreach ($previousStep in @($journal.completed)) {
            if (-not (Test-ObservedStep $journal $previousStep)) {
                throw 'An earlier identity resource changed before the next write.'
            }
        }
        Submit-IdentityStep $journal $step
    }
}
if ($Action -ceq 'Observe') {
    Get-PendingIdentityObservation $journal
    return
}
if ($Action -ceq 'Remove') {
    if ($journal.pending) { throw 'An identity operation is unsettled. Observe; do not replay.' }
    if (-not $PSCmdlet.ShouldProcess("$Stage $($journal.identityName)", 'Remove owned GitHub identity and grants')) { return }
    Assert-CleanupSnapshot $journal
    if (-not $journal['removalStarted']) {
        $journal.removalStarted = $true
        $journal.removed = @()
        $journal.removalCompleted = $false
        Save-RetailState -State $journal -Path $journalPath
    }
    $reverse = @($journal.completed)
    [array]::Reverse($reverse)
    foreach ($step in $reverse) {
        if ($step -cin @($journal.removed)) { continue }
        $target = Assert-LifecycleEstate $stageName
        Assert-IdentityReceipt $journal $target $account.tenantId
        Submit-IdentityRemoval $journal $step
    }
    Assert-CleanupSnapshot $journal
    $journal.removalCompleted = $true
    Save-RetailState -State $journal -Path $journalPath
    Write-Output 'Owned identity, federation, grants and role definitions are absent. Preserve the journal.'
    return
}
if ($journal['removalStarted']) { throw 'Identity cleanup has started; workflow configuration is unavailable.' }
if ($journal.pending -or @($journal.completed).Count -ne $steps.Count) {
    throw 'Identity provisioning is incomplete; observe any pending operation first.'
}
foreach ($step in $steps) {
    if ($step -cnotin @($journal.completed) -or -not (Test-ObservedStep $journal $step)) {
        throw 'Identity or a required grant is missing.'
    }
}
$grants = @(Invoke-Az @('role', 'assignment', 'list', '--assignee-object-id', $journal.principalId, '--all'))
$effective = @(Invoke-Az @('role', 'assignment', 'list', '--assignee-object-id', $journal.principalId,
    '--scope', $journal.appId, '--include-inherited', '--include-groups'))
if ($grants.Count -ne 2 -or @($grants | Where-Object { $_.name -in @($journal.webGrantId, $journal.groupGrantId) }).Count -ne 2 -or
    $effective.Count -ne 2 -or @($effective | Where-Object { $_.name -in @($journal.webGrantId, $journal.groupGrantId) }).Count -ne 2) {
    throw 'Identity has unexpected role assignments; refuse to issue workflow configuration.'
}
[pscustomobject]@{
    githubEnvironment = $ghEnvironment
    oidcSubject = $subject
    AZURE_CLIENT_ID = $journal.clientId
    AZURE_TENANT_ID = $journal.tenantId
    AZURE_SUBSCRIPTION_ID = $journal.subscriptionId
    RETAILX_RESOURCE_GROUP = $journal.groupName
    RETAILX_WEBAPP_NAME = $target.state.outputs.webAppName
    RETAILX_APP_RESOURCE_ID = $journal.appId
    RETAILX_ENVIRONMENT_NAME = $stageName
    RETAILX_LOCATION = $journal.location
    RETAILX_OWNER_TOKEN = $journal.ownerToken
    warning = 'Verify GitHub OIDC subject customization and environment protections separately; no live exchange has been tested.'
}
} finally {
    if ($lock) { $lock.Dispose() }
    if ($estateLock) { $estateLock.Dispose() }
}
