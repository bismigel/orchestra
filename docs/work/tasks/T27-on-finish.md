---
id: T27
title: One finish callback any harness can use, fired once, with a digest
status: ready
depends: T25, T22
delegation: worker
wave: 1
---
## Goal
`ORCHESTRA_ON_FINISH=<command>` runs exactly once when a run finishes or is reaped as died, whichever process got there first,
detached with its own timeout, and carrying enough on its command line to be useful without reading the transcript. `herdr
agent prompt <me> "from orchestra: T203 exit 0"` is one value of it — not a special case in the code — so pi, Claude Code and
agy all get the same behaviour, and a lost notification is recoverable from disk.

## Evidence
On 2026-12-07 three workers were launched detached (to survive a herdr restart) and the orchestrator learned their outcome by
polling a log file that could be stale in both directions; one was called dead while two processes were alive. The watch pane,
which exists for exactly this, was not in use because herdr had crashed. A run that ends should be able to say so, once, in
whatever channel the orchestrator is actually listening to.

## Decisions
- **Fired by whoever writes the finish record**, under the same exclusive lock (`runs/run-N.finish.lock`): the worker's own
  exit path in the normal case, the reaper (T25) when the process died. Exactly once across both, by construction.
- **Detached, bounded, never fatal.** The callback runs in its own process group with `ORCHESTRA_ON_FINISH_TIMEOUT` (default
  30 s); its failure, timeout or absence is logged and never changes the run's exit code. A notification bug must not turn a
  clean run into a failed one.
- **Everything it needs is in the environment**: `ORCHESTRA_TASK`, `ORCHESTRA_RUN` (the run number), `ORCHESTRA_EXIT`,
  `ORCHESTRA_WORKTREE`, `ORCHESTRA_STATE`, `ORCHESTRA_DIGEST`, `ORCHESTRA_REAPED` (`0`/`1`). Nothing to parse.
- **The digest is the recoverable part**: `sha256` over `report.json`, `result.json` and `diff --stat`, so a callback that
  arrives days late (reaped on read) can be compared with what is on disk. A callback is a fast path; disk stays the truth.
- **Precedence unchanged**: set by the profile like every other `ORCHESTRA_*` key, so a repo can point it at its own channel
  and a single run can override it in the environment.
- **`doctor` says whether it is set**, one line, like the fallback line, because a callback nobody configured is a silent
  promise.

## Owns
- `bin/orchestra-worker`: `load_config` key, the fire path shared with the record writer, `doctor` line.

## Touches
- `tests/run.sh`: a callback runs once on a clean exit, once on a reaped death (`ORCHESTRA_REAPED=1`), never twice across both;
  a failing or hanging callback leaves the exit code untouched; the digest matches the artefacts.
- `tests/fixtures/flaky-harness.sh`: the compaction-death mode from T25 is reused, so the reaped-fire path is exercised through
  a real run rather than a unit stub.
- `config/config.example.env`: the key, commented, beside the fallback block.
- `docs/orchestrator-guide.md`: the row and "a callback is a fast path, disk is truth".
- `README.md`: the same row in the command table.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/all.sh`
- Manual: `ORCHESTRA_ON_FINISH='echo "$ORCHESTRA_TASK $ORCHESTRA_EXIT $(date +%s)" >> /tmp/finish.log'` on a clean run and on the
  reaped-death fixture; `/tmp/finish.log` has one line each, the second carrying `ORCHESTRA_REAPED=1`.

## Out of scope
- Any built-in notification channel (herdr, Slack, mail): the command is the interface.
- The heartbeat and the reaper themselves (T25).
- A queue or scheduler that uses the callback.