---
id: T14
title: One shared herdr watch pane showing all running workers, not one pane per task
status: ready
depends: T23, T13
delegation: worker
wave: 2
---
## Goal
Today every run opens its own herdr watch pane (`orchestra-worker watch <task>`), so N workers stack N panes, each
showing one task. The user wants ONE pane below that shows ALL currently running tasks and their status, refreshing.
`orchestra-worker watch` with no task id already redraws the full status table plus every running worker's last
actions every 2s and exits when nothing runs. Change `herdr_watch_pane` to open a SINGLE shared pane running
`watch` (all workers) and reuse it across runs instead of splitting a new pane per task. Applies to `auto` and
`batch`. The pane closes itself when the last worker finishes (watch exits); the next batch opens a fresh one.

## Decisions
- `herdr_watch_pane <here> <repo> <task>` (the task arg becomes unused for the pane content; keep the signature for
  the callers):
  - Keep the `auto|batch` guard and `herdr_on || return 0`.
  - `base="$(dirname "$repo")/$(basename "$repo")-worktrees"`; `mkdir -p "$base" 2>/dev/null || true`.
    Marker `"$base/.orchestra-watch"` holds the shared pane id; lock `"$base/.orchestra-watch.lock"`.
  - Inside `flock -x 9` (skip quietly if flock is missing):
    - If the marker exists and `timeout 5 herdr pane get "$(cat "$marker")"` succeeds (pane still alive) → reuse it,
      return (no new split).
    - Otherwise split the pane (`herdr pane split --current --direction down --ratio 0.3 --cwd "$repo" --no-focus`,
      bounded, failure ignored), parse the pane id (the existing python), write it to the marker, and run
      `"$worker" watch; exit` in it — **no task id**, so it shows every running worker. (Drop the per-task
      `watch <task>`.)
  - Every herdr call bounded and its failure ignored; herdr never changes an exit code or leaks into output.
- The marker/lock are dotfiles in the worktrees base dir (never in a repo). A stale marker (pane closed by hand) is
  detected by the `pane get` liveness check, which then opens a fresh pane.
- `config/config.example.env`: update the ORCHESTRA_HERDR comment to say the watch pane is one shared view of all
  running workers (auto/batch).
- `CHANGELOG.md`: one bullet under `## 0.8.0 (unreleased)`: the herdr watch pane is now a single shared view of all
  running workers, reused across runs, instead of one pane per task.
- Do NOT change cmd_watch itself, the notification logic (T13), or run/scout/prove/land.

## Owns
- `bin/orchestra-worker` (herdr_watch_pane; chained on T13)

## Touches
- `config/config.example.env`: the ORCHESTRA_HERDR comment.
- `CHANGELOG.md`: one bullet.
- `tests/herdr.sh`: the fake herdr must answer `pane get <id>`: when `FAKE_PANE_ALIVE=1` (default) print
  `{"result":{"pane":{"pane_id":"<id>"}}}` and exit 0; when `FAKE_PANE_ALIVE=0` exit 1 (pane gone). Keep the existing
  pane split / pane run / notification behaviour and the HERDR-LEAK guard.
  - UPDATE case 1: the pane runs the all-workers `watch; exit` (assert `pane run w1:p9 .*watch; exit` and that it is
    NOT `watch T1`); still exactly one split and one notification (auto).
  - ADD a reuse case: with a marker present and FAKE_PANE_ALIVE=1, a second run does NOT split again (split count
    stays 1) — it reuses the shared pane.
  - ADD a reopen case: with FAKE_PANE_ALIVE=0 (stale marker), a run splits a fresh pane.
  - Keep the batch cases (T13) and auto/notify/off behaviour green.
- Read-only, must stay green: `tests/all.sh`, `tests/run.sh`, `tests/scout.sh`, `tests/docs.sh`, every suite.

## Acceptance
- proof: `bash tests/herdr.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/herdr.sh`
- Orchestrator: run two workers with ORCHESTRA_HERDR=auto and confirm ONE pane below showing both tasks refreshing,
  not two panes.

## Out of scope
- cmd_watch rendering/interval changes, notification behaviour (T13), a persistent idle pane, cross-repo aggregation.
