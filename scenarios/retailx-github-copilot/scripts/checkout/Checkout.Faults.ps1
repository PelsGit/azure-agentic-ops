#Requires -Version 7.2
function Get-CheckoutRouteSettings {
    <#
    .SYNOPSIS
    Read only the three declared route settings from the scenario web app.
    .DESCRIPTION
    The latency fault and its fix are reviewed changes to infra/checkout/price-routes.json,
    applied by the environment-gated route deploy workflow. This lifecycle only reads routes.
    #>
    param([hashtable]$State)
    $rows = @(Invoke-Az @('webapp', 'config', 'appsettings', 'list', '--resource-group', $groupName,
        '--name', $State.outputs.webAppName, '--query',
        "[?name=='PRICE_ROUTE_BE' || name=='PRICE_ROUTE_NL' || name=='ROUTE_CHANGE_REF'].{name:name,value:value}"))
    $settings = @{}
    foreach ($row in $rows) {
        if ($settings.ContainsKey($row.name)) { throw 'Duplicate checkout route setting.' }
        $settings[$row.name] = $row.value
    }
    return $settings
}
