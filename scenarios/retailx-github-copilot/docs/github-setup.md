# GitHub setup

This scenario uses its own workflows, deployment environment, labels and Azure
identity. It does not use or modify the original Retailx `demo/checkout`
branch, baseline tags or deployment identity.

## Workflows

| Workflow | Trigger | Azure access |
| --- | --- | --- |
| `retailx-github-copilot-ci.yml` | Pull requests and pushes touching the scenario | None. Runs tests and validates the route transition against the PR base |
| `retailx-github-copilot-fault.yml` | Manual dispatch | None. Opens the fault pull request |
| `retailx-github-copilot-deploy.yml` | Push to `main` changing `price-routes.json`, or manual dispatch in `check` or `apply` mode | OIDC through the `retailx-copilot-deploy` environment, limited to the scenario web app |

Pull request code never runs with Azure credentials. Only a human-reviewed
merge to `main` changes Azure; the deploy then runs without a separate
approval.

## Prepared by the scripts

`Invoke-CheckoutDeployIdentity.ps1 Configure`, `Grant` and `Check` prepare and
verify:

- A user-assigned managed identity with a federated credential for
  `repo:<owner>/<repo>:environment:retailx-copilot-deploy`.
- A custom role on the scenario web app only, allowing it to read and update
  app settings.
- The `retailx-copilot-deploy` environment with a `main`-only deployment
  branch policy and no required reviewer. `Configure` removes an existing
  reviewer; `Check` reports `RequiredReviewers` as empty.
- Environment secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and
  `AZURE_SUBSCRIPTION_ID`, and variables `CHECKOUT_RESOURCE_GROUP` and
  `CHECKOUT_WEBAPP_NAME`.

## Repository settings already applied

Verify these before a demo because administrators can change them:

- Actions default workflow permissions are read-only, with **Allow GitHub
  Actions to create and approve pull requests** enabled so the fault workflow
  can open its PR.
- `main` requires a pull request (admins included) but no approving review.
  This is a single-maintainer demo repository, so the presenter reviews PRs
  and merges them directly. The PR requirement stops unreviewed workflow code,
  which runs on Copilot's pushes without approval, from pushing to `main`.
- Labels `retailx-copilot-fault` and `retailx-copilot-incident` exist.
- Copilot coding agent (`copilot-swe-agent`) is assignable to issues.
- **Require approval for workflow runs** is disabled under **Settings >
  Copilot > Cloud agent**, so CI runs on Copilot's pushes without an
  **Approve and run workflows** click. GitHub has no API for this setting.

## Presenter actions

1. **Merge the scenario pull request.** Workflows must be on `main` before they
   can be dispatched or triggered. Review it and merge once CI passes.
2. **Verify the deployment identity.** In **Actions**, run **Retailx GitHub
   Copilot Routes Deploy** with mode `check`. It
   confirms OIDC sign-in and that the deployed routes match `main`.
3. **Connect SRE to GitHub.** Create a fine-grained personal access token for
   this repository only, with **Issues: read and write** and **Metadata:
   read-only**. Enter it only in the SRE Agent portal, following the
   [connector guide](agent-context/github-connector.md). Then run
   `ConfigureSre`, `VerifySre`, `EnableAlert` and `Ready` from the
   [README](../README.md#connect-sre-to-github) with the exact exposed tool
   names.
4. **During the demo**, the presenter merges the fault PR, assigns the SRE
   issue to Copilot, and reviews and merges Copilot's fix PR. There are no
   deployment, workflow-run or SRE approval prompts.

Fault pull requests are authored by `github-actions` and fix pull requests by
Copilot, so the presenter can review and merge both.
