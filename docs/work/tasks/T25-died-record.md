---
id: T25
title: A run that dies leaves a record and a diagnosis, not an empty worktree
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
A run can never end with no record: when the harness dies between `launch_worker` returning and the record writer — a crash,
an OOM kill of the process group, a `set -e` trip, a context exhausted under compaction — orchestra still writes
`runs/run-N.result.json` and prints a card, and the card names what happened ("context exhausted before a report: 8
compactions, 91 tool calls, 146 turns"). The worker prompt also tells a worker to write early, so the case is rarer rather
than only visible.

## Evidence (the T200 run, easyshortlist, 2026-12-07)
`.orchestra/runs/` held `run-1.err` and a **20.7 MB** `run-1.jsonl`, and nothing else: no `usage.json`, no `result.json`, no
`report.json`, worktree at the claim commit. The log ends mid-stream on a `thinking_delta`, with no `message_end` and no end
event; it contains **16 compaction events (8 compactions)**, 91 tool calls, 146 message ends, 54 turns.
The orchestrator was told the run ended "done" and found an untouched worktree. The existing guard
(`elif ! check_report …; then [ "$rc" = 0 ] && rc=4`) never ran: the shell exited before it. So "a run must not end 0 without
a report" was already true, and the hole is one layer earlier — the run left no record at all.

## Decisions
- **The record is written on every exit path**, not only the happy one: the post-launch section (models-used, usage,
  report check, `result.json`, card) is wrapped so that a failure or a signal still writes `result.json` with
  `died_before_record: true` and prints a card saying where it stopped. `run.json`'s EXIT trap already proves the shell can
  run cleanup on every path; this extends the same guarantee to the record.
- **The diagnosis comes from the events, not from a guess.** With no report and compaction events present →
  `reason: "context-exhausted"`, with the counts (`compactions`, `tool_calls`, `turns`). With no report and no compaction →
  `reason: "no-report"` as today (exit 4). A signal death keeps its number (137 killed, 124 timed out) and gets the same
  record.
- **Exit codes stay stable**: 4 = no valid report (now with a reason), 137/124 unchanged, and the `died_before_record` case
  is non-zero so `land` still refuses. The card carries the reason because scripts read codes but humans read cards.
- **One prompt line, in the shared template** (`prompts/worker.md`), not in per-repo specs: after about 25 tool calls
  without a write, write the file you have — a wrong patch is reviewable, a compacted context is not.
- **No new refusal and no behaviour change on the happy path**: a successful run's record is byte-identical.

## Owns
- `bin/orchestra-worker`: the post-launch record section of `cmd_run` and `cmd_scout` (one shared writer), the reason
  classification.
- `prompts/worker.md`: the write-early line.

## Touches
- `tests/fixtures/flaky-harness.sh`: a mode that writes compaction events and then dies mid-stream (no report, no end event).
- `tests/run.sh`: the died-before-record case — `result.json` exists with `died_before_record` and the reason, the exit is
  non-zero, and the card names it; plus the unchanged happy-path record.
- `tests/scout.sh`: the same guarantee for a scout (its own `run.json` and record).
- `docs/orchestrator-guide.md`: what "died before a record" means and what to do (narrow the spec, do not re-run unchanged).
- `README.md`: the exit-code table row.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/scout.sh`
- proof: `bash tests/all.sh`
- Manual: with the flaky fixture in the compaction mode, read the card and `result.json`: the reason line names the
  compaction count and the tool-call count, and `status` does not report the run as merely "stale".

## Out of scope
- The spec lint rule that warns when a spec owns many files (a separate task).
- Bounding what a worker may read, and any change to compaction itself (a harness concern).
- Trimming `message_update` deltas from the event log (a follow-up: 60 403 of T200's events were deltas for 146 messages).