# GitHub setup

This scenario uses its own GitHub environments and labels. It does not use or
modify the original Retailx `demo/checkout` branch, baseline tags or
deployment identity.

## Prepared in this repository

The following settings were checked during setup; verify them again before a
demo because repository administrators can change them:

- GitHub Actions is enabled. `main` requires one approving review and the
  rule applies to administrators.
- The previously prepared `retailx-copilot-test` and `retailx-copilot-prod`
  environments allow `main` and require `PelsGit` as a deployment reviewer.
  The simplified flow does not use a pre-merge Azure test deployment.
- The labels `retailx-copilot-incident`, `retailx-copilot-fault` and
  `retailx-copilot-test-deploy` exist.

## Remaining configuration

1. Verify Copilot coding agent is available and permitted for this repository
   and that the presenter can assign it to an issue.
2. Arrange an independent `main` PR reviewer; the author cannot approve their
   own PR.
3. Configure the SRE Agent's GitHub MCP connector as described in the
   [scenario README](../README.md). Token creation and entry belong in the
   native GitHub and SRE interfaces, not chat or repository files.
4. Finish the presenter-controlled, post-merge deployment path for this
   scenario's owned App Service. **This integration is not yet complete.**
   No separate test environment or pre-merge Azure deployment is needed.
   Do not use original Retailx credentials or execute untrusted PR code with
   Azure access.
5. Verify the merged scenario workflows and complete a live rehearsal before
   treating the fault, issue handoff, fix deployment or alert as operational.

The environment approval is separate from the required human PR review.
Passing a workflow alone does not establish a successful customer checkout.

The read-only `scripts/verify_reviewed_route.py` checks a merged fault or fix
PR, its exact-head offline check, independent human review and the declared
route transition. It does not deploy or establish recovery, and is not yet
integrated with the presenter-controlled deployment path. Its behavior against
live GitHub PRs remains unverified.
