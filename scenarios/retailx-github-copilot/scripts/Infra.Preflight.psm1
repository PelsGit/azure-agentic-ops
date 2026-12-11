#Requires -Version 7.2
Set-StrictMode -Version Latest

function Test-InfraRouteConfig {
    <#
    .SYNOPSIS
    Validate the non-secret, two-key route configuration.
    #>
    param([Parameter(Mandatory)][hashtable]$Routes)
    if ($Routes.Count -ne 2 -or -not $Routes.ContainsKey('PRICE_ROUTE_BE') -or
        -not $Routes.ContainsKey('PRICE_ROUTE_NL')) {
        throw 'Route configuration must contain exactly PRICE_ROUTE_BE and PRICE_ROUTE_NL.'
    }
    if ($Routes.PRICE_ROUTE_BE -isnot [string] -or $Routes.PRICE_ROUTE_BE -cnotin @('primary', 'legacy') -or
        $Routes.PRICE_ROUTE_NL -isnot [string] -or $Routes.PRICE_ROUTE_NL -cne 'primary') {
        throw 'BE must be primary or legacy; NL must remain primary.'
    }
}

function ConvertFrom-InfraRouteJson {
    <#
    .SYNOPSIS
    Parse routes while rejecting duplicate or incorrectly cased keys.
    #>
    param([Parameter(Mandatory)][string]$Json)
    $document = [System.Text.Json.JsonDocument]::Parse($Json)
    try {
        if ($document.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
            throw 'Route configuration must be an object.'
        }
        $routes = @{}
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if ($property.Name -cnotin @('PRICE_ROUTE_BE', 'PRICE_ROUTE_NL') -or
                $routes.ContainsKey($property.Name) -or
                $property.Value.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                throw 'Route configuration contains a duplicate, unknown, incorrectly cased or non-string key.'
            }
            $routes[$property.Name] = $property.Value.GetString()
        }
        Test-InfraRouteConfig -Routes $routes
        return $routes
    } finally { $document.Dispose() }
}

Export-ModuleMember -Function Test-InfraRouteConfig, ConvertFrom-InfraRouteJson
