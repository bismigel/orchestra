---
id: T20
title: An aborted pi tool call reports what happened instead of resolving with nothing
status: done
depends: T19
delegation: worker
wave: 1
---
## Goal
`orchestra_run` and `orchestra_scout` never resolve with an empty result. An aborted tool call is a *session* event, not
a verdict on the run: by default it leaves the worker going and returns a card in the usual shape — what happened, the
transcript path, the last three progress lines, how to poll, and how to continue the same run — while
`ORCHESTRA_ABORT_ON_SESSION_END=1` restores the old stop, whose exit code then appears in the card. The rule is written
into the shared skill, so Claude Code and agy inherit it: silence is not a verdict, `orchestra-worker status` is.

## Decisions
- **A bug of silence, not of stopping.** A report from a peer: a 12-minute run was SIGTERMed on a session replacement,
  the tool resolved with `""` (shown as "No result provided"), and nothing could distinguish *interrupted* from *no
  report*; the orchestrator waited an hour on a run that was already dead.
- **Default: do not kill.** The child is spawned `detached: true`; on abort the promise settles with what it has instead
  of waiting for a close that may be minutes away. Killing is opt-in (`ORCHESTRA_ABORT_ON_SESSION_END=1`), read at abort
  time rather than module load so a mid-session change takes effect.
- **`interruptedCard` is the only path on abort** and it is also the fallback whenever the captured output yields no
  card, so the empty result is unreachable. It names: state (still running / interrupted), duration, why, the process id,
  the transcript (`<worktree>/.orchestra/runs/run-N.jsonl`, from `status --json`), the last three lines of output, and the
  next command — polling for a live run, re-running for a dead one.
- **Scout gets the same guard**, including a `scout <task>` label so the card reads correctly.
- The rule for the other harnesses lives in `skills/claude-code/orchestra/SKILL.md` (shared by Claude Code, agy and pi via
  `install.sh`), next to "launch in the background", not in three prompts that would drift.

## Owns
- `examples/pi/orchestra.ts` (`runOW` abort handling, `statusFor`, `interruptedCard`, both tool result paths; chained on T19)

## Touches
- `tests/pi-extension.sh`: a stub `orchestra-worker` that ignores SIGTERM plus two cases — abort with the default leaves
  the worker running and returns a card naming `status`; `ORCHESTRA_ABORT_ON_SESSION_END=1` stops it and the card says
  `interrupted` and how it stopped, never "(no output)".
- `skills/claude-code/orchestra/SKILL.md`: "silence is not a verdict" next to the launch step.
- `docs/orchestrator-guide.md`: the stop rule and its one exception.
- `README.md`: the `status` row names stale state as the answer to "is it still going?".
- `CHANGELOG.md`: one bullet.

## Acceptance
- proof: `bash tests/pi-extension.sh`
- proof: `bash tests/all.sh`
- proof: `node ~/.pi/agent/tests/verify-extensions.js`
- Manual: abort a real `orchestra_run` mid-run; the tool returns a card and `orchestra-worker status` still lists the run,
  then it finishes and `review` works; with the env flag set, the same abort leaves a stale run and a card with the exit.

## Out of scope
- A queue or a resume-from-transcript mechanism.
- Changing how the CLI itself behaves on SIGTERM (a shell Ctrl-C still stops the worker: exit 130).
- The Claude Code and agy prompt commands, which only carry the settings flow.
