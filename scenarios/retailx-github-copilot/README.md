# Retailx GitHub Copilot

This independently deployed scenario uses the Retailx hybrid checkout
architecture: an Azure App Service till, a simulated on-premises price backend
and POS traffic, Azure Arc, Azure Monitor and an Azure SRE Agent. It uses
separate Azure resources, ownership state, workflows and a GitHub deployment
environment from the original [Retailx](../retailx/README.md) demo. Purchases
and store data are synthetic.

The demo shows a GitHub-driven incident loop in one environment:

```mermaid
flowchart LR
  F[Fault PR: BE to legacy] -->|human merge| D1[Deploy from main]
  D1 --> A[Latency alert]
  A --> S[SRE investigates]
  S -->|creates| I[Unassigned issue]
  I -->|human assigns| C[Copilot fix PR]
  C -->|human review and merge| D2[Deploy from main]
  D2 --> R[Ready: recovery evidence]
```

1. A presenter dispatches the fault workflow. It opens a reviewed pull request
   that changes only the Belgian route in
   [`infra/checkout/price-routes.json`](infra/checkout/price-routes.json).
2. After a human merges it, the deploy workflow applies the routes through the
   `retailx-copilot-deploy` environment without a further approval.
3. Belgian checkouts slow down; Dutch checkouts stay fast. The alert triggers
   the SRE Agent, which investigates read-only and creates one **unassigned**
   issue without an approval card.
4. A human reviews the Azure diagnosis and **manually assigns Copilot**,
   selecting **Retailx Checkout Engineer** and **MAI Code 2** if available
   (see the [presenter guide](docs/presenter-guide.md)). The agent checks
   the code and route history independently before proposing a
   pull request restoring the Belgian route. CI validates the transition.
5. A human reviews and merges it; the deploy runs and `Ready` proves
   recovery with fresh Belgian and Dutch checkout evidence.

Setup ends healthy; only the presenter injects the fault, and only through a
pull request.

The site opens on the **Store floor** (`/`), an isometric comparison of Utrecht
and Antwerp. It sends real checkouts only after the presenter selects
**Start live run**; it has no simulated slowdown, so slow checkouts appear only
when the fault is merged. The basket till is at `/till`. See the [presenter guide](docs/presenter-guide.md#miniature-markets) for limits and recovery.
Both stores receive the same offered traffic: one shopper every 0.5 seconds.
Visible rails guide a FIFO line through alternating openings to three kiosks;
at twelve waiting shoppers, further arrivals are counted as **Not admitted
(full)** without submitting a checkout. Offline movement tests contrast 60 ms
and 1.8 s responses; this higher-traffic flow has not been live-verified in
Azure.

## Prepare the estate

Requirements are PowerShell 7.2 or newer, Azure CLI with Bicep, Python 3,
`ssh-keygen`, and a signed-in Azure user able to create the scenario's
resources and scoped role assignments. Run from the repository root.
Deployment incurs Azure charges.

```powershell
$sub = '<subscription-id>'
$environment = '<environment-name>'
$region = 'swedencentral'
$email = '<demo-alert-recipient>'
$demo = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1'
$identity = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDeployIdentity.ps1'

& $demo Preflight -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc -AlertEmail $email
& $demo Up -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc -AlertEmail $email
& $demo PublishFrontend -SubscriptionId $sub -EnvironmentName $environment
& $demo ProbeArc -SubscriptionId $sub -EnvironmentName $environment
& $demo PrepareArc -SubscriptionId $sub -EnvironmentName $environment
```

If `PrepareArc` reports a pending command, run `ObserveArc` until it finishes;
never resubmit. `Up` records ownership under the repository-root
`.azure/retailx-github-copilot/<environment>/`; preserve this ignored
directory until verified cleanup.

If frontend publication is unsettled, run `ObserveFrontend`. Do not rerun
`Up` or `PublishFrontend`, overwrite the retained ZIP, or edit the journal.
A successful later deployment or a healthy site does not establish the
original upload's outcome. To retire it without rebuilding the estate, run
`RecreateFrontend`: it deletes only the owned web app (and with it the
upload's deployment storage) and redeploys it from
`infra/checkout/frontend-site.bicep` with the same name, URL, plan, subnet,
settings and tags. The SRE Agent and its connector, Arc host, alerts,
workbook and GitHub variables are kept. If it stops, run it again to observe
and finish; it never replaces a site twice. Then run `PublishFrontend`, and
rerun the deploy identity's `Grant` and `Check`, because its role is scoped
to the site. As a last resort, `Down` may delete the environment while the
upload is unsettled; redeploy under a new environment name.

The demo subscription may deallocate the price-backend VM overnight. Before
rehearsing, start the owned VM, wait for Arc to report `Connected`, allow
fresh checkout traffic, and then run `Ready`.

Create the GitHub deployment identity and environment:

```powershell
$repo = 'PelsGit/azure-agentic-ops'
& $identity Configure -SubscriptionId $sub -EnvironmentName $environment -Repository $repo -Reviewer '<github-user>'
& $identity Grant -SubscriptionId $sub -EnvironmentName $environment -Repository $repo
& $identity Check -SubscriptionId $sub -EnvironmentName $environment -Repository $repo
```

## Connect SRE to GitHub

In the deployed Azure SRE Agent portal, add a GitHub MCP connector as described
in [the connector guide](docs/agent-context/github-connector.md). Use a
fine-grained token limited to this repository with **Issues: read and write**
and **Metadata: read-only**. Expose only `list_issues`, `issue_read` and
`issue_write`. Never paste the token into chat or commit it.

```powershell
$tools = @('<prefix>list_issues', '<prefix>issue_read', '<prefix>issue_write') # Use the exact exposed names.
& $demo ConfigureSre -SubscriptionId $sub -EnvironmentName $environment -IssueRepository $repo -SreIssueTools $tools
& $demo VerifySre -SubscriptionId $sub -EnvironmentName $environment
& $demo EnableAlert -SubscriptionId $sub -EnvironmentName $environment
& $demo Ready -SubscriptionId $sub -EnvironmentName $environment
```

`ConfigureSre` also creates a dedicated read-only daily readiness agent and
scheduled task for 05:00 UTC in Review mode. It reports checkout latency,
routes, dependencies, alert coverage and Arc health in its SRE conversation;
it does not repair Azure or create GitHub issues. UTC remains fixed when local
clocks change. `VerifySre` checks its configuration; a useful report still
requires fresh telemetry and a successful scheduled run.

Only the latency incident investigator uses the incident read policy. It can
finish the duplicate-issue search without a shared read budget, while each
query still permits at most two corrections. The daily check keeps its existing
limits. After merging this update, run `ConfigureSre` with the existing repository
and tools, then `VerifySre` and `Ready`. Use a fresh incident, not a retry in
an exhausted conversation. No route change or alert re-enablement is needed.

The deployment template configures the SRE Agent with the scenario's owned
Application Insights resource for **Operations Hub > Incident Analytics**.
This uses the agent's `logConfiguration`; it is separate from the
managed-identity connector used to query checkout telemetry.
For an existing deployment, follow the
[Incident Analytics setup guide](docs/incident-analytics.md). The dashboard
needs incident activity before it can show meaningful metrics.

Configuration uses the preview SRE data-plane API. Writes are journaled:
if an outcome is unknown, run `ObserveSre` and retain the ownership state;
do not replay the write. Existing unowned readiness resources are not adopted.
If an owned readiness agent's instructions differ from the current runbook,
`ConfigureSre` stops before changing the investigator. Reconcile the owned
agent safely before reconfiguring; do not delete it or discard ownership state
to bypass the check.
An earlier manually configured `Retailx daily health check` must be reconciled
before configuring the managed one, to avoid duplicate daily runs. The managed
configuration is covered by offline tests but has not yet been live-verified.

`Ready` must report `ready=True` before presenting. Then follow the
[presenter guide](docs/presenter-guide.md). The
[GitHub setup checklist](docs/github-setup.md) lists the one-time repository
settings.

After a merged change to `infra/checkout/latency-alert.bicep`, apply only the
alert while both live routes are `primary`. It returns disabled, so enable it
again:

```powershell
& $demo UpdateAlert -SubscriptionId $sub -EnvironmentName $environment
& $demo EnableAlert -SubscriptionId $sub -EnvironmentName $environment
```

## Teardown

After any incident is resolved:

```powershell
& $demo Down -SubscriptionId $sub -EnvironmentName $environment
& $identity Remove -SubscriptionId $sub -EnvironmentName $environment -Repository $repo
```

Cleanup deletes only resources it can verify as owned. Preserve the state and
reconcile any reported pending operation rather than retrying blindly.
Deployed resources incur costs until removed.
