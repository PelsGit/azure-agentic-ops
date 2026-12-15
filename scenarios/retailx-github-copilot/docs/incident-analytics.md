# Enable Incident Analytics on a deployed environment

Use this guide for an existing Retailx GitHub Copilot deployment. New
deployments receive this setting automatically.

1. In the Azure portal, open the environment's resource group
   `rg-retailxgh-checkout-<environment>-<location>`, then open its Application
   Insights resource, `appi-retailxgh-checkout-<environment>`.
2. On **Overview**, copy **Connection string** from **Essentials**.
3. In the deployed Azure SRE Agent portal, open **Operations Hub** and select
   **Incident Analytics**. Follow the setup prompt to open the agent settings,
   enter the connection string, and save.
4. Return to **Incident Analytics** and select **Refresh**. Confirm the
   configuration warning is gone and the dashboard has a **Last updated**
   time. Metrics may remain zero or show no data until incidents have been
   processed.

Use only the Application Insights resource owned by this scenario. Enter the
connection string only in the agent settings; do not commit it or share it in
chat. This setting does not change the agent's read-only Azure access or alert
configuration. `ConfigureSre` does not manage it, and `Up` cannot be replayed
for an existing deployment generation.

See Microsoft's guides for [Operations Hub](https://learn.microsoft.com/azure/sre-agent/operations-hub)
and [finding an Application Insights connection string](https://learn.microsoft.com/azure/azure-monitor/app/create-workspace-resource#configure-monitoring).
