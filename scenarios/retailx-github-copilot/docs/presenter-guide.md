# Presenter guide

**Status:** the standalone scenario is under construction. Do not start a
fault until the GitHub deployment and evidence gates are implemented and
verified. No complete SRE-to-Copilot rehearsal has been established.

## What the audience sees

Retailx is a synthetic self-checkout application. Its Azure web till calls
price services on an Azure VM representing an on-premises datacenter. Azure
Arc connects the VM; Application Insights and Azure Monitor observe the
checkout path. Purchases, stores and payments are simulated.

In the intended incident, the Belgian route changes from the fast primary
price service to a slow legacy service. Dutch traffic stays on the primary
service. Monitor detects country-specific latency and an SRE Agent
investigates. A human permits one issue to be created, reviews it and
assigns GitHub Copilot. Copilot proposes a fix; a human reviews the test
evidence, approves the PR and authorizes release. The demo ends only after
new Belgian and Dutch checkout results show recovery.

## Before the session

1. Deploy the independent estate and configure its SRE connector using the
   [scenario README](../README.md). Preserve its ownership state.
2. Verify GitHub Copilot coding agent access for this repository and the
   presenter's account. The presenter must be able to review the SRE issue
   and manually assign Copilot.
3. Ensure an independent person can approve PRs into `main`. The PR author
   cannot provide the required approving review.
4. Verify the scenario-specific GitHub test and production environments, their
   reviewers and deployment identities. Both target this demo's App Service;
   never reuse the original Retailx `demo/checkout` branch, environments,
   state or credentials.
5. Run the scenario's `Ready` check and open the web till. Confirm new
   checkouts in both countries are healthy. A process health response alone
   is not proof of successful or fast checkouts.

## Run the incident

1. Open the till and its **Architecture** walkthrough. Show a Belgian
   checkout and a Dutch checkout using the fast service.
2. After the fault workflow and its provenance gates are available, the
   presenter opens and obtains approval for a fault PR changing the
   scenario's declared Belgian route to `legacy`. Authorize the corresponding
   gated deployment. Do not simulate a different Azure-only change: Copilot
   needs an actual faulty source revision to fix.
3. Show the difference between Belgian and Dutch checkout behavior. Wait for
   fresh, sufficient Monitor samples and the actual alert; do not infer an
   alert from a slow browser response.
4. Open the SRE investigation and inspect its evidence. For any proposed
   issue creation, inspect the native approval card: it must create exactly
   one unassigned issue in the intended repository. Do not use blanket
   approval. If the write times out or its outcome is unknown, stop and
   reconcile rather than retrying.
5. Review the issue and its observed source revision, then manually assign
   GitHub Copilot. SRE must not assign Copilot or directly change the route.
6. Review Copilot's PR. The fix is limited to
   `scenarios/retailx-github-copilot/infra/checkout/price-routes.json`,
   restoring Belgium to `primary` and preserving the Dutch route. Require
   evidence for the exact current PR head. A reviewer-approved test uses the
   demo App Service and can restore the live route before the PR is merged;
   this is a test, not a production release.
7. An independent reviewer approves the PR. After merge, a person authorizes
   the scenario's gated production release. Wait for fresh Belgian and Dutch
   checkout evidence and natural alert clearance before calling it recovered.

The GitHub workflow names, deployment inputs and commands will be documented
once the remaining provenance and identity integration is complete. A PR,
approval or successful workflow alone is not evidence that the SRE alert
fired or that customer-facing recovery occurred.

## Stop safely

Deny any pending SRE approval card if abandoning the incident, let running
operations settle, and follow the scenario's explicit recovery procedure.
Never replay an uncertain write. Keep ownership state until `Down` verifies
cleanup; the [README](../README.md) contains the teardown command.
