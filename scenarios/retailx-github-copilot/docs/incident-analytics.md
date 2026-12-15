# Enable Incident Analytics on a deployed environment

Use this guide for an existing Retailx GitHub Copilot deployment. The
deployment template specifies the setting for new environments.

The Application Insights **connector** in **Build + setup** is for querying
application telemetry; it does not set the agent's own logging configuration.
Adding that connector alone does not clear the Incident Analytics error.

1. Identify the existing SRE Agent and Application Insights resource in the
   owned resource group `rg-retailxgh-checkout-<environment>-<location>`.
   The Application Insights resource is `appi-retailxgh-checkout-<environment>`.
2. Ask an Azure administrator to update the agent's
   `properties.logConfiguration.applicationInsightsConfiguration` using a
   targeted ARM `PATCH` to `Microsoft.App/agents` with API version
   `2026-01-01`. Set `appId` and `connectionString` from that owned Application
   Insights resource's `AppId` and `ConnectionString` properties. The PATCH
   body must contain only that logging configuration; do not replace the agent
   resource or change its identity, permissions, action mode or incident setup.
   Microsoft documents the fields in the
   [agent resource schema](https://learn.microsoft.com/azure/templates/microsoft.app/2026-01-01/agents).
3. If the update's outcome is unknown, inspect the original operation and
   agent configuration; do not submit it again. Once the update succeeds,
   refresh **Operations Hub > Incident Analytics**. Confirm the configuration
   error is gone. Metrics may remain empty until incidents are processed.

Do not put the connection string in chat, source control, or an operation
journal. `ConfigureSre` does not manage this ARM setting, and `Up` cannot be
replayed for an existing deployment generation. We have not verified a portal
setting for this update; the connector screen is not that setting.
