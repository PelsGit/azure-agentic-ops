targetScope = 'resourceGroup'

@allowed(['prod', 'test'])
param stage string
@description('Public, immutable OCI image reference; the image must listen on port 8000.')
param image string
@minLength(1)
param priceRouteBE string
@minLength(1)
param priceRouteNL string
@description('Non-secret owner token matching the separately managed resource group.')
@minLength(1)
param ownerToken string
param location string = resourceGroup().location

var tags = {
  scenario: 'retailx-github-copilot'
  ownerToken: ownerToken
  stage: stage
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-rxgc-${stage}'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource environment 'Microsoft.App/managedEnvironments@2025-07-01' = {
  name: 'cae-rxgc-${stage}'
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: workspace.properties.customerId
        sharedKey: workspace.listKeys().primarySharedKey
      }
    }
  }
}

resource app 'Microsoft.App/containerApps@2025-07-01' = {
  name: 'checkout'
  location: location
  tags: tags
  properties: {
    environmentId: environment.id
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8000
        transport: 'http'
        allowInsecure: false
      }
    }
    template: {
      containers: [{
        name: 'checkout'
        image: image
        env: [
          { name: 'PRICE_ROUTE_BE', value: priceRouteBE }
          { name: 'PRICE_ROUTE_NL', value: priceRouteNL }
        ]
        resources: { cpu: json('0.25'), memory: '0.5Gi' }
        probes: [
          {
            type: 'Startup'
            httpGet: { path: '/healthz', port: 8000 }
            periodSeconds: 5
            failureThreshold: 24
          }
          {
            type: 'Readiness'
            httpGet: { path: '/healthz', port: 8000 }
            periodSeconds: 10
            failureThreshold: 3
          }
        ]
      }]
      scale: { minReplicas: 1, maxReplicas: 1 }
    }
  }
}

// Disabled until the application's actual telemetry schema and query are verified.
resource latencyAlert 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = {
  name: 'alert-rxgc-${stage}-latency'
  location: location
  tags: tags
  properties: {
    displayName: 'Retailx GitHub Copilot ${stage} checkout latency'
    description: 'Disabled pending live verification of checkout telemetry and SRE handoff.'
    enabled: false
    severity: 2
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    scopes: [workspace.id]
    autoMitigate: true
    criteria: {
      allOf: [{
        query: '''
ContainerAppConsoleLogs_CL
| where ContainerAppName_s == "checkout"
| extend event = parse_json(Log_s)
| where tostring(event.event) == "checkout" and tostring(event.country) in ("BE", "NL")
| extend durationMs = todouble(event.duration_ms), country = tostring(event.country)
| where isnotnull(durationMs) and durationMs >= 0
| summarize p95 = percentile(durationMs, 95), n = count() by country
| where n >= 5 and p95 > 1000
'''
        timeAggregation: 'Count'
        operator: 'GreaterThan'
        threshold: 0
        dimensions: [{ name: 'country', operator: 'Include', values: ['*'] }]
        failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
      }]
    }
  }
}

output appUrl string = 'https://${app.properties.configuration.ingress.fqdn}'
output workspaceId string = workspace.id
output alertId string = latencyAlert.id
