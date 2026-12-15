#Requires -Version 7.2
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$script:checks = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}

$compiled = & bicep build (Join-Path $repository 'infra\checkout\main.bicep') --stdout
if ($LASTEXITCODE -ne 0) { throw 'Checkout Bicep compilation failed.' }
$template = $compiled -join "`n" | ConvertFrom-Json -AsHashtable
$estate = @($template.resources | Where-Object { $_.name -ceq 'checkout-estate' })[0]
$estateTemplate = $estate.properties.template
$alertDeployment = @($estateTemplate.resources | Where-Object { $_.name -ceq 'checkout-latency-alert' })[0]
Assert-Test ($template.parameters.deferLatencyAlert.defaultValue -eq $false -and
    $estate.properties.parameters.deferLatencyAlert.value -ceq "[parameters('deferLatencyAlert')]" -and
    $alertDeployment.condition -ceq "[not(parameters('deferLatencyAlert'))]") `
    'Lifecycle may defer creation of the latency alert until the workspace is ready.'
$alert = $alertDeployment.properties.template.resources[0]
Assert-Test (-not $alert.ContainsKey('condition') -and $alert.properties.enabled -eq $false) `
    'Latency alerts must start disabled until the separate readiness gate passes.'
Assert-Test (-not $alert.properties.ContainsKey('skipQueryValidation')) 'Workspace propagation must not bypass alert query validation.'
$actionGroup = @($estateTemplate.resources | Where-Object { $_.type -ceq 'Microsoft.Insights/actionGroups' })[0]
Assert-Test ($actionGroup.properties.enabled -eq $true -and
    @($actionGroup.properties.emailReceivers).Count -eq 1 -and $actionGroup.properties.Keys.Count -eq 3) `
    'The action group must retain email notifications without automation receivers.'
$sreAgent = @($estateTemplate.resources | Where-Object { $_.type -ceq 'Microsoft.App/agents' })[0]
$appInsightsConfiguration = $sreAgent.properties.logConfiguration.applicationInsightsConfiguration
$ownedAppInsightsReference = "resourceId('Microsoft.Insights/components', format('appi-{0}', variables('stem')))"
Assert-Test ($appInsightsConfiguration.appId.EndsWith('.AppId]') -and
    $appInsightsConfiguration.connectionString.EndsWith('.ConnectionString]') -and
    $appInsightsConfiguration.appId.Contains($ownedAppInsightsReference) -and
    $appInsightsConfiguration.connectionString.Contains($ownedAppInsightsReference)) `
    'The SRE Agent must use the owned Application Insights resource for Operations Hub analytics.'
$dashboard = @($estateTemplate.resources | Where-Object { $_.name -ceq 'checkout-workbook' })[0]
Assert-Test (-not $dashboard.ContainsKey('condition')) 'The workbook must deploy with the checkout estate.'
$workbookTemplate = $dashboard.properties.template
$workbook = $workbookTemplate.resources[0]
Assert-Test ($workbook.type -ceq 'Microsoft.Insights/workbooks' -and $workbook.kind -ceq 'shared') `
    'The workbook must be a persistent shared resource, deleted with the estate.'
Assert-Test ($workbook.properties.sourceId -ceq "[parameters('workspaceId')]") `
    'Workbook queries must bind to the deployed workspace, never a live hardcoded ID.'
$variables = $workbookTemplate.variables
Assert-Test ($variables.requests.Contains('Name == "POST /checkout"') -and
    $variables.requests.Contains('Properties["retail.country"]') -and
    $variables.requests.Contains('country in ("BE", "NL")')) 'Charts must use bounded checkout country telemetry.'
$panels = @{}
foreach ($panel in $variables.panels) {
    $panels[$panel.name] = $panel.query
    Assert-Test ($panel.query.Contains("variables('requests')") -and $panel.query -notmatch '\$\{requests\}') `
        'Every chart must resolve the shared checkout query rather than interpolate a raw multiline string.'
    Assert-Test ($panel.query.Contains('bin(TimeGenerated, 1m)')) 'Every chart must show time-bucketed telemetry.'
}
Assert-Test ($panels.Count -eq 4) 'Expected latency, dependency, success and volume charts.'
Assert-Test ($panels['checkout-latency'].Contains('Success == true') -and
    $panels['checkout-latency'].Contains('percentile(DurationMs, 95)') -and
    $panels['checkout-latency'].Contains('samples >= 5')) 'Latency must match successful-request alert evidence with sample gating.'
Assert-Test ($panels['price-dependency'].Contains('distinct OperationId, country') -and
    $panels['price-dependency'].Contains('join kind=inner checkouts on OperationId') -and
    $panels['price-dependency'].Contains('"erp-price-service", "legacy-price-gateway"')) `
    'Dependency country must come from a deduplicated checkout operation join with known targets.'
Assert-Test ($panels['checkout-success'].Contains('100.0 * successes / samples') -and
    $panels['checkout-success'].Contains('real(null)')) 'Thin success samples must not produce a healthy-looking rate.'
Assert-Test ($workbook.properties.serializedData.Contains('datatable(country:string) ["BE", "NL"]') -and
    $workbook.properties.serializedData.Contains('join kind=leftouter recent') -and
    $workbook.properties.serializedData.Contains('UNKNOWN / insufficient or stale data')) `
    'Missing countries must remain visible as unknown in the freshness table.'
$chart = $variables.copy[0].input.content
Assert-Test ($chart.visualization -ceq 'timechart' -and $chart.timeContext.durationMs -eq 3600000 -and
    $chart.resources[0] -ceq "[parameters('workspaceId')]") 'Charts must bind to the workspace with a one-hour window.'
Assert-Test ($template.outputs.workbookId.value.Contains("outputs.workbookId.value")) 'Lifecycle outputs must expose the workbook.'
[pscustomobject]@{ checks = $script:checks; result = 'Passed (compiled Bicep and workbook contracts; no Azure deployment)' }
