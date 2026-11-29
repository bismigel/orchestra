---
id: T7
title: /orchestra settings command for pi, Claude Code and agy, linked by install.sh
status: done
depends: T6
delegation: worker
---
## Goal
`/orchestra` works the same in pi, Claude Code and agy: bare shows the worker model profile and running workers,
`/orchestra profile [name]` shows or switches the model profile through `orchestra-worker profile` (T6, on main),
`/orchestra doctor` summarizes the setup check. The command files are thin prompt wrappers — all logic stays in
the CLI. `install.sh` links them into each harness present on the machine; nothing is created for absent harnesses.

## Decisions
- New top-level `commands/` directory with three files, one shared body (below), per-harness argument syntax:
  - `commands/pi/orchestra.md` — pi prompt template: YAML front matter `description: Orchestra settings - worker
    model profile, status, doctor` and `argument-hint: "[profile [name] | doctor]"`; body starts
    `Orchestra settings. Arguments: ${@:-status} (empty means status).` (pi substitutes before the agent sees it).
  - `commands/claude-code/orchestra.md` — same front matter; body starts
    `Orchestra settings. Arguments: $ARGUMENTS (empty means status).`
  - `commands/agy/orchestra.toml` — `description = "Orchestra settings - worker model profile, status, doctor"`
    and `prompt = """..."""` starting `Orchestra settings. Arguments: {{args}} (empty means status).`
    (Gemini-CLI convention; no `!{...}` shell injection).
- The shared body, verbatim after the Arguments line, in all three:
  ```
  - status: run `orchestra-worker profile` and `orchestra-worker status`; report the active model profile, its
    model, and any running workers in a few lines.
  - profile: run `orchestra-worker profile`; read the available profile names (the case labels) from the
    ORCHESTRA_MODEL_PROFILE case block in ~/.config/orchestra/config.env; show current and available, ask which one.
  - profile <name>: run `orchestra-worker profile <name>`; report its output (old -> new and the model). Surface
    any environment-override note it prints.
  - doctor: run `orchestra-worker doctor`; summarize failures and warnings.
  - any other settings request (thinking, timeout, budget, gate, ...): edit ~/.config/orchestra/config.env for it,
    keep the ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-name} default line intact, and confirm with
    `orchestra-worker profile` or `orchestra-worker doctor`.
  Never print API keys or other secret values (refer to them by name). Do not launch workers
  (`orchestra-worker run`) from this command unless the user explicitly asks.
  ```
- `install.sh`, after the skills linking and before the starter-config copy:
  ```
  # /orchestra settings command for each harness present on this machine.
  mkdir -p "$HOME/.claude/commands"
  ln -sfn "$here/commands/claude-code/orchestra.md" "$HOME/.claude/commands/orchestra.md"
  if [ -d "$HOME/.pi/agent" ]; then
    mkdir -p "$HOME/.pi/agent/prompts"
    ln -sfn "$here/commands/pi/orchestra.md" "$HOME/.pi/agent/prompts/orchestra.md"
  fi
  if [ -d "$HOME/.gemini" ]; then
    mkdir -p "$HOME/.gemini/commands"
    ln -sfn "$here/commands/agy/orchestra.toml" "$HOME/.gemini/commands/orchestra.toml"
  fi
  ```
  Claude Code is always linked (install.sh already creates `~/.claude/skills` unconditionally); pi and agy only
  when their config dir exists, and the link dirs are created only inside those branches.
- `--uninstall`: remove each of the three command links only when it is a symlink pointing into `$here/commands/`
  (the skills-loop pattern); unrelated files in those directories survive. The "removed ..." echo mentions commands.
- The installed-summary heredoc gains one line per linked command (claude always; pi/agy only when linked).
- README.md: after the "Make it the default in Claude Code" subsection add:
  ```
  ### /orchestra from pi, Claude Code and agy
  `install.sh` also links the `/orchestra` settings command into each harness present:
  `~/.claude/commands/orchestra.md`, `~/.pi/agent/prompts/orchestra.md` (pi: run `/reload` after installing),
  `~/.gemini/commands/orchestra.toml` (agy). Bare `/orchestra` reports the worker profile and running workers,
  `/orchestra profile [name]` shows or switches the model profile, `/orchestra doctor` checks the setup.
  ```
- CHANGELOG.md, top of `## 0.8.0 (unreleased)`, one bullet:
  `- **/orchestra settings command** for pi, Claude Code and agy: \`install.sh\` links \`commands/<harness>/orchestra.*\` into each harness present. \`/orchestra profile [name]\` shows or switches the worker model profile (via \`orchestra-worker profile\`); bare \`/orchestra\` reports profile and running workers; \`/orchestra doctor\` summarizes the setup check.`
- Board file: as the last step copy the provided spec (`.orchestra/spec.md`) to
  `docs/work/tasks/T7-orchestra-command.md` unchanged and include it in the commit.

## Owns
- `commands/pi/orchestra.md` (new)
- `commands/claude-code/orchestra.md` (new)
- `commands/agy/orchestra.toml` (new)
- `install.sh`
- `tests/install.sh`
- `README.md` (the one subsection)
- `CHANGELOG.md` (the one bullet)
- `docs/work/tasks/T7-orchestra-command.md` (new, copy of the spec)

## Touches
- `examples/pi/prompts/land.md` (read for the pi template style; do not change)
- `tests/docs.sh` (scans README/docs/prompts/skills/examples for command names; must keep passing; do not change)
- `bin/orchestra-worker` (read: `profile` exists on main since T6; do not change)

## Acceptance
`tests/install.sh` keeps every existing case passing and gains (same `run_install`/`new_home` helpers, fake HOME):
1. HOME with pre-created `.pi/agent` and `.gemini` dirs: install exits 0; all three command links exist, are
   symlinks resolving into `$ROOT/commands/`; re-running install exits 0 and leaves them unchanged (idempotent).
2. Bare HOME (no `.pi`, no `.gemini`): install exits 0; the Claude command link exists; `$HOME/.pi` and
   `$HOME/.gemini` were NOT created.
3. Uninstall after case 1: all three command links are gone; an unrelated regular file pre-placed in
   `$HOME/.claude/commands/` survives; the config file is kept (existing behavior).
4. The three command files exist and contain the shared body's key lines: each names `orchestra-worker profile`,
   `orchestra-worker doctor` and `orchestra-worker status`; the pi file has `${@:-status}`, the Claude file
   `$ARGUMENTS`, the TOML `{{args}}` and a `prompt =` key; none contains a `!{` shell-injection marker.

proof: `bash tests/install.sh`
proof: `bash tests/all.sh`
proof: `shellcheck -S warning install.sh tests/install.sh`

## Out of scope
- `bin/orchestra-worker` changes; the `profile` command itself (T6, landed).
- Linking `land.md` or the pi extensions in install.sh; `~/.agent/AGENTS.md`'s symlink map (orchestrator updates it).
- skills and guide content.