#!/usr/bin/env bash
# parallel: the two guards that keep two workers from writing the same paths. Offline, no model calls.
#   1. a second run is refused when ORCHESTRA_MAX_PARALLEL workers are already running (default 2);
#   2. a run whose spec's Owns paths overlap a running task's Owns paths is refused even below the cap;
#   3. --allow-parallel and ORCHESTRA_MAX_PARALLEL=0 are the explicit overrides;
#   4. a run that fails its own proof escapes to ORCHESTRA_ESCALATE_PROFILE exactly once.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
WORKER="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'kill "$LIVE" 2>/dev/null; rm -rf "$TMP"' EXIT
export XDG_CONFIG_HOME="$TMP/cfg"
for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
mkdir -p "$XDG_CONFIG_HOME/orchestra"
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

REPO="$TMP/repo"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO" || exit 1
BASE="$TMP/repo-worktrees"

cat > "$XDG_CONFIG_HOME/orchestra/config.env" <<'CONF'
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-plain}
ORCHESTRA_MAX_PARALLEL=${ORCHESTRA_MAX_PARALLEL:-2}
ORCHESTRA_ESCALATE_PROFILE=${ORCHESTRA_ESCALATE_PROFILE:-}
ORCHESTRA_ESCALATE_ON=6
case "$ORCHESTRA_MODEL_PROFILE" in
plain)  ORCHESTRA_MODEL=fake/worker-1 ;;
strong) ORCHESTRA_MODEL=fake/strong ;;
esac
ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/strong
CONF
export ORCHESTRA_HARNESS="$ROOT/tests/fixtures/fake-harness.sh" ORCHESTRA_KEY_ENV=FAKE_API_KEY
export ORCHESTRA_SANDBOX=none ORCHESTRA_ALLOW_UNSANDBOXED=1 ORCHESTRA_TIMEOUT=60s
export ORCHESTRA_KEY_CMD='printf %s sk-test' FAKE_MODEL=fake/worker-1

# One live worker, with a spec that owns internal/web/. The pid only has to be alive; it never works.
bash -c 'trap "exit 0" TERM; while :; do sleep 0.2; done' & LIVE=$!
mkdir -p "$BASE/T01/.orchestra"
cat > "$BASE/T01/.orchestra/spec.md" <<'SPEC'
## Owns
- `internal/web/`
SPEC
python3 -I - "$BASE/T01/.orchestra/run.json" "$LIVE" <<'PY'
import json, sys, time
path, pid = sys.argv[1:]
json.dump({"task": "T01", "pid": int(pid), "run": 1, "worktree": path.rsplit("/.orchestra/", 1)[0],
           "model": "fake/worker-1", "harness": "fixture", "profile": "dev", "kind": "run",
           "started": int(time.time()), "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY

spec() { # spec <file> <owned-path>
  cat > "$1" <<SPEC
## Goal
x
## Owns
- \`$2\`
## Acceptance
- x
SPEC
}
spec "$TMP/overlap.md" "internal/web/x.go"
spec "$TMP/disjoint.md" "internal/other/x.go"

out=$("$WORKER" run T10 --spec "$TMP/overlap.md" --dry-run 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "overlaps" <<<"$out" && ok "a run whose Owns overlaps a running task is refused" \
  || bad "overlap not refused (rc $rc): $out"
grep -q "T01" <<<"$out" && ok "the refusal names the running task" || bad "no task named: $out"

out=$("$WORKER" run T11 --spec "$TMP/disjoint.md" --dry-run 2>&1); rc=$?
[ "$rc" = 0 ] && ok "a disjoint second run is allowed" || bad "disjoint run refused (rc $rc): $out"

# A second live worker, disjoint from T01. Now the cap is the thing that refuses.
mkdir -p "$BASE/T02/.orchestra"
cat > "$BASE/T02/.orchestra/spec.md" <<'SPEC'
## Owns
- `internal/api/`
SPEC
python3 -I - "$BASE/T02/.orchestra/run.json" "$LIVE" <<'PY'
import json, sys, time
path, pid = sys.argv[1:]
json.dump({"task": "T02", "pid": int(pid), "run": 1, "worktree": path.rsplit("/.orchestra/", 1)[0],
           "model": "fake/worker-1", "harness": "fixture", "profile": "dev", "kind": "run",
           "started": int(time.time()), "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY

out=$("$WORKER" run T12 --spec "$TMP/disjoint.md" --dry-run 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "at most 2" <<<"$out" && ok "a third worker is refused at the cap" \
  || bad "cap not enforced (rc $rc): $out"

out=$(env ORCHESTRA_MAX_PARALLEL=0 "$WORKER" run T12 --spec "$TMP/disjoint.md" --dry-run 2>&1); rc=$?
[ "$rc" = 0 ] && ok "ORCHESTRA_MAX_PARALLEL=0 removes the cap" || bad "cap 0 refused (rc $rc): $out"

out=$("$WORKER" run T12 --spec "$TMP/disjoint.md" --dry-run --allow-parallel 2>&1); rc=$?
[ "$rc" = 0 ] && ok "--allow-parallel overrides both guards" || bad "--allow-parallel refused (rc $rc): $out"
grep -qF -- "warning: --allow-parallel" <<<"$out" && ok "--allow-parallel is logged" || bad "no override warning: $out"

# --queue: wait for a slot instead of refusing, and time out with the guard's reason.
rm -rf "$BASE/T02"
( sleep 1; rm -f "$BASE/T01/.orchestra/run.json" ) &
out=$(env ORCHESTRA_MAX_PARALLEL=1 ORCHESTRA_QUEUE_POLL=1 "$WORKER" run T13 --spec "$TMP/disjoint.md" --dry-run --queue 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "queued:" <<<"$out" && ok "--queue waits for a slot and then runs" || bad "queue run rc $rc: $out"

mkdir -p "$BASE/T01/.orchestra"
python3 -I - "$BASE/T01/.orchestra/run.json" "$LIVE" <<'PY'
import json, sys, time
path, pid = sys.argv[1:]
json.dump({"task": "T01", "pid": int(pid), "run": 1, "worktree": path.rsplit("/.orchestra/", 1)[0],
           "model": "fake/worker-1", "harness": "fixture", "profile": "dev", "kind": "run",
           "started": int(time.time()), "started_at": "2026-01-01T00:00:00Z"}, open(path, "w"))
PY
out=$(env ORCHESTRA_MAX_PARALLEL=1 ORCHESTRA_QUEUE_TIMEOUT=1 ORCHESTRA_QUEUE_POLL=1 "$WORKER" run T14 --spec "$TMP/disjoint.md" --dry-run --queue 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "queued for 1s" <<<"$out" && ok "--queue times out with the guard's reason" || bad "queue timeout rc $rc: $out"
rm -rf "$BASE/T01"

# Escalation: one failed proof must retry once on the stronger profile, and only once.
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
rm -rf "$BASE/T01" "$BASE/T02"
cat > "$TMP/proof.md" <<'SPEC'
## Goal
x
## Owns
- `hello/`
## Acceptance
- x
proof: `false`
SPEC

out=$(env ORCHESTRA_ESCALATE_PROFILE=strong "$WORKER" run esc1 --spec "$TMP/proof.md" 2>&1); rc=$?
[ "$rc" = 6 ] && ok "a failed proof exits 6" || bad "proof failure rc $rc, want 6: $out"
grep -q "escalation: plain -> strong" <<<"$out" && ok "the failed proof escalates to the stronger profile" \
  || bad "no escalation in output: $out"
grep -q "escalated from plain" <<<"$out" && ok "the escalated run names the attempt it replaced" \
  || bad "no escalated-from note: $out"
[ "$(grep -c "escalation:" <<<"$out")" = 1 ] && ok "it escalates once, not in a loop" \
  || bad "escalated more than once: $out"

printf 'parallel: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]