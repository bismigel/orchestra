---
id: T16
title: Pick the worker model from a list - profile list in the CLI, /workermodel in pi
status: done
depends: T15
delegation: worker
wave: 1
---
## Goal
Switching the worker model no longer means typing an exact profile name. `orchestra-worker profile list [--json]`
prints every profile the config defines with the model it produces, marks the active one, and flags a profile whose
model is outside `ORCHESTRA_ALLOWED_MODELS`. In pi, `/workermodel` shows the same list as a picker (up/down, enter
switches, esc cancels) and completes names for `/workermodel <name>`. The list is read from the config's case labels,
so there is no second registry to keep in sync.

## Decisions
- New first-class subcommand `profile list [--json]`, not a flag on `profile`: `profile` alone keeps meaning "show the
  active profile" (a switch is `profile <name>`), so nothing that exists changes behaviour.
- Candidate names are the case labels inside the `case "$ORCHESTRA_MODEL_PROFILE" in` block of the repo config
  (`.orchestra/config.env`, which wins) and then the user config; the `*)` catch-all is not a profile.
- Each name is resolved in a subshell that sources only those config files, so a name cannot inherit this session's
  `ORCHESTRA_MODEL` and validate falsely. A listing never runs `ORCHESTRA_KEY_CMD`: no key is fetched to print a list.
- Fields travel between the bash loop and the JSON/table output separated by ASCII `\x1f`, not a tab: bash collapses
  runs of IFS whitespace, which swallowed an empty `ORCHESTRA_TIMEOUT` and shifted the allowlist into its column.
- `status` column semantics: `allowed` is false when the profile produces no model or a model outside the allowlist.
  The human table prints `-` for a missing timeout and appends `(not in ORCHESTRA_ALLOWED_MODELS)`.
- pi: `pi.registerCommand("workermodel")` in `examples/pi/workers.ts` beside `/workers` (both are worker-state
  commands, and the file is already symlinked into `~/.pi/agent/extensions/`). No UI (print mode): it prints the list
  as notifications instead of failing. A switch reports that runs already in flight keep their model.
- The `/orchestra` command files (pi, Claude Code, agy) read `profile list` instead of parsing the case block by hand.

## Owns
- `bin/orchestra-worker` (`cmd_profile` list branch, usage comment)
- `examples/pi/workers.ts` (`workermodel` command)

## Touches
- `tests/profile.sh`: a `profile list` case (default marked, out-of-allowlist flagged, JSON shape, the key command
  never runs, an extra argument exits 2). Read-only, must stay green: every other profile case.
- `README.md`: the commands-table row for `profile`, and a bullet for `/workermodel` next to `watch`/`--json`.
- `commands/{pi,claude-code,agy}/orchestra.*`: `profile` now reads `orchestra-worker profile list`.
- `CHANGELOG.md`: one bullet under `## 0.8.0 (unreleased)`.

## Acceptance
- proof: `bash tests/profile.sh`
- proof: `bash tests/docs.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/profile.sh`
- proof: `node ~/.pi/agent/tests/verify-extensions.js`
- Manual: `/workermodel` in pi shows the profiles with the active one marked, entering one switches the default line
  and reports the new model; esc leaves the file byte-identical.

## Out of scope
- Switching `ORCHESTRA_THINKING`, timeout or binds per profile from the picker (they follow the profile as written).
- A picker for Claude Code or agy (they keep the `/orchestra profile` prompt), and editing profile case blocks from
  the picker.