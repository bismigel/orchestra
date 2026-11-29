---
id: T11
title: Process docs for the forge board - planning/orchestrator guides, skills, task template
status: ready
depends: T10
delegation: worker
wave: 1
---
## Goal
The guides and skills teach the improved planning loop: tasks mirror to a forge issue board with a linked context
artifact per task, workers read a bundled context file, the orchestrator reads the board in one call, and the whole
forge layer falls back to the local markdown board (and can be turned off per profile). This is the process-docs
capstone of proposal 0005 (`docs/proposals/0005-forge-board.md`); the code landed in T8–T10. Prose only — no code,
no behaviour change. Every command named already exists: `orchestra-worker board sync|status|context`,
`ORCHESTRA_BOARD=auto|off|forgejo|github`, `.orchestra/context.md`, `docs/work/board.json`.

## Decisions
- Facts to state accurately (from the implemented code, do not invent):
  - Local task files stay the source of truth; the forge is a one-way mirror updated by `board sync`. Forgejo 17 has
    no projects/boards API, so the board is issues + `orchestra`/`status:*`/`delegation:*` labels + `wave-<w>`
    milestones; a `/projects` kanban view is a human UI overlay. GitHub uses the same issue mirror.
  - `board sync` publishes one stable context artifact per task (spec + bundle, account_required, update-in-place)
    and links it in the issue body; re-syncing unchanged content is a no-op. `--no-artifact` skips artifacts;
    `--dry-run` plans without network or writes.
  - `board status [--json] [--local]` is one compact read (forge when configured, else a local scan; a forge failure
    falls back to local with a warning). `board context <id>` prints the bundle.
  - `run`/`scout` materialize `.orchestra/context.md` (scout: `/home/worker/context.md`) host-side: architecture hard
    rules, the decisions the spec cites (D#/V#), the last 20 lessons, the scout findings, capped ~6 KB. Workers read
    it with the spec. No credentials or network enter the sandbox.
  - `ORCHESTRA_BOARD=off` (user config, a model-profile case block, repo `.orchestra/config.env`, or env) restores the
    previous local-only process with no context file. No forge remote / no token / unreachable API → local fallback.
  - `docs/work/board.json` is committed mirror state (task → issue/artifact + hashes); commit it so other machines
    reuse issue numbers.
- `docs/planning-guide.md`:
  - In the planning-pack table add a row: `docs/work/board.json` | (forge mirror state) | Decompose/Check.
  - In **Decompose** (or **Check**) add a step: after the task files and BOARD.md exist, run `orchestra-worker board
    sync` to mirror them to the repo's forge (issues + labels + wave milestones) and publish each task's linked
    context artifact; with `ORCHESTRA_BOARD=off` or no reachable forge, keep the local board only. Write specs that
    cite their decisions by id (D#/V#) so the context bundle picks them up.
  - In **refine**: after rewriting a spec, re-run `board sync` (it updates the issue and the artifact in place).
  - In **After each landed task**: set `status: done` in the task file, then `board sync` closes the issue.
- `docs/orchestrator-guide.md`:
  - **Before delegating**: add a step — read the board with `orchestra-worker board status` (one compact call)
    instead of re-reading the whole pack; open a task's Context artifact link for its full spec + rules + lessons.
  - **Launching**: note the worker automatically gets `.orchestra/context.md`; `board sync` after refine keeps the
    forge issue and artifact current.
  - **Landing**: after `status: done`, run `board sync` to close the issue (one sentence added to the existing
    "set the task's status: done" instruction).
  - **Setup check**: mention `doctor` echoes the board/artifact config, and `ORCHESTRA_BOARD=off` disables the forge
    layer (per profile/repo/env).
- `skills/claude-code/orchestra-plan/SKILL.md`: add to the Decompose/Check essentials a board-sync step (mirror tasks
  to forge issues + linked context artifacts; local fallback when off/no forge) and to Refine "re-sync the board".
  Keep the skill lean — one or two sentences each, pointing at `guide planning` for detail.
- `skills/claude-code/orchestra/SKILL.md`: in step 2 (Spec) or 3 (Launch) add `orchestra-worker board status` as the
  cheap board read; in step 6 (Land) add "then `board sync` closes the issue". One clause each, no new section.
- `templates/task.md`: add an optional commented front-matter line `# wave: 1            # optional: groups the task
  into a forge milestone (wave-<w>) on board sync` after `delegation:`. Do not change the required fields.
- Keep every guide's progressive-disclosure style (lean, pointer to `guide <name> --section`). No code blocks beyond
  the command names. Do not rename or remove existing sections.

## Owns
- `docs/planning-guide.md` (the planning-loop doc this task primarily updates)

## Touches
- `docs/orchestrator-guide.md`: the four small additions above; no existing instruction removed.
- `skills/claude-code/orchestra-plan/SKILL.md`: board-sync + re-sync clauses.
- `skills/claude-code/orchestra/SKILL.md`: board status read + board sync on land clauses.
- `templates/task.md`: one optional commented `wave:` line.
- Read-only, must stay green: `tests/docs.sh` (every `orchestra-worker <word>` named in docs/prompts must be a real
  command — board sync/status/context are real after T9/T10), `tests/all.sh`, every existing suite.

## Acceptance
- proof: `bash tests/docs.sh`
- proof: `bash tests/all.sh`
- Orchestrator: read the updated planning guide and orchestra skill end to end; confirm the board steps, the
  fallback/toggle and the context bundle are described accurately and match the implemented commands.

## Out of scope
- Any code, config, test or CHANGELOG change (T8–T10 own those).
- New guide files, README restructuring, or pi-extension tools.
- GitHub Projects v2 / Forgejo kanban UI automation.
