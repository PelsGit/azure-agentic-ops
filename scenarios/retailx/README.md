# Retailx: hybrid checkout continuity

A synthetic hybrid retail demo with one Azure web till, one simulated
on-premises price backend, Azure Monitor and a Review-mode Azure SRE Agent.
Retailx is the hybrid-cloud scenario in the
[Azure Agentic Ops demo collection](../../README.md), primarily for customer
conversations where Azure Arc manages on-premises services.

| Incident | Customer impact | Human-approved repair |
|---|---|---|
| `latency` | Belgian checkouts wait about two seconds; Dutch checkouts stay fast. | Restore the Belgian App Service price route to `primary`. |
| `service` | The shared price service stops; both countries cannot check out. | Start the exact price service through Azure Arc. |

The web till remains reachable during the service outage, preserves the basket
and allows retry. Purchases and store data are synthetic; no real payment occurs.
The backend is an Azure-hosted hybrid simulation, not a production on-premises
deployment. Network peering is not a VPN.

The till's **Architecture** button (also available on the checkout result screen)
opens an interactive Azure service map. Recent checkout results highlight the
observed country-specific price path; optional operations are marked explicitly.
See [website architecture and publishing](docs/website-architecture.md).

## Deploy and prepare

Requirements: PowerShell 7.2+, Azure CLI with Bicep, Python 3, `ssh-keygen`,
and an account that can create resource groups and role assignments.
Run from this repository's root with the intended Azure account signed in.

```powershell
$sub = '<subscription-id>'
$envName = 'checkout01' # Fresh, neutral name; 3-12 lowercase letters/digits.
$region = 'italynorth' # Example only: validate against your subscription first.

# Check the complete template and provider eligibility without deploying.
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Preflight -SubscriptionId $sub -EnvironmentName $envName -Location $region -WithArc -AlertEmail '<alert-recipient>'

# Deploy the app, monitoring, SRE configuration and daily readiness brief.
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Up -SubscriptionId $sub -EnvironmentName $envName -Location $region -WithArc -AlertEmail '<alert-recipient>'

# Verify guest-command delivery, then install the guarded service controller.
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 ProbeArc -SubscriptionId $sub -EnvironmentName $envName
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 PrepareArc -SubscriptionId $sub -EnvironmentName $envName

# Wait for fresh telemetry and continue only when ready is True.
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Ready -SubscriptionId $sub -EnvironmentName $envName
```

Deployment and preparation do not inject a fault. To check deployment integrity
without running an incident, complete these steps and then run **Tear down**.
If an Arc command is pending or its outcome is unknown, use `ObserveArc` on
the same environment rather than submitting preparation again.

```powershell
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 ObserveArc -SubscriptionId $sub -EnvironmentName $envName
```

`Up` repeats provider preflight before provisioning. A failed preflight creates
no ownership manifest or cloud resources; you can select another region without
`Down`. Preflight may create a local SSH key but does not reserve capacity.
Listed SKU support is not subscription quota, and positive validation cannot
guarantee live allocation. B1 App Service instance quota (one Linux instance)
is separate from Standard BS Family VM quota (two vCPUs). Regions such as Italy
North or Spain Central are candidates, not guaranteed fallbacks. See
[Azure provider validation](https://learn.microsoft.com/en-us/cli/azure/deployment/sub#az-deployment-sub-validate).

After provisioning starts, all follow-up commands, including `Down`, infer the
region from the ownership manifest (including older manifests). Do not change
regions on an existing environment: complete owned `Down` first. Existing
deployment receipts without a matching manifest block a new `Up` before it
creates resources; reconcile their ownership or select a fresh environment name.

An Arc observation timeout now reports `status=Pending`, not a confirmed guest
failure or success. `ObserveArc` reads only the original command and records its
completed preparation or service-fault transition. Do not rerun `Inject` or
`PrepareArc` while pending. A recovered service still needs same-run evidence,
fresh BE/NL checkout telemetry, settled SRE actions and the common `Ready` gate.
After a route rollback, wait for App Service restart and telemetry ingestion
instead of reinjecting when the sample count is too small.
`ObserveArc` reports `NoPendingCommand` when completion was already recorded;
use `Ready`, not a replacement command. If admission finishes with a real guest
failure before applying a fault, `Ready` may retire that attempt only after
post-completion healthy service evidence and fresh customer samples prove it
was not applied. Partial guest side effects still require the exact-run `Undo`.

If Arc disconnects, first check whether the backend VM is running, including any
subscription-level shutdown automation. This lifecycle does not automatically
start a stopped VM, disable shutdown policies or use native VM guest commands.

Omit `-WithArc` for latency only and skip `ProbeArc`/`PrepareArc`. For a fresh
latency workbook/email-alert rehearsal without agents, use `-AlertsOnly`
instead; it cannot be combined with `-WithArc`.

## Run one incident

```powershell
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Inject -SubscriptionId $sub -EnvironmentName $envName -Scenario latency
# Or select -Scenario service, never both at once.
# Review and approve the SRE Agent's exact native action card.
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Ready -SubscriptionId $sub -EnvironmentName $envName
```

Repair and verify one incident, settle pending cards and wait for natural alert
clearance before explicitly starting the other. Faults persist until repair or
explicit undo; there is no timed or reboot recovery.

If an approval card says `commandRedactedUnavailable` or `unscannable`, do not
approve an unreadable action or allow the entire thread. Inspect the expanded
command: service repair must invoke only the approved controller for the current
machine and run, never reboot or change routes. An Arc Run Command creates a
command resource, which the portal may label "Creating new Azure resource";
that label alone is not enough to review the action. Keep the native human
approval gate; an unclear card is not permission to bypass it or resubmit.

To abandon an incident, deny pending SRE cards, let the thread settle, and run
`Undo -Scenario <service|latency>` followed by `Ready`. This is operator recovery,
not evidence that SRE performed the repair.

## Tear down

```powershell
.\scenarios\retailx\scripts\Invoke-CheckoutDemo.ps1 Down -SubscriptionId $sub -EnvironmentName $envName
```

`Down` removes the owned environment, agent, scheduled brief and tracked
external configuration/grants. Keep the gitignored `.azure\<env>\` ownership
state, and use the same checkout until cleanup completes. Unknown operations
and residuals must be reconciled, not bypassed by deleting state.
The state remains at the repository root after this reorganization; existing
`retailtx-*` resource and service names are unchanged. See the
[migration notes](../../docs/scenarios.md#retailx-migration-and-compatibility).
Deployed resources and agent runs are billable; expiry tags are not automatic
teardown. Reusable GitHub/Copilot identities have their own separate lifecycle.

## Guides and extensions

- [Scenario guide and verification boundaries](docs/checkout-latency-scenario.md).
- [Presenter runsheet](docs/presenter/checkout-latency-runsheet.md) and
  [interactive architecture](docs/presenter/checkout-architecture.html).
- [SRE to GitHub Copilot code loop](docs/checkout-code-loop.md):
  sanitized RCA issue, reviewed change to `demo/checkout`, gated deploy/reset;
  never use `main` as the demo change target.
- [Copilot cloud-agent identity](docs/copilot-cloud-agent.md).
- [Checkout delivery plan](docs/implementation-plan.md).
- [Personal Teams pilot](docs/teams-pilot.md): optional fixture-first front door
  to the Foundry assistant, with independently scoped live checkout attachment.
  Basic conversations are retained; further enrichment is paused. Live
  SRE-progress reporting remains unverified, not a supported presenter capability.
- [Foundry incident assistant](docs/incident-management-agent.md): optional,
  read-only business assistant with its own lifecycle; attaches to a checkout
  deployment for live evidence. The basic question-answering scope is retained;
  broader acceptance remains deferred, with recorded evidence limits in its doc.

The standalone foundation, disk, native guest-repair and posting/backlog proofs
are retired from the active tree. Their evidence remains in Git history and
closed issues/PRs, not as supported fallback deployments.
