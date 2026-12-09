---
id: T29
title: A fallback that would change the model is a decision, not a default
status: ready
depends: T27, T28
delegation: worker
wave: 2
---
## Goal
A run does not silently finish on a different model than it started on. The fallback still retries — that is what it is for —
but when the retry would answer with a **different model** (not the same model on another host or lane), it is refused
unless the repository asked for it with `ORCHESTRA_FALLBACK_CROSS_MODEL=1`. The card and the state record name the model of
**every** attempt, so "who read this" is never a question the artifacts cannot answer.

## Evidence
- easyshortlist, 2026-12-08: a local run (`qwen4xtx`) failed on a sandbox DNS problem and `ORCHESTRA_FALLBACK_PROFILE=qwen`
  re-ran the same task on a cloud model. The retry was visible only as "run 2"; the reader had changed. For a product where
  the model is the reader and the reader affects the answer, that is contamination, not resilience.
- The card now names the model that answered and the attempt a fallback replaced (T23), and T24 pins the claimed
  profile/model/lane/source in the claim — so the facts exist per attempt; what is missing is the **rule** and the
  comparison that makes a cross-model retry visible and opt-in.
- The same principle as issue #62: the artifact says what happened, and the default is the safe one.

## Decisions
- **The reader is a triple: model id, alias, engine build.** Before a fallback runs, resolve it for the fallback profile and
  compare it with the claimed one (T24's `model`, plus the alias the profile calls, plus `ORCHESTRA_MODEL_BUILD`). All three
  equal → allowed (another host, another lane, a different key: the same reader). Any one different → refused by default.
  The build is in the triple on measurement, not principle: on 2026-12-08 two engines served the *same GGUF sha* and one
  answered a CV 82 while the other returned no usable evidence five times out of five — same model id, same file, different
  reader. A card cannot explain that afterwards, so it must not happen by default.
- **Unknown is different.** When either side has no declared build, the comparison fails and says so — defaulting to "same"
  would let through exactly the case that bit. `ORCHESTRA_MODEL_BUILD` is a per-profile string (what the owner read from
  `/props` or the release line), and `doctor` prints it when set. The gateway exposes no `/props`, so a build cannot be
  discovered from the client side; declaring it is the honest mechanism, and leaving it unset means "do not switch by
  default", which is the safe end of the same rule.
- **`ORCHESTRA_FALLBACK_CROSS_MODEL`** (default `0`) in the profile or the environment is the only way to allow a
  differing reader. It is per repository, like the fallback itself, because the answer to "may the reader change" is a product decision.
- **A refusal is loud, cheap and names the field**: the run keeps its exit (124, 4, or the harness error), no worktree is
  created, and the card says what would have changed rather than which profiles differ, e.g.
  `fallback refused: reader would change (model: same, alias: same, build: b12973-59b716523 -> unknown); set
  ORCHESTRA_FALLBACK_CROSS_MODEL=1`. The record carries the same line. Wording chosen to be read at 3 a.m.: the field that
  differs first, then the values.
- **Per-attempt models in the record**: `runs/run-N.result.json` gains `model` (the model of that attempt) and, on a retry,
  `fallback_from {profile, model, exit}`; the card prints a `models:` line when the attempts differ, so one glance answers
  "did this answer come from the model I asked for".
- **`doctor` says which mode is in force** beside the fallback line: `fallback: qwen4xtx -> qwen on timeout,no-report,error
  (cross-model refused)`, so the setting is visible before a run needs it.
- **No change to the trigger set**: budget, policy, usage and SIGINT still never retry.

## Owns
- `bin/orchestra-worker`: `load_config` keys (`ORCHESTRA_FALLBACK_CROSS_MODEL`, `ORCHESTRA_MODEL_BUILD`), the fallback
  decision (`fallback_profile`/`run_or_scout`), the per-attempt record fields, `print_summary`'s `models:` line and the
  refusal line, `doctor`'s two lines.

## Touches
- `tests/run.sh`: the four comparison cases — all three equal (retries), model differs (refused), alias differs (refused),
  build differs or unknown (refused, and the line names build `unknown`); with the gate on each of them retries and the card
  prints both readers; the record carries `model` and `build` per attempt.
- `tests/profile.sh`: the key is listed by `profile --json` and honoured from a profile block.
- `tests/doctor.sh`: the `(cross-model refused)` suffix.
- `config/config.example.env`: the key, commented, beside the fallback block.
- `docs/orchestrator-guide.md`: "a fallback across readers is a decision", one paragraph.
- `README.md`: the fallback row.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/profile.sh`
- proof: `bash tests/doctor.sh`
- proof: `bash tests/all.sh`
- Manual: a local profile with `ORCHESTRA_FALLBACK_PROFILE` pointing at a cloud profile, forced to fail on a missing key:
  the card refuses the switch and names the field that differs (build, since none is declared); with
  `ORCHESTRA_MODEL_BUILD` declared equal on both and `ORCHESTRA_FALLBACK_CROSS_MODEL=1` the retry runs and the card's
  `models:` line shows both.

## Out of scope
- Disabling the fallback for timeouts on the same model (allowed by design: one reader, another host).
- Any per-consumer policy in the gateway; this is orchestra's rule.
- Deciding *for* a repository that a cross-model retry is acceptable — that stays the owner's call, one line of config.