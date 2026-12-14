# Retailx GitHub Copilot

This independently owned scenario is based on the Retailx checkout
architecture. It must not depend on, adopt, modify or delete any original
Retailx deployment, state, GitHub environment, branch, identity or resource.

- Preserve the copied checkout's real App Service, simulated on-premises price
  backends and POS, Arc, Monitor and SRE architecture.
- Store ownership separately at `.azure/retailx-github-copilot/<environment>/`.
  Use distinct names and tags, refuse adoption, observe unknown outcomes
  without replay, and delete only verified owned resources.
- One Azure environment. Setup ends healthy. The Belgian latency fault arrives
  only through a reviewed pull request from the fault workflow; Dutch checkout
  stays fast.
- Routes change only in
  `scenarios/retailx-github-copilot/infra/checkout/price-routes.json`. CI
  validates the exact Fault or Fix transition. Only a push to `main` (after a
  human-reviewed merge) applies routes to Azure, through the main-only
  `retailx-copilot-deploy` environment without a required reviewer. Never run
  PR code with Azure access.
- SRE investigates read-only and creates one unassigned GitHub issue without
  an approval card; Azure writes stay denied. It must not repair Azure, assign Copilot, or create
  or merge PRs. A human reviews the issue and manually assigns Copilot, then
  reviews and merges Copilot's pull request. These are the demo's only human
  gates besides merging the fault PR.
- Use scenario-specific workflows (`retailx-github-copilot-*.yml`), labels and
  identities. Do not touch Retailx's `demo/checkout` branch or baseline tags.
- Do not commit credentials, live identifiers, customer data or operational
  receipts. Distinguish documented behavior from live-verified results.
