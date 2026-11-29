---
id: T13
title: herdr batch notifications - notify once when all workers are done, not per worker
status: ready
depends: none
delegation: worker
wave: 2
---
## Goal
With several workers running, `ORCHESTRA_HERDR=auto|notify` fires a notification on EVERY worker exit, which is
noisy. Add a `batch` mode: keep the live watch pane, but suppress the per-worker notification and fire ONE
notification only when the last running worker finishes ("all workers done"). A new run re-arms it for the next
batch. `auto`, `notify` and `off` keep their exact current behaviour.

## Decisions
- `load_config`: `ORCHESTRA_HERDR` accepts `auto|notify|batch|off` (add `batch`); update the validation case and the
  error message to `ORCHESTRA_HERDR must be auto, notify, batch or off (got '...')`. Update the comment.
- `herdr_watch_pane`: open the watch pane for `auto` AND `batch` (change the `[ "$ORCHESTRA_HERDR" = auto ]` guard to
  a case matching `auto|batch`). `notify` and `off` still open no pane.
- `herdr_notify_end <task> <rc> <kind>`: when `ORCHESTRA_HERDR=batch`, call `herdr_notify_batch` and return (no
  per-task notification). `auto|notify` keep the existing per-task notification unchanged.
- New `herdr_notify_batch`:
  - `herdr_on || return 0`. Compute `repo=$(git rev-parse --show-toplevel 2>/dev/null) || return 0` and
    `base="$(dirname "$repo")/$(basename "$repo")-worktrees"`; `mkdir -p "$base" 2>/dev/null || true`.
  - Serialize with `flock` on `"$base/.orchestra-notify.lock"` (fd 9); if flock is unavailable, skip quietly
    (`|| exit 0` inside the subshell) — a missing flock must never break a run.
  - Count live workers with a new `herdr_running_count <base>`: glob `"$base"/*/.orchestra/run.json`, count entries
    whose `pid` is alive (`os.kill(pid,0)`), stdlib python3 -I (mirror the cmd_status pid check). The finishing run's
    own run.json is already removed by the cmd_run/cmd_scout trap before herdr_notify_end runs, so it is not counted.
  - If the count is 0 AND the idle marker `"$base/.orchestra-idle"` does not exist: create the marker, then
    `timeout 5 herdr notification show "orchestra: all workers done" --body "next: orchestra-worker status" --sound done`
    (failure ignored). If the count is > 0, or the marker already exists, do nothing.
- Re-arm: `write_run_state` (the python heredoc) removes the idle marker at the start of every run/scout:
  `os.remove(os.path.join(os.path.dirname(wt), ".orchestra-idle"))` wrapped in try/except OSError (wt is argv[4]).
  So the next batch can notify again. The marker and lock file live in the worktrees base dir (dotfiles, never in
  the repo).
- `config/config.example.env`: extend the ORCHESTRA_HERDR comment to document `batch` (watch pane + one notification
  when all workers finish).
- `CHANGELOG.md`: one bullet under `## 0.8.0 (unreleased)`: `ORCHESTRA_HERDR=batch` notifies once when all workers
  are done instead of per worker.
- Never let herdr (or flock, or the marker) change a run's exit code or leak into its output (the existing rule).

## Owns
- `bin/orchestra-worker` (the herdr batch helpers + config; chained on the merged herdr support)

## Touches
- `config/config.example.env`: the ORCHESTRA_HERDR comment.
- `CHANGELOG.md`: one bullet.
- `tests/herdr.sh`: update the bogus-value assertion (case 7) to the new message naming `batch`. ADD cases:
  8. `ORCHESTRA_HERDR=batch`, a single run with no other workers → exactly ONE notification, and it is
     `orchestra: all workers done` (NOT `orchestra run T8`); a watch pane IS opened.
  9. `batch`, a run finishes while another worker is still running (plant a fake `<base>/T9/.orchestra/run.json`
     whose pid is a live background `sleep`) → NO notification.
  10. after case 9's live worker exits (kill the sleep / remove its run.json), the next finishing run with count 0
     → ONE `all workers done` notification; and a subsequent new run removes the idle marker (re-arms).
  Keep cases 1–6 unchanged (auto/notify/off behaviour identical).
- Read-only, must stay green: `tests/all.sh`, `tests/run.sh`, `tests/scout.sh`, `tests/docs.sh`, every suite.

## Acceptance
- proof: `bash tests/herdr.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/herdr.sh`
- Orchestrator: run two workers with ORCHESTRA_HERDR=batch and confirm one notification at the end, none per worker.

## Out of scope
- Any change to auto/notify/off behaviour, the watch pane content, run/scout/prove/land logic, or the sandbox.
- A cross-repo "all workers" aggregation (batch is per repository worktrees base).
