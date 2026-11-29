---
id: T12
title: Conditional visual artifacts - board sync publishes an artifact only when a wireframe/visual aid is helpful
status: ready
depends: T10
delegation: worker
wave: 2
---
## Goal
Today `board sync` publishes a context artifact for EVERY task. Most tasks (backend, refactor, docs) are text-only
and gain nothing from an HTML artifact — it is noise and cost. Change it so an artifact is created **only when a
wireframe or something visual is helpful**: a text-only task gets no artifact (the issue body + spec file suffice),
and a visual task gets an artifact that actually shows the wireframe. The orchestrator opts a task in with an
`artifact: visual` front-matter flag; referencing a wireframe in the spec opts it in automatically. `--no-artifact`
still forces everything off. Builds on the merged forge board (proposal 0005, `lib/board.py`).

## Decisions
- `make_task` (`lib/board.py`): add `"artifact": (front.get("artifact") or "").strip()` to the task dict, and read
  the spec text once (`artifact.load_text(path)`) into `"spec_text"` for wireframe detection. Keep every existing
  field unchanged.
- New helper `wants_artifact(repo, task)`:
  - `flag = task["artifact"].lower()`.
  - flag in `none|false|no|off` → **False** (explicit opt-out wins).
  - flag in `visual|true|yes|on` → **True** (explicit opt-in).
  - flag empty/anything else → **True iff `wireframes_for(repo, task)` is non-empty** (an auto opt-in requires at
    least one EXISTING referenced wireframe, so a dangling reference never publishes an empty artifact).
- New helper `wireframes_for(repo, task)`: find every `docs/plan/wireframes/<name>.html` referenced in
  `task["spec_text"]` (regex `docs/plan/wireframes/[A-Za-z0-9._-]+\.html`), dedupe in order of appearance, and return
  `[(relpath, html_text)]` for those that EXIST under `repo` (read with `artifact.load_text`; skip missing). These are
  the visual aids the artifact embeds.
- `cmd_sync`: replace the artifact gate so an artifact is prepared only when wanted:
  `if no_artifact or not wants_artifact(repo, task):` → CLEAR the entry's `artifact_url`, `artifact_id`,
  `artifact_version`, `context_hash` to `""` (a task that previously published but is now text-only must lose its
  stale artifact fields), set `context_value = context_line("")`, and do NOT render/write/publish.
  `else: task_entry, context_value = prepare_context(...)`. A skipped task's issue body `Context:` line is
  `(not published)`.
- `prepare_context`: use `task["spec_text"]` (read once in make_task; do not re-read the file). Compute
  `wireframes = wireframes_for(repo, task)`, pass them to `render_context_html`, and set
  `context_hash = sha256((spec_text + "\n" + bundle_text + "\n" + "\n".join(html for _rel, html in wireframes)).encode())`
  so a wireframe edit publishes a new version. Everything else (local copy first, stable update-in-place, graceful
  failure) stays identical.
- `render_context_html(task, spec_text, bundle_text, wireframes)`: when `wireframes` is non-empty, add a
  `<section class="card"><h2>Wireframes</h2>…</section>` BEFORE the spec section, one block per wireframe: a heading
  with the relpath and `<iframe sandbox="" srcdoc="{artifact.esc(html)}" style="width:100%;height:32rem;border:1px
  solid var(--line);border-radius:8px;background:#fff"></iframe>`. `sandbox=""` disables scripts; the wireframe HTML
  is attribute-escaped via `artifact.esc`. No wireframes → no such section (page unchanged otherwise).
- `prepare_context` hash/local-write sequence is unchanged apart from the wireframe bytes above.
- `cmd_sync` `--dry-run`: append ` +artifact` to a task's plan line when `wants_artifact(repo, task)` and not
  `no_artifact` (local-only check, no network), so the plan shows which tasks would publish.
- `templates/task.md`: add an optional commented front-matter line after `delegation:`:
  `# artifact: visual     # optional: publish a context artifact (embeds referenced wireframes); omit for text-only tasks`.
- `docs/planning-guide.md`: in the Decompose board-sync paragraph, add one sentence: an artifact is published only
  for visual tasks — set `artifact: visual` (or reference a wireframe in the spec); text-only tasks get no artifact.
- `docs/orchestrator-guide.md`: tweak the two artifact mentions ("Open a task's Context artifact link" and sync
  keeps "its context artifact" current) to say artifacts exist for visual tasks only.
- `skills/claude-code/orchestra-plan/SKILL.md`: tweak the two clauses ("with linked context artifacts" / "update the
  issue and artifact") to say artifacts are for visual tasks (`artifact: visual` or a referenced wireframe).
- `CHANGELOG.md`: one bullet under `## 0.8.0 (unreleased)`: context artifacts are now opt-in for visual tasks
  (`artifact: visual` or a referenced wireframe), embed the wireframes, and text-only tasks skip them.
- Do NOT change the issue/label/milestone mirror, the token handling, `publish_context_remote`, or `--no-artifact`.

## Owns
- `lib/board.py` (the conditional-artifact change; chained on the merged T9/T10)

## Touches
- `templates/task.md`: one optional commented `artifact:` line.
- `docs/planning-guide.md`: one sentence in the board-sync paragraph.
- `CHANGELOG.md`: one bullet.
- `tests/board.sh`: the EXISTING artifact cases (11–15) assume every task publishes — add `artifact: visual` to
  their fixture task files so they still publish and stay green. ADD new cases:
  16. a text-only task (no flag, no wireframe) → ZERO artifact uploads, no local index.html, issue body
      `Context: (not published)`, board entry artifact fields empty.
  17. a task whose spec references an existing `docs/plan/wireframes/w.html` (no flag) → artifact published and the
      local index.html contains the wireframe HTML in an `iframe ... srcdoc`.
  18. `artifact: none` on a task that references a wireframe → skipped (opt-out wins), zero uploads.
  19. `--no-artifact` with `artifact: visual` → skipped, zero uploads.
  Each of cases 16–19 uses a FRESH fixture repo AND a fresh `ORCHESTRA_ARTIFACTS_DIR` (the case-14/15 pattern), so a
  stale local index.html from another task cannot leak into a "no local copy" assertion. Keep cases 1–10 unchanged.
- Read-only, must stay green: `tests/artifact.sh`, `tests/context.sh`, `tests/docs.sh`, `tests/all.sh`, every suite.

## Acceptance
- proof: `bash tests/board.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/board.sh`
- Orchestrator: on a scratch repo, sync a text-only task (no artifact) and a visual task (artifact with the
  wireframe embedded); confirm the issue Context lines differ accordingly.

## Out of scope
- Kanban project/column/card API support (deferred to Forgejo v18 stable — the API is unreleased and partial).
- Any change to run/scout/prove/land, the sandbox, egress, key handling, the report schema, or the issue mirror.
