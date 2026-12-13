#!/usr/bin/env bash
# status: a live run is reported running, a dead one is reported stale, and the JSON is machine-readable.
# Offline: no model calls. Fixture worktrees are named so `status --json` can be checked structurally.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORKER="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# Never read the developer's own config or an outer orchestra-worker's environment.
export XDG_CONFIG_HOME="$TMP/cfg"; for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
pass=0; fail=0
ok()   { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

# A repository whose sibling worktree base holds the fixture state files.
REPO="$TMP/repo"; mkdir -p "$REPO" "$TMP/repo-worktrees/T01/.orchestra" "$TMP/repo-worktrees/T02/.orchestra"
git -C "$REPO" init -q 2>/dev/null || true
git -C "$REPO" rev-parse --show-toplevel >/dev/null || { echo "fixture is not a git repo"; exit 1; }

# A process that is definitely alive and records SIGTERM with exit 42, and a pid that definitely is not.
# TERM, not INT: a background job inherits SIGINT ignored, which is exactly why `stop` sends TERM.
bash -c 'trap "exit 42" TERM; while :; do sleep 0.2; done' & LIVE=$!
DEAD=999999
python3 -I - "$TMP/repo-worktrees/T01/.orchestra/run.json" "$LIVE" <<'PY'
import json, sys, time
path, pid = sys.argv[1:]
json.dump({"task": "T01", "pid": int(pid), "run": 1, "worktree": path.rsplit("/.orchestra/", 1)[0],
           "model": "deepseek/deepseek-flash", "harness": "pi", "profile": "dev",
           "started": int(time.time()) - 125, "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY
python3 -I - "$TMP/repo-worktrees/T02/.orchestra/run.json" "$DEAD" <<'PY'
import json, sys, time
path, pid = sys.argv[1:]
json.dump({"task": "T02", "pid": int(pid), "run": 1, "worktree": path.rsplit("/.orchestra/", 1)[0],
           "model": "deepseek/deepseek-flash", "harness": "pi", "profile": "dev",
           "started": int(time.time()) - 7260, "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY

# A live run with a progress reader: context pressure is part of "what is it doing now", because a run climbing towards
# overflow is the one that stops writing. Every harness's orchestrator reads `status`.
mkdir -p "$TMP/repo-worktrees/T03/.orchestra/runs"
cat > "$TMP/repo-worktrees/T03/.orchestra/runs/run-1.jsonl" <<'JSONL'
{"type":"session","cwd":"/w"}
{"type":"compaction_start","reason":"threshold"}
{"type":"tool_execution_start","toolName":"edit","args":{"path":"lib/a.sh"}}
{"type":"compaction_start","reason":"overflow"}
JSONL
python3 -I - "$TMP/repo-worktrees/T03/.orchestra/run.json" "$LIVE" "$ROOT" <<'PY'
import json, sys, time
path, pid, root = sys.argv[1:]
wt = path.rsplit("/.orchestra/", 1)[0]
json.dump({"task": "T03", "pid": int(pid), "run": 1, "worktree": wt,
           "model": "deepseek/deepseek-flash", "harness": "pi", "profile": "dev",
           "progress": root + "/lib/harness/pi_progress.py", "events": wt + "/.orchestra/runs/run-1.jsonl",
           "started": int(time.time()) - 30, "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY

out=$(cd "$REPO" && "$WORKER" status 2>/dev/null)
grep -q "T01 .*running" <<<"$out" && ok "live pid reported running" || bad "live pid not reported running: $out"
grep -q "T02 .*stale"   <<<"$out" && ok "dead pid reported stale"   || bad "dead pid not reported stale: $out"
grep -qE "2m0[56]s"     <<<"$out" && ok "elapsed formatted from started" || bad "elapsed missing: $out"
grep -q "T02" <<<"$(cd "$REPO" && "$WORKER" status 2>&1 >/dev/null)" && ok "stale run explained on stderr" || bad "no stale hint"

grep -q "T03 .*2 compactions" <<<"$out" && ok "status shows live context pressure" || bad "no compaction count: $out"

grep -q "MODEL" <<<"$out" && ok "status has a model column" || bad "no model column: $out"
grep -q "T01 .*deepseek-flash" <<<"$out" && ok "the model that answered is shown" || bad "model missing from row: $out"

# edit with no editor and no terminal prints the paths instead of failing: usable in a script.
edit_out=$(cd "$REPO" && env -u EDITOR -u VISUAL -u ORCHESTRA_EDITOR "$WORKER" edit T01 2>/dev/null)
grep -q "repo-worktrees/T01" <<<"$edit_out" && ok "edit prints the worktree when there is no editor" || bad "edit printed: $edit_out"

js=$(cd "$REPO" && "$WORKER" status --json 2>/dev/null)
python3 -I - "$js" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["running"] == 2, d["running"]   # T01 and T03 share the live pid; T02 is gone
by = {r["task"]: r for r in d["runs"]}
assert by["T01"]["state"] == "running", by["T01"]
assert by["T03"]["compactions"] == 2, by["T03"]
assert by["T03"]["tool_calls"] == 1 and by["T03"]["files_touched"] == ["lib/a.sh"], by["T03"]
assert by["T01"]["compactions"] is None, by["T01"]   # no reader: unknown, never a fabricated zero
assert by["T02"]["state"] == "stale", by["T02"]
assert by["T01"]["elapsed_seconds"] >= 120, by["T01"]
assert by["T01"]["model"] and by["T01"]["worktree"], by["T01"]
print("ok   --json shape")
PY
[ $? = 0 ] && pass=$((pass+1)) || bad "--json shape"

# No state files at all: a positive-looking empty answer, not an error.
mkdir -p "$TMP/empty" && git -C "$TMP/empty" init -q 2>/dev/null && out=$(cd "$TMP/empty" && "$WORKER" status 2>&1)
grep -q "no runs" <<<"$out" && ok "no runs reported when nothing is running" || bad "expected 'no runs', got: $out"
js=$(cd "$TMP/empty" && "$WORKER" status --json 2>/dev/null)
python3 -I - "$js" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["running"] == 0 and d["runs"] == [], d
print("ok   --json empty")
PY
[ $? = 0 ] && pass=$((pass+1)) || bad "--json empty"

# --prune removes the stale file and leaves the live one alone.
(cd "$REPO" && "$WORKER" status --prune >/dev/null 2>&1)
[ -f "$TMP/repo-worktrees/T01/.orchestra/run.json" ] && ok "--prune keeps a live run" || bad "--prune removed a live run"
[ -f "$TMP/repo-worktrees/T02/.orchestra/run.json" ] && bad "--prune left a stale file" || ok "--prune removes a stale file"
out=$(cd "$REPO" && "$WORKER" status 2>/dev/null)
grep -q "T02" <<<"$out" && bad "pruned run still listed" || ok "pruned run no longer listed"

# stop: TERM the live run. The fixture traps TERM and exits 42, so the signal is observable.
out=$(cd "$REPO" && "$WORKER" stop T01 2>&1)
grep -q "TERM -> T01" <<<"$out" && ok "stop signals the running task" || bad "stop said: $out"
# A killed child is a zombie until reaped, and kill -0 still succeeds on a zombie: wait for the trap's exit code.
for _ in $(seq 1 30); do kill -0 "$LIVE" 2>/dev/null || break; sleep 0.1; done
wait "$LIVE" 2>/dev/null; stop_rc=$?
[ "$stop_rc" = 42 ] && ok "the process took the TERM (exit 42)" || { kill -9 "$LIVE" 2>/dev/null; bad "stopped process exit $stop_rc, want 42"; }
out=$(cd "$REPO" && "$WORKER" stop T99 2>&1); rc=$?
[ "$rc" != 0 ] && ok "stop with no such run is an error" || bad "stop T99 exited 0"

kill "$LIVE" 2>/dev/null || true
printf 'status: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
