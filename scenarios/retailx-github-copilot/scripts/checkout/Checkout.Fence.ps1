#Requires -Version 7.2

# Transport only. Do not admit target mutations until the shared journal,
# ownership verification, and same-attempt completion protocol are wired in.
function Invoke-CheckoutFenceBlob {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'The Azure CLI returns an ephemeral OAuth token; Invoke-WebRequest requires a SecureString.')]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageAccountName,
        [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9]{2,11}$')][string]$EnvironmentName,
        [Parameter(Mandatory)][ValidateSet('Inspect', 'Intent', 'Acquire', 'Read', 'Write', 'Release')][string]$Operation,
        [Parameter(Mandatory)][guid]$LeaseId,
        [Parameter(Mandatory)][guid]$RequestId,
        [string]$ETag,
        [string]$Content
    )
    if ($LeaseId -eq [guid]::Empty -or $RequestId -eq [guid]::Empty) {
        throw 'Fence lease and request IDs must be unique nonempty GUIDs.'
    }

    if ($Operation -cin @('Acquire', 'Intent', 'Write') -and $ETag -cnotmatch '^"[^"\r\n]+"$') {
        throw 'Fence acquisition and writes require the exact strong prior journal ETag.'
    }
    if ($Operation -cin @('Intent', 'Write') -and (
            [string]::IsNullOrEmpty($Content) -or [Text.Encoding]::UTF8.GetByteCount($Content) -gt 16384)) {
        throw 'Fence writes require a prior ETag and bounded nonempty journal.'
    }
    $uri = "https://$StorageAccountName.blob.core.windows.net/retailx-github-copilot/$EnvironmentName.json"
    $headers = @{
        'x-ms-version' = '2021-12-02'
        'x-ms-date' = [DateTimeOffset]::UtcNow.ToString('r', [Globalization.CultureInfo]::InvariantCulture)
        'x-ms-client-request-id' = $RequestId.ToString()
    }
    $request = @{
        Uri = $uri
        Method = 'PUT'
        Headers = $headers
        TimeoutSec = 60
        MaximumRedirection = 0
        MaximumRetryCount = 0
        SkipHttpErrorCheck = $true
        NoProxy = $true
    }
    switch ($Operation) {
        'Acquire' {
            $request.Uri += '?comp=lease'
            $headers['x-ms-lease-action'] = 'acquire'
            $headers['x-ms-lease-duration'] = '-1'
            $headers['x-ms-proposed-lease-id'] = $LeaseId.ToString()
            $headers['If-Match'] = $ETag
        }
        'Inspect' {
            $request.Method = 'GET'
            $headers['x-ms-range'] = 'bytes=0-16384'
        }
        'Read' {
            $request.Method = 'GET'
            $headers['x-ms-lease-id'] = $LeaseId.ToString()
            $headers['x-ms-range'] = 'bytes=0-16384'
        }
        { $_ -cin @('Intent', 'Write') } {
            if ($Operation -ceq 'Write') { $headers['x-ms-lease-id'] = $LeaseId.ToString() }
            $headers['x-ms-blob-type'] = 'BlockBlob'
            $headers['If-Match'] = $ETag
            $request.ContentType = 'application/json; charset=utf-8'
            $request.Body = [Text.Encoding]::UTF8.GetBytes($Content)
        }
        'Release' {
            $request.Uri += '?comp=lease'
            $headers['x-ms-lease-action'] = 'release'
            $headers['x-ms-lease-id'] = $LeaseId.ToString()
        }
    }
    $credentials = Invoke-Az @('account', 'get-access-token', '--resource', 'https://storage.azure.com/') -TimeoutSeconds 60
    if (-not $credentials.accessToken) { throw 'No Blob Storage access token was returned.' }
    $request.Authentication = 'Bearer'
    $request.Token = ConvertTo-SecureString $credentials.accessToken -AsPlainText -Force
    $credentials = $null
    try {
        try {
            $response = Invoke-WebRequest @request
        } catch {
            throw "Fence $Operation outcome is unknown. Retain the journal and do not retry or break the lease."
        }
    } finally {
        $request.Token.Dispose()
        $request.Token = $null
    }

    $expectedStatus = switch ($Operation) {
        'Acquire' { 201 }
        'Inspect' { 206 }
        'Read' { 206 }
        'Intent' { 201 }
        'Write' { 201 }
        'Release' { 200 }
    }
    if ($response.StatusCode -ne $expectedStatus) {
        throw "Fence $Operation returned HTTP $($response.StatusCode). Retain ownership and do not retry or break the lease."
    }
    if ($Operation -ceq 'Acquire' -and [string]$response.Headers['x-ms-lease-id'] -ine $LeaseId.ToString()) {
        throw 'Fence acquisition returned a different lease ID; preserve the unknown outcome.'
    }
    if ($Operation -cin @('Inspect', 'Read')) {
        $range = [string]$response.Headers['Content-Range']
        if ($range -cnotmatch '^bytes 0-([0-9]+)/([0-9]+)$' -or
            [long]$Matches[2] -gt 16384 -or [long]$Matches[1] + 1 -ne [long]$Matches[2]) {
            throw 'Fence journal is empty, oversized, or incompletely read; retain the lease.'
        }
        $bytes = if ($response.Content -is [byte[]]) { $response.Content } else {
            [Text.Encoding]::UTF8.GetBytes([string]$response.Content)
        }
        if ($bytes.Length -ne [long]$Matches[2]) { throw 'Fence journal length does not match the response.' }
        $contentText = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $responseEtag = [string]$response.Headers['ETag']
        if ($responseEtag -cnotmatch '^"[^"\r\n]+"$') { throw 'Fence journal has no usable strong ETag.' }
        return @{ content = $contentText; etag = $responseEtag }
    }
    if ($Operation -cin @('Intent', 'Write')) {
        $responseEtag = [string]$response.Headers['ETag']
        if ($responseEtag -cnotmatch '^"[^"\r\n]+"$' -or $responseEtag -ceq $ETag) {
            throw 'Fence journal write has no new ETag; retain the lease.'
        }
        return @{ etag = $responseEtag }
    }
}

function Assert-CheckoutFenceRoute {
    param([Parameter(Mandatory)][object]$Routes)
    if ($Routes -isnot [System.Collections.IDictionary] -or $Routes.Count -ne 3) {
        throw 'Fence route record is not a three-key object.'
    }
    $keys = @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL', 'ROUTE_CHANGE_REF')
    foreach ($key in $Routes.Keys) {
        if ($key -cnotin $keys -or $Routes[$key] -isnot [string]) {
            throw 'Fence route record contains an unexpected key or value.'
        }
    }
    if ($Routes['PRICE_ROUTE_BE'] -cnotin @('primary', 'legacy') -or
        $Routes['PRICE_ROUTE_NL'] -cne 'primary' -or
        $Routes['ROUTE_CHANGE_REF'] -cnotmatch '^[A-Za-z0-9._-]{1,64}$') {
        throw 'Fence route record has invalid route values.'
    }
}

function Assert-CheckoutFenceBinding {
    param([Parameter(Mandatory)][hashtable]$Binding)
    foreach ($key in @('environmentName', 'subscriptionId', 'ownerToken', 'appId',
            'storageAccountId', 'fenceGeneration', 'storageCreatedAtUtc')) {
        if ($Binding[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($Binding[$key])) {
            throw 'Fence ownership binding is incomplete.'
        }
    }
    foreach ($key in @('subscriptionId', 'ownerToken', 'fenceGeneration')) {
        $value = [guid]::Empty
        if (-not [guid]::TryParse($Binding[$key], [ref]$value) -or $value -eq [guid]::Empty) {
            throw 'Fence ownership binding contains an invalid GUID.'
        }
    }
    $created = [DateTimeOffset]::MinValue
    if ($Binding['storageCreatedAtUtc'] -cnotmatch '(Z|\+00:00)$' -or
        -not [DateTimeOffset]::TryParse($Binding['storageCreatedAtUtc'], [ref]$created) -or
        $created.Offset -ne [TimeSpan]::Zero) {
        throw 'Fence storage generation timestamp is invalid.'
    }
    $environment = $Binding['environmentName']
    if ($environment -cnotmatch '^[a-z][a-z0-9]{2,11}$') { throw 'Invalid fence environment.' }
    $subscription = [regex]::Escape($Binding['subscriptionId'])
    $escapedEnvironment = [regex]::Escape($environment)
    if ($Binding['appId'] -inotmatch "^/subscriptions/$subscription/resourceGroups/(rg-retailxgh-checkout-$escapedEnvironment-[a-z][a-z0-9]+)/providers/Microsoft\.Web/sites/app-rxgh-checkout-$escapedEnvironment-[a-z0-9]{6}$") {
        throw 'Fence target is not the selected scenario App Service.'
    }
    $targetGroup = $Matches[1]
    if ($Binding['storageAccountId'] -inotmatch "^/subscriptions/$subscription/resourceGroups/([^/]+)/providers/Microsoft\.Storage/storageAccounts/([a-z0-9]{3,24})$" -or
        $Matches[1] -ieq $targetGroup) {
        throw 'Fence storage must be a separate resource group in the selected subscription.'
    }
}

function Assert-CheckoutFenceJsonElement {
    param([Parameter(Mandatory)][System.Text.Json.JsonElement]$Element)
    if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $seen.Add($property.Name)) { throw 'Fence journal contains a duplicate key.' }
            Assert-CheckoutFenceJsonElement -Element $property.Value
        }
    } elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Element.EnumerateArray()) { Assert-CheckoutFenceJsonElement -Element $item }
    }
}

function ConvertFrom-CheckoutFenceJournal {
    param([Parameter(Mandatory)][string]$Content, [Parameter(Mandatory)][hashtable]$Binding)
    Assert-CheckoutFenceBinding -Binding $Binding
    if ([Text.Encoding]::UTF8.GetByteCount($Content) -gt 16384) { throw 'Fence journal is oversized.' }
    $document = [System.Text.Json.JsonDocument]::Parse($Content)
    $createdText = $null
    try {
        Assert-CheckoutFenceJsonElement -Element $document.RootElement
        $createdElement = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.ValueKind -eq [System.Text.Json.JsonValueKind]::Object -and
            $document.RootElement.TryGetProperty('storageCreatedAtUtc', [ref]$createdElement) -and
            $createdElement.ValueKind -eq [System.Text.Json.JsonValueKind]::String) {
            $createdText = $createdElement.GetString()
        }
    }
    finally { $document.Dispose() }
    $journal = ConvertFrom-Json -InputObject $Content -AsHashtable
    if ($journal -is [System.Collections.IDictionary]) {
        $keys = @('schemaVersion', 'scenario', 'environmentName', 'subscriptionId', 'ownerToken',
            'appId', 'storageAccountId', 'storageCreatedAtUtc', 'fenceGeneration',
            'status', 'routes', 'attempt', 'lastAttempt')
        if ($journal.Count -ne $keys.Count -or @($journal.Keys | Where-Object { $_ -cnotin $keys }).Count) {
            throw 'Fence journal has missing, incorrectly cased, or unexpected fields.'
        }
        $journal['storageCreatedAtUtc'] = $createdText
    }
    if ($journal -isnot [System.Collections.IDictionary] -or
        ($journal['schemaVersion'] -isnot [int] -and $journal['schemaVersion'] -isnot [long]) -or
        $journal['schemaVersion'] -ne 1 -or
        $journal['scenario'] -cne 'retailx-github-copilot' -or
        $journal['environmentName'] -cne $Binding['environmentName'] -or
        $journal['subscriptionId'] -ine $Binding['subscriptionId'] -or
        $journal['ownerToken'] -ine $Binding['ownerToken'] -or
        $journal['appId'] -ine $Binding['appId'] -or
        $journal['storageAccountId'] -ine $Binding['storageAccountId'] -or
        $createdText -cnotmatch '(Z|\+00:00)$' -or
        [DateTimeOffset]$createdText -ne [DateTimeOffset]$Binding['storageCreatedAtUtc'] -or
        $journal['fenceGeneration'] -ine $Binding['fenceGeneration'] -or
        $journal['status'] -cnotin @('settled', 'pending')) {
        throw 'Fence journal identity or status does not match the owned target.'
    }
    Assert-CheckoutFenceRoute -Routes $journal['routes']
    if ($journal['status'] -ceq 'settled' -and $null -ne $journal['attempt']) {
        throw 'Settled fence journal retains an unresolved attempt.'
    }
    if ($journal['status'] -ceq 'pending' -and $journal['attempt'] -isnot [System.Collections.IDictionary]) {
        throw 'Pending fence journal has no attempt.'
    }
    return $journal
}

function Assert-CheckoutFenceSettled {
    param([Parameter(Mandatory)][object]$Journal)
    if ($Journal -isnot [System.Collections.IDictionary] -or $Journal['status'] -cne 'settled' -or
        $null -ne $Journal['attempt']) {
        throw 'A prior fence attempt is pending or unrecognized; retain it and reconcile manually.'
    }
    $prior = $Journal['lastAttempt']
    $keys = @('id', 'operation', 'sourceRevision', 'resourceId', 'clientRequestId', 'providerRequestId', 'completedAtUtc')
    $id = [guid]::Empty
    $providerId = [guid]::Empty
    $completed = [DateTimeOffset]::MinValue
    if ($prior -isnot [System.Collections.IDictionary] -or $prior.Count -ne $keys.Count -or
        @($prior.Keys | Where-Object { $_ -cnotin $keys }).Count -or
        -not [guid]::TryParse([string]$prior['id'], [ref]$id) -or $id -eq [guid]::Empty -or
        $prior['clientRequestId'] -cne $id.ToString() -or
        -not [guid]::TryParse([string]$prior['providerRequestId'], [ref]$providerId) -or $providerId -eq [guid]::Empty -or
        $prior['operation'] -cnotin @('DemoTest', 'DemoSync', 'EnableAlert') -or
        [string]$prior['sourceRevision'] -cnotmatch '^([0-9a-f]{40}|lifecycle)$' -or
        (($prior['operation'] -ceq 'EnableAlert') -ne ($prior['sourceRevision'] -ceq 'lifecycle')) -or
        [string]::IsNullOrWhiteSpace([string]$prior['resourceId']) -or
        -not [DateTimeOffset]::TryParse([string]$prior['completedAtUtc'], [ref]$completed)) {
        throw 'Fence genesis or prior terminal receipt is unverified; bootstrap must not adopt a settled blob.'
    }
}

function Get-CheckoutFenceSnapshot {
    param([Parameter(Mandatory)][hashtable]$Binding)
    Assert-CheckoutFenceBinding -Binding $Binding
    $appParts = $Binding.appId -split '/'
    $storageParts = $Binding.storageAccountId -split '/'
    $targetGroup = $appParts[4]
    $webAppName = $appParts[8]
    $storageGroup = $storageParts[4]
    $storageName = $storageParts[8]
    $account = Invoke-Az @('account', 'show') -TimeoutSeconds 60
    if ($account.id -ine $Binding.subscriptionId) { throw 'Fence subscription drifted.' }
    $target = Invoke-Az @('group', 'show', '--name', $targetGroup) -TimeoutSeconds 60
    $storageOwner = Invoke-Az @('group', 'show', '--name', $storageGroup) -TimeoutSeconds 60
    $app = Invoke-Az @('resource', 'show', '--ids', $Binding.appId) -TimeoutSeconds 60
    $storage = Invoke-Az @('resource', 'show', '--ids', $Binding.storageAccountId) -TimeoutSeconds 60
    foreach ($resource in @($target, $storageOwner, $app, $storage)) {
        if ($resource.tags['demo'] -cne 'retailx-github-copilot' -or
            $resource.tags['managedBy'] -cne 'invoke-retailxgh-checkout' -or
            $resource.tags['environmentId'] -cne $Binding.environmentName -or
            $resource.tags['ownerToken'] -ine $Binding.ownerToken) {
            throw 'Fence or target ownership tags drifted.'
        }
    }
    $created = [DateTimeOffset]$storage.properties.creationTime
    if ($target.name -ine $targetGroup -or $storageOwner.name -ine $storageGroup -or
        $app.id -ine $Binding.appId -or $app.tags['component'] -cne 'checkout-web' -or
        $storage.id -ine $Binding.storageAccountId -or $storage.name -cne $storageName -or
        $storage.tags['component'] -cne 'route-fence' -or
        $storage.tags['fenceGeneration'] -ine $Binding.fenceGeneration -or
        $created -ne [DateTimeOffset]$Binding.storageCreatedAtUtc -or
        $storage.properties.primaryEndpoints.blob -cne "https://$storageName.blob.core.windows.net/") {
        throw 'Fence or target identity, generation, or endpoint drifted.'
    }
    $query = "[?name=='PRICE_ROUTE_BE' || name=='PRICE_ROUTE_NL' || name=='ROUTE_CHANGE_REF'].{name:name,value:value}"
    $routes = @{}
    foreach ($row in @(Invoke-Az @('webapp', 'config', 'appsettings', 'list', '--resource-group', $targetGroup,
                '--name', $webAppName, '--query', $query) -TimeoutSeconds 60)) {
        if ($row['name'] -cnotin @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL', 'ROUTE_CHANGE_REF') -or
            $routes.ContainsKey($row['name'])) { throw 'Duplicate or unexpected live route setting.' }
        $routes[$row['name']] = $row['value']
    }
    Assert-CheckoutFenceRoute -Routes $routes
    return $routes
}

function Test-CheckoutFenceRouteMatch {
    param([Parameter(Mandatory)][object]$Left, [Parameter(Mandatory)][object]$Right)
    Assert-CheckoutFenceRoute -Routes $Left
    Assert-CheckoutFenceRoute -Routes $Right
    foreach ($key in @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL', 'ROUTE_CHANGE_REF')) {
        if ($Left[$key] -cne $Right[$key]) { return $false }
    }
    return $true
}

function Start-CheckoutFenceAttempt {
    param(
        [Parameter(Mandatory)][hashtable]$Binding,
        [Parameter(Mandatory)][ValidateSet('DemoTest', 'DemoSync', 'EnableAlert')][string]$Operation,
        [Parameter(Mandatory)][ValidatePattern('^([0-9a-f]{40}|lifecycle)$')][string]$SourceRevision,
        [Parameter(Mandatory)][hashtable]$ExpectedRoutes,
        [Parameter(Mandatory)][hashtable]$DesiredRoutes,
        [Parameter(Mandatory)][guid]$AttemptId
    )
    Assert-CheckoutFenceBinding -Binding $Binding
    if ($AttemptId -eq [guid]::Empty) { throw 'Fence attempt ID must not be empty.' }
    Assert-CheckoutFenceRoute -Routes $ExpectedRoutes
    Assert-CheckoutFenceRoute -Routes $DesiredRoutes
    if ($Operation -ceq 'EnableAlert' -and -not (Test-CheckoutFenceRouteMatch $ExpectedRoutes $DesiredRoutes)) {
        throw 'Alert admission may not change routes.'
    }
    if (($Operation -ceq 'EnableAlert') -ne ($SourceRevision -ceq 'lifecycle')) {
        throw 'The operation and source revision are inconsistent.'
    }
    $snapshot = Get-CheckoutFenceSnapshot -Binding $Binding
    if (-not (Test-CheckoutFenceRouteMatch $snapshot $ExpectedRoutes)) {
        throw 'Live routes differ from the expected prior routes.'
    }
    $accountName = ($Binding.storageAccountId -split '/')[-1]
    $leaseId = [guid]::NewGuid()
    $read = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $Binding.environmentName `
        -Operation Inspect -LeaseId $leaseId -RequestId ([guid]::NewGuid())
    $prior = ConvertFrom-CheckoutFenceJournal -Content $read.content -Binding $Binding
    Assert-CheckoutFenceSettled -Journal $prior
    if ($prior['lastAttempt'] -is [System.Collections.IDictionary] -and
        $prior['lastAttempt']['id'] -ceq $AttemptId.ToString()) {
        throw 'Fence attempt ID has already been used; do not replay it.'
    }
    if (-not (Test-CheckoutFenceRouteMatch $prior.routes $ExpectedRoutes)) {
        throw 'Live routes differ from the last settled fence record.'
    }
    $pending = @{}
    foreach ($key in $prior.Keys) { $pending[$key] = $prior[$key] }
    $pending.status = 'pending'
    $targetGroupId = $Binding.appId.Substring(0, $Binding.appId.IndexOf('/providers/', [StringComparison]::OrdinalIgnoreCase))
    $operationResourceId = if ($Operation -ceq 'EnableAlert') {
        "$targetGroupId/providers/Microsoft.Insights/scheduledQueryRules/alert-rxgh-checkout-latency-$($Binding.environmentName)"
    } else { "$($Binding.appId)/config/appsettings" }
    $pending.attempt = @{
        id = $AttemptId.ToString()
        operation = $Operation
        resourceId = $operationResourceId
        sourceRevision = $SourceRevision
        desiredRoutes = $DesiredRoutes
        startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    }
    $intent = $pending | ConvertTo-Json -Depth 20 -Compress
    $write = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $Binding.environmentName `
        -Operation Intent -LeaseId $leaseId -RequestId ([guid]::NewGuid()) -ETag $read.etag -Content $intent
    Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $Binding.environmentName `
        -Operation Acquire -LeaseId $leaseId -RequestId ([guid]::NewGuid()) -ETag $write.etag
    $held = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $Binding.environmentName `
        -Operation Read -LeaseId $leaseId -RequestId ([guid]::NewGuid())
    if ($held.etag -cne $write.etag -or $held.content -cne $intent) {
        throw 'The acquired fence does not contain this exact pending intent; retain the lease.'
    }
    $snapshot = Get-CheckoutFenceSnapshot -Binding $Binding
    if (-not (Test-CheckoutFenceRouteMatch $snapshot $ExpectedRoutes)) {
        throw 'Live routes changed while acquiring the fence; retain the lease.'
    }
    return @{
        binding = $Binding.Clone(); leaseId = $leaseId; attemptId = $AttemptId
        operation = $Operation; operationResourceId = $operationResourceId
        sourceRevision = $SourceRevision; desiredRoutes = $DesiredRoutes.Clone()
        pending = $pending; intent = $intent; etag = $held.etag
    }
}

function Complete-CheckoutFenceAttempt {
    param(
        [Parameter(Mandatory)][hashtable]$Handle,
        [Parameter(Mandatory)][scriptblock]$VerifyTerminal
    )
    $binding = $Handle.binding
    Assert-CheckoutFenceBinding -Binding $binding
    $accountName = ($binding.storageAccountId -split '/')[-1]
    $held = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $binding.environmentName `
        -Operation Read -LeaseId $Handle.leaseId -RequestId ([guid]::NewGuid())
    if ($held.etag -cne $Handle.etag -or $held.content -cne $Handle.intent) {
        throw 'The pending fence intent changed; retain the lease.'
    }
    $proof = & $VerifyTerminal $Handle.attemptId
    $requestId = [guid]::Empty
    if ($proof -isnot [System.Collections.IDictionary] -or $proof['terminal'] -isnot [bool] -or
        $proof['terminal'] -ne $true -or
        $proof['attemptId'] -cne $Handle.attemptId.ToString() -or
        $proof['clientRequestId'] -cne $Handle.attemptId.ToString() -or
        $proof['resourceId'] -ine $Handle.operationResourceId -or
        -not [guid]::TryParse([string]$proof['providerRequestId'], [ref]$requestId) -or
        $requestId -eq [guid]::Empty) {
        throw 'No verified same-attempt terminal provider evidence; retain the lease.'
    }
    $snapshot = Get-CheckoutFenceSnapshot -Binding $binding
    if (-not (Test-CheckoutFenceRouteMatch $snapshot $Handle.desiredRoutes)) {
        throw 'Live routes do not match the same-attempt target; retain the lease.'
    }
    $settled = $Handle.pending.Clone()
    $settled.status = 'settled'
    $settled.routes = $Handle.desiredRoutes
    $settled.lastAttempt = @{
        id = $Handle.attemptId.ToString(); operation = $Handle.operation
        sourceRevision = $Handle.sourceRevision; resourceId = $Handle.operationResourceId
        clientRequestId = $Handle.attemptId.ToString(); providerRequestId = $requestId.ToString()
        completedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    }
    $settled.attempt = $null
    $content = $settled | ConvertTo-Json -Depth 20 -Compress
    $write = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $binding.environmentName `
        -Operation Write -LeaseId $Handle.leaseId -RequestId ([guid]::NewGuid()) -ETag $held.etag -Content $content
    $confirmed = Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $binding.environmentName `
        -Operation Read -LeaseId $Handle.leaseId -RequestId ([guid]::NewGuid())
    if ($confirmed.etag -cne $write.etag -or $confirmed.content -cne $content) {
        throw 'The terminal journal record could not be verified; retain the lease.'
    }
    Invoke-CheckoutFenceBlob -StorageAccountName $accountName -EnvironmentName $binding.environmentName `
        -Operation Release -LeaseId $Handle.leaseId -RequestId ([guid]::NewGuid())
    return [pscustomobject]@{ status = 'Settled'; attemptId = $Handle.attemptId.ToString()
        operation = $Handle.operation; providerRequestId = $requestId.ToString() }
}
