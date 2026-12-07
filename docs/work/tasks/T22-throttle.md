---
id: T22
title: A throttled run waits and retries the same model instead of switching to another one
status: draft
depends: T23, T13, T14
delegation: worker
wave: 1
---
## Goal
When a run's turns are refused with `429` (rate limit, `retry-after` present), orchestra does not treat it as "no report"
and does not fall back to another model. It sleeps the `Retry-After`, re-executes **the same profile**, and only when
`ORCHESTRA_THROTTLE_RETRIES` is spent does the normal fallback rule apply — with the card naming throttling as the cause.

## Evidence (measured, 2026-12-06)
Two concurrent scouts on `qwen4xtx` at the old 20/min key limit: run-1 ended with four consecutive `429` assistant turns
(`stopReason: error`, output 0), the harness saw no report (exit 4) and re-executed under `deepseek`, which wrote the
report. The card read `scout T92 · 4 responses · $0.0000`: no model, no fallback, no cost, because the fallback model is on
a plan. A green card whose answer came from another model is worse than a red one. The gateway's 429 carries
`retry-after: 60` and `router_settings.num_retries` is deliberately 0 there: the retry decision belongs to the caller.

## Decisions
- **Throttling is not a verdict on the model.** A 429 says "later", not "broken": waiting costs less than a silent model
  switch, and it is the only failure the run itself can fix.
- **Detection by transcript, in one file.** Exit 4 alone is ambiguous. The detector reads the attempt's
  `runs/run-N.jsonl` for assistant `message_end` events whose `errorMessage` starts with `429` (the same inline-python
  pattern as `probe_model`), and parses `retry-after` from that message (header if the harness recorded it, else the JSON
  body, else `ORCHESTRA_THROTTLE_DEFAULT_WAIT`, default 60). It stays in `bin/orchestra-worker`: one caller, one file, and
  a harness-contract function would have to be added to all five fixtures and `docs/adding-a-harness.md` for one use.
- **Re-exec, as the fallback already does.** `guard_running` refuses a second `cmd_run`/`cmd_scout` in the same process
  because `run.json` holds this pid; the working pattern is `rm -f "$ORCHESTRA_LAST_STATE/run.json"` followed by `exec`
  with `ORCHESTRA_THROTTLE_FROM`, `ORCHESTRA_THROTTLE_WAIT` and `ORCHESTRA_THROTTLE_RETRIES` decremented. Do not invent a
  loop that calls `cmd_run` again.
- **A throttled retry is a new attempt (run N+1)**, like a fallback: the transcript and the usage record are per attempt,
  and the card's response count and cost would otherwise mix two runs.
- **Same profile, separate budget.** `ORCHESTRA_THROTTLE_RETRIES` (default 2) is its own count, so a throttled run does
  not spend its one fallback. The retry keeps `ORCHESTRA_MODEL_PROFILE` unchanged.
- **Bounded twice, and the tighter bound wins.** `ORCHESTRA_THROTTLE_MAX_WAIT` (default 120 s) caps the cumulative sleep;
  when a single `retry-after` exceeds what is left of it, do not sleep at all — stop throttling, let the normal rule decide
  (fallback or exit 4) and say on the card that the cap stopped it. Defaults make the worst case 2 × 60 s = 120 s against
  a 25–30 min profile timeout, so the ladder can never turn a throttle into a timeout.
- **Logged and on the card.** One line per wait (`throttle: waiting 60s, retry 1/2`), and a card line when
  `ORCHESTRA_THROTTLE_FROM` is set, in the same place as the existing `fallback from …` line (chained on T23, which owns that
  block).

## Owns
- `bin/orchestra-worker`: `load_config` keys (`ORCHESTRA_THROTTLE_RETRIES`, `ORCHESTRA_THROTTLE_MAX_WAIT`,
  `ORCHESTRA_THROTTLE_DEFAULT_WAIT`), the detector, and the throttle branch in `run_or_scout` ahead of `fallback_profile`;
  the card line, chained on T23.

## Touches
- `config/config.example.env`: the three new keys as a commented block beside the fallback block (`:42-48`).
- `tests/fixtures/flaky-harness.sh`: a `FAKE_THROTTLE=<n>` mode that answers `n` assistant turns with
  `stopReason: error` and a `429` errorMessage carrying `retry-after: 1`, then a clean report — the existing
  fail-then-succeed marker pattern, which is what the fallback tests already use.
- `tests/run.sh`: the throttle acceptance cases listed under Acceptance.
- `tests/profile.sh`: `--json` still lists the three keys; a profile may set them.
- `docs/orchestrator-guide.md`: the throttle row next to the fallback row.
- `README.md`: the same row in the command table.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/profile.sh`
- proof: `bash tests/all.sh`
- Manual: `FAKE_THROTTLE=2 bash tests/run.sh` and read the card — two waits of 1 s, one clean attempt, no fallback line;
  then `FAKE_THROTTLE=2 ORCHESTRA_THROTTLE_RETRIES=0 bash tests/run.sh` and the old behaviour (fallback or exit 4) returns.

## Out of scope
- pi's own per-turn retry (upstream), and any change to `lib/harness/*` or the harness contract.
- Recording throttle waits in `runs/run-N.result.json` (the card and the log carry them) — that would pull in `lib/review.py`
  and `tests/review.sh`.
- `doctor --probe` learning to distinguish a throttle from a broken model (a follow-up, not this task).