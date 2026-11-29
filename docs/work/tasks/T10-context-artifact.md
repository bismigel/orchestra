---
id: T10
title: Linked context artifact per task - board sync publishes/updates a stable artifact and links it in the issue
status: ready
depends: T9
delegation: worker
wave: 1
---
## Goal
Each task on the forge board links to one **context artifact** on the Artifact Server: the task spec plus its context
bundle (T8) rendered as one HTML page, published `account_required` and updated **in place** so the link is stable.
`board sync` publishes it, stores the link in `board.json` and puts it in the issue body's `Context:` line, so any
agent or human opens one link for the full context. Re-syncing unchanged content makes **zero** artifact uploads and
zero issue writes. A publish failure never blocks the issue mirror (graceful local fallback). This is the artifact
capstone of proposal 0005; the process docs are T11. Builds on T9's `lib/board.py` and T8's `lib/context.py`.

## Decisions
- `lib/artifact.py`: add `publish_context_remote(origin, token, path, name, existing=None)` returning
  `(url, reason, artifact_id, version_id)`. Reuse the EXISTING upload-plan machinery — refactor the shared
  create-plan + PUT steps of `publish_remote` into one helper (e.g. `_upload_plan(opener, base, token, payload_bytes)`
  returning `(commit_url, reason)`) used by BOTH `publish_remote` and `publish_context_remote`. `publish_remote`'s
  signature, behaviour and `(url, reason)` return must stay IDENTICAL (tests/artifact.sh unchanged and green).
  - commit target: `existing` None → `{"kind":"new_artifact","accessSetting":"account_required","name":name,
    "tags":["orchestra","context"]}`; else → `{"kind":"new_version","artifactId":existing["artifact_id"],
    "expectedCurrentVersionId":existing["artifact_version"]}`.
  - read `committed["artifact"]["id"]` and `committed["version"]["id"]` from the commit response (the MCP
    artifact_commit_upload schema); url = links.review then links.artifact (the existing loop). Keep every
    origin-validation, NoRedirect, redact and token-in-URL guard `publish_remote` already has.
  - Use a STABLE Idempotency-Key (not uuid4): for new_artifact `sha256(("context:"+name).encode()).hexdigest()[:32]`,
    for new_version `sha256((artifact_id+":"+expected_version).encode()).hexdigest()[:32]`. A retry after a later
    issue-write failure then REPLAYS the same artifact instead of creating an orphan duplicate (≥16 chars per schema).
- `lib/board.py`:
  - `import artifact` via the same `sys.path.insert(0, dirname(abspath(__file__)))` pattern (artifact.py is in lib/).
  - `render_context_html(task, spec_text, bundle_text)`: a standalone HTML page (title `<id> — <title>`), the spec and
    the context bundle rendered with `artifact.render_markdown`, a links line naming the repo spec path, minimal inline
    CSS. Escape with `artifact.esc`. No external assets, NO issue URL (the issue links to the artifact, not the reverse
    — this avoids a publish/issue ordering cycle).
  - The bundle comes from `context.py` (run `python3 -I lib/context.py --repo R --task id --spec <specfile>` and capture
    stdout; reuse the cmd_context path). spec_text = the task file contents.
  - Local copy ALWAYS saved (even when publishing fails): `<ORCHESTRA_ARTIFACTS_DIR or
    ~/.local/share/orchestra/artifacts>/<repo-name>/context/<id>/index.html`, repo-name = slug with `/`→`_`. Atomic
    write (temp + os.replace).
  - Publish only when `ORCHESTRA_ARTIFACT_SERVER_ORIGIN` and a token (`artifact.remote_origin()` /
    `artifact.remote_token()`) are available AND `--no-artifact` was not passed AND the content changed: store
    `context_hash` = sha256(spec_text + "\n" + bundle_text) in the board entry; if it equals the stored value AND an
    artifact_url exists, SKIP publishing (no new version). Otherwise call `publish_context_remote` with
    `existing={"artifact_id","artifact_version"}` from the entry when present, else None, and `name=f"{id} context"`.
    On success store artifact_url (the review link), artifact_id, artifact_version, context_hash. On failure: warn to
    stderr, leave artifact_url empty, still save the local copy and still sync the issue.
  - Ordering: publish the artifact BEFORE the issue create/update (the issue body needs artifact_url). The stable
    idempotency key means a subsequent issue-write failure leaves a reusable artifact, not an orphan. `--dry-run`
    skips ALL artifact work (no render, no publish, no local write) — T9's no-network/no-write contract holds.
  - Issue body `Context:` line: the artifact_url when published; `(not published; local copy: <local path>)` when a
    server was configured but publishing FAILED; plain `(not published)` when no server is configured or
    `--no-artifact` (this keeps tests/board.sh's existing case-1–10 assertion `Context: (not published)` UNCHANGED).
    Because the artifact URL is STABLE (update-in-place), unchanged content keeps the same body and issue hash → a
    no-op re-sync.
  - `--no-artifact`: skip all artifact work (no publish, no local render needed), body shows `(not published)`.
  - board entry gains `context_hash` (keep T9's artifact_url/artifact_id/artifact_version fields).
- `bin/orchestra-worker` `cmd_board`: also export `ORCHESTRA_ARTIFACT_SERVER_ORIGIN`, `ORCHESTRA_ARTIFACT_TOKEN_CMD`,
  `ORCHESTRA_ARTIFACTS_DIR` to the board.py environment (the cmd_artifact pattern). No other command changes.
- `bin/orchestra-worker` `cmd_doctor`: add a warn-only board echo (never fail, never a new subcommand): print
  `board: <ORCHESTRA_BOARD>`, whether `ORCHESTRA_FORGE_URL` / `ORCHESTRA_FORGE_TOKEN_CMD` are set, and the Artifact
  Server origin for context artifacts. Config presence ONLY — do not call board.detect or parse git remotes here.
  Never print a token. tests/doctor.sh must stay green (rc unchanged).
- `tests/fixtures/fake-artifact-server.py`: extend minimally to accept a `new_version` commit target (log the target
  kind + artifactId + expectedCurrentVersionId, return artifact.id/version.id and links.review). Keep every existing
  FAKE_MODE behaviour and the request-log shape; tests/artifact.sh must stay green.
- `tests/board.sh`: add cases 11–15 (keep 1–10 GREEN AND UNCHANGED, including the `Context: (not published)`
  assertion). Every artifact case MUST pin `ORCHESTRA_ARTIFACTS_DIR` to a temp dir (never write to the real home):
  11. sync with the fake artifact server → the issue body `Context:` carries the review URL; board.json has
      artifact_id/artifact_version/artifact_url/context_hash; the local index.html copy exists.
  12. re-sync unchanged → ZERO artifact uploads (no POST /api/v1/uploads) AND zero issue writes.
  13. change the spec text → a `new_version` commit carrying expectedCurrentVersionId; the issue is PATCHed.
  14. artifact publish failure (unreachable origin) → a warning, the issue is STILL created, body shows
      `(not published; local copy: …)`, the local copy exists.
  15. `--no-artifact` → zero artifact requests.
  In every case the artifact token string appears in NO stdout/stderr/board.json/issue body.
- `CHANGELOG.md`: extend the board bullet naming the linked context artifact (stable, update-in-place) and
  `--no-artifact`.
- `docs/proposals/0005-forge-board.md`: set Status to **implemented in 0.8.0**; leave the "Open" section as is.
- Security unchanged: token never printed/stored/on a command line; requests only to the configured origin; no
  redirect with the token; artifacts account_required; `board sync` the only forge write.

## Owns
- `lib/board.py` (the context-artifact half: render/publish/local-save, context_hash, the Context body line;
  chained on T9, which created the file)

## Touches
- `lib/artifact.py`: ONLY the shared-upload-plan refactor + the new `publish_context_remote`. `publish_remote`
  behaviour/return identical; every existing guard kept.
- `bin/orchestra-worker`: ONLY cmd_board's three artifact env exports and the cmd_doctor board echo.
- `tests/board.sh`: add cases 11–15; keep 1–10 unchanged (the plain `(not published)` fallback preserves them).
- `tests/fixtures/fake-artifact-server.py`: add new_version commit support (keep all existing modes/log shape).
- `CHANGELOG.md`: extend the board bullet.
- `docs/proposals/0005-forge-board.md`: Status line only.
- Read-only, must stay green: `tests/artifact.sh` (publish_remote unchanged — preserve its exact failure-reason
  strings and the ok201 commit-target assertions: name `A1 review`, tags `[orchestra]`, kind `new_artifact`),
  `tests/doctor.sh` (warn-only echo, rc unchanged), `tests/all.sh`, `tests/docs.sh`, `tests/context.sh`, every
  existing suite. `.github/workflows/ci.yml` shellchecks tests/*.sh.

## Acceptance
- proof: `bash tests/board.sh`
- proof: `bash tests/artifact.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/board.sh`
- Orchestrator: on a scratch repo with a reachable Artifact Server, sync a task, open the Context link, confirm the
  spec + bundle render; re-sync and confirm no new artifact version and no issue edit.

## Out of scope
- Guide/skill/template process docs (T11): planning-guide, orchestrator-guide, orchestra-plan + orchestra SKILL.md,
  templates/task.md wave comment.
- GitHub Projects v2 / Forgejo kanban UI (no API).
- Any change to run/scout/prove/land, the sandbox, egress, key handling or the report schema.
