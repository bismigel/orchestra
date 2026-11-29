---
id: T9
title: Forge-backed task board - board sync/status mirror task files to Forgejo/GitHub issues
status: ready
depends: T8
delegation: worker
wave: 1
---
## Goal
The task board lives on the repo's forge as well as in git: `orchestra-worker board sync` mirrors each task file to
one issue (compact body, status/delegation labels, wave milestone, closed when done) and `board status` reads the
whole board in one API call. Local markdown stays the source of truth; the forge is a one-way mirror. This is the
forge half of proposal 0005 (`docs/proposals/0005-forge-board.md`), building on T8's `ORCHESTRA_BOARD` key and
`lib/context.py`. Forgejo 17 has NO projects/boards REST API (measured: swagger has zero project paths), so the board
is issues + labels + milestones; a `/projects` kanban view is a human UI overlay, out of scope. Context-artifact
publishing is T10. `ORCHESTRA_BOARD=off` makes `board sync` exit 2 and `board status` use the local board; an
unreachable forge makes `sync` fail loudly (exit 2) while `status` falls back to the local board with a warning.

## Decisions
- New `lib/board.py`, stdlib only (`urllib.request`, `json`, `hashlib`, `argparse`, `subprocess`, `os`, `re`, `glob`).
  Reuse `task_lint.parse` for front matter/sections via the `sys.path.insert(0, dirname(abspath(__file__)))` +
  `import task_lint` pattern (copy `lib/artifact.py:29-30`). Read config from the ENVIRONMENT (cmd_board exports it,
  the `cmd_artifact` pattern): `ORCHESTRA_BOARD`, `ORCHESTRA_FORGE_URL`, `ORCHESTRA_FORGE_TOKEN_CMD`,
  `ORCHESTRA_BOARD_REPO`, `ORCHESTRA_TASKS_DIR` (default `docs/work/tasks`), `ORCHESTRA_BASE` (default `origin/main`).
  CLI: `python3 -I lib/board.py --repo R <sync|status|context> ...`. Exit 0 ok, 2 usage/config/forge error.
- **Provider detection** (`detect(repo)`): remote = the `<remote>` part of `ORCHESTRA_BASE` when it is
  `<remote>/<branch>` and `git -C repo remote` lists it, else `origin`. URL = `git -C repo remote get-url <remote>`.
  owner/repo = the last two path segments of the URL with any trailing `.git` stripped (handle `git@host:owner/repo`
  ssh and `http(s)://host[:port]/owner/repo`). `ORCHESTRA_BOARD_REPO` (form `owner/repo`) overrides owner/repo.
  provider: `ORCHESTRA_BOARD=forgejo|github` forces it; else host `github.com` (or `*.github.com`) → github, else
  forgejo. API base: `ORCHESTRA_FORGE_URL` override (normalized to scheme://host[:port], reuse the
  `artifact.normalised_origin` approach — copy it, do not import artifact.py in T9); else github →
  `https://api.github.com`, forgejo → scheme://host[:port] parsed from the remote URL. No remote / no owner/repo →
  exit 2 "no forge remote found (set ORCHESTRA_BOARD_REPO and ORCHESTRA_FORGE_URL, or ORCHESTRA_BOARD=off)".
- **Token**: `ORCHESTRA_FORGE_TOKEN_CMD` run host-side with `subprocess.run(cmd, shell=True, capture_output=True,
  timeout=15)`; stdout.strip() is the token. When unset and provider github, default cmd `gh auth token`. Never print
  the token, never pass it on a command line, never write it to disk. Every error string passes through a
  `redact(text, token)` that replaces the token with `***` (copy `artifact.redact`). No token → exit 2 "no forge
  token: set ORCHESTRA_FORGE_TOKEN_CMD (a command that prints it)".
- **HTTP client**: one `request(method, url, token, payload=None)` helper. Auth header: forgejo `Authorization: token
  <t>`, github `Authorization: Bearer <t>` plus `Accept: application/vnd.github+json`. `User-Agent: orchestra-board`.
  Build the opener with a no-redirect handler (copy `artifact.NoRedirect`: a 3xx surfaces as an error, the token is
  never sent to a redirect target). Only ever request URLs whose origin equals the configured API base. Timeout 30.
  Returns (status, parsed_json_or_{}, reason); reason is redacted. Network error → status 0.
- **Reachability probe**: GET the repo endpoint (forgejo `/api/v1/repos/{repo}`, github `/repos/{repo}`). HTTP 401/403
  → exit 2 "forge token rejected (HTTP <code>): check ORCHESTRA_FORGE_TOKEN_CMD". Any other non-JSON / error / status
  0 → exit 2 "forge API not reachable at <base> (set ORCHESTRA_FORGE_URL to the API base, e.g. a port-forward)". A
  successful probe returns JSON containing `full_name` or `id`. This is why the public hostname is not assumed.
- **Endpoints** (forgejo / github):
  - labels: GET `/api/v1/repos/{repo}/labels?limit=50&page=N` / `/repos/{repo}/labels?per_page=100`; create POST
    `{name, color}` (github color is hex WITHOUT `#`). Forgejo labels are referenced by numeric `id`, github by `name`.
  - milestones: GET `/api/v1/repos/{repo}/milestones?state=open&limit=50` / `/repos/{repo}/milestones?state=open&per_page=100`;
    create POST `{title}`. Forgejo milestone `id`, github milestone `number`.
  - issues list: GET `/api/v1/repos/{repo}/issues?labels=orchestra&state=all&type=issues&limit=50&page=N` /
    `/repos/{repo}/issues?labels=orchestra&state=all&per_page=100` (github: DROP items that have a `pull_request` key).
  - issue create: POST `/api/v1/repos/{repo}/issues` / `/repos/{repo}/issues` `{title, body, labels, milestone}`
    (labels = ids for forgejo, names for github; milestone omitted when no wave).
  - issue update: PATCH `/api/v1/repos/{repo}/issues/{index}` / `/repos/{repo}/issues/{n}` `{title, body, state,
    milestone}` (state `closed` when status done, else `open`; include `milestone` when a wave is set so a wave change
    repairs the milestone, omit it otherwise).
  - issue labels replace: PUT `/api/v1/repos/{repo}/issues/{index}/labels` / `/repos/{repo}/issues/{n}/labels`
    `{labels}` (ids / names).
  Paginate until a page returns fewer than the page size.
- **Fixed labels** (name → color): `orchestra`=0e8a16, `status:draft`=fbca04, `status:ready`=0e8a16,
  `status:done`=6f42c1, `delegation:worker`=1d76db, `delegation:split`=d93f0b, `delegation:orchestrator`=5319e7.
  Ensure all exist before syncing (create only the missing ones). Milestone title `wave-<wave>` from optional `wave:`
  front matter; no wave → no milestone.
- **board.json** at `<repo>/<dirname(TASKS_DIR)>/board.json` (i.e. `docs/work/board.json` for the default tasks dir).
  It is a COMMITTED state file (like BOARD.md): committing it lets the next machine reuse issue numbers instead of
  creating duplicates. Do NOT gitignore it. Tests use temp fixture repos and must never write a board.json into the
  real checkout. Shape: `{"provider","forge_url","repo","tasks":{<id>:{"issue":N,"issue_url":"...","hash":"<sha256hex>",
  "artifact_url":"","artifact_id":"","artifact_version":""}}}`. Atomic write: temp file in the same dir + `os.replace`
  (the cmd_profile pattern). Written only when something changed. T10 fills the artifact fields.
- **Issue body** (compact, ≤ 1200 chars, NEVER the whole spec):
  ```
  **<id> · <delegation> · wave <w>** — status: <status>

  <goal: first paragraph of the Goal section, collapsed to one line, ≤ 300 chars>

  Acceptance: <up to 3 `proof:` commands from the Acceptance section, inline code>
  Owns: <up to 6 backticked paths from Owns>
  Spec: `<tasks-dir>/<filename>`
  Context: <artifact_url from board.json, or "(not published)">

  Synced by orchestra from <repo>. Edit the task file, not this issue; re-run board sync.
  ```
  Title: `<id>: <title>`. Truncate the body at 1200 chars on a line boundary if needed.
- **hash** = sha256 of `title + "\n" + status + "\n" + delegation + "\n" + wave + "\n" + body` (the body as rendered,
  including its `Context:` artifact_url). An entry whose hash matches AND has an issue number is **unchanged**: skip
  ALL API writes for it (idempotent re-sync). T10 keeps a STABLE artifact URL (update-in-place), so unchanged content
  means an unchanged body and hash and a no-op re-sync.
- **Status source is the markdown front matter only** (one-way mirror, no git-log coupling). The orchestrator sets
  `status: done` in the task file when landing (T10 documents this in the guide); board sync then closes the issue.
- `board sync [ids...] [--dry-run] [--no-artifact]`:
  - `ORCHESTRA_BOARD=off` → exit 2 "ORCHESTRA_BOARD=off: the forge board is disabled".
  - `--dry-run`: NO network, NO token, NO file writes; print one planned line per task (`create`/`update`/`unchanged`)
    from local files + board.json, exit 0.
  - otherwise: detect, token, probe, load board.json, ensure labels, then for each task (the given ids, or all
    `<tasks-dir>/*.md` sorted): parse, build body+hash, ensure milestone, create or update the issue + replace labels
    + set state, update the entry. Print `T8: issue #12 created|updated|unchanged (ready)`. Atomic-write board.json.
  - A given id with no `<tasks-dir>/<id>-*.md` file → exit 2 "no task file for <id>". In the all-files glob, a file
    whose front matter has no `id:` → skip it with a warning to stderr (never create an issue from nothing).
  - `--no-artifact` is accepted (T9 never publishes artifacts; T10 makes it skip publishing).
- `board status [--json] [--local]`:
  - `--local` or `ORCHESTRA_BOARD=off` → local scan only.
  - else detect+token+probe+list issues; ANY failure → print a warning to stderr and fall back to the local scan,
    exit 0 (status is read-only and never fatal).
  - forge issues: id = the title prefix before the first `:`; status/delegation from the `status:`/`delegation:`
    labels. Merge with local task files for wave/title. Table columns `ID STATUS DELEGATION WAVE ISSUE TITLE` (title
    ≤ 60 chars). `--json` (works for BOTH the forge and the local scan): array of
    `{id,title,status,delegation,wave,issue,issue_url,artifact_url}`.
  - local scan: glob task files, parse front matter → same columns (ISSUE empty).
- `board context <id> [--out F]`: run `python3 -I <here>/lib/context.py --repo R --task id [--out F]` (T8). cmd_board
  passes `--here` via env `ORCHESTRA_HERE` so board.py can locate context.py.
- `bin/orchestra-worker`: add `board) cmd_board "$here" "$@" ;;` to main()'s case, `board` to the unknown-command
  `try:` list, and the three usage lines in the header comment block. `cmd_board`: `repo=$(git rev-parse
  --show-toplevel) || die`; `ORCHESTRA_NEEDS_MODEL=0 load_config "$repo"`; export ORCHESTRA_BOARD/FORGE_URL/
  FORGE_TOKEN_CMD/BOARD_REPO/TASKS_DIR/BASE and ORCHESTRA_HERE=$here; `python3 -I "$here/lib/board.py" --repo "$repo" "$@"`.
  `load_config`: add `ORCHESTRA_FORGE_URL=${ORCHESTRA_FORGE_URL:-}`, `ORCHESTRA_FORGE_TOKEN_CMD=${ORCHESTRA_FORGE_TOKEN_CMD:-}`,
  `ORCHESTRA_BOARD_REPO=${ORCHESTRA_BOARD_REPO:-}` (ORCHESTRA_BOARD already exists from T8).
- `config/config.example.env`: a board block after the Review-artifacts block documenting ORCHESTRA_BOARD
  (auto|off|forgejo|github, default auto), ORCHESTRA_FORGE_URL, ORCHESTRA_FORGE_TOKEN_CMD, ORCHESTRA_BOARD_REPO, with
  a commented per-profile off example (`ORCHESTRA_BOARD=off` inside a model-profile case block) and a note that
  Forgejo has no projects API so the board is issues+labels+milestones.
- `README.md`: add `orchestra-worker board sync|status|context` to the command table (around the existing
  run/status/review rows). REQUIRED: `tests/docs.sh` fails if a command in main()'s case is named in neither README.md
  nor the orchestra skill; the full guide/skill prose is T10, but this one table line keeps docs.sh green now.
- Security: `board sync` is the ONLY forge write. status/context never write. No token in any output, log, board.json
  or issue body. Requests only to the configured origin; no redirect with the token.

## Owns
- `lib/board.py` (new)
- `tests/board.sh` (new)
- `tests/fixtures/fake-forge-server.py` (new)

## Touches
- `bin/orchestra-worker`: ONLY main()'s `board` case + try-list word, the three header usage lines, `cmd_board`, and
  the three new load_config defaults. No change to run/scout/prove/land or any other command.
- `config/config.example.env`: one new board block (commented), no existing line changed.
- `CHANGELOG.md`: extend the T8 bullet (or add one) naming `board sync/status/context` and the new ORCHESTRA_FORGE_*
  / ORCHESTRA_BOARD_REPO keys.
- `README.md`: one command-table line for `board` (see Decisions).
- Read-only, must stay green: `tests/all.sh` (auto-discovers board.sh), `tests/docs.sh` (needs the README line above),
  `tests/context.sh` (asserts the exact `ORCHESTRA_BOARD must be auto, off, forgejo or github` message — do not change
  it), `tests/profile.sh` (the try-list edit must keep `profile` in it), every existing suite (no behaviour change to
  run/scout). `.github/workflows/ci.yml` shellchecks tests/*.sh — keep board.sh and the fake server clean.
- Size note: this is a self-contained NEW module + fake server + offline tests (~1200-1400 new lines, no existing-code
  refactor). Accepted as one run on that basis (T8 precedent); if it cannot fit, report `partial` with the seam rather
  than half-wiring it.

## Acceptance
- proof: `bash tests/board.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/board.sh`
- proof: `python3 -I lib/board.py --repo . status --local` (this repo: local table of the T8/T9 task files, exit 0,
  no network)
- Orchestrator: run `board sync --dry-run` against a real forge repo and read the planned lines; confirm a real sync
  on a scratch repo creates issues with the compact body and that re-sync is a no-op.

`tests/board.sh` + `tests/fixtures/fake-forge-server.py` (offline, stdlib, the tests/artifact.sh ok/bad style; the
fake binds 127.0.0.1 on a free port, prints the port, persists labels/milestones/issues in a FAKE_FORGE_STATE json
file, and appends every request to FAKE_FORGE_LOG as `{method,path,auth_ok,body}` — never the token value):
1. forgejo sync of 2 task files (ready/worker/wave 1, draft/split/no wave) → the fixed labels + `wave-1` milestone
   created, 2 issues created, board.json has issue numbers + hashes; issue body contains the spec path, the status
   line and a `Context:` line; the ready issue has labels orchestra+status:ready+delegation:worker.
2. re-sync unchanged → ZERO POST/PATCH/PUT in the fake log for the second sync (idempotent).
3. change a task's status ready→done → that issue is PATCHed to state closed and its labels include status:done.
4. `ORCHESTRA_BOARD=off` → sync exit 2 and zero requests; `status` exit 0 with a local table and zero requests.
5. unreachable forge (a port with no listener) → sync exit 2 whose message names `ORCHESTRA_FORGE_URL`; status exit 0
   falling back to the local table.
6. `--dry-run` → zero requests and board.json is not created or modified.
7. the fake token string appears in NO stdout/stderr of any command; the fake log shows auth_ok true on sync.
8. `status --json` → a JSON array whose entries have id/status/issue.
9. github provider: set BOTH `ORCHESTRA_BOARD=github` (client provider) and `FAKE_FORGE_PROVIDER=github` (fake shape)
   → sync creates issues using label NAMES and a milestone number; status drops items carrying a `pull_request` key.
10. bad token (fake returns 401 on the probe) → sync exit 2 whose message names `ORCHESTRA_FORGE_TOKEN_CMD` (the
   token-error branch, not the reachability branch), token never printed.

## Out of scope
- Context-artifact publishing, the artifact link in the issue body, artifact update-in-place (T10).
- Guide/skill doc edits, doctor board check, templates/task.md wave comment (T10).
- GitHub Projects v2 / Forgejo kanban UI automation (no API; proposal 0005 "Open").
- Any change to run/scout/prove/land, the sandbox, egress, key handling or the report schema.
