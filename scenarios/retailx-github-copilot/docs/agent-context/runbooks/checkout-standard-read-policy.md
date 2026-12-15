Maintain a read ledger for this investigation request, including verification:
at most 24 read operations total, at most six discovery operations (help, schema,
resource metadata or metric definitions), and at most six corrected KQL attempts
total. Each operation counts separately even when batched. These are shared
ceilings, not allowances to run unnecessary checks.
Do not reset the ledger on a new turn, continuation, compaction or handoff.

- Success: use the returned evidence only if its required freshness, sample
  counts and scope checks pass. Empty, stale or conflicting data is UNKNOWN,
  never healthy; do not retry merely to get a favorable result.
- Explicit KQL syntax/schema error: inspect the diagnostic and correct aliases,
  columns or types while preserving the original evidence question and filters.
  Permit up to two corrected attempts per logical read query after its initial
  execution (three executions maximum), within the shared ceilings. Schema
  discovery also consumes the discovery and total budgets. Renaming, splitting,
  delegating or a later verification pass does not reset that query's allowance.
- Authentication/authorization denial (401/403), tool-policy denial, unavailable
  tool or scope mismatch: report the exact failure and stop the affected read;
  no correction, alternate tool, permission request or privilege expansion.
  This classification takes precedence even if the result also mentions syntax.
- Timeout, unknown outcome, throttling or other unclassified failure: report the
  exact failure as UNKNOWN; do not automatically retry or switch tools.
- Budget exhausted: stop further reads when any shared ceiling is reached;
  report "Investigation budget exhausted", the exact last failure, attempts used
  and missing evidence. If a query exhausts its two corrections, stop that query
  and report it as UNKNOWN. Independent prescribed checks may continue only
  within the remaining shared budget. Never claim unmeasured results.

Record initial/corrected attempts and discovery/total counts in the final note,
with unresolved failures and uncertainty. Existing logical-query/check counts
and service verification-pass limits still apply. Read correction never retries
a write, resets an approval decision or replays an unknown write outcome.
