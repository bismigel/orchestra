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
- **The test is the model, not the profile.** Before a fallback runs, resolve the fallback profile's model and compare it
  with the claimed model (T24's `model` field). Same model → allowed (another host, another lane, a different key: the same
  reader). Different model → refuse by default.
- **`ORCHESTRA_FALLBACK_CROSS_MODEL`** (default `0`) in the profile or the environment is the only way to allow the second
  case. It is per repository, like the fallback itself, because the answer to "may the reader change" is a product decision.
- **A refusal is loud and cheap**: the run keeps its exit (124, 4, or the harness error), the card prints
  `fallback refused: qwen4xtx (malunggay-ai/bakuran-qwen4-xtx) -> qwen (qwen-token-plan/deepseek-v4.1-flash-1017) would
  change the model; set ORCHESTRA_FALLBACK_CROSS_MODEL=1`, and the record carries the same line. No worktree is created for
  a refused retry, exactly like the lane guard's refusal.
- **Per-attempt models in the record**: `runs/run-N.result.json` gains `model` (the model of that attempt) and, on a retry,
  `fallback_from {profile, model, exit}`; the card prints a `models:` line when the attempts differ, so one glance answers
  "did this answer come from the model I asked for".
- **`doctor` says which mode is in force** beside the fallback line: `fallback: qwen4xtx -> qwen on timeout,no-report,error
  (cross-model refused)`, so the setting is visible before a run needs it.
- **No change to the trigger set**: budget, policy, usage and SIGINT still never retry.

## Owns
- `bin/orchestra-worker`: `load_config` key, the fallback decision (`fallback_profile`/`run_or_scout`), the per-attempt
  record fields, `print_summary`'s `models:` line, `doctor`'s line.

## Touches
- `tests/run.sh`: same-model fallback still retries; a cross-model fallback with the gate off exits with its original code,
  creates no second attempt and prints the refusal; with the gate on it retries and the card prints both models; the record
  carries `model` per attempt.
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
  the card refuses the switch and names both models; with `ORCHESTRA_FALLBACK_CROSS_MODEL=1` the retry runs and the card's
  `models:` line shows both.

## Out of scope
- Disabling the fallback for timeouts on the same model (allowed by design: one reader, another host).
- Any per-consumer policy in the gateway; this is orchestra's rule.
- Deciding *for* a repository that a cross-model retry is acceptable — that stays the owner's call, one line of config.