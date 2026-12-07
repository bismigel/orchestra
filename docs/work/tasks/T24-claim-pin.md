---
id: T24
title: A run's model and lane are fixed when it claims, not when it resolves
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
The target of a run — profile, model, lane, and where each came from — is written into the run's claim (`run.json`) at
claim time. Everything after the claim reads the claim instead of the ambient defaults: the lane guard, the sandbox
environment, the card, `status --json` and `review`. A re-execution (fallback, and T22's throttle retry) keeps the claimed
profile slot and records why it moved, and when the ambient default has drifted from the claim the run says so in one line.

## Evidence
- 2026-12-06: the default profile was switched under a live session 40 minutes earlier; a run in another pane resolved
  `flashnext` (which names `coder`) and started a lane guard nobody had asked it for, and the hunt went to a shell leak
  that did not exist. Naming the profile in the lane line (PR #60) made it visible after the fact; nothing makes a run's
  target stable, and nothing records who chose it.
- 2026-12-06: a scout on `qwen4xtx` fell back to `deepseek`; the card now names the model that answered (T23), but the
  claim still holds no model, so `status --json` and `review` cannot answer "which model was this run started on".
- The default profile stays global (out of scope). `env ORCHESTRA_MODEL_PROFILE=x` is and remains the way to pin a pane;
  the claim is what makes the choice a run's own once it has started.

## Decisions
- **Claim fields.** `run.json` gains `profile`, `model`, `lane`, `lane_source` (`profile` | `env` | `flag` | `none`) and
  `resolved_at`. The claim is written in the same place and with the same atomicity as the pid it already holds.
- **The claim is the only source after it is written.** `resolve_lane`, the sandbox environment, `print_summary`,
  `status --json` and `review` read the claim. Re-reading the ambient variables after the claim is the bug this task fixes.
- **The claim wins, and says so.** When the ambient default differs from the claimed profile at a re-execution (or at
  `status`), print exactly one line: `profile changed under this run: claimed X, ambient Y; the claim wins`.
- **Exactly two sanctioned changes after the claim**: the fallback re-exec and T22's throttle retry. Both already re-exec;
  they record `fallback_from {profile, model, exit}` / `throttle_from {…}` and the new attempt writes its own claim. No other
  path may change profile, model or lane mid-run — a third one is a bug by construction.
- **`--lane` is recorded as `lane_source=flag`** and is immutable after the claim; `ORCHESTRA_LANE` from a profile is
  `lane_source=profile`, from the environment `lane_source=env`, absent `none`.
- **Visible, not enforced.** No new refusal: the pin makes the ambiguity unrepresentable rather than rejecting a run.
- **`review` keeps both models**: claimed and answered, so a fallback is legible without the transcript.

## Owns
- `bin/orchestra-worker`: the claim writer, `guard_running`/`resolve_lane`, `print_summary`, `cmd_status`, `cmd_review`.

## Touches
- `lib/scout_view.py`: the scout card and its claim, if the scout's claim is written the same way (it is a `run.json` too).
- `tests/run.sh`: the claim fields; the drift line; the fallback keeps the claimed slot and records `fallback_from`.
- `tests/lane.sh`: `lane_source` for the four cases (profile, env, flag, none).
- `tests/status.sh` + `tests/review.sh`: `--json` exposes the claim; the claimed model appears in the review digest.
- `docs/orchestrator-guide.md`: what the claim is and that it wins over the ambient default.
- `README.md`: the `status --json` row.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/lane.sh`
- proof: `bash tests/profile.sh`
- proof: `bash tests/status.sh`
- proof: `bash tests/all.sh`
- Manual: start a run, then change the default profile in `~/.config/orchestra/config.env` before the fallback re-executes; the
  drift line appears exactly once, the retry keeps the claimed profile's fallback, and `status --json` still reports the
  claimed profile with its `lane_source`.

## Out of scope
- Making the default profile non-global, and any per-pane pin beyond `env`/`--profile`.
- The throttle wait logic itself (T22); it only has to update the claim.
- A claim for an already-running legacy run: a missing claim reads as `none`, never as an error.