#Requires -Version 7.2
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
. (Join-Path $repository 'scripts\checkout\Checkout.Fence.ps1')

$leaseId = [guid]'11111111-1111-4111-8111-111111111111'
$requestId = [guid]'22222222-2222-4222-8222-222222222222'
$script:checks = 0
$script:requests = @()
$script:mode = 'success'
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}
function Invoke-Az {
    param([string[]]$Arguments, [int]$TimeoutSeconds)
    Assert-Test (($Arguments -join ' ') -ceq 'account get-access-token --resource https://storage.azure.com/' -and
        $TimeoutSeconds -eq 60) 'The storage token request must use the exact resource and a bounded timeout.'
    return @{ accessToken = 'synthetic-only' }
}
function Invoke-WebRequest {
    param($Uri, $Method, $Headers, $TimeoutSec, $MaximumRedirection, $MaximumRetryCount, $SkipHttpErrorCheck,
        $NoProxy, $Authentication, $Token, $ContentType, $Body)
    $script:requests += , @{
        uri = $Uri; method = $Method; headers = $Headers.Clone(); body = $Body
        contentType = $ContentType
    }
    Assert-Test ($TimeoutSec -eq 60 -and $MaximumRedirection -eq 0 -and $MaximumRetryCount -eq 0 -and $SkipHttpErrorCheck -and
        $NoProxy -and $Authentication -ceq 'Bearer' -and $Token -is [securestring] -and
        $Headers['x-ms-version'] -ceq '2021-12-02' -and
        $Headers['x-ms-client-request-id'] -ceq $requestId.ToString() -and $Headers['x-ms-date']) `
        'Fence requests must use bounded, direct, authenticated versioned requests.'
    if ($script:mode -ceq 'timeout') { throw [TimeoutException]::new('Synthetic token must not escape.') }
    if ($script:mode -ceq 'conflict') { return @{ StatusCode = 409; Headers = @{}; Content = '' } }
    if ($Uri.EndsWith('?comp=lease') -and $Headers['x-ms-lease-action'] -ceq 'acquire') {
        $returned = if ($script:mode -ceq 'wrong-id') { [guid]::NewGuid().ToString() } else { $leaseId.ToString() }
        return @{ StatusCode = 201; Headers = @{ 'x-ms-lease-id' = $returned }; Content = '' }
    }
    if ($Uri.EndsWith('?comp=lease') -and $Headers['x-ms-lease-action'] -ceq 'release') {
        return @{ StatusCode = 200; Headers = @{}; Content = '' }
    }
    if ($Method -ceq 'GET') {
        $content = [Text.Encoding]::UTF8.GetBytes('{"status":"idle"}')
        $range = if ($script:mode -ceq 'oversized') { 'bytes 0-16384/16385' } else {
            "bytes 0-$($content.Length - 1)/$($content.Length)"
        }
        return @{ StatusCode = 206; Headers = @{ ETag = '"old"'; 'Content-Range' = $range }; Content = $content }
    }
    if ($Method -ceq 'PUT') {
        $etag = if ($script:mode -ceq 'same-etag') { '"old"' } else { '"new"' }
        return @{ StatusCode = 201; Headers = @{ ETag = $etag }; Content = '' }
    }
    throw 'Unexpected request.'
}
function Invoke-Fence {
    param([string]$Operation, [string]$ETag, [string]$Content)
    Invoke-CheckoutFenceBlob -StorageAccountName 'ownedfence123' -EnvironmentName 'demo01' `
        -Operation $Operation -LeaseId $leaseId -RequestId $requestId -ETag $ETag -Content $Content
}
function Assert-Rejected {
    param([string]$Operation, [string]$Expected, [string]$ETag, [string]$Content)
    $before = $script:requests.Count
    $failure = $null
    try { Invoke-Fence -Operation $Operation -ETag $ETag -Content $Content } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and $failure.Exception.Message -like "*$Expected*" -and
        $script:requests.Count -le ($before + 1)) 'Failure must be explicit and must never replay a request.'
}

$inspect = Invoke-Fence -Operation Inspect
$request = $script:requests[-1]
Assert-Test ($inspect.content -ceq '{"status":"idle"}' -and $inspect.etag -ceq '"old"' -and
    -not $request.headers.ContainsKey('x-ms-lease-id')) `
    'Pre-acquisition inspection must be read-only and bounded.'
$intent = Invoke-Fence -Operation Intent -ETag '"old"' -Content '{"status":"pending"}'
$request = $script:requests[-1]
Assert-Test ($intent.etag -ceq '"new"' -and $request.headers['If-Match'] -ceq '"old"' -and
    -not $request.headers.ContainsKey('x-ms-lease-id')) `
    'The pre-acquisition intent must be conditionally journaled without adopting an existing lease.'
Invoke-Fence -Operation Acquire -ETag '"old"'
$request = $script:requests[-1]
Assert-Test ($request.uri -ceq 'https://ownedfence123.blob.core.windows.net/retailx-github-copilot/demo01.json?comp=lease' -and
    $request.method -ceq 'PUT' -and $request.headers['x-ms-lease-action'] -ceq 'acquire' -and
    $request.headers['x-ms-lease-duration'] -ceq '-1' -and
    $request.headers['x-ms-proposed-lease-id'] -ceq $leaseId.ToString() -and
    $request.headers['If-Match'] -ceq '"old"') `
    'Acquisition must use a unique proposed ID and an infinite lease on the fixed scenario blob.'
$read = Invoke-Fence -Operation Read
$request = $script:requests[-1]
Assert-Test ($read.content -ceq '{"status":"idle"}' -and $read.etag -ceq '"old"' -and
    $request.headers['x-ms-lease-id'] -ceq $leaseId.ToString() -and
    $request.headers['x-ms-range'] -ceq 'bytes=0-16384') `
    'Reads must prove lease ownership and reject an unbounded journal.'
$write = Invoke-Fence -Operation Write -ETag '"old"' -Content '{"status":"pending"}'
$request = $script:requests[-1]
Assert-Test ($write.etag -ceq '"new"' -and $request.headers['If-Match'] -ceq '"old"' -and
    $request.headers['x-ms-lease-id'] -ceq $leaseId.ToString() -and
    $request.headers['x-ms-blob-type'] -ceq 'BlockBlob' -and
    [Text.Encoding]::UTF8.GetString($request.body) -ceq '{"status":"pending"}') `
    'Writes must be conditional on the previous journal ETag and active lease.'
Invoke-Fence -Operation Release
$request = $script:requests[-1]
Assert-Test ($request.headers['x-ms-lease-action'] -ceq 'release' -and
    $request.headers['x-ms-lease-id'] -ceq $leaseId.ToString()) `
    'Release must require the exact owned lease ID.'
foreach ($test in @(
        @{ mode = 'timeout'; operation = 'Acquire'; expected = 'outcome is unknown'; etag = '"old"' },
        @{ mode = 'conflict'; operation = 'Acquire'; expected = 'HTTP 409'; etag = '"old"' },
        @{ mode = 'wrong-id'; operation = 'Acquire'; expected = 'different lease ID'; etag = '"old"' },
        @{ mode = 'oversized'; operation = 'Read'; expected = 'oversized' },
        @{ mode = 'same-etag'; operation = 'Write'; expected = 'no new ETag'; etag = '"old"'; content = '{}' }
    )) {
    $script:mode = $test.mode
    Assert-Rejected -Operation $test.operation -Expected $test.expected -ETag $test['etag'] -Content $test['content']
}
$before = $script:requests.Count
Assert-Rejected -Operation Write -Expected 'prior journal ETag' -Content '{}'
Assert-Rejected -Operation Intent -Expected 'prior journal ETag' -ETag '*' -Content '{}'
Assert-Test ($script:requests.Count -eq $before) 'Invalid journal writes must fail before network access.'
Assert-Test (@($script:requests | Where-Object { $_.headers['x-ms-lease-action'] -ceq 'break' }).Count -eq 0) `
    'The fence transport must never break a lease.'

$binding = @{
    environmentName = 'demo01'; subscriptionId = '33333333-3333-4333-8333-333333333333'
    ownerToken = '44444444-4444-4444-8444-444444444444'
    appId = '/subscriptions/33333333-3333-4333-8333-333333333333/resourceGroups/rg-retailxgh-checkout-demo01-swedencentral/providers/Microsoft.Web/sites/app-rxgh-checkout-demo01-abc123'
    storageAccountId = '/subscriptions/33333333-3333-4333-8333-333333333333/resourceGroups/rg-retailxgh-fence-demo01/providers/Microsoft.Storage/storageAccounts/ownedfence123'
    storageCreatedAtUtc = '2026-01-01T00:00:00Z'; fenceGeneration = '55555555-5555-4555-8555-555555555555'
}
$journal = @{
    schemaVersion = 1; scenario = 'retailx-github-copilot'; environmentName = $binding.environmentName
    subscriptionId = $binding.subscriptionId; ownerToken = $binding.ownerToken; appId = $binding.appId
    storageAccountId = $binding.storageAccountId; storageCreatedAtUtc = $binding.storageCreatedAtUtc
    fenceGeneration = $binding.fenceGeneration; status = 'settled'; attempt = $null
    lastAttempt = @{ id = '99999999-9999-4999-8999-999999999999'; operation = 'EnableAlert'
        sourceRevision = 'lifecycle'; resourceId = '/mock/alert'
        clientRequestId = '99999999-9999-4999-8999-999999999999'
        providerRequestId = '77777777-7777-4777-8777-777777777777'; completedAtUtc = '2026-01-01T00:00:00Z' }
    routes = @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary'; ROUTE_CHANGE_REF = 'baseline' }
}
$json = $journal | ConvertTo-Json -Depth 10 -Compress
$parsed = ConvertFrom-CheckoutFenceJournal -Content $json -Binding $binding
Assert-Test ($parsed.status -ceq 'settled' -and $parsed.routes.PRICE_ROUTE_BE -ceq 'primary') `
    'An exact scenario and storage generation binding must parse.'
foreach ($change in @('owner', 'storage-generation', 'foreign-route', 'unsettled', 'same-group', 'duplicate')) {
    $altered = $journal.Clone()
    $alteredBinding = $binding.Clone()
    switch ($change) {
        'owner' { $altered.ownerToken = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' }
        'storage-generation' { $altered.storageCreatedAtUtc = '2026-01-02T00:00:00Z' }
        'foreign-route' { $altered.routes = @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'legacy'; ROUTE_CHANGE_REF = 'baseline' } }
        'unsettled' { $altered.attempt = @{ id = 'unresolved' } }
        'same-group' { $alteredBinding.storageAccountId = $alteredBinding.storageAccountId.Replace('rg-retailxgh-fence-demo01', 'rg-retailxgh-checkout-demo01-swedencentral') }
    }
    $inputJson = $altered | ConvertTo-Json -Depth 10 -Compress
    if ($change -ceq 'duplicate') { $inputJson = $inputJson.Insert(1, '"status":"settled",') }
    $failure = $null
    try { $null = ConvertFrom-CheckoutFenceJournal -Content $inputJson -Binding $alteredBinding } catch { $failure = $_ }
    Assert-Test ($null -ne $failure) "$change journal must fail closed."
}
$pending = $parsed.Clone()
$pending.status = 'pending'
$pending.attempt = @{ id = 'unresolved' }
$failure = $null
try { Assert-CheckoutFenceSettled -Journal $pending } catch { $failure = $_ }
Assert-Test ($failure.Exception.Message -like '*prior fence attempt*') 'An unresolved shared attempt must never be cleared.'
foreach ($prior in @($null, @{}, @{ id = 'unverified' })) {
    $altered = $parsed.Clone()
    $altered.lastAttempt = $prior
    $failure = $null
    try { Assert-CheckoutFenceSettled -Journal $altered } catch { $failure = $_ }
    Assert-Test ($failure.Exception.Message -like '*unverified*') `
        'Unverified genesis and malformed prior receipts must block before a write.'
}

$tags = @{ demo = 'retailx-github-copilot'; managedBy = 'invoke-retailxgh-checkout'
    environmentId = 'demo01'; ownerToken = $binding.ownerToken }
$script:ownershipDrift = ''
function Invoke-Az {
    param([string[]]$Arguments, [int]$TimeoutSeconds)
    Assert-Test ($TimeoutSeconds -eq 60) 'Ownership and route reads must be bounded.'
    if (($Arguments -join ' ') -ceq 'account show') { return @{ id = $binding.subscriptionId } }
    if ($Arguments[0] -ceq 'group') { return @{ name = $Arguments[3]; tags = $tags } }
    if ($Arguments[0] -ceq 'resource') {
        if ($Arguments[3] -ceq $binding.appId) {
            $appTags = $tags.Clone()
            $appTags.component = 'checkout-web'
            if ($script:ownershipDrift -ceq 'owner') { $appTags.ownerToken = 'foreign' }
            return @{ id = $binding.appId; tags = $appTags }
        }
        $storageTags = $tags.Clone()
        $storageTags.component = 'route-fence'
        $storageTags.fenceGeneration = $binding.fenceGeneration
        $created = if ($script:ownershipDrift -ceq 'recreated') { '2026-01-02T00:00:00Z' } else { $binding.storageCreatedAtUtc }
        return @{ id = $binding.storageAccountId; name = 'ownedfence123'; tags = $storageTags
            properties = @{ creationTime = $created; primaryEndpoints = @{ blob = 'https://ownedfence123.blob.core.windows.net/' } } }
    }
    if ($Arguments[0] -ceq 'webapp') {
        return @(@{ name = 'PRICE_ROUTE_BE'; value = 'primary' }, @{ name = 'PRICE_ROUTE_NL'; value = 'primary' },
            @{ name = 'ROUTE_CHANGE_REF'; value = 'baseline' })
    }
    throw 'Unexpected Azure request.'
}
$snapshot = Get-CheckoutFenceSnapshot -Binding $binding
Assert-Test ($snapshot.PRICE_ROUTE_BE -ceq 'primary' -and $snapshot.PRICE_ROUTE_NL -ceq 'primary') `
    'Only the owned app and separate owned fence account may provide route evidence.'
foreach ($drift in @('owner', 'recreated')) {
    $script:ownershipDrift = $drift
    $failure = $null
    try { $null = Get-CheckoutFenceSnapshot -Binding $binding } catch { $failure = $_ }
    Assert-Test ($null -ne $failure) "$drift must fail closed before any mutation."
}

$script:initialJournal = $json
$script:baseRoutes = @{ PRICE_ROUTE_BE = 'primary'; PRICE_ROUTE_NL = 'primary'; ROUTE_CHANGE_REF = 'baseline' }
$script:attemptId = [guid]'66666666-6666-4666-8666-666666666666'
function Reset-FenceSimulation {
    $script:blobContent = $script:initialJournal
    $script:blobVersion = 1
    $script:lease = $null
    $script:operations = @()
    $script:failureMode = ''
    $script:snapshotReads = 0
    $script:driftAt = 0
}
function Get-CheckoutFenceSnapshot {
    param([hashtable]$Binding)
    $script:snapshotReads++
    if ($script:driftAt -and $script:snapshotReads -ge $script:driftAt) {
        return @{ PRICE_ROUTE_BE = 'legacy'; PRICE_ROUTE_NL = 'primary'; ROUTE_CHANGE_REF = 'drift' }
    }
    return $script:baseRoutes.Clone()
}
function Invoke-CheckoutFenceBlob {
    param([string]$StorageAccountName, [string]$EnvironmentName, [string]$Operation,
        [guid]$LeaseId, [guid]$RequestId, [string]$ETag, [string]$Content)
    $script:operations += $Operation
    $currentEtag = "`"v$script:blobVersion`""
    switch ($Operation) {
        'Inspect' { return @{ content = $script:blobContent; etag = $currentEtag } }
        'Intent' {
            if ($ETag -cne $currentEtag -or $script:lease) { throw 'Synthetic CAS conflict.' }
            $script:blobContent = $Content
            $script:blobVersion++
            if ($script:failureMode -ceq 'intent-timeout') { throw 'Synthetic unknown intent.' }
            return @{ etag = "`"v$script:blobVersion`"" }
        }
        'Acquire' {
            if ($ETag -cne $currentEtag -or $script:lease) { throw 'Synthetic lease conflict.' }
            $script:lease = $LeaseId
            if ($script:failureMode -ceq 'acquire-timeout') { throw 'Synthetic unknown acquire.' }
            return
        }
        'Read' {
            if ($LeaseId -ne $script:lease) { throw 'Synthetic lost lease.' }
            return @{ content = $script:blobContent; etag = $currentEtag }
        }
        'Write' {
            if ($LeaseId -ne $script:lease -or $ETag -cne $currentEtag) { throw 'Synthetic lost lease or CAS.' }
            $script:blobContent = $Content
            $script:blobVersion++
            if ($script:failureMode -ceq 'write-timeout') { throw 'Synthetic unknown terminal write.' }
            return @{ etag = "`"v$script:blobVersion`"" }
        }
        'Release' {
            if ($LeaseId -ne $script:lease) { throw 'Synthetic wrong lease.' }
            $script:lease = $null
        }
        default { throw 'Unexpected simulated operation.' }
    }
}
function Start-SimulatedFence {
    Start-CheckoutFenceAttempt -Binding $binding -Operation DemoSync -SourceRevision ('a' * 40) `
        -ExpectedRoutes $script:baseRoutes -DesiredRoutes $script:baseRoutes -AttemptId $script:attemptId
}
$proof = {
    param($attempt)
    return @{ terminal = $true; attemptId = $attempt.ToString(); clientRequestId = $attempt.ToString()
        resourceId = "$($binding.appId)/config/appsettings"
        providerRequestId = '77777777-7777-4777-8777-777777777777' }
}
Reset-FenceSimulation
$handle = Start-SimulatedFence
Assert-Test (($script:operations -join ',') -ceq 'Inspect,Intent,Acquire,Read' -and
    $script:lease -and (ConvertFrom-Json -InputObject $script:blobContent -AsHashtable).status -ceq 'pending') `
    'A pending CAS intent must be written before acquiring the infinite lease.'
$result = Complete-CheckoutFenceAttempt -Handle $handle -VerifyTerminal $proof
Assert-Test ($result.status -ceq 'Settled' -and -not $script:lease -and
    ($script:operations -join ',') -ceq 'Inspect,Intent,Acquire,Read,Read,Write,Read,Release' -and
    (ConvertFrom-Json -InputObject $script:blobContent -AsHashtable).status -ceq 'settled') `
    'Release is allowed only after terminal proof, conditional journal write, and readback.'

foreach ($mode in @('intent-timeout', 'acquire-timeout')) {
    Reset-FenceSimulation
    $script:failureMode = $mode
    $failure = $null
    try { $null = Start-SimulatedFence } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and 'Release' -notin $script:operations -and
        (ConvertFrom-Json -InputObject $script:blobContent -AsHashtable).status -ceq 'pending') `
        "$mode must leave the shared intent unresolved with no replay or release."
}
Reset-FenceSimulation
$pendingRecord = $journal.Clone()
$pendingRecord.status = 'pending'
$pendingRecord.attempt = @{ id = 'unresolved' }
$script:blobContent = $pendingRecord | ConvertTo-Json -Depth 10 -Compress
$failure = $null
try { $null = Start-SimulatedFence } catch { $failure = $_ }
Assert-Test ($null -ne $failure -and ($script:operations -join ',') -ceq 'Inspect') `
    'Another unresolved attempt must block before a journal or lease write.'
Reset-FenceSimulation
$script:driftAt = 2
$failure = $null
try { $null = Start-SimulatedFence } catch { $failure = $_ }
Assert-Test ($null -ne $failure -and $script:lease -and 'Release' -notin $script:operations -and
    (ConvertFrom-Json -InputObject $script:blobContent -AsHashtable).status -ceq 'pending') `
    'Route drift while acquiring must retain the lease and intent.'
Reset-FenceSimulation
$handle = Start-SimulatedFence
$failure = $null
try {
    $null = Complete-CheckoutFenceAttempt -Handle $handle -VerifyTerminal {
        param($attempt)
        return @{ terminal = $true; attemptId = $attempt.ToString(); clientRequestId = [guid]::NewGuid().ToString()
            resourceId = "$($binding.appId)/config/appsettings"
            providerRequestId = '77777777-7777-4777-8777-777777777777' }
    }
} catch { $failure = $_ }
Assert-Test ($null -ne $failure -and $script:lease -and 'Write' -notin $script:operations -and
    'Release' -notin $script:operations) 'Mismatched provider correlation must retain the lease.'
Reset-FenceSimulation
$handle = Start-SimulatedFence
$script:failureMode = 'write-timeout'
$failure = $null
try { $null = Complete-CheckoutFenceAttempt -Handle $handle -VerifyTerminal $proof } catch { $failure = $_ }
Assert-Test ($null -ne $failure -and $script:lease -and 'Release' -notin $script:operations -and
    @($script:operations | Where-Object { $_ -ceq 'Write' }).Count -eq 1) `
    'An uncertain terminal journal write must never be replayed or followed by release.'

. (Join-Path $repository 'scripts\checkout\Checkout.Alert.ps1')
$statePath = 'mock-state-only'
$script:saves = 0
$script:admissionCalls = @()
$script:admissionFailure = ''
function Save-RetailState { param($State, $Path) $script:saves++ }
function Start-CheckoutFenceAttempt {
    param($Binding, $Operation, $SourceRevision, $ExpectedRoutes, $DesiredRoutes, $AttemptId)
    $script:admissionCalls += 'start'
    Assert-Test ($state.pendingFence.id -ceq $AttemptId.ToString() -and $script:saves -eq 1) `
        'Local attempt intent must be persisted before fence acquisition.'
    if ($script:admissionFailure -ceq 'start') { throw 'Synthetic fence failure.' }
    return @{ attemptId = $AttemptId }
}
function Invoke-CheckoutEnableAlert {
    param($State, $FenceAttemptId)
    $script:admissionCalls += 'alert'
    if ($script:admissionFailure -ceq 'alert') { throw 'Synthetic unknown alert.' }
    return [pscustomobject]@{ status = 'EnabledObserved'; alertRuleId = '/mock/alert'
        routing = 'Live rehearsal required'; fenceReceipt = @{ attemptId = $FenceAttemptId.ToString() } }
}
function Complete-CheckoutFenceAttempt {
    param($Handle, $VerifyTerminal)
    $script:admissionCalls += 'complete'
    if ($script:admissionFailure -ceq 'complete') { throw 'Synthetic unknown completion.' }
    Assert-Test ((& $VerifyTerminal $Handle.attemptId).attemptId -ceq $Handle.attemptId.ToString()) `
        'Completion must receive the original alert receipt.'
}
function New-AdmissionState {
    return @{
        subscriptionId = $binding.subscriptionId; environmentName = $binding.environmentName
        ownerToken = $binding.ownerToken; phase = 'ready-pending-telemetry'; fenceBinding = $binding.Clone()
        outputs = @{ resourceGroupId = $binding.appId.Substring(0, $binding.appId.IndexOf('/providers/'))
            webAppName = ($binding.appId -split '/')[-1] }
    }
}
$state = New-AdmissionState
$result = Invoke-CheckoutAlertAdmission -State $state
Assert-Test (($script:admissionCalls -join ',') -ceq 'start,alert,complete' -and
    $script:saves -eq 2 -and $null -eq $state.pendingFence -and $result.status -ceq 'EnabledObserved') `
    'Successful alert admission must settle the shared fence before clearing local intent.'
foreach ($mode in @('start', 'alert', 'complete')) {
    $state = New-AdmissionState
    $script:saves = 0
    $script:admissionCalls = @()
    $script:admissionFailure = $mode
    $failure = $null
    try { $null = Invoke-CheckoutAlertAdmission -State $state } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and $null -ne $state.pendingFence -and $script:saves -eq 1) `
        "$mode failure must retain local intent and stop without replay."
}
foreach ($pending in @($true, @{})) {
    $state = New-AdmissionState
    $state.pendingFrontend = $pending
    $script:saves = 0
    $script:admissionCalls = @()
    $failure = $null
    try { $null = Invoke-CheckoutAlertAdmission -State $state } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and $script:saves -eq 0 -and $script:admissionCalls.Count -eq 0) `
        'The original or an unfamiliar frontend journal must block before any fence or alert write.'
}
[pscustomobject]@{ checks = $script:checks; result = 'Passed (mocked Blob API; no resource changes)' }
