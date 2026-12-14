// Checkout front-end web app. Shared by checkout.bicep and the targeted RecreateFrontend action.
targetScope = 'resourceGroup'

param name string
param location string
param tags object
param planName string
param vnetName string
param appInsightsName string
param backendIp string

var priceRoutes = loadJsonContent('price-routes.json')

resource plan 'Microsoft.Web/serverfarms@2024-04-01' existing = {
  name: planName
}

resource cloudVnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: vnetName
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource web 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  tags: tags
  kind: 'app,linux'
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    virtualNetworkSubnetId: '${cloudVnet.id}/subnets/app'
    siteConfig: {
      linuxFxVersion: 'PYTHON|3.12'
      appCommandLine: 'gunicorn --workers 2 --threads 1 --worker-class uvicorn.workers.UvicornWorker --timeout 60 --bind 0.0.0.0:8000 app:app'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      vnetRouteAllEnabled: false
      healthCheckPath: '/health'
      appSettings: [
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'OTEL_SERVICE_NAME', value: 'checkout-web' }
        { name: 'SCM_DO_BUILD_DURING_DEPLOYMENT', value: 'true' }
        { name: 'PRICE_PRIMARY_URL', value: 'http://${backendIp}:8080' }
        { name: 'PRICE_LEGACY_URL', value: 'http://${backendIp}:8081' }
        { name: 'PRICE_ROUTE_BE', value: priceRoutes.PRICE_ROUTE_BE }
        { name: 'PRICE_ROUTE_NL', value: priceRoutes.PRICE_ROUTE_NL }
        { name: 'ROUTE_CHANGE_REF', value: priceRoutes.ROUTE_CHANGE_REF }
      ]
    }
  }
}

output name string = web.name
output id string = web.id
output defaultHostName string = web.properties.defaultHostName
