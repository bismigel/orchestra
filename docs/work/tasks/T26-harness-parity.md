---
id: T26
title: The lane and the profile reach Claude Code, agy and pi's tools, not only the binary
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
The three things a run needs to name before it starts — model profile, lane, fallback — are reachable from every harness that
uses orchestra, and are documented where the orchestrator actually reads: the shared skill. Today they exist only in
`bin/orchestra-worker`: the skill that Claude Code and agy follow names none of them, pi's two tools cannot pass a profile at
all, and the `/orchestra` command in Claude and agy has no lane surface.

## Evidence
- `grep -ic` on `skills/claude-code/orchestra/SKILL.md` (loaded by Claude Code, agy and pi via `install.sh`): `profile` 0,
  `fallback` 0, `lane` 0. The procedure says nothing about the features shipped in T16–T21.
- `examples/pi/orchestra.ts`: `orchestra_run` and `orchestra_scout` take `task`, `spec`, `prompt`, `feedback`, `allowStale`,
  `worktree`, `cwd` — no profile. `runOW` spawns with `env: process.env`, so a pi-driven run can only choose a model by
  exporting `ORCHESTRA_MODEL_PROFILE` first. On 2026-12-06 a pi-tool run resolved the default `flashnext`, went for the
  `coder` lane, and spent five minutes on a lane that could not schedule — the run never had a way to say which profile it
  wanted.
- `commands/claude-code/orchestra.md` and `commands/agy/orchestra.toml` expose `profile` and `doctor` only; a lane can be
  evicted by a run and there is no surface where a lane is visible in either harness. pi has `/lane` and `/workermodel`.

## Decisions
- **The CLI is the contract; the harnesses expose it.** Every addition names an existing `orchestra-worker` command or
  variable, so the three stay in step. No new CLI behaviour in this task.
- **A `profile` parameter on both pi tools**, optional, passed as `ORCHESTRA_MODEL_PROFILE` in the child's environment only
  (extend `runOW` with an optional env override rather than mutating `process.env`). The tool description says one run, not a
  persisting switch: `profile` picks the model for *this* run, and `orchestra-worker profile <name>` is the persistent switch.
- **The skill gains one short section, before the launch step**: how a run's model is chosen (`profile list`, `profile <name>`,
  `ORCHESTRA_MODEL_PROFILE=<name>` for one run, `/workermodel` in pi), how a lane is chosen (a profile may name
  `ORCHESTRA_LANE`; `--lane <name>` overrides; a protected lane is refused without `--evict-lane` and refusing is free —
  milliseconds, no worktree), what the fallback does (one retry on `timeout`, `no-report` or a harness error; never on
  budget, model policy, usage or SIGINT), and why `doctor --probe` exists (a provider that silently answers with a different
  model, so the only proof is *which* model answered). Terse: the skill is context, not a manual.
- **`lane` in the `/orchestra` command is read-only.** It reports the profile's lane and whether it is loaded (`doctor`), and
  says that switching is an ops action on the workstation, not something a slash command does. A lane switch evicts a model;
  the command that reads state must not also be the one that evicts.
- **Docs must stay lint-clean**: `tests/docs.sh` checks that a doc naming a command references a command that exists.

## Owns
- `skills/claude-code/orchestra/SKILL.md`: the new section.
- `examples/pi/orchestra.ts`: the `profile` parameter on `orchestra_run` and `orchestra_scout`, and the `runOW` env override.
- `commands/claude-code/orchestra.md`: the `lane` argument and its read-only bullet.
- `commands/agy/orchestra.toml`: the same, in TOML.

## Touches
- `tests/pi-extension.sh`: a case with a stub worker that prints `ORCHESTRA_MODEL_PROFILE` — the tool passes the profile to the
  child, and passes nothing when the parameter is absent (so the ambient default still wins).
- `tests/docs.sh`: if it enumerates commands the skill may mention, add the new ones; otherwise nothing.
- `docs/orchestrator-guide.md`: the pointer from the guide to the skill section, one line.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/pi-extension.sh`
- proof: `bash tests/docs.sh`
- proof: `node ~/.pi/agent/tests/verify-extensions.js`
- proof: `bash tests/all.sh`
- Manual: in pi, `orchestra_run` with `profile: "qwen4xtx"` prints a log line naming that model, and without the parameter the
  default profile still applies.

## Out of scope
- Any new `orchestra-worker` command, and any lane switching from a harness (T18 defines `--lane`; an ops action stays one).
- The skill's planning and ops variants (`orchestra-plan`, `ops-change`): this task touches the orchestrator skill only.
- Rewriting `docs/orchestrator-guide.md`; it already documents the features, this only points at the section.