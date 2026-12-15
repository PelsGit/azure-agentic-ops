# Presenter guide

This guide walks through the Retailx GitHub Copilot incident loop from start
to finish in one Azure environment. Every route change reaches Azure only
through a human-reviewed pull request merged to `main`, which deploys
automatically. The presenter's only other action is assigning Copilot.

## What the audience sees

Retailx is a synthetic self-checkout application. Its Azure web till calls
price services on an Azure VM representing an on-premises datacenter. Azure
Arc connects the VM; Application Insights and Azure Monitor observe the
checkout path. A POS simulator on the VM keeps Belgian and Dutch checkouts
flowing. Purchases, stores and payments are simulated.

| Step | Who | GitHub or Azure surface |
| --- | --- | --- |
| Inject fault | Presenter | **Retailx GitHub Copilot Fault PR** workflow opens a PR |
| Merge fault | Presenter | PR review and merge; the deploy runs automatically |
| Detect | Azure Monitor | Belgian latency alert |
| Investigate | SRE Agent | Read-only queries, then creates an unassigned issue |
| Hand off | Presenter | Assigns Copilot to the issue |
| Fix | Copilot | Pull request restoring the Belgian route |
| Review and release | Presenter | PR review and merge; the deploy runs automatically |
| Verify | Presenter | `Ready` reports fresh healthy evidence |

## Before the session

1. Complete the [scenario README](../README.md) and the
   [GitHub setup checklist](github-setup.md).
2. Set the variables used below in a PowerShell 7 session at the repository
   root:

   ```powershell
   $sub = '<subscription-id>'
   $environment = '<environment-name>'
   $demo = '.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1'
   ```

3. Run `& $demo Ready -SubscriptionId $sub -EnvironmentName $environment`. It
   must report `ready=True`: fresh Belgian and Dutch checkouts, p95 below
   500 ms, both routes `primary`, SRE configured and the alert enabled.
4. Confirm `main` declares both routes `primary` in
   `scenarios/retailx-github-copilot/infra/checkout/price-routes.json`, and
   that no PR titled `[retailx-copilot-fault]` and no open
   `retailx-copilot-incident` issue remain from a previous run.
5. Open these tabs:
   - The till web app (`checkoutUrl` in the `Ready` output).
   - Application Insights for the scenario, to show request duration by country.
   - The SRE Agent portal for the scenario's agent.
   - The repository's **Actions**, **Pull requests** and **Issues** pages.

## 1. Show a normal day (2 minutes)

### Miniature markets

The site opens on the **Store floor**. It has no simulated slowdown; slow
Belgian checkouts appear only after the fault pull request is merged. In one
presenter tab, select **Start live run**. Utrecht (`NL-401`) and
Antwerp South (`BE-102`) each have three kiosks and room for twelve waiting
shoppers. Both stores receive the same constant offered traffic: approximately
one shopper every **0.5 seconds** (two per second per store). Rails with
alternating end openings explain the serpentine walk; shoppers follow those
openings and leave the line before turning into the kiosk aisle. Kiosks take
shoppers from the head of the line in FIFO order; independent requests may
complete in a different order.

Healthy stores should keep up; at roughly 1.8-second checkout responses the
slow store develops a visible standing queue. This is offered traffic, not a
promise of two successful purchases per second. A full line turns additional
arrivals away and increments **Not admitted (full)**; these shoppers neither
appear off-floor nor submit requests, and are not failed checkouts. There is
no hidden retry or deferred overflow backlog. Walking and occupied kiosks can
also limit throughput. Browser scheduling may reduce the arrival rate; missed
arrivals are never replayed in a catch-up burst.

Each kiosk timer runs from submission to receipt, with no extra dwell.
**Last checkout** and **Avg checkout** measure successful browser round-trips,
not Azure server duration. **Shoppers waiting** counts everyone in the
serpentine line, including walkers. **Avg queue wait** averages stationary
time in line for shoppers dispatched to a kiosk, including zero waits.
These are simulated queue metrics. Both averages reset on a new run.
No live control can change the route. Pausing stops new requests; outstanding
requests settle. The live run continues when the tab is hidden, subject to
browser suspension or tab disposal. End the run to stop permanently.
A run keeps sending until you select **End run**, so it covers the fault,
alert and fix; its one-hour deadline applies even while the tab is hidden. No
requests are sent after that deadline when the browser resumes. Select **Start
new run** to clear the floor and begin again without reloading. Do not restart
while showing a backlog drain. A timeout blocks that store without replay;
investigate the service before starting another run. Use `Ready`, not the
animation, to prove recovery.

This increases the previous floor traffic from about 0.83 to two offered
shoppers per second per store, in addition to the VM's independent POS
traffic. One floor tab offers at most 7,200 arrivals per store during its
one-hour run (14,400 total); capacity and safety stops can reduce actual
requests. Do not open multiple live floor tabs.

Offline verification runs the actual controller and walking code with a
deterministic clock and test-only responses at 60 ms (NL) and 1.8 s (BE).
Over 90 seconds, both stores receive 180 offered arrivals: the fast store
completes 174, has five shoppers walking and no overflow; the slow store
completes 108, has ten queued and turns away 59. These are local simulation
results, not Azure observations or fabricated live outcomes. Tests also cover
FIFO kiosk allocation, rail openings, twelve-person capacity, no retry and
the one-hour stop. The increased load, browser rendering/suspension behavior,
actual response distribution and recovery backlog drain still require an
authorized live rehearsal after normal human-reviewed release. This change
does not deploy, inject a fault or reset the demo.

Open **Basket till** (`/till`) and complete a Belgian and a Dutch checkout. Both return quickly.
Use the architecture view in the till to explain the price route per country
and that routes are declared in Git, not changed in the portal.

## 2. Introduce the change through GitHub (3 minutes)

1. In **Actions**, run **Retailx GitHub Copilot Fault PR** on `main`.
2. It opens `[retailx-copilot-fault] Route Belgian price lookups to legacy
   (CHG-n)`, labelled `retailx-copilot-fault`. Show the one-line diff:
   `PRICE_ROUTE_BE` changes to `legacy` and `ROUTE_CHANGE_REF` records the
   change.
3. Explain that this is a realistic, reviewed configuration change. Merge it.
4. **Retailx GitHub Copilot Routes Deploy** starts automatically and applies
   the routes to the web app with OIDC; no secret is stored.

## 3. Show the impact (3 to 5 minutes)

Belgian checkouts now take about two seconds but still succeed; Dutch checkouts
stay fast. Applying the route restarts the web app, so for a minute or two
both countries may briefly stall; this is expected and is not the fault. Show
the steady state in the till and in Application Insights. The latency alert
fires on the Belgian median after about five minutes of sustained slow
checkouts; a brief restart spike does not move the median.

## 4. SRE investigates and opens an issue (5 to 10 minutes)

1. In the SRE Agent portal, open the incident thread created by the alert.
2. Show the read-only evidence: Belgian versus Dutch median and p95 latency
   and the `legacy`
   route and change reference (`CHG-n`) that every checkout reports in
   Application Insights. SRE never reads App Service settings; if it asks for
   extra permissions, reject the request and do not grant access.
3. SRE creates one issue with `issue_write` `method=create` without an
   approval card. Show the call in the thread: a body with the marker line, the
   `retailx-copilot-incident` label and **no assignees**.
4. Open the unassigned issue. Compare the baseline and incident tables,
   UTC timeline, dependency evidence and sanitized KQL. Highlight what SRE
   ruled out and what still needs to be confirmed in the repository.

## 5. Hand off to GitHub Copilot (1 minute)

Review the issue as the on-call engineer would. On GitHub.com choose
**Assignees** > **Copilot**, target `main`, select **Retailx Checkout Engineer**
and explicitly select **MAI Code 2** before confirming. SRE cannot assign
Copilot itself. If the specialist is missing, check that the
[agent profile](../../../.github/agents/retailx-checkout-engineer.agent.md)
is on `main` before proceeding. The profile requests MAI Code 2, but do not
assume the cloud session honors the preference. Check the model picker and
session evidence during rehearsal; if unavailable, report the model as
unverified rather than presenting Auto as MAI. See GitHub's
[agent configuration](https://docs.github.com/en/copilot/reference/custom-agents-configuration)
and [cloud model selection](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/cloud-agent/changing-the-ai-model).

## 6. Review Copilot's pull request (5 to 15 minutes)

1. Copilot reacts to the issue and opens a draft pull request. Show the agent
   session log if time allows.
2. The expected diff changes only `PRICE_ROUTE_BE` back to `primary` in
   `price-routes.json`, keeping `PRICE_ROUTE_NL` and the same
   `ROUTE_CHANGE_REF`.
3. **Retailx GitHub Copilot CI** runs on Copilot's pushes without approval
   and validates the Fix transition against `main`.
4. When CI passes and Copilot marks the PR ready, review the diff and merge
   it. `main` enforces no approval count, so the presenter's review is the
   human gate; Copilot cannot merge its own PR.

## 7. Release and verify recovery (5 to 10 minutes)

1. Show **Retailx GitHub Copilot Routes Deploy** applying the fix after the
   merge.
2. Show new Belgian checkouts returning quickly in the till.
3. Run `Ready`. After at least five fresh Belgian and Dutch checkouts in the
   last five minutes per country, check for `ready=True`. Separately confirm
   both countries' post-deployment primary samples in Application Insights
   carry the issue's change reference and pricing latency is back to baseline.
   `Ready` alone does not correlate references. The alert resolves on its own.
4. Close the issue if Copilot's PR did not close it, and summarise the loop:
   one change, detected by Azure Monitor, diagnosed by SRE, fixed by Copilot,
   released by people.

## Reset and stop

- The environment is ready for the next run once `Ready` reports `ready=True`
  and `main` declares both routes `primary`.
- If a run is abandoned while Belgium is `legacy`, open a pull request that
  restores `primary` on `main` and merge it; the deploy runs automatically. Do not change
  the web app settings in the portal; the next deploy would overwrite them.
- To stop costs, follow the teardown in the [README](../README.md#teardown).

## Troubleshooting

| Symptom | Action |
| --- | --- |
| Fault workflow refuses to run | Close the old fault PR, or restore `primary` on `main` |
| Deploy waits for approval | Remove the required reviewer: rerun `Invoke-CheckoutDeployIdentity.ps1 Configure` |
| No alert | Check `Ready`; the alert must be enabled and traffic flowing |
| SRE tool call fails | Check the connector token and the exact tool names in `ConfigureSre` |
| Copilot not assignable | See the [GitHub setup checklist](github-setup.md) |
| CI did not run on Copilot's PR | Approve and run workflows once, then disable **Require approval for workflow runs** ([GitHub setup](github-setup.md)) |
