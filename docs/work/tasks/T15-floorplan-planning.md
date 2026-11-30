---
id: T15
title: Floorplan in the planning loop - map the code that exists, blueprint the system being planned
status: done
depends: T11
delegation: worker
wave: 1
---
## Goal
The planning loop can start from a map instead of from guesses and grep. When the (optional, third-party) Floorplan
skill is installed, `guide planning` and the `orchestra-plan` skill say: in **Discover**, map the repository that
already exists before the first round of questions (interactive parts/files/endpoints map in plain words plus its
health check), and after **Decide**, ask for a **blueprint** of the system being planned, using the planning pack as
the source, whose design review turns into `decisions.md` rows before Decompose. Nothing changes for a machine
without the skill: no new command, no new config key, no new dependency.

## Decisions
- Floorplan is **optional and detected, never configured**: the guide names the three places the skill comes from
  (Claude Code plugin, pi package, Codex plugin) and says to skip the paragraph when it is absent. No
  `ORCHESTRA_FLOORPLAN` key — the stable interface stays as it is.
- **The pack is the source of truth, the map is derived.** The blueprint is drawn *from* `docs/plan/brief.md`,
  `scope.md` and `architecture.md` (not from a paste of the chat); when the map and the pack disagree, the pack wins
  and the map is redrawn. The map's open questions become `decisions.md` rows (or an explicit assumption in the
  brief) before Decompose, so the blueprint feeds the loop instead of decorating it.
- **The map is a reading aid, not evidence.** The guide says to open the file behind a card before planning a change
  against it: a card that names a page does not prove what the page does.
- **Never committed.** `floorplan/` ignores itself; the pack records only that the map exists and what it confirmed.
  Wireframes stay the screen-level artifact, the blueprint is the system-level one.
- **Refresh, not restart.** After a wave lands, "update the floorplan" re-reads only what changed and marks the cards
  the wave touched, which makes the next phase's Discover cheap. That is why the piece lives in the guide's Discover
  and Design phases rather than in a new skill.
- `orchestra-plan`'s SKILL.md gains one bullet (the skill is the loop only, detail stays in the guide); README's
  `plan` bullet and `CHANGELOG.md` name the integration in one sentence each.

## Owns
- `docs/planning-guide.md` (the Discover and Design additions)

## Touches
- `skills/claude-code/orchestra-plan/SKILL.md`: one bullet in Essentials, pointing at the guide's Discover and Design.
- `README.md`: the `plan` bullet names the optional map and blueprint.
- `CHANGELOG.md`: one bullet under `## 0.8.0 (unreleased)`.
- Read-only, must stay green: `tests/docs.sh` (no unknown `orchestra-worker` command named, no dead relative link),
  `tests/all.sh`.

## Acceptance
- proof: `bash tests/docs.sh`
- proof: `bash tests/all.sh`
- Manual: with the Floorplan skill installed (Claude Code plugin, pi package), a planning session on an existing repo
  produces `floorplan/index.html` in Discover and a blueprint after Decide, and the design review's open questions
  land as `decisions.md` rows; with the skill absent the session runs exactly as before.

## Out of scope
- Installing Floorplan for the user, vendoring or forking it, patching its `${CLAUDE_SKILL_DIR}` placeholders.
- A config key, a CLI command, a board/artifact change, or committing the generated map.
- The ops and orchestrator guides.