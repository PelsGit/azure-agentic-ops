# Retailx GitHub Copilot scenario

This scenario is independently owned. It must not depend on a Retailx or
OrderFlow deployment, resources, state or runtime code.

- Use synthetic data. Setup ends healthy; only a presenter starts a fault.
- The incident is a Belgian route change to the slow legacy price path. The
  Netherlands route remains primary.
- SRE investigates and publishes an unassigned issue; a human reviews it and
  assigns Copilot. SRE must not repair Azure or create, modify or merge PRs.
- For an incident issue, change only
  `scenarios/retailx-github-copilot/deploy/price-routes.json`. Restore the BE
  route to primary, preserve the NL route and open a PR for human review.
- Require proof for the exact current PR head in an isolated test environment
  before a human merges. Do not execute untrusted PR code with Azure credentials.
- Keep state under `.azure/retailx-github-copilot/<environment>/`. Refuse
  adoption, preserve ownership receipts on failure and observe unknown
  outcomes without replay. Teardown only verified owned resources.
- Do not commit credentials, live identifiers, customer data or operational
  receipts. Distinguish offline checks from live-verified behavior.
