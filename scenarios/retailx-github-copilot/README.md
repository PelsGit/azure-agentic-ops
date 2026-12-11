# Retailx GitHub Copilot

This independent synthetic checkout scenario demonstrates an SRE investigation
handed to a human-reviewed GitHub Copilot coding-agent pull request. It does
not require an existing Retailx deployment or share its Azure resources,
ownership state, GitHub environments or demo branch.

**Status: under construction.** The standalone deployment, automatic incident
handoff and exact-head test/release flow have not been verified. Do not use
this scenario for a live demonstration until its lifecycle and gates are
implemented and rehearsed.

The intended incident routes Belgian price lookups through a slower legacy
path while Dutch checkouts continue through the primary path. A presenter starts
the fault. SRE investigates and creates an unassigned issue; a human reviews
and assigns Copilot. The proposed repair changes only
[`deploy/price-routes.json`](deploy/price-routes.json), restoring the Belgian
route to primary. A human reviews and merges the resulting pull request.

The [investigator instructions](docs/sre-investigator.md) describe the
evidence, publication and approval boundaries. The route validator can be run
offline from the repository root:

```powershell
python .\scenarios\retailx-github-copilot\tools\check_routes.py --healthy
python -m pytest .\scenarios\retailx-github-copilot\tests
```

This is not a deployment guide. Azure resources incur costs; no automatic
expiry or budget enforcement is provided. Live rehearsal and teardown require
a separately verified owned lifecycle.
