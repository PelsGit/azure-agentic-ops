# Retailx GitHub Copilot

This independently deployed scenario uses the Retailx hybrid checkout
architecture: an Azure App Service till, a simulated on-premises price backend
and POS traffic, Azure Arc, Azure Monitor and an Azure SRE Agent. It uses
separate Azure resources, ownership state and GitHub deployment gates from the
original [Retailx](../retailx/README.md) demo. Purchases and store data are
synthetic.

The intended presenter-led incident changes only the Belgian price route to a
slow legacy service. The Dutch route stays fast. SRE investigates the latency
and requests human approval to create an unassigned GitHub issue. A person
reviews the issue and assigns GitHub Copilot, then reviews its proposed fix,
test evidence and deployment. Recovery requires fresh Belgian and Dutch
checkout evidence; a merged PR by itself does not prove recovery.

**Status: under construction.** The independent deployment and complete
SRE-to-Copilot handoff have not yet been verified. Do not use the original
Retailx lifecycle, branch, environment, state or credentials for this
scenario. Fault and recovery deployments remain blocked while the presenter-controlled
single-target path is incomplete and the unknown frontend upload is unresolved.
Setup must end healthy; only the presenter injects a fault.

## Prepare the isolated estate

Requirements are PowerShell 7.2 or newer, Azure CLI with Bicep, Python 3,
`ssh-keygen`, and a signed-in Azure user able to create the scenario's
resources and scoped role assignments. Use a fresh environment name and run
from the repository root. Deployment incurs Azure charges.

```powershell
$sub = '<subscription-id>'
$environment = '<new-environment-name>'
$region = 'swedencentral'
$email = '<demo-alert-recipient>'
$demo = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1'

& $demo Preflight -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc -AlertEmail $email
& $demo Up -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc -AlertEmail $email
```

Preflight does not reserve Azure capacity. `Up` records ownership under the
repository-root `.azure/retailx-github-copilot/<environment>/`; preserve this
ignored directory, including after a partial failure. Do not replay an
operation whose outcome is unknown. The latency alert starts disabled and
must remain disabled until the separate SRE configuration and evidence gates
are satisfied. If frontend publication has an unknown outcome, use
`ObserveFrontend`; a healthy page alone does not establish which upload ran.

In the deployed Azure SRE Agent interface, configure a GitHub MCP connector
for this repository with a short-lived, repository-scoped token granting
**Issues: read and write** and **Metadata: read-only**. Expose only
`list_issues`, `issue_read` and `issue_write`; use the actual connector-prefixed
tool names if applicable. Never paste the token into chat or commit it.
`issue_write` is capable of updating issues too: the human must inspect the
native approval card and approve only the single unassigned create request.

```powershell
$tools = @('list_issues', 'issue_read', 'issue_write') # Replace with actual exposed names.
& $demo ConfigureSre -SubscriptionId $sub -EnvironmentName $environment -IssueRepository 'PelsGit/azure-agentic-ops' -SreIssueTools $tools
& $demo VerifySre -SubscriptionId $sub -EnvironmentName $environment
& $demo EnableAlert -SubscriptionId $sub -EnvironmentName $environment
& $demo Ready -SubscriptionId $sub -EnvironmentName $environment
```

`VerifySre` checks configuration, not actual alert delivery or connector
credentials. `EnableAlert` requires fresh healthy checkout telemetry and
verified bindings. If a configuration or alert write has an unknown outcome,
use `ObserveSre` or `ObserveAlert` respectively; never resubmit it blindly.
See the [presenter guide](docs/presenter-guide.md) and
[GitHub setup checklist](docs/github-setup.md).

## Teardown

Once operations have settled, any incident is resolved, and the
presenter-controlled lifecycle is complete, run:

```powershell
& $demo Down -SubscriptionId $sub -EnvironmentName $environment
```

Cleanup currently remains blocked. It refuses resources it cannot verify as
owned or operations it cannot prove have settled. Preserve the state and
reconcile any reported pending or unknown operation rather than deleting it or
retrying a cloud mutation blindly. Deployed resources continue to incur costs.
