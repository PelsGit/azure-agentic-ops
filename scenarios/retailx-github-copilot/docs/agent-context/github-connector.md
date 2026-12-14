# GitHub issue connector and SRE configuration

After the scenario's owned `Up` finishes and its SRE Agent is Running, but
before `ConfigureSre`, a human creates a short-lived fine-grained GitHub PAT
limited to the demo repository: Issues read/write and Metadata read-only.
Grant no Contents, pull request, Actions or other permissions. Enter the PAT
only in the protected SRE Agent **Builder > Connectors > Add connector > MCP >
GitHub MCP** credential field. Do not send it to chat, commands, environment
variables, state or logs. Wait for any GitHub owner approval.

Select only `list_issues`, `issue_read` and `issue_write` from that connector.
Discover and supply their exact common-prefix tool names. Confirm their
deployed schemas support complete pagination, full issue reads, and unassigned
`issue_write` method `create`; the script checks the selected names, not schema
semantics or credential validity. `ConfigureSre` puts these three tools on the
global allow list, so they run without an approval card. Generic `issue_write`
also supports updates: the investigator instructions and the PAT's single
repository scope are the boundary, not a server-enforced create-only restriction.

From the owning checkout, after replacing placeholders:

```powershell
$common = @{ SubscriptionId = '<subscription-guid>'; EnvironmentName = '<environment>' }
$tools = @('<actual-prefix>_list_issues', '<actual-prefix>_issue_read', '<actual-prefix>_issue_write')
.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1 ConfigureSre @common `
    -IssueRepository '<owner>/<repository>' -SreIssueTools $tools
.\scenarios\retailx-github-copilot\scripts\Invoke-CheckoutDemo.ps1 VerifySre @common
```

If a configuration operation times out or fails after submission, preserve the
state and run `ObserveSre` with the same `$common`. It only observes the original
write. If the expected result is not visible, stop and inspect the original
operation; do not replay, delete or hand-edit the journal. A later successful
observation permits configuration to continue from its next stage.

`VerifySre` checks current identity roles, Review mode, alert/workspace binding,
the exact connector profile, approval policy, investigator, response filter,
hooks, overrides, threads and Azure Monitor connectivity. It does **not** prove
that a real alert routed successfully, that the PAT works, or that end-to-end
publication and recovery have been rehearsed. The filter uses the alert title
and workspace rather than an exact-ID predicate. Verify the actual incident's
alert ID and carry out a separately authorized controlled rehearsal before
claiming a working demo. The SRE agent has no permitted Azure repair action.
Both SRE principals must retain the required resource-group reader roles.
The platform's default Monitoring Contributor assignment is accepted only at
the owned subscription, as in the Orderflow scenario; any other write-capable
role or scope blocks configuration and verification.

SRE creates one unassigned issue without an approval card. Azure writes,
shell and Python tools stay on the deny list. After publication the human
reviews the issue and manually assigns Copilot; that assignment is the handoff.
Settle any unknown publication before retrying or retiring the connector. Revoke the dedicated PAT after all operations settle.
