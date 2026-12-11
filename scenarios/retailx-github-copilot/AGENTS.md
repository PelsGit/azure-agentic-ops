# Retailx GitHub Copilot

This independently owned scenario is based on the Retailx checkout
architecture. It must not depend on, adopt, modify or delete any original
Retailx deployment, state, GitHub environment, branch, identity or resource.

- Preserve the copied checkout's real App Service, simulated on-premises price
  backends and POS, Arc, Monitor and SRE architecture. Do not substitute the
  simplified prototype.
- Store ownership separately at `.azure/retailx-github-copilot/<environment>/`.
  Use distinct names and tags, refuse adoption, journal mutations, observe
  unknown outcomes without replay, and delete only verified owned resources.
- Setup ends healthy. Only the presenter starts the Belgian latency fault;
  Dutch checkout stays fast. Do not start a service outage automatically.
- SRE investigates and creates an unassigned GitHub issue after native human
  approval. It must not repair Azure, assign Copilot, or create or merge PRs.
  A human reviews the issue and manually assigns Copilot.
- The incident PR changes only
  `scenarios/retailx-github-copilot/infra/checkout/price-routes.json`, restoring
  the Belgian route to primary while retaining the fault reference. Require
  exact-current-head offline test evidence and human review before merge.
  The presenter deploys after merge; do not deploy an unmerged PR to Azure.
- Use scenario-specific GitHub environments, labels, identities and workflows.
  Do not touch Retailx's `demo/checkout` branch or its immutable baseline tags.
- Do not commit credentials, live identifiers, customer data or operational
  receipts. Distinguish documented behavior from live-verified results.
