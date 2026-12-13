#Requires -Version 7.2
<#
.SYNOPSIS
Validate, check or apply this scenario's declared checkout price routes.
.DESCRIPTION
scenarios/retailx-github-copilot/infra/checkout/price-routes.json is the source of truth.
Validate and ValidateTransition are offline. Check reports drift between the file and the live
web app. Apply sets only drifted route keys, verifies the ARM settings and then waits until the
running application reports the declared routes. Only the three route keys are read, so no other
app setting leaves Azure CLI or reaches the log. This follows the original Retailx route deploy.
.PARAMETER Action
Validate, ValidateTransition, Check or Apply.
.PARAMETER SubscriptionId
Subscription that holds the scenario checkout web app.
.PARAMETER ResourceGroup
Scenario checkout resource group (from the GitHub environment variable).
.PARAMETER WebAppName
Scenario checkout web app name (from the GitHub environment variable).
.PARAMETER Transition
ValidateTransition: Fault (BE primary to legacy) or Fix (BE legacy back to primary).
.PARAMETER PreviousRoutesPath
ValidateTransition: the base revision of the routes file.
.PARAMETER Healthy
Validate: also require both routes to be primary.
.PARAMETER RoutesPath
Declared routes file.
.EXAMPLE
./scenarios/retailx-github-copilot/scripts/Sync-CheckoutRoutes.ps1 Check -SubscriptionId <guid> -ResourceGroup <rg> -WebAppName <app>
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('Validate', 'ValidateTransition', 'Check', 'Apply')][string]$Action,
    [guid]$SubscriptionId,
    [ValidatePattern('^rg-retailxgh-checkout-[a-z0-9]+-[a-z0-9]+$')][string]$ResourceGroup,
    [ValidatePattern('^app-rxgh-checkout-[a-z0-9]+-[a-z0-9]{6}$')][string]$WebAppName,
    [ValidateSet('Fault', 'Fix')][string]$Transition,
    [string]$PreviousRoutesPath,
    [switch]$Healthy,
    [ValidateRange(30, 900)][int]$HealthTimeoutSeconds = 420,
    [string]$RoutesPath = (Join-Path $PSScriptRoot '../infra/checkout/price-routes.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$routeKeys = @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL', 'ROUTE_CHANGE_REF')

function ConvertFrom-DeclaredRoute {
    <# Strict parse: exactly three case-sensitive string keys, no duplicates, BE primary/legacy, NL primary. #>
    param([Parameter(Mandatory)][string]$Content, [switch]$RequireHealthy)
    if ([Text.Encoding]::UTF8.GetByteCount($Content) -gt 16384) { throw 'Route file exceeds size limit.' }
    $doc = [System.Text.Json.JsonDocument]::Parse($Content)
    try {
        if ($doc.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
            throw 'Routes must be an object.'
        }
        $routes = @{}
        foreach ($property in $doc.RootElement.EnumerateObject()) {
            if ($property.Name -cnotin $routeKeys -or $routes.ContainsKey($property.Name) -or
                $property.Value.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                throw 'Duplicate, unknown, incorrectly cased or non-string route setting.'
            }
            $routes[$property.Name] = $property.Value.GetString()
        }
        if ($routes.Count -ne 3 -or $routes.PRICE_ROUTE_BE -cnotin @('primary', 'legacy') -or
            $routes.PRICE_ROUTE_NL -cne 'primary' -or
            $routes.ROUTE_CHANGE_REF -cnotmatch '^[A-Za-z0-9._-]{1,64}$') {
            throw 'Invalid checkout route configuration.'
        }
        if ($RequireHealthy -and $routes.PRICE_ROUTE_BE -cne 'primary') {
            throw 'Fix candidate must restore both routes to primary.'
        }
        return $routes
    } finally { $doc.Dispose() }
}

$declared = ConvertFrom-DeclaredRoute -Content ([IO.File]::ReadAllText($RoutesPath)) -RequireHealthy:$Healthy
if ($Action -eq 'Validate') { Write-Output 'Route configuration is valid.'; return }
if ($Action -eq 'ValidateTransition') {
    if (-not $Transition -or -not $PreviousRoutesPath) {
        throw 'ValidateTransition requires -Transition and -PreviousRoutesPath.'
    }
    $previous = ConvertFrom-DeclaredRoute -Content ([IO.File]::ReadAllText($PreviousRoutesPath))
    if ($Transition -ceq 'Fault') {
        if ($previous.PRICE_ROUTE_BE -cne 'primary' -or $declared.PRICE_ROUTE_BE -cne 'legacy' -or
            $declared.ROUTE_CHANGE_REF -ceq 'baseline' -or
            $declared.ROUTE_CHANGE_REF -ceq $previous.ROUTE_CHANGE_REF) {
            throw 'Fault must change Belgium from primary to legacy with a new non-baseline reference.'
        }
    } elseif ($previous.PRICE_ROUTE_BE -cne 'legacy' -or $declared.PRICE_ROUTE_BE -cne 'primary' -or
        $previous.ROUTE_CHANGE_REF -ceq 'baseline' -or
        $declared.ROUTE_CHANGE_REF -cne $previous.ROUTE_CHANGE_REF) {
        throw 'Fix must restore the same declared Belgian fault to primary.'
    }
    Write-Output "$Transition transition is valid."
    return
}

if ($SubscriptionId -eq [guid]::Empty -or -not $ResourceGroup -or -not $WebAppName) {
    throw 'Check and Apply require -SubscriptionId, -ResourceGroup and -WebAppName.'
}
Import-Module (Join-Path $PSScriptRoot '..\..\..\scripts\Azure.Common.psm1') -Force

function Assert-ScenarioWebApp {
    <# Refuse any app that is not this scenario's tagged checkout front end. #>
    # az webapp show also requests publishing credentials, outside the route-writer role.
    $siteId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.Web/sites/$WebAppName"
    $app = Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
        'rest', '--method', 'get', '--url', "${siteId}?api-version=2024-11-01",
        '--query', '{name:name, hostName:properties.defaultHostName, demo:tags.demo, component:tags.component, managedBy:tags.managedBy}')
    if ($app.demo -cne 'retailx-github-copilot' -or $app.component -cne 'checkout-web' -or
        $app.managedBy -cne 'invoke-retailxgh-checkout') {
        throw 'Target web app is not the Retailx GitHub Copilot checkout front end; refusing.'
    }
    return $app
}

function Get-LiveRoute {
    <# Query only the route keys; values for other settings are never requested. #>
    $query = "[?name=='PRICE_ROUTE_BE' || name=='PRICE_ROUTE_NL' || name=='ROUTE_CHANGE_REF'].{name:name,value:value}"
    $live = @{}
    foreach ($item in @(Invoke-RetailAzure -SubscriptionId $SubscriptionId -Arguments @(
                'webapp', 'config', 'appsettings', 'list', '--resource-group', $ResourceGroup, '--name', $WebAppName, '--query', $query))) {
        if ($item -and $item.name -cin $routeKeys) { $live[$item.name] = [string]$item.value }
    }
    return $live
}

function Get-RouteDrift {
    param([Parameter(Mandatory)][hashtable]$Declared, [Parameter(Mandatory)][hashtable]$Live)
    return @($routeKeys | Where-Object { -not $Live.ContainsKey($_) -or $Live[$_] -cne $Declared[$_] })
}

function Write-RouteSummary {
    <# Route values are non-sensitive demo configuration and safe for the job summary. #>
    param([hashtable]$Declared, [hashtable]$Live, [string[]]$Drift, [string]$Outcome)
    $lines = @("### Checkout price routes: $Outcome", '', '| Setting | Declared | Live |', '|---|---|---|')
    foreach ($key in $routeKeys) {
        $observed = if ($Live.ContainsKey($key)) { $Live[$key] } else { '(missing)' }
        $marker = if ($key -cin $Drift) { ' (drift)' } else { '' }
        $lines += "| ``$key`` | ``$($Declared[$key])`` | ``$observed``$marker |"
    }
    $lines | ForEach-Object { Write-Information $_ -InformationAction Continue }
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value ($lines -join "`n") }
}

function Wait-RunningRoute {
    <# The App Service restarts after a settings change; wait until /health reports the declared routes. #>
    param([Parameter(Mandatory)][string]$HostName)
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($HealthTimeoutSeconds)
    do {
        try {
            $health = Invoke-RestMethod -Uri "https://$HostName/health" -TimeoutSec 20 -MaximumRedirection 0
            if ($health.routes.BE -ceq $declared.PRICE_ROUTE_BE -and $health.routes.NL -ceq $declared.PRICE_ROUTE_NL) {
                Write-Information "Running application reports BE=$($health.routes.BE), NL=$($health.routes.NL)." -InformationAction Continue
                return
            }
        } catch { Write-Verbose "Health not yet available: $($_.Exception.Message)" }
        Start-Sleep -Seconds 15
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw "The running application did not report the declared routes within $HealthTimeoutSeconds seconds."
}

$app = Assert-ScenarioWebApp
$live = Get-LiveRoute
$drift = Get-RouteDrift $declared $live
if ($Action -eq 'Check') {
    Write-RouteSummary $declared $live $drift $(if ($drift) { 'drift detected' } else { 'in sync' })
    if ($drift) { throw "Live checkout routes differ from price-routes.json: $($drift -join ', ')." }
    return
}
if (-not $drift) {
    Write-RouteSummary $declared $live $drift 'already in sync'
    Wait-RunningRoute -HostName $app.hostName
    return
}
if ($PSCmdlet.ShouldProcess($WebAppName, "Set $($drift -join ', ') from price-routes.json")) {
    $null = Invoke-RetailAzure -SubscriptionId $SubscriptionId -TimeoutSeconds 180 -Arguments (@(
            'webapp', 'config', 'appsettings', 'set', '--resource-group', $ResourceGroup, '--name', $WebAppName,
            '--query', '[0].name', '--settings') + @($drift | ForEach-Object { "$_=$($declared[$_])" }))
    $after = Get-LiveRoute
    $remaining = Get-RouteDrift $declared $after
    Write-RouteSummary $declared $after $remaining $(if ($remaining) { 'apply failed' } else { 'applied' })
    if ($remaining) { throw "Route apply did not converge: $($remaining -join ', ')." }
    Wait-RunningRoute -HostName $app.hostName
}
