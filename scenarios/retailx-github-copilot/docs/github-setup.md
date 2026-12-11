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

Pull request code never runs with Azure credentials. Only a merge to `main`
followed by an approved environment deployment changes Azure.

## Prepared by the scripts

`Invoke-CheckoutDeployIdentity.ps1 Configure`, `Grant` and `Check` prepare and
verify:

- A user-assigned managed identity with a federated credential for
  `repo:<owner>/<repo>:environment:retailx-copilot-deploy`.
- A custom role on the scenario web app only, allowing it to read and update
  app settings.
- The `retailx-copilot-deploy` environment with the presenter as required
  reviewer and a `main`-only deployment branch policy.
- Environment secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and
  `AZURE_SUBSCRIPTION_ID`, and variables `CHECKOUT_RESOURCE_GROUP` and
  `CHECKOUT_WEBAPP_NAME`.

## Repository settings already applied

Verify these before a demo because administrators can change them:

- Actions default workflow permissions are read-only, with **Allow GitHub
  Actions to create and approve pull requests** enabled so the fault workflow
  can open its PR.
- `main` requires one approving review, including for administrators.
- Labels `retailx-copilot-fault` and `retailx-copilot-incident` exist.
- Copilot coding agent (`copilot-swe-agent`) is assignable to issues.

## Presenter actions

1. **Merge the scenario pull request.** Workflows must be on `main` before they
   can be dispatched or triggered. The author cannot approve their own PR, so
   ask a second reviewer, or temporarily disable *Do not allow bypassing the
   above settings* for `main`, merge, and re-enable it.
2. **Verify the deployment identity.** In **Actions**, run **Retailx GitHub
   Copilot Routes Deploy** with mode `check` and approve the environment. It
   confirms OIDC sign-in and that the deployed routes match `main`.
3. **Connect SRE to GitHub.** Create a fine-grained personal access token for
   this repository only, with **Issues: read and write** and **Metadata:
   read-only**. Enter it only in the SRE Agent portal, following the
   [connector guide](agent-context/github-connector.md). Then run
   `ConfigureSre`, `VerifySre`, `EnableAlert` and `Ready` from the
   [README](../README.md#connect-sre-to-github) with the exact exposed tool
   names.
4. **During the demo**, approve the deployment environment twice (fault and
   fix) and, if prompted, **Approve and run workflows** on Copilot's PR.

Fault pull requests are authored by `github-actions` and fix pull requests by
Copilot, so the presenter can review and approve both.
