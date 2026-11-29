# Proposal 0005: a forge-backed task board with a linked context artifact per task

Status: **implemented in 0.8.0** (2026-12-01)

## Why
Planning today ends in a local markdown board (`docs/work/BOARD.md` + `docs/work/tasks/Txx-*.md`). It works offline
and keeps history in git, but:
- The board is invisible to anyone (or any agent session) not reading the checkout. The forge already has the
  natural home for it: the repo's issues/projects area (e.g. `https://git.bismigel.dev/bismigel/bakuran-gitops`).
- A worker reads its spec, but the **context that makes the spec correct** — architecture hard rules, the decisions
  it cites, the lessons from past misses, the scout's findings — lives in other files it was never told to open.
  Every run re-derives that context, or misses it.
- The orchestrator re-reads the whole planning pack each session to know where things stand.

## What the forge actually supports (measured, not assumed)
Probed on the target instance (Forgejo `17.0.2+gitea-1.22.0`, `swagger.v1.json`, 331 paths):
- **No projects/boards REST API.** `/api/v1/repos/{owner}/{repo}/projects` → 404; zero `project`/`board`/`kanban`
  paths in the swagger. The `/projects` UI page exists but is session-auth only.
- **Issues, labels and milestones have a full API** on both Forgejo (Gitea-compatible) and GitHub.

So the board is built from **issues + labels + milestones**, which is the substrate both forges expose. A kanban
`/projects` view is a UI overlay the human attaches once (drag the `orchestra` issues onto a board); orchestra does
not drive the UI. GitHub Projects v2 (GraphQL, extra token scope) is deliberately out of scope for v1.

## Decision
One new config knob, `ORCHESTRA_BOARD=auto|off|forgejo|github` (default `auto`), settable in the user config, a
model-profile case block, the repo's `.orchestra/config.env`, or the environment. `off` is exactly today's process.

Three layers, each useful without the next:

1. **Context bundle (local, no network).** `lib/context.py` renders `.orchestra/context.md` for a task: the
   architecture **Hard rules**, the **decisions the spec cites** (D#/V#), the **lessons**, and the **scout's**
   files/tests/patterns — capped at ~6 KB, sections that do not exist are skipped. `run` and `scout` materialize it
   host-side into the worktree, so the worker reads one bundled file instead of hunting the pack. No credentials,
   no egress change, sandbox untouched.
2. **Forge mirror (`board sync`, `board status`).** Local task files stay the **source of truth**; the forge is a
   one-way mirror. One issue per task: title `Txx: …`, a **compact body** (goal, acceptance commands, owns, spec
   path, context-artifact link — ≤ ~1200 chars, never the whole spec), labels `orchestra` + `status:<s>` +
   `delegation:<d>`, milestone `wave-<w>` from optional `wave:` front matter, closed when `status: done`.
   `docs/work/board.json` maps task → issue/artifact and a content hash, so re-syncing an unchanged task makes
   **zero API writes**. `board status` is **one** list call → a compact table (the orchestrator's cheap read).
3. **Linked context artifact.** `board sync` publishes the task's spec + context bundle as one HTML artifact on the
   Artifact Server (reusing `lib/artifact.py`'s upload-plan flow), `account_required`, updated **in place**
   (`new_version`) on re-sync so the link is stable. The issue body and `board.json` carry the link. Any agent or
   human opens one link for the full context; the worker gets the same bundle locally (layer 1).

## Token efficiency
- Issue bodies are summaries; the full spec/context is **not** duplicated into the forge.
- `board status` = one API call + a short table, not N file reads.
- Sync skips unchanged tasks (hash), and artifact re-publish is a new version of the same artifact, not a new one.
- The worker reads `spec` + one capped `context.md`, not the whole `docs/plan/` tree.
- The orchestrator opens one artifact link for deep context instead of re-reading brief+decisions+architecture.

## Fallback
- `ORCHESTRA_BOARD=off`, no forge remote, no token, or an unreachable API → the local markdown board, exactly as
  today. `board status` falls back to a local scan with a warning; `board sync` fails loudly (exit 2) without
  touching local files. The context bundle still works locally whenever a planning pack exists and board ≠ off.

## Security
- The forge token comes from `ORCHESTRA_FORGE_TOKEN_CMD` (GitHub default `gh auth token`), runs host-side, is never
  printed, never on a command line, never written to disk; every error reason is redacted (the `artifact.py`
  pattern). Requests go only to the configured forge origin; redirects are not followed with the token attached.
- `board sync` is the **only** command that writes to the forge. `run`, `scout`, `status`, `prove`, `land` never
  write. Workers never see the token and never contact the forge: context is materialized host-side.
- Context artifacts are `account_required`; issue bodies are built from already-reviewed spec files.

## Cost / scope
Three chained worker tasks: T8 context bundle + worker wiring; T9 forge mirror (`lib/board.py`, CLI, config,
offline tests against a fake forge); T10 context artifacts + guide/skill docs. Reuses `task_lint.parse`,
`artifact.py` publish helpers and `tests/fixtures/fake-artifact-server.py`. No new service, no sandbox change.

## Open
- Literal `/projects` kanban cards need a Forgejo projects API (absent today) or UI automation (rejected: fragile,
  session credentials). Revisit if Forgejo ships the API.
- GitHub Projects v2 attachment, if ever wanted, is a follow-up behind the same `board` interface.
