---
id: T17
title: One fallback attempt on another model profile when a run ends in a way another model could fix
status: done
depends: T16
delegation: worker
wave: 1
---
## Goal
`ORCHESTRA_FALLBACK_PROFILE=<profile>` retries a `run` or `scout` once under that profile when the attempt ends in a way
a different model could actually fix — a timeout (124), no valid report (4), or a harness/transport error — and never
for the endings that are decisions: over budget (5), a model-policy stop (3), a usage error (2) or Ctrl-C (130). Empty
by default, so a failed run stays failed exactly as before. The motivating shape: a free, single-slot local lane as the
worker, with the paid-by-credits plan as the safety net.

## Decisions
- **One retry, never a chain.** The fallback run carries `ORCHESTRA_FALLBACK_FROM`, and `fallback_profile` refuses to
  fall back again, so a broken task cannot loop through profiles burning money.
- **The retry is an ordinary run, not a special mode.** It re-execs the CLI with `ORCHESTRA_MODEL_PROFILE=<fb>` and
  `ORCHESTRA_FALLBACK_PROFILE=''`; therefore the worktree is reused, the attempt becomes `run N+1`, the state and the
  end card are the normal ones, and `history`/`review` see two real runs instead of a hidden retry.
- **The run claim is released before the exec.** `exec` replaces the process, so the EXIT trap that removes
  `run.json` never runs and the second attempt would refuse with "task is already running". `cmd_run` records
  `ORCHESTRA_LAST_STATE`; `run_or_scout` removes that claim first. This is the one sharp edge in the design and the
  test that pins it would fail loudly if it regressed.
- **Triggers are named kinds, not exit codes**, so a new harness exit code does not silently gain the right to spend
  money: `timeout` (124), `no-report` (4), `error` (any other nonzero not listed as final). `ORCHESTRA_FALLBACK_ON`
  selects the kinds; default `timeout,no-report,error`.
- **Visible, not silent.** `log "fallback: <from> -> <to> (after exit <rc>)"`, the fallback run's start line says
  `(fallback from <profile> after exit <rc>)`, its `run.result.json` has `fallback_from: {profile, exit}`, and the card
  prints `fallback  from <profile> (exit <rc>), this attempt on run N`. `doctor` reports the setting or its absence.
- The dispatch stays one command per line in the `case "$cmd" in` block (`tests/docs.sh` parses it to know which
  commands exist), so the logic lives in `run_or_scout`, not inline.
- The `.pi` extension's `orchestra_run` tool inherits this for free: it shells out to `orchestra-worker run`.
- **`scout` claims live in a different state dir** (`.scout/<task>`), so `cmd_scout` records `ORCHESTRA_LAST_STATE` too.
  Missing that made the scout retry die on its own claim (`exec` keeps the pid, so `guard_running` sees a live run): the
  first cut of this task shipped the bug, a scout on the local lane found it, and `tests/run.sh` now retries a scout.

## Owns
- `bin/orchestra-worker` (`fallback_kind`, `fallback_profile`, `run_or_scout`, the dispatch lines, `ORCHESTRA_LAST_STATE`,
  the config keys, the start lines, `run.result.json`, the card line, `doctor`; chained on T16)
- `tests/fixtures/flaky-harness.sh`

## Touches
- `tests/run.sh`: fourteen fallback assertions — a timeout retries and the second attempt uses the fallback model, both
  attempts stay in the history, one retry only, the card and `result.json` name the attempt it replaced, an error
  retries, `ORCHESTRA_FALLBACK_ON=timeout` does not retry an error, a policy stop and an unset profile never retry.
- `config/config.example.env`: the three keys, documented and empty by default.
- `docs/orchestrator-guide.md`: "Reviewing a finished run" says the first exit may be a fallback attempt.
- `README.md`: the money/robustness row names `ORCHESTRA_FALLBACK_PROFILE`.
- `CHANGELOG.md`: one bullet.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/docs.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/run.sh tests/fixtures/flaky-harness.sh`
- Manual: `ORCHESTRA_MODEL_PROFILE=flashnext orchestra-worker doctor` reports the fallback, and a real scout on the
  local lane that times out retries on the plan profile with a run 2 in the card.

## Out of scope
- A chain of fallbacks, per-task fallback configuration, or falling back on a budget stop.
- Rewriting `review`/`history` output to group the two attempts (the card and `result.json` name the pair).
- A fallback for `land`/`prove`: those are checks and pushes, not model work.