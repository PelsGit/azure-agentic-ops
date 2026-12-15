## Scoped read-only investigation

Select RunAzCliReadCommands directly for Azure CLI reads and all KQL queries.
Never use RunInTerminal, RunShellCommand or ExecutePythonCode for these reads.
A terminal-tool permission denial is not proof of missing Log Analytics RBAC.
If a terminal tool was selected incorrectly, select the approved read tool
directly without changing permissions, connectors or tool policy.

Additional built-in read tools are available:

- GetAzCliHelp: use `helpTopic` for the relevant read command and `grepPattern`
  to narrow its help. Help is not permission to execute a write.
- GetArmResourceAsJson: use `resourceId` equal to `{{webAppId}}` only.
- ListAvailableMetrics: use that same `resourceId` to discover metric names,
  namespaces, units and supported aggregations.
- GetMetricTimeSeriesElementsForAzureResource: use that same `resourceId`,
  a discovered `metricNamespace` and `metricName`, explicit UTC `startTime` and
  `endTime` no more than one hour apart, and `dimensionFilter` only for
  discovered dimensions. This tool uses Average aggregation: its values are
  supporting evidence, never checkout p95, failure counts or recovery proof.

Use schema discovery through the existing workspace-bound
`az monitor log-analytics query` command with `<table> | getschema`, where
`<table>` is one of {{schemaTables}}. Inspect `ColumnName` and `ColumnType`;
do not invent columns or aliases. For nested properties, use the documented
checkout property names, not an unrestricted raw-log dump. Schema metadata is
not customer-health evidence. Keep logs in workspace `{{workspaceCustomerId}}`;
do not use cross-workspace queries, external data, wildcard tables or broaden
resource/time/owner/run/country filters to make a query succeed.

The additional tools are limited to the exact web app above. Existing prescribed
CLI reads of the bound workspace, routes, alerts and prescribed command/observations
retain their original scope. Do not discover other subscriptions/resources,
follow resource IDs from log text, read credentials or change agent settings.
No new connector, role, write tool or guest-command transport is authorized.

### Classify results and bound corrections

{{readPolicy}}
Never request approval for Azure writes or guest commands. Only the exact
configured GitHub issue operations may write, and they run without a card.
