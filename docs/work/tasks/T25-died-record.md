---
id: T25
title: A run that dies leaves a decidable state, a record and a diagnosis
status: ready
depends: T28
delegation: worker
wave: 1
---
## Goal
No run can be in an undecidable state. A run's condition is derivable from disk alone — `running`, `finished` or `died` — and a
`died` run gets a `result.json` with a diagnosis the moment any command looks at it. `status` says how long ago the run last
did anything, so "stale" stops being a guess in either direction: a live run is never called dead, and a dead run is never
silent.

## Evidence (easyshortlist T200 and two misdiagnoses on 2026-12-07)
A run died mid-stream and left `run-1.err` and a **20.7 MB** `run-1.jsonl` and nothing else: no `usage.json`, no
`result.json`, no `report.json`; `run.json` had been removed by the EXIT trap, so `status` could only call it stale. The log
held 8 compactions, 91 tool calls, 146 `message_end`, and ended on a `thinking_delta` — no end event.
The same day, in the other direction: three workers were started detached, one "stalled on a stale log" was called dead while
`pgrep` showed two alive. Both misdiagnoses come from the same missing thing: **absence of an artefact was asked to mean
something it never did**.

## Decisions
- **The heartbeat is the event log's own clock, plus a ticker when the log is quiet.** The harness writes `run-N.jsonl`
  continuously (60 403 update events in T200), so its mtime already proves progress. Add `runs/run-N.heartbeat`, touched by
  the progress follower (a process that is alive exactly while the worker is) every `ORCHESTRA_HEARTBEAT_SECS` (default 10),
  because a long prefill can stream nothing for a while. The state is `max(mtime(jsonl), mtime(heartbeat))`.
- **The heartbeat is local, never a network probe.** The state is the event log's mtime plus the follower's tick and the
  run's own pid — no HTTP check of the gateway or of a lane. A TLS/CA rotation, a gateway restart or a lane switch would
  then read as "the run died", which is the inversion of what a death detector must do: it must be certain about the run,
  not about the network. A lane-health signal is a separate thing, reported separately (2026-12-09: the estate CA landed
  in the host trust store, so a gateway probe now fails loudly instead of passing quietly — which is exactly why it must
  not be wired into the run state).
- **Three states, one function, no guessing.** A single shared `run_state <state-dir> <n>` answers `running` (pid alive),
  `finished` (`result.json` present), `died` (pid gone, heartbeat older than `ORCHESTRA_HEARTBEAT_STALE` (default 120 s), no
  `result.json`), or `unknown` (pid gone, heartbeat fresh — a race worth naming, not hiding). `status`, `watch`, `review`,
  `summary` and the preflight of `run`/`scout` all use it; `status --json` carries `state`, `heartbeat_age_s`, `last_event`.
- **The record is written when someone looks, not when the process dies.** `run.json` is removed by the EXIT trap, which is
  exactly why a dead run left nothing: a wrapper cannot write a record if it was killed with the worker. So every reader
  *reaps*: a `died` run without `result.json` gets one written (`died_before_record: true`, `reason`, `heartbeat_age_s`,
  `last_event`, and the counts from the log) under an exclusive lock on `runs/run-N.reap.lock`, so concurrent readers cannot
  double-write. Cheap, self-healing, and correct after a cgroup kill that takes the whole process tree — the case a wrapper
  cannot survive.
- **The diagnosis is classified, not guessed.** No report + compaction events present → `reason: "context-exhausted"` with
  `compactions`, `tool_calls`, `turns`. No report, no compaction → `no-report`. A signal death keeps its number (137, 124).
- **"Finished without a report" is not a death, and must not be dressed as one.** A run that left `result.json` and
  `usage.json` but no `report.json` never crossed the death line: it exited and skipped the one step nobody re-reads. It is
  `finished` with `report_missing: true` in `status --json` and one line on the end card — not a `died` record with a
  `reason`, which would make the reaper report a death that did not happen. The artifacts tell the three cases apart in one
  `ls`, and the reading should say which one it is (from a real run: T213, 68 tool calls, 14 compactions, report
  never written).
- **Polite exits still write the record themselves** (the existing path stays), and the reaper is the backstop, so the normal
  case is unchanged and byte-identical.
- **One prompt line, in the shared template** (`prompts/worker.md`): after about 25 tool calls without a write, write the file
  you have — a wrong patch is reviewable, a compacted context is not.
- **No new refusal**: a `died` run does not block the next run of the task (its claim is gone), it just stops being invisible.

## Owns
- `bin/orchestra-worker`: `run_state`, the reaper, `cmd_status` (`--json` fields), `cmd_watch`, `cmd_summary`, `cmd_review`,
  and the preflight call in `cmd_run`/`cmd_scout`.
- `prompts/worker.md`: the write-early line.

## Touches
- `tests/fixtures/flaky-harness.sh`: a mode that writes compaction events, then dies mid-stream (no report, no end event, no
  usage), and one that stops writing (quiet log) but stays alive.
- `tests/status.sh`: `running`/`finished`/`died`/`unknown` from disk alone; `heartbeat_age_s` and `last_event` in `--json`;
  a dead run is never reported as running, a live one never as died.
- `tests/run.sh`: the died-before-record case — after one `status`, `result.json` exists with `died_before_record` and the
  reason; the reaper is idempotent (two readers, one record); the happy path's record is unchanged.
- `tests/scout.sh`: the same guarantee for a scout (its claim is `<base>/.scout/<task>/run.json`).
- `docs/orchestrator-guide.md`: what the three states mean and that the reaper writes the record on read.
- `README.md`: the exit-code/state table row.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/status.sh`
- proof: `bash tests/run.sh`
- proof: `bash tests/scout.sh`
- proof: `bash tests/all.sh`
- Manual: with the compaction fixture, run the worker, let it die, then `status` — the run reads `died`, the next `status`
  is identical (no second record), and `result.json` names the compaction and tool-call counts.

## Out of scope
- The finish callback (`ORCHESTRA_ON_FINISH`, T27): it fires from the same place but is its own task.
- The spec lint rule that warns when a spec owns many files.
- Bounding what a worker may read, and any change to compaction itself (a harness concern).
- Trimming `message_update` deltas from the event log (a follow-up).