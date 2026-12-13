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
  F[Fault PR: BE to legacy] -->|human merge| D1[Gated deploy]
  D1 --> A[Latency alert]
  A --> S[SRE investigates]
  S -->|native approval| I[Unassigned issue]
  I -->|human assigns| C[Copilot fix PR]
  C -->|human review and merge| D2[Gated deploy]
  D2 --> R[Ready: recovery evidence]
```

1. A presenter dispatches the fault workflow. It opens a reviewed pull request
   that changes only the Belgian route in
   [`infra/checkout/price-routes.json`](infra/checkout/price-routes.json).
2. After a human merges it, the deploy workflow waits for approval of the
   `retailx-copilot-deploy` environment and applies the routes.
3. Belgian checkouts slow down; Dutch checkouts stay fast. The alert triggers
   the SRE Agent, which investigates read-only and, after native approval,
   creates one **unassigned** issue.
4. A human reviews the issue and **manually assigns Copilot**. Copilot opens a
   pull request restoring the Belgian route. CI validates the transition.
5. A human reviews and merges it, approves the deploy and runs `Ready` to prove
   recovery with fresh Belgian and Dutch checkout evidence.

Setup ends healthy; only the presenter injects the fault, and only through a
pull request.

## Prepare the estate

Requirements are PowerShell 7.2 or newer, Azure CLI with Bicep, Python 3,
`ssh-keygen`, and a signed-in Azure user able to create the scenario's
resources and scoped role assignments. Run from the repository root.
Deployment incurs Azure charges.

Supply the approved alert recipient privately in the provisioning session only.
Set `RETAILTX_ALERT_EMAIL` in that session (or pass `-AlertEmail` for one
invocation); never commit, post, or save the address in a script, state file,
or GitHub, and never infer it from the Azure sign-in. A fresh estate must pass
`Preflight -WithArc` in the same session before `Up`; both stop before any
provider validation or deployment while the recipient is missing or invalid.
Later commands do not need the address.

```powershell
$sub = '<subscription-id>'
$environment = '<environment-name>'
$region = 'swedencentral'
$env:RETAILTX_ALERT_EMAIL = '<approved-alert-recipient>' # this session only; do not save or commit
$demo = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1'
$identity = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDeployIdentity.ps1'

& $demo Preflight -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc
& $demo Up -SubscriptionId $sub -EnvironmentName $environment -Location $region -WithArc
& $demo PublishFrontend -SubscriptionId $sub -EnvironmentName $environment
& $demo ProbeArc -SubscriptionId $sub -EnvironmentName $environment
& $demo PrepareArc -SubscriptionId $sub -EnvironmentName $environment
```

If `PrepareArc` reports a pending command, run `ObserveArc` until it finishes;
never resubmit. `Up` records ownership under the repository-root
`.azure/retailx-github-copilot/<environment>/`; preserve this ignored
directory until verified cleanup.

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

This connector step is a separate human action after provisioning: a human
creates the limited credential in the SRE portal, and only then does the
operator run `ConfigureSre`. If `EnableAlert` reports a pending outcome, run
`ObserveAlert` to settle that original operation; do not replay it.
`EnableAlert` re-verifies the owned action group's single email receiver
before enabling the alert. `Ready` must report `ready=True` before
presenting. Then follow the
[presenter guide](docs/presenter-guide.md). The
[GitHub setup checklist](docs/github-setup.md) lists the one-time repository
settings.

## Teardown

After any incident is resolved:

```powershell
& $demo Down -SubscriptionId $sub -EnvironmentName $environment
& $identity Remove -SubscriptionId $sub -EnvironmentName $environment -Repository $repo
```

Cleanup deletes only resources it can verify as owned. Preserve the state and
reconcile any reported pending operation rather than retrying blindly.
Deployed resources incur costs until removed.
