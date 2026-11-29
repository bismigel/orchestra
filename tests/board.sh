#!/usr/bin/env bash
# board: the forge-backed task board (lib/board.py) against a fake Forgejo/GitHub on 127.0.0.1. Offline.
# Covers the compact issue body, labels, milestones, the committed board.json, idempotent re-sync, status changes,
# ORCHESTRA_BOARD=off, an unreachable forge, --dry-run, token secrecy, status --json, the GitHub shape and a bad token.
set -uo pipefail

main() {
  local _v; for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
  local ROOT; ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
  local BOARD="$ROOT/lib/board.py"
  local FAKE_SERVER="$ROOT/tests/fixtures/fake-forge-server.py"
  local FAKE_ART_SERVER="$ROOT/tests/fixtures/fake-artifact-server.py"
  local TMP; TMP=$(mktemp -d)
  local OUT="$TMP/out"
  mkdir -p "$OUT"
  # Never write context artifacts to the real home: every board test keeps them under TMP.
  export ORCHESTRA_ARTIFACTS_DIR="$TMP/artifacts"
  # shellcheck disable=SC2064  # expanded now on purpose: TMP is out of scope when the trap runs
  trap "fake_stop; fake_art_stop; rm -rf $(printf '%q' "$TMP")" EXIT
  local pass=0 fail=0

  ok()  { pass=$((pass+1)); echo "ok   $*"; }
  bad() { fail=$((fail+1)); echo "FAIL $*"; }
  check_rc() { local want=$1 name=$2 got=$3
    if [ "$got" = "$want" ]; then ok "$name (rc $got)"; else bad "$name: rc $got, want $want"; fi; }
  file_has() { local file=$1 needle=$2 name=$3
    if grep -qF -- "$needle" "$file"; then ok "$name"; else
      bad "$name: '$file' lacks '$needle'"; sed 's/^/     /' "$file" | head -20
    fi; }
  file_lacks() { local file=$1 needle=$2 name=$3
    if grep -qF -- "$needle" "$file"; then bad "$name: '$file' has '$needle'"; else ok "$name"; fi; }
  exists() { [ -e "$1" ] && ok "$2" || bad "$2: missing $1"; }

  board() {  # board REPO OUT ERR [ENV=value ...] -- ARGS...
    local repo=$1 out=$2 err=$3; shift 3
    local -a envs=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    [ "$#" -gt 0 ] && shift
    env "${envs[@]}" python3 -I "$BOARD" --repo "$repo" "$@" > "$out" 2> "$err"
  }
  writes() { grep -cE '"method": "(POST|PATCH|PUT)"' "$1" 2>/dev/null || true; }
  requests() { grep -c . "$1" 2>/dev/null || true; }

  fake_start() {  # fake_start PROVIDER STATE LOG TOKEN: sets FAKE_PID, FAKE_PORT, FORGE_URL
    local provider=$1 state=$2 log=$3 token=$4
    FAKE_OUT=$(mktemp)
    FAKE_ERR=$(mktemp)
    env FAKE_FORGE_PROVIDER="$provider" FAKE_FORGE_STATE="$state" FAKE_FORGE_LOG="$log" \
        FAKE_FORGE_TOKEN="$token" python3 -I "$FAKE_SERVER" > "$FAKE_OUT" 2> "$FAKE_ERR" &
    FAKE_PID=$!
    FAKE_PORT=""
    local i
    for ((i = 0; i < 250; i++)); do
      [ -s "$FAKE_OUT" ] && break
      sleep 0.02
    done
    [ -s "$FAKE_OUT" ] && FAKE_PORT=$(head -n 1 "$FAKE_OUT")
    case "$FAKE_PORT" in
      ''|*[!0-9]*) bad "fake forge ($provider) did not report a port"; head -5 "$FAKE_ERR" | sed 's/^/     /' ;;
    esac
    FORGE_URL="http://127.0.0.1:$FAKE_PORT"
  }
  fake_stop() {
    if [ -n "${FAKE_PID:-}" ]; then
      kill "$FAKE_PID" 2>/dev/null
      wait "$FAKE_PID" 2>/dev/null
      FAKE_PID=""
    fi
    return 0
  }

  fake_art_start() {  # fake_art_start LOG: sets ART_PID and ART_PORT (ok201 mode)
    local log=$1
    ART_OUT=$(mktemp)
    ART_ERR=$(mktemp)
    env FAKE_MODE=ok201 FAKE_LOG="$log" FAKE_TOKEN="$ART_TOKEN" python3 -I "$FAKE_ART_SERVER" \
        > "$ART_OUT" 2> "$ART_ERR" &
    ART_PID=$!
    ART_PORT=""
    local i
    for ((i = 0; i < 250; i++)); do
      [ -s "$ART_OUT" ] && break
      sleep 0.02
    done
    [ -s "$ART_OUT" ] && ART_PORT=$(head -n 1 "$ART_OUT")
    case "$ART_PORT" in
      ''|*[!0-9]*) bad "fake artifact server did not report a port"; head -5 "$ART_ERR" | sed 's/^/     /' ;;
    esac
  }
  fake_art_stop() {
    if [ -n "${ART_PID:-}" ]; then
      kill "$ART_PID" 2>/dev/null
      wait "$ART_PID" 2>/dev/null
      ART_PID=""
    fi
    return 0
  }

  art_token_absent() {  # art_token_absent NAME PATH...: the artifact token is in no output or saved file
    local name=$1; shift
    if grep -rqF -- "$ART_TOKEN" "$OUT" "$@" 2>/dev/null; then
      bad "$name: the artifact token leaked into output or a saved file"
    else
      ok "$name: the artifact token is never printed or stored"
    fi
  }

  local TOKEN="dummy-forge-token-never-print"
  local BAD_TOKEN="bad-forge-token-never-print"
  local ART_TOKEN="dummy-artifact-token-never-print"
  printf '%s' "$TOKEN" > "$TMP/token"
  printf '%s' "$BAD_TOKEN" > "$TMP/bad-token"
  printf '%s' "$ART_TOKEN" > "$TMP/artifact-token"
  local TOKEN_CMD="cat '$TMP/token'"
  local BAD_TOKEN_CMD="cat '$TMP/bad-token'"
  local ART_TOKEN_CMD="cat '$TMP/artifact-token'"
  local STATE="$TMP/forgejo-state.json"
  local LOG="$TMP/forgejo-log.jsonl"
  : > "$LOG"

  # ---- a fixture repository with two task files ----------------------------------------------------------------
  local REPO="$TMP/repo"
  mkdir -p "$REPO/docs/work/tasks" "$REPO/src"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.email t@t
  git -C "$REPO" config user.name t
  printf 'print(0)\n' > "$REPO/src/greet.py"
  cat > "$REPO/docs/work/tasks/A1-ready.md" <<'TASK'
---
id: A1
title: Ready task
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal

The user sees a greeting, collapsed to one line.

## Owns
- `src/greet.py`
- `src/new_module.py` (new)
- `src/third.py` (new)
- `src/fourth.py` (new)
- `src/fifth.py` (new)
- `src/sixth.py` (new)
- `src/seventh.py` (new)
## Acceptance
- proof: `python3 -m unittest -v`
- proof: `tests/lint.sh`
- proof: `tests/extra.sh`
- proof: `tests/ignored.sh`
## Out of scope
Everything else.
TASK
  cat > "$REPO/docs/work/tasks/A2-draft.md" <<'TASK'
---
id: A2
title: Draft task
status: draft
depends: none
delegation: split
---
## Goal

A draft with no wave.
## Owns
- `src/draft.py` (new)
## Acceptance
- proof: `tests/draft.sh`
## Out of scope
Nothing.
TASK
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm init

  # ---- 1. Forgejo sync creates labels, a milestone and two issues with compact bodies -----------------------------
  fake_start forgejo "$STATE" "$LOG" "$TOKEN"
  git -C "$REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local SYNC_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD")
  : > "$LOG"
  board "$REPO" "$OUT/sync1.out" "$OUT/sync1.err" "${SYNC_ENV[@]}" -- sync
  check_rc 0 "forgejo sync exits 0" "$?"
  file_has "$OUT/sync1.out" "A1: issue #1 created (ready)" "sync reports the ready issue as created"
  file_has "$OUT/sync1.out" "A2: issue #2 created (draft)" "sync reports the draft issue as created"
  exists "$REPO/docs/work/board.json" "board.json is written in the tasks-dir parent"
  python3 -I - "$REPO/docs/work/board.json" "$STATE" "$FORGE_URL" "$LOG" <<'PY'
import json, sys
board_path, state_path, forge_url, log_path = sys.argv[1:]
board = json.load(open(board_path, encoding="utf-8"))
assert board["provider"] == "forgejo", board
assert board["repo"] == "owner/repo", board
assert board["forge_url"] == forge_url, board
a1, a2 = board["tasks"]["A1"], board["tasks"]["A2"]
assert a1["issue"] == 1 and a2["issue"] == 2, board
assert len(a1["hash"]) == 64 and len(a2["hash"]) == 64, board
assert a1["issue_url"].endswith("/issues/1"), a1
assert a1["artifact_url"] == "", a1
state = json.load(open(state_path, encoding="utf-8"))
names = {label["name"] for label in state["labels"]}
want = {"orchestra", "status:draft", "status:ready", "status:done",
        "delegation:worker", "delegation:split", "delegation:orchestrator"}
assert names == want, (names, want)
assert [m["title"] for m in state["milestones"]] == ["wave-1"], state["milestones"]
assert len(state["issues"]) == 2, state["issues"]
issue_a1 = next(i for i in state["issues"] if i["title"].startswith("A1:"))
assert issue_a1["title"] == "A1: Ready task", issue_a1
assert set(issue_a1["labels"]) == {"orchestra", "status:ready", "delegation:worker"}, issue_a1
assert issue_a1["milestone"] == "wave-1", issue_a1
body = issue_a1["body"]
assert len(body) <= 1200, len(body)
assert "**A1 · worker · wave 1** — status: ready" in body, body
assert "Spec: `docs/work/tasks/A1-ready.md`" in body, body
assert "Context: (not published)" in body, body
assert "Acceptance: `python3 -m unittest -v`, `tests/lint.sh`, `tests/extra.sh`" in body, body
assert "tests/ignored.sh" not in body, body
assert body.count("`src/") == 6, body
issue_a2 = next(i for i in state["issues"] if i["title"].startswith("A2:"))
assert issue_a2["milestone"] is None, issue_a2
assert set(issue_a2["labels"]) == {"orchestra", "status:draft", "delegation:split"}, issue_a2
entries = [json.loads(line) for line in open(log_path, encoding="utf-8") if line.strip()]
assert entries and all(entry["auth_ok"] for entry in entries), entries
PY
  [ "$?" = 0 ] && ok "board.json, labels, milestone and compact issue bodies are correct" \
    || bad "the forgejo sync state is wrong"
  if [ "$(writes "$LOG")" -gt 0 ]; then ok "the first sync wrote to the forge"; else bad "the first sync made no writes"; fi

  # ---- 2. An unchanged re-sync makes zero POST/PATCH/PUT --------------------------------------------------------
  : > "$LOG"
  board "$REPO" "$OUT/sync2.out" "$OUT/sync2.err" "${SYNC_ENV[@]}" -- sync
  check_rc 0 "unchanged re-sync exits 0" "$?"
  [ "$(writes "$LOG")" = 0 ] && ok "unchanged re-sync makes zero writes" \
    || { bad "unchanged re-sync made $(writes "$LOG") writes"; sed 's/^/     /' "$LOG"; }
  file_has "$OUT/sync2.out" "A1: issue #1 unchanged (ready)" "unchanged re-sync says unchanged"

  # ---- 3. A status change PATCHes the issue closed and replaces its labels --------------------------------------
  sed -i 's/^status: ready$/status: done/' "$REPO/docs/work/tasks/A1-ready.md"
  : > "$LOG"
  board "$REPO" "$OUT/sync3.out" "$OUT/sync3.err" "${SYNC_ENV[@]}" -- sync
  check_rc 0 "done status sync exits 0" "$?"
  python3 -I - "$STATE" "$LOG" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
issue = next(i for i in state["issues"] if i["title"].startswith("A1:"))
assert issue["state"] == "closed", issue
assert "status:done" in issue["labels"] and "status:ready" not in issue["labels"], issue
entries = [json.loads(line) for line in open(sys.argv[2], encoding="utf-8") if line.strip()]
writes = [e for e in entries if e["method"] in ("POST", "PATCH", "PUT")]
methods = [e["method"] for e in writes]
assert "PATCH" in methods and "PUT" in methods, methods
assert "POST" not in methods, methods
patch = next(e for e in writes if e["method"] == "PATCH")
assert patch["path"].endswith("/issues/1") and patch["body"]["state"] == "closed", patch
labels = next(e for e in writes if e["method"] == "PUT")
assert labels["path"].endswith("/issues/1/labels"), labels
PY
  [ "$?" = 0 ] && ok "ready -> done closes the issue and swaps status labels" \
    || bad "the done-status update is wrong"

  # ---- 4. ORCHESTRA_BOARD=off: sync is an error, status is local, and neither makes a request ------------------
  : > "$LOG"
  board "$REPO" "$OUT/off-sync.out" "$OUT/off-sync.err" "ORCHESTRA_BOARD=off" -- sync
  check_rc 2 "sync with ORCHESTRA_BOARD=off exits 2" "$?"
  file_has "$OUT/off-sync.err" "ORCHESTRA_BOARD=off" "the off sync error names ORCHESTRA_BOARD"
  [ "$(requests "$LOG")" = 0 ] && ok "off sync makes zero requests" || bad "off sync made requests"
  board "$REPO" "$OUT/off-status.out" "$OUT/off-status.err" "ORCHESTRA_BOARD=off" -- status
  check_rc 0 "status with ORCHESTRA_BOARD=off exits 0" "$?"
  file_has "$OUT/off-status.out" "ID" "the local status table has a header"
  file_has "$OUT/off-status.out" "A1" "the local status table lists a task"
  [ "$(requests "$LOG")" = 0 ] && ok "off status makes zero requests" || bad "off status made requests"

  # ---- 5. An unreachable forge: sync fails loudly, status falls back to the local board --------------------------
  : > "$LOG"
  board "$REPO" "$OUT/down-sync.out" "$OUT/down-sync.err" \
    "ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=http://127.0.0.1:1" \
    "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD" -- sync
  check_rc 2 "sync against an unreachable forge exits 2" "$?"
  file_has "$OUT/down-sync.err" "ORCHESTRA_FORGE_URL" "the sync error names ORCHESTRA_FORGE_URL"
  board "$REPO" "$OUT/down-status.out" "$OUT/down-status.err" \
    "ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=http://127.0.0.1:1" \
    "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD" -- status
  check_rc 0 "status against an unreachable forge exits 0" "$?"
  file_has "$OUT/down-status.out" "A1" "status falls back to the local board"
  file_has "$OUT/down-status.err" "using the local board" "status warns about the fallback"
  [ "$(requests "$LOG")" = 0 ] && ok "the unreachable forge received zero requests" \
    || bad "the unreachable forge received requests"

  # ---- 6. --dry-run: zero requests and board.json is neither created nor modified ------------------------------
  cp "$REPO/docs/work/board.json" "$TMP/board.bak"
  rm -f "$REPO/docs/work/board.json"
  : > "$LOG"
  board "$REPO" "$OUT/dry.out" "$OUT/dry.err" "${SYNC_ENV[@]}" -- sync --dry-run
  check_rc 0 "dry-run exits 0" "$?"
  [ ! -e "$REPO/docs/work/board.json" ] && ok "dry-run does not create board.json" \
    || bad "dry-run created board.json"
  [ "$(requests "$LOG")" = 0 ] && ok "dry-run makes zero requests" || bad "dry-run made requests"
  file_has "$OUT/dry.out" "A1: create" "dry-run plans a create from local files"
  cp "$TMP/board.bak" "$REPO/docs/work/board.json"
  sed -i 's/^status: done$/status: ready/' "$REPO/docs/work/tasks/A1-ready.md"
  before=$(sha256sum "$REPO/docs/work/board.json" | awk '{print $1}')
  board "$REPO" "$OUT/dry2.out" "$OUT/dry2.err" "${SYNC_ENV[@]}" -- sync --dry-run
  after=$(sha256sum "$REPO/docs/work/board.json" | awk '{print $1}')
  [ "$before" = "$after" ] && ok "dry-run does not modify an existing board.json" \
    || bad "dry-run modified board.json"
  file_has "$OUT/dry2.out" "A1: update" "dry-run plans an update when the status changed"
  sed -i 's/^status: ready$/status: done/' "$REPO/docs/work/tasks/A1-ready.md"

  # ---- 8. status --json reads the whole forge board in one list call --------------------------------------------
  : > "$LOG"
  board "$REPO" "$OUT/status.json" "$OUT/status.err" "${SYNC_ENV[@]}" -- status --json
  check_rc 0 "forge status --json exits 0" "$?"
  python3 -I - "$OUT/status.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(rows, list) and len(rows) == 2, rows
by_id = {row["id"]: row for row in rows}
for task_id in ("A1", "A2"):
    assert {"id", "status", "issue"} <= set(by_id[task_id]), by_id[task_id]
assert by_id["A1"]["status"] == "done" and by_id["A1"]["issue"] == 1, by_id["A1"]
assert by_id["A2"]["status"] == "draft" and by_id["A2"]["issue"] == 2, by_id["A2"]
assert by_id["A1"]["wave"] == "1", by_id["A1"]
PY
  [ "$?" = 0 ] && ok "status --json is a JSON array with id/status/issue" \
    || bad "status --json has the wrong shape"

  # ---- 7. The good token appears in no output, board.json, state or request log ---------------------------------
  if grep -rqF -- "$TOKEN" "$OUT" "$REPO" "$STATE" "$LOG" 2>/dev/null; then
    bad "the forge token leaked into output, board.json, state or the log"
  else
    ok "the forge token is never printed or stored"
  fi

  # ---- 9. GitHub: label names, a milestone number, and pull requests dropped from status ------------------------
  fake_stop
  local GH_REPO="$TMP/repo-gh"
  mkdir -p "$GH_REPO/docs/work/tasks" "$GH_REPO/src"
  git init -q -b main "$GH_REPO"
  git -C "$GH_REPO" config user.email t@t
  git -C "$GH_REPO" config user.name t
  cp "$REPO/docs/work/tasks/A2-draft.md" "$GH_REPO/docs/work/tasks/A2-draft.md"
  sed 's/^status: done$/status: ready/' "$REPO/docs/work/tasks/A1-ready.md" \
    > "$GH_REPO/docs/work/tasks/A1-ready.md"
  git -C "$GH_REPO" add -A
  git -C "$GH_REPO" commit -qm init
  local GH_STATE="$TMP/github-state.json"
  local GH_LOG="$TMP/github-log.jsonl"
  : > "$GH_LOG"
  fake_start github "$GH_STATE" "$GH_LOG" "$TOKEN"
  git -C "$GH_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local GH_ENV=("ORCHESTRA_BOARD=github" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD")
  board "$GH_REPO" "$OUT/gh-sync.out" "$OUT/gh-sync.err" "${GH_ENV[@]}" -- sync
  check_rc 0 "github sync exits 0" "$?"
  python3 -I - "$GH_STATE" "$GH_LOG" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert [m["title"] for m in state["milestones"]] == ["wave-1"], state["milestones"]
assert len(state["issues"]) == 2, state["issues"]
a1 = next(i for i in state["issues"] if i["title"].startswith("A1:"))
assert set(a1["labels"]) == {"orchestra", "status:ready", "delegation:worker"}, a1
assert a1["milestone"] == "wave-1", a1
entries = [json.loads(line) for line in open(sys.argv[2], encoding="utf-8") if line.strip()]
assert all(entry["auth_ok"] for entry in entries), entries
create = next(e for e in entries if e["method"] == "POST" and e["path"].endswith("/issues"))
labels = create["body"]["labels"]
assert isinstance(labels, list) and all(isinstance(name, str) for name in labels), labels
assert "orchestra" in labels and "status:ready" in labels, labels
assert create["body"]["milestone"] == 1, create["body"]
PY
  [ "$?" = 0 ] && ok "github sync uses label names and a milestone number" \
    || bad "the github issue payload is wrong"
  board "$GH_REPO" "$OUT/gh-status.json" "$OUT/gh-status.err" "${GH_ENV[@]}" -- status --json
  check_rc 0 "github status --json exits 0" "$?"
  python3 -I - "$OUT/gh-status.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1], encoding="utf-8"))
ids = {row["id"] for row in rows}
assert ids == {"A1", "A2"}, rows
assert "PR" not in ids, rows
PY
  [ "$?" = 0 ] && ok "github status drops items carrying a pull_request key" \
    || bad "github status kept a pull request item"

  # ---- 10. A rejected token names ORCHESTRA_FORGE_TOKEN_CMD (not the reachability branch) ---------------------
  : > "$GH_LOG"
  board "$GH_REPO" "$OUT/badtoken.out" "$OUT/badtoken.err" \
    "ORCHESTRA_BOARD=github" "ORCHESTRA_FORGE_URL=$FORGE_URL" \
    "ORCHESTRA_FORGE_TOKEN_CMD=$BAD_TOKEN_CMD" -- sync
  check_rc 2 "sync with a rejected token exits 2" "$?"
  file_has "$OUT/badtoken.err" "ORCHESTRA_FORGE_TOKEN_CMD" "the token error names ORCHESTRA_FORGE_TOKEN_CMD"
  file_lacks "$OUT/badtoken.err" "not reachable" "a rejected token is not the reachability branch"
  file_lacks "$OUT/badtoken.err" "$BAD_TOKEN" "the bad token is never printed"
  [ "$(writes "$GH_LOG")" = 0 ] && ok "a rejected probe makes zero writes" \
    || bad "a rejected probe made writes"

  if grep -rqF -- "$BAD_TOKEN" "$OUT" "$GH_REPO" "$GH_STATE" "$GH_LOG" 2>/dev/null; then
    bad "the bad token leaked into output, board.json, state or the log"
  else
    ok "the bad token is never printed or stored"
  fi

  # ---- 11. A context artifact is published and linked from the issue body --------------------------------------
  fake_stop
  local ART_REPO="$TMP/repo-art"
  mkdir -p "$ART_REPO/docs/work/tasks" "$ART_REPO/docs/plan/wireframes" "$ART_REPO/src"
  git init -q -b main "$ART_REPO"
  git -C "$ART_REPO" config user.email t@t
  git -C "$ART_REPO" config user.name t
  printf '<!doctype html><html><body><h1>Context wireframe one</h1></body></html>\n' \
    > "$ART_REPO/docs/plan/wireframes/ctx.html"
  cat > "$ART_REPO/docs/work/tasks/A1-context.md" <<'TASK'
---
id: A1
title: Linked context task
status: ready
depends: none
delegation: worker
artifact: visual
wave: 1
---
## Goal

A distinctive-spec-goal-marker shown only in the spec.
See the wireframe `docs/plan/wireframes/ctx.html`.
## Owns
- `src/thing.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$ART_REPO" add -A
  git -C "$ART_REPO" commit -qm init
  local ART_STATE="$TMP/art-forge-state.json"
  local ART_FORGE_LOG="$TMP/art-forge-log.jsonl"
  : > "$ART_FORGE_LOG"
  fake_start forgejo "$ART_STATE" "$ART_FORGE_LOG" "$TOKEN"
  git -C "$ART_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local ART_REQUESTS="$TMP/art-requests.jsonl"
  : > "$ART_REQUESTS"
  fake_art_start "$ART_REQUESTS"
  local ART_REVIEW_URL="http://127.0.0.1:$ART_PORT/review?x=1"
  local ART_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD")
  local ART_LOCAL="$ORCHESTRA_ARTIFACTS_DIR/owner_repo/context/A1/index.html"
  board "$ART_REPO" "$OUT/art11.out" "$OUT/art11.err" "${ART_ENV[@]}" -- sync
  check_rc 0 "context artifact sync exits 0" "$?"
  python3 -I - "$ART_REQUESTS" "$ART_STATE" "$ART_REPO/docs/work/board.json" "$ART_REVIEW_URL" <<'PY'
import json, sys
requests, state_path, board_path, want_url = sys.argv[1:]
entries = [json.loads(line) for line in open(requests, encoding="utf-8") if line.strip()]
assert [(e["method"], e["path"]) for e in entries] == [
    ("POST", "/api/v1/uploads"),
    ("PUT", "/api/v1/uploads/fake-plan/index.html"),
    ("POST", "/api/v1/uploads/fake-plan/commit"),
], entries
assert all(e["auth_ok"] for e in entries), entries
assert all(e["ua"] == "orchestra-artifact" for e in entries), entries
target = entries[2]["body"]["target"]
assert target["kind"] == "new_artifact", target
assert target["accessSetting"] == "account_required", target
assert target["name"] == "A1 context", target
assert target["tags"] == ["orchestra", "context"], target
assert entries[2]["idem"] is True, entries[2]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
assert f"Context: {want_url}" in state["issues"][0]["body"], state["issues"][0]["body"]
board = json.load(open(board_path, encoding="utf-8"))
a1 = board["tasks"]["A1"]
assert a1["artifact_url"] == want_url, a1
assert a1["artifact_id"] == "fake-artifact", a1
assert a1["artifact_version"] == "fake-version-1", a1
assert len(a1["context_hash"]) == 64, a1
PY
  [ "$?" = 0 ] && ok "the first sync publishes a new_artifact and links it in the issue" \
    || bad "the published context artifact or its issue link is wrong"
  exists "$ART_LOCAL" "the context artifact local copy exists"
  file_has "$ART_LOCAL" "Linked context task" "the local copy renders the task title"
  file_has "$ART_LOCAL" '<h2>Wireframes</h2>' "the local copy shows the Wireframes section"
  file_has "$ART_LOCAL" 'Context wireframe one' "the local copy embeds the wireframe"
  file_lacks "$ART_LOCAL" "distinctive-spec-goal-marker" "the local copy does not duplicate the spec text"
  file_lacks "$ART_LOCAL" "Context bundle" "the local copy has no context bundle section"
  art_token_absent context11 "$ART_REPO" "$ART_STATE" "$ART_FORGE_LOG" "$ART_REQUESTS"

  # ---- 12. An unchanged re-sync uploads no artifact and writes no issue -----------------------------------------
  : > "$ART_REQUESTS"
  : > "$ART_FORGE_LOG"
  local BEFORE12; BEFORE12=$(sha256sum "$ART_REPO/docs/work/board.json" | awk '{print $1}')
  board "$ART_REPO" "$OUT/art12.out" "$OUT/art12.err" "${ART_ENV[@]}" -- sync
  check_rc 0 "unchanged context re-sync exits 0" "$?"
  [ "$(requests "$ART_REQUESTS")" = 0 ] && ok "unchanged re-sync makes zero artifact requests" \
    || bad "unchanged re-sync made $(requests "$ART_REQUESTS") artifact requests"
  [ "$(writes "$ART_FORGE_LOG")" = 0 ] && ok "unchanged re-sync makes zero issue writes" \
    || bad "unchanged re-sync made $(writes "$ART_FORGE_LOG") issue writes"
  file_has "$OUT/art12.out" "A1: issue #1 unchanged (ready)" "unchanged re-sync says unchanged"
  local AFTER12; AFTER12=$(sha256sum "$ART_REPO/docs/work/board.json" | awk '{print $1}')
  [ "$BEFORE12" = "$AFTER12" ] && ok "unchanged re-sync does not rewrite board.json" \
    || bad "unchanged re-sync rewrote board.json"
  art_token_absent context12 "$ART_REPO" "$ART_STATE" "$ART_FORGE_LOG" "$ART_REQUESTS"

  # ---- 13. Only a wireframe change republishes: a spec-text edit does not, a wireframe edit makes a new_version --
  printf '\nAn added spec-only line must not republish the artifact.\n' >> "$ART_REPO/docs/work/tasks/A1-context.md"
  : > "$ART_REQUESTS"
  : > "$ART_FORGE_LOG"
  board "$ART_REPO" "$OUT/art13spec.out" "$OUT/art13spec.err" "${ART_ENV[@]}" -- sync
  check_rc 0 "a spec-only change sync exits 0" "$?"
  [ "$(requests "$ART_REQUESTS")" = 0 ] && ok "a spec-text-only change republishes no artifact" \
    || bad "a spec-text-only change made $(requests "$ART_REQUESTS") artifact requests"
  file_has "$OUT/art13spec.out" "A1: issue #1 unchanged (ready)" "a spec-text-only change leaves the issue unchanged"
  python3 -I - "$ART_REPO/docs/work/board.json" "$ART_LOCAL" <<'PY'
import json, sys
board = json.load(open(sys.argv[1], encoding="utf-8"))
a1 = board["tasks"]["A1"]
assert a1["artifact_version"] == "fake-version-1", a1
local = open(sys.argv[2], encoding="utf-8").read()
assert "An added spec-only line must not republish the artifact." not in local, local
assert "distinctive-spec-goal-marker" not in local, local
PY
  [ "$?" = 0 ] && ok "a spec-text-only change keeps the published version and leaves the artifact visual-only" \
    || bad "a spec-text-only change published a new version or leaked spec text"
  printf '<!doctype html><html><body><h1>Context wireframe two</h1></body></html>\n' \
    > "$ART_REPO/docs/plan/wireframes/ctx.html"
  : > "$ART_REQUESTS"
  : > "$ART_FORGE_LOG"
  board "$ART_REPO" "$OUT/art13.out" "$OUT/art13.err" "${ART_ENV[@]}" -- sync
  check_rc 0 "a changed wireframe sync exits 0" "$?"
  python3 -I - "$ART_REQUESTS" "$ART_FORGE_LOG" "$ART_REPO/docs/work/board.json" "$ART_REVIEW_URL" <<'PY'
import json, sys
requests, forge_log, board_path, want_url = sys.argv[1:]
entries = [json.loads(line) for line in open(requests, encoding="utf-8") if line.strip()]
assert len(entries) == 3, entries
target = entries[2]["body"]["target"]
assert target["kind"] == "new_version", target
assert target["artifactId"] == "fake-artifact", target
assert target["expectedCurrentVersionId"] == "fake-version-1", target
writes = [json.loads(line) for line in open(forge_log, encoding="utf-8") if line.strip()]
assert any(e["method"] == "PATCH" and e["path"].endswith("/issues/1") for e in writes), writes
assert not any(e["method"] == "POST" and e["path"].endswith("/issues") for e in writes), writes
board = json.load(open(board_path, encoding="utf-8"))
a1 = board["tasks"]["A1"]
assert a1["artifact_version"] == "fake-version-2", a1
assert a1["artifact_url"] == want_url, a1
PY
  [ "$?" = 0 ] && ok "a changed wireframe publishes a new_version and PATCHes the issue" \
    || bad "the changed-wireframe new_version or issue PATCH is wrong"
  file_has "$ART_LOCAL" 'Context wireframe two' "the local copy is refreshed in place"
  file_lacks "$ART_LOCAL" 'Context wireframe one' "the old wireframe is gone from the local copy"
  art_token_absent context13 "$ART_REPO" "$ART_STATE" "$ART_FORGE_LOG" "$ART_REQUESTS"

  # ---- 14. A publish failure warns, still creates the issue, and names the local fallback copy -------------------
  fake_stop
  local FAIL_REPO="$TMP/repo-art-fail"
  mkdir -p "$FAIL_REPO/docs/work/tasks" "$FAIL_REPO/src"
  git init -q -b main "$FAIL_REPO"
  git -C "$FAIL_REPO" config user.email t@t
  git -C "$FAIL_REPO" config user.name t
  cat > "$FAIL_REPO/docs/work/tasks/F1-fail.md" <<'TASK'
---
id: F1
title: Unpublished context task
status: ready
depends: none
delegation: worker
artifact: visual
---
## Goal

The issue is still mirrored when the artifact server is down.
## Owns
- `src/fail.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$FAIL_REPO" add -A
  git -C "$FAIL_REPO" commit -qm init
  local FAIL_STATE="$TMP/art-fail-forge-state.json"
  local FAIL_FORGE_LOG="$TMP/art-fail-forge-log.jsonl"
  : > "$FAIL_FORGE_LOG"
  fake_start forgejo "$FAIL_STATE" "$FAIL_FORGE_LOG" "$TOKEN"
  git -C "$FAIL_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local FAIL_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:1" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD")
  local FAIL_LOCAL="$ORCHESTRA_ARTIFACTS_DIR/owner_repo/context/F1/index.html"
  board "$FAIL_REPO" "$OUT/art14.out" "$OUT/art14.err" "${FAIL_ENV[@]}" -- sync
  check_rc 0 "a failed artifact publish still exits 0" "$?"
  file_has "$OUT/art14.err" "context artifact publish failed" "a failed publish warns"
  python3 -I - "$FAIL_STATE" "$FAIL_REPO/docs/work/board.json" "$FAIL_LOCAL" <<'PY'
import json, sys
state_path, board_path, local_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
body = state["issues"][0]["body"]
assert "Context: (not published; local copy: " in body, body
assert local_path in body, body
board = json.load(open(board_path, encoding="utf-8"))
f1 = board["tasks"]["F1"]
assert f1["artifact_url"] == "", f1
assert len(f1["context_hash"]) == 64, f1
PY
  [ "$?" = 0 ] && ok "a publish failure still creates the issue and points at the local copy" \
    || bad "the publish-failure fallback is wrong"
  exists "$FAIL_LOCAL" "the failed publish keeps the local context copy"
  file_has "$FAIL_LOCAL" "(no visual content referenced)" "a visual task without wireframes shows the muted note"
  art_token_absent context14 "$FAIL_REPO" "$FAIL_STATE" "$FAIL_FORGE_LOG"

  # ---- 15. --no-artifact makes zero artifact requests and says (not published) ---------------------------------
  fake_stop
  local NO_REPO="$TMP/repo-art-none"
  mkdir -p "$NO_REPO/docs/work/tasks" "$NO_REPO/src"
  git init -q -b main "$NO_REPO"
  git -C "$NO_REPO" config user.email t@t
  git -C "$NO_REPO" config user.name t
  cat > "$NO_REPO/docs/work/tasks/N1-none.md" <<'TASK'
---
id: N1
title: No artifact task
status: ready
depends: none
delegation: worker
artifact: visual
---
## Goal

No artifact work at all.
## Owns
- `src/none.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$NO_REPO" add -A
  git -C "$NO_REPO" commit -qm init
  local NO_STATE="$TMP/art-none-forge-state.json"
  local NO_FORGE_LOG="$TMP/art-none-forge-log.jsonl"
  : > "$NO_FORGE_LOG"
  fake_start forgejo "$NO_STATE" "$NO_FORGE_LOG" "$TOKEN"
  git -C "$NO_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  : > "$ART_REQUESTS"
  local NO_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD")
  local NO_LOCAL="$ORCHESTRA_ARTIFACTS_DIR/owner_repo/context/N1/index.html"
  board "$NO_REPO" "$OUT/art15.out" "$OUT/art15.err" "${NO_ENV[@]}" -- sync --no-artifact
  check_rc 0 "--no-artifact sync exits 0" "$?"
  [ "$(requests "$ART_REQUESTS")" = 0 ] && ok "--no-artifact makes zero artifact requests" \
    || bad "--no-artifact made $(requests "$ART_REQUESTS") artifact requests"
  python3 -I - "$NO_STATE" "$NO_REPO/docs/work/board.json" <<'PY'
import json, sys
state_path, board_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
assert "Context: (not published)" in state["issues"][0]["body"], state["issues"][0]["body"]
board = json.load(open(board_path, encoding="utf-8"))
assert board["tasks"]["N1"]["artifact_url"] == "", board["tasks"]["N1"]
PY
  [ "$?" = 0 ] && ok "--no-artifact keeps the plain (not published) body" \
    || bad "--no-artifact changed the issue body"
  [ ! -e "$NO_LOCAL" ] && ok "--no-artifact writes no local context copy" \
    || bad "--no-artifact wrote $NO_LOCAL"
  art_token_absent context15 "$NO_REPO" "$NO_STATE" "$NO_FORGE_LOG" "$ART_REQUESTS"

  # ---- 16. A text-only task publishes no artifact and says (not published) ------------------------------------
  fake_stop
  fake_art_stop
  local T16_REPO="$TMP/repo-text-only"
  local T16_ARTIFACTS="$TMP/artifacts-text-only"
  mkdir -p "$T16_REPO/docs/work/tasks" "$T16_REPO/src"
  git init -q -b main "$T16_REPO"
  git -C "$T16_REPO" config user.email t@t
  git -C "$T16_REPO" config user.name t
  cat > "$T16_REPO/docs/work/tasks/T16-text.md" <<'TASK'
---
id: T16
title: Text only task
status: ready
depends: none
delegation: worker
---
## Goal

A backend change with no visual aid.
## Owns
- `src/text.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$T16_REPO" add -A
  git -C "$T16_REPO" commit -qm init
  local T16_STATE="$TMP/text-forge-state.json"
  local T16_FORGE_LOG="$TMP/text-forge-log.jsonl"
  : > "$T16_FORGE_LOG"
  fake_start forgejo "$T16_STATE" "$T16_FORGE_LOG" "$TOKEN"
  git -C "$T16_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local T16_REQUESTS="$TMP/text-requests.jsonl"
  : > "$T16_REQUESTS"
  fake_art_start "$T16_REQUESTS"
  local T16_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD"
    "ORCHESTRA_ARTIFACTS_DIR=$T16_ARTIFACTS")
  local T16_LOCAL="$T16_ARTIFACTS/owner_repo/context/T16/index.html"
  board "$T16_REPO" "$OUT/art16dry.out" "$OUT/art16dry.err" "${T16_ENV[@]}" -- sync --dry-run
  file_has "$OUT/art16dry.out" "T16: create" "dry-run plans a text-only task without +artifact"
  file_lacks "$OUT/art16dry.out" "T16: create +artifact" "dry-run marks no artifact for a text-only task"
  board "$T16_REPO" "$OUT/art16.out" "$OUT/art16.err" "${T16_ENV[@]}" -- sync
  check_rc 0 "text-only sync exits 0" "$?"
  [ "$(requests "$T16_REQUESTS")" = 0 ] && ok "a text-only task makes zero artifact requests" \
    || bad "a text-only task made $(requests "$T16_REQUESTS") artifact requests"
  [ ! -e "$T16_LOCAL" ] && ok "a text-only task writes no local context copy" \
    || bad "a text-only task wrote $T16_LOCAL"
  python3 -I - "$T16_STATE" "$T16_REPO/docs/work/board.json" <<'PY'
import json, sys
state_path, board_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
assert "Context: (not published)" in state["issues"][0]["body"], state["issues"][0]["body"]
entry = json.load(open(board_path, encoding="utf-8"))["tasks"]["T16"]
for key in ("artifact_url", "artifact_id", "artifact_version", "context_hash"):
    assert entry[key] == "", (key, entry)
PY
  [ "$?" = 0 ] && ok "a text-only task has empty artifact fields and a (not published) body" \
    || bad "the text-only board entry or issue body is wrong"
  art_token_absent context16 "$T16_REPO" "$T16_STATE" "$T16_FORGE_LOG" "$T16_REQUESTS"

  # ---- 17. A referenced existing wireframe publishes an artifact that embeds it ---------------------------------
  fake_stop
  fake_art_stop
  local T17_REPO="$TMP/repo-wireframe"
  local T17_ARTIFACTS="$TMP/artifacts-wireframe"
  mkdir -p "$T17_REPO/docs/work/tasks" "$T17_REPO/docs/plan/wireframes" "$T17_REPO/src"
  git init -q -b main "$T17_REPO"
  git -C "$T17_REPO" config user.email t@t
  git -C "$T17_REPO" config user.name t
  printf '<!doctype html><html><body><h1>Wireframe W</h1></body></html>\n' \
    > "$T17_REPO/docs/plan/wireframes/w.html"
  cat > "$T17_REPO/docs/work/tasks/T17-visual.md" <<'TASK'
---
id: T17
title: Wireframe task
status: ready
depends: none
delegation: worker
---
## Goal

Implement the screen shown in `docs/plan/wireframes/w.html`.
## Owns
- `src/visual.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$T17_REPO" add -A
  git -C "$T17_REPO" commit -qm init
  local T17_STATE="$TMP/wireframe-forge-state.json"
  local T17_FORGE_LOG="$TMP/wireframe-forge-log.jsonl"
  : > "$T17_FORGE_LOG"
  fake_start forgejo "$T17_STATE" "$T17_FORGE_LOG" "$TOKEN"
  git -C "$T17_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local T17_REQUESTS="$TMP/wireframe-requests.jsonl"
  : > "$T17_REQUESTS"
  fake_art_start "$T17_REQUESTS"
  local T17_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD"
    "ORCHESTRA_ARTIFACTS_DIR=$T17_ARTIFACTS")
  local T17_LOCAL="$T17_ARTIFACTS/owner_repo/context/T17/index.html"
  board "$T17_REPO" "$OUT/art17dry.out" "$OUT/art17dry.err" "${T17_ENV[@]}" -- sync --dry-run
  file_has "$OUT/art17dry.out" "T17: create +artifact" "dry-run marks a referenced-wireframe task as +artifact"
  [ "$(requests "$T17_REQUESTS")" = 0 ] && ok "dry-run makes zero artifact requests" \
    || bad "dry-run made $(requests "$T17_REQUESTS") artifact requests"
  board "$T17_REPO" "$OUT/art17.out" "$OUT/art17.err" "${T17_ENV[@]}" -- sync
  check_rc 0 "a referenced wireframe sync exits 0" "$?"
  [ "$(requests "$T17_REQUESTS")" = 3 ] && ok "a referenced wireframe publishes an artifact" \
    || bad "a referenced wireframe made $(requests "$T17_REQUESTS") artifact requests, want 3"
  exists "$T17_LOCAL" "the wireframe context artifact local copy exists"
  file_has "$T17_LOCAL" '<h2>Wireframes</h2>' "the local copy has a Wireframes section"
  file_has "$T17_LOCAL" '<iframe sandbox="" srcdoc="&lt;!doctype html&gt;' \
    "the local copy embeds the wireframe escaped in a sandboxed iframe"
  file_has "$T17_LOCAL" 'Wireframe W' "the local copy carries the wireframe content"
  file_lacks "$T17_LOCAL" 'Implement the screen shown in' "the local copy does not duplicate the spec goal"
  python3 -I - "$T17_STATE" "$T17_REPO/docs/work/board.json" <<'PY'
import json, sys
state_path, board_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
body = state["issues"][0]["body"]
assert "Context: (not published)" not in body, body
assert "Context: http://" in body, body
entry = json.load(open(board_path, encoding="utf-8"))["tasks"]["T17"]
assert entry["artifact_url"].startswith("http://"), entry
assert len(entry["context_hash"]) == 64, entry
PY
  [ "$?" = 0 ] && ok "an auto-opted-in wireframe task links a published artifact" \
    || bad "the wireframe task artifact link or board entry is wrong"
  art_token_absent context17 "$T17_REPO" "$T17_STATE" "$T17_FORGE_LOG" "$T17_REQUESTS"

  # ---- 18. artifact: none opts out even when the spec references a wireframe ------------------------------------
  fake_stop
  fake_art_stop
  local T18_REPO="$TMP/repo-artifact-none"
  local T18_ARTIFACTS="$TMP/artifacts-artifact-none"
  mkdir -p "$T18_REPO/docs/work/tasks" "$T18_REPO/docs/plan/wireframes" "$T18_REPO/src"
  git init -q -b main "$T18_REPO"
  git -C "$T18_REPO" config user.email t@t
  git -C "$T18_REPO" config user.name t
  printf '<!doctype html><html><body><h1>Wireframe W</h1></body></html>\n' \
    > "$T18_REPO/docs/plan/wireframes/w.html"
  cat > "$T18_REPO/docs/work/tasks/T18-none.md" <<'TASK'
---
id: T18
title: Opted-out task
status: ready
depends: none
delegation: worker
artifact: none
---
## Goal

Implement the screen shown in `docs/plan/wireframes/w.html` without an artifact.
## Owns
- `src/none.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$T18_REPO" add -A
  git -C "$T18_REPO" commit -qm init
  local T18_STATE="$TMP/artifact-none-forge-state.json"
  local T18_FORGE_LOG="$TMP/artifact-none-forge-log.jsonl"
  : > "$T18_FORGE_LOG"
  fake_start forgejo "$T18_STATE" "$T18_FORGE_LOG" "$TOKEN"
  git -C "$T18_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local T18_REQUESTS="$TMP/artifact-none-requests.jsonl"
  : > "$T18_REQUESTS"
  fake_art_start "$T18_REQUESTS"
  local T18_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD"
    "ORCHESTRA_ARTIFACTS_DIR=$T18_ARTIFACTS")
  local T18_LOCAL="$T18_ARTIFACTS/owner_repo/context/T18/index.html"
  board "$T18_REPO" "$OUT/art18.out" "$OUT/art18.err" "${T18_ENV[@]}" -- sync
  check_rc 0 "artifact: none sync exits 0" "$?"
  [ "$(requests "$T18_REQUESTS")" = 0 ] && ok "artifact: none makes zero artifact requests" \
    || bad "artifact: none made $(requests "$T18_REQUESTS") artifact requests"
  [ ! -e "$T18_LOCAL" ] && ok "artifact: none writes no local context copy" \
    || bad "artifact: none wrote $T18_LOCAL"
  python3 -I - "$T18_STATE" "$T18_REPO/docs/work/board.json" <<'PY'
import json, sys
state_path, board_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
assert len(state["issues"]) == 1, state["issues"]
assert "Context: (not published)" in state["issues"][0]["body"], state["issues"][0]["body"]
entry = json.load(open(board_path, encoding="utf-8"))["tasks"]["T18"]
assert entry["artifact_url"] == "", entry
PY
  [ "$?" = 0 ] && ok "artifact: none beats a referenced wireframe and stays unpublished" \
    || bad "artifact: none did not override the wireframe opt-in"
  art_token_absent context18 "$T18_REPO" "$T18_STATE" "$T18_FORGE_LOG" "$T18_REQUESTS"

  # ---- 19. --no-artifact beats artifact: visual ----------------------------------------------------------------
  fake_stop
  fake_art_stop
  local T19_REPO="$TMP/repo-no-artifact-flag"
  local T19_ARTIFACTS="$TMP/artifacts-no-artifact-flag"
  mkdir -p "$T19_REPO/docs/work/tasks" "$T19_REPO/src"
  git init -q -b main "$T19_REPO"
  git -C "$T19_REPO" config user.email t@t
  git -C "$T19_REPO" config user.name t
  cat > "$T19_REPO/docs/work/tasks/T19-visual.md" <<'TASK'
---
id: T19
title: Forced-off visual task
status: ready
depends: none
delegation: worker
artifact: visual
---
## Goal

A visual task whose artifact is forced off.
## Owns
- `src/forced.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$T19_REPO" add -A
  git -C "$T19_REPO" commit -qm init
  local T19_STATE="$TMP/no-artifact-forge-state.json"
  local T19_FORGE_LOG="$TMP/no-artifact-forge-log.jsonl"
  : > "$T19_FORGE_LOG"
  fake_start forgejo "$T19_STATE" "$T19_FORGE_LOG" "$TOKEN"
  git -C "$T19_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local T19_REQUESTS="$TMP/no-artifact-requests.jsonl"
  : > "$T19_REQUESTS"
  fake_art_start "$T19_REQUESTS"
  local T19_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD"
    "ORCHESTRA_ARTIFACTS_DIR=$T19_ARTIFACTS")
  local T19_LOCAL="$T19_ARTIFACTS/owner_repo/context/T19/index.html"
  board "$T19_REPO" "$OUT/art19.out" "$OUT/art19.err" "${T19_ENV[@]}" -- sync --no-artifact
  check_rc 0 "--no-artifact on a visual task exits 0" "$?"
  [ "$(requests "$T19_REQUESTS")" = 0 ] && ok "--no-artifact beats artifact: visual with zero requests" \
    || bad "--no-artifact on a visual task made $(requests "$T19_REQUESTS") artifact requests"
  [ ! -e "$T19_LOCAL" ] && ok "--no-artifact on a visual task writes no local copy" \
    || bad "--no-artifact on a visual task wrote $T19_LOCAL"
  file_has "$T19_STATE" "Context: (not published)" "--no-artifact on a visual task says (not published)"
  art_token_absent context19 "$T19_REPO" "$T19_STATE" "$T19_FORGE_LOG" "$T19_REQUESTS"

  # ---- 20. A task that becomes text-only loses its stale artifact fields ----------------------------------------
  fake_stop
  fake_art_stop
  local T20_REPO="$TMP/repo-stale-artifact"
  local T20_ARTIFACTS="$TMP/artifacts-stale-artifact"
  mkdir -p "$T20_REPO/docs/work/tasks" "$T20_REPO/src"
  git init -q -b main "$T20_REPO"
  git -C "$T20_REPO" config user.email t@t
  git -C "$T20_REPO" config user.name t
  cat > "$T20_REPO/docs/work/tasks/T20-stale.md" <<'TASK'
---
id: T20
title: Stale artifact task
status: ready
depends: none
delegation: worker
artifact: visual
---
## Goal

A task that starts visual.
## Owns
- `src/stale.py` (new)
## Acceptance
- proof: `true`
## Out of scope
Nothing.
TASK
  git -C "$T20_REPO" add -A
  git -C "$T20_REPO" commit -qm init
  local T20_STATE="$TMP/stale-forge-state.json"
  local T20_FORGE_LOG="$TMP/stale-forge-log.jsonl"
  : > "$T20_FORGE_LOG"
  fake_start forgejo "$T20_STATE" "$T20_FORGE_LOG" "$TOKEN"
  git -C "$T20_REPO" remote add origin "$FORGE_URL/owner/repo.git"
  local T20_REQUESTS="$TMP/stale-requests.jsonl"
  : > "$T20_REQUESTS"
  fake_art_start "$T20_REQUESTS"
  local T20_ENV=("ORCHESTRA_BOARD=forgejo" "ORCHESTRA_FORGE_URL=$FORGE_URL" "ORCHESTRA_FORGE_TOKEN_CMD=$TOKEN_CMD"
    "ORCHESTRA_ARTIFACT_SERVER_ORIGIN=http://127.0.0.1:$ART_PORT" "ORCHESTRA_ARTIFACT_TOKEN_CMD=$ART_TOKEN_CMD"
    "ORCHESTRA_ARTIFACTS_DIR=$T20_ARTIFACTS")
  board "$T20_REPO" "$OUT/art20a.out" "$OUT/art20a.err" "${T20_ENV[@]}" -- sync
  python3 -I - "$T20_REPO/docs/work/board.json" <<'PY'
import json, sys
entry = json.load(open(sys.argv[1], encoding="utf-8"))["tasks"]["T20"]
assert entry["artifact_url"] and entry["artifact_id"] and entry["artifact_version"], entry
assert len(entry["context_hash"]) == 64, entry
PY
  [ "$?" = 0 ] && ok "the fixture task starts with a published artifact" \
    || bad "the fixture task did not publish before the opt-out"
  sed -i 's/^artifact: visual$/artifact: none/' "$T20_REPO/docs/work/tasks/T20-stale.md"
  : > "$T20_REQUESTS"
  : > "$T20_FORGE_LOG"
  board "$T20_REPO" "$OUT/art20b.out" "$OUT/art20b.err" "${T20_ENV[@]}" -- sync
  check_rc 0 "the opted-out re-sync exits 0" "$?"
  [ "$(requests "$T20_REQUESTS")" = 0 ] && ok "the opted-out re-sync makes zero artifact requests" \
    || bad "the opted-out re-sync made $(requests "$T20_REQUESTS") artifact requests"
  python3 -I - "$T20_STATE" "$T20_REPO/docs/work/board.json" <<'PY'
import json, sys
state_path, board_path = sys.argv[1:]
state = json.load(open(state_path, encoding="utf-8"))
body = state["issues"][0]["body"]
assert "Context: (not published)" in body, body
entry = json.load(open(board_path, encoding="utf-8"))["tasks"]["T20"]
for key in ("artifact_url", "artifact_id", "artifact_version", "context_hash"):
    assert entry[key] == "", (key, entry)
PY
  [ "$?" = 0 ] && ok "an opted-out task loses its stale artifact fields and body link" \
    || bad "the opt-out left stale artifact fields or a stale Context link"
  art_token_absent context20 "$T20_REPO" "$T20_STATE" "$T20_FORGE_LOG" "$T20_REQUESTS"

  printf 'board: %d passed, %d failed\n' "$pass" "$fail"
  [ "$fail" = 0 ]
}

main "$@"