Use only the reads needed to investigate and verify the evidence. Where issue
creation is authorized, complete the duplicate-issue checks before writing.

- Success: use the returned evidence only if its required freshness, sample
  counts and scope checks pass. Empty, stale or conflicting data is UNKNOWN,
  never healthy; do not retry merely to get a favorable result.
- Explicit KQL syntax/schema error: inspect the diagnostic and correct aliases,
  columns or types while preserving the original evidence question and filters.
  Permit up to two corrected attempts per logical read query after its initial
  execution (three executions maximum). Renaming, splitting, delegating or a
  later verification pass does not reset that query's allowance. If both
  corrections fail, report the query as UNKNOWN; independent checks may continue.
- Authentication/authorization denial (401/403), tool-policy denial, unavailable
  tool or scope mismatch: report the exact failure and stop the affected read;
  no correction, alternate tool, permission request or privilege expansion.
  This classification takes precedence even if the result also mentions syntax.
- Timeout, unknown outcome, throttling or other unclassified failure: report the
  exact failure as UNKNOWN; do not automatically retry or switch tools.

Report unresolved failures and uncertainty. Existing logical-query/check counts
and service verification-pass limits still apply. Read correction never retries
a write, resets an approval decision or replays an unknown write outcome.
