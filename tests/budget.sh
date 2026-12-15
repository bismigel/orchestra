#!/usr/bin/env bash
# One run per task at a time, the ORCHESTRA_MAX_COST cap, and Ctrl-C: each stops the worker for real.
# Offline: a fake harness that spends $0.01 every 0.2 s until it is killed.
set -uo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
W="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); SLEEPER=""; trap 'kill $SLEEPER 2>/dev/null; rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $*"; }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
export ORCHESTRA_TEST_ROOT=$ROOT XDG_CONFIG_HOME="$TMP/cfg" ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_TIMEOUT=60s
export ORCHESTRA_HARNESS="$ROOT/tests/fixtures/loop-harness.sh" ORCHESTRA_SANDBOX=none ORCHESTRA_ALLOW_UNSANDBOXED=1
git init -q -b main "$TMP/repo" && git -C "$TMP/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
echo "# spec" > "$TMP/repo/spec.md"
WT="$TMP/repo-worktrees"

# 1. The cap stops a run that keeps spending.
t0=$SECONDS
( cd "$TMP/repo" && ORCHESTRA_MAX_COST=0.05 "$W" run B1 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && ok "over budget exits 5" || { bad "over budget: rc $rc"; sed 's/^/     /' "$TMP/out"; }
[ $((SECONDS - t0)) -lt 30 ] && ok "stopped well before the timeout" || bad "took $((SECONDS - t0))s"
grep -q "over budget: \$0.0600 > \$0.0500" "$TMP/out" && ok "progress says why it stopped" || bad "no over-budget line"
grep -q "exit 5 (OVER BUDGET" "$TMP/out" && ok "card explains exit 5" || bad "card lacks OVER BUDGET"
sleep 0.5; alive "$(cat "$WT/B1/.orchestra/loop.pid" 2>/dev/null)" && bad "the worker process survived" || ok "the worker process is gone"
[ ! -f "$WT/B1/.orchestra/run.json" ] && ok "run state removed" || bad "run.json left behind"
python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["exit"] == 5' "$WT/B1/.orchestra/runs/run-1.result.json" \
  && ok "result file records exit 5" || bad "result file lacks exit 5"
# The cap also works with the progress lines turned off.
( cd "$TMP/repo" && ORCHESTRA_PROGRESS=0 ORCHESTRA_MAX_COST=0.03 "$W" run B2 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && ok "cap enforced with ORCHESTRA_PROGRESS=0" || bad "quiet cap: rc $rc"
grep -q ' #1 \| quiet for' "$TMP/out" && bad "progress lines printed despite ORCHESTRA_PROGRESS=0" || ok "no progress lines when off"

# 2. A malformed cap refuses to start.
( cd "$TMP/repo" && ORCHESTRA_MAX_COST=lots "$W" run B3 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q "must be a number" "$TMP/out" && ok "malformed cap refused" || bad "malformed cap: rc $rc"

# 3. A second run on a task that is running is refused; a stale state file is cleared.
mkdir -p "$WT/B4/.orchestra"; git -C "$TMP/repo" worktree add -q -b orchestra/B4x "$WT/B4x" HEAD
sleep 300 & SLEEPER=$!
mkdir -p "$WT/B4x/.orchestra" && printf '{"task":"B4x","pid":%d,"run":1}' "$SLEEPER" > "$WT/B4x/.orchestra/run.json"
( cd "$TMP/repo" && "$W" run B4x --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q "already running (pid $SLEEPER)" "$TMP/out" && ok "second run on a live task refused" || { bad "concurrent run: rc $rc"; sed 's/^/     /' "$TMP/out"; }
[ -f "$WT/B4x/.orchestra/run.json" ] && ok "the live run's state is untouched" || bad "live run.json removed"
kill $SLEEPER 2>/dev/null; wait $SLEEPER 2>/dev/null
( cd "$TMP/repo" && ORCHESTRA_MAX_COST=0.02 "$W" run B4x --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
grep -q "removing stale run state" "$TMP/out" && [ "$rc" = 5 ] && ok "stale state cleared, run proceeds" || { bad "stale state: rc $rc"; sed 's/^/     /' "$TMP/out"; }

# 4. Stopping orchestra-worker stops the worker and cleans up: SIGTERM (how Claude Code and pi stop a background
#    command) and SIGINT (Ctrl-C). A script's background job starts with SIGINT ignored, so the INT case restores the
#    default handler first, as a terminal's foreground process has it.
for sig in TERM INT; do
  t="B5$sig"
  if [ "$sig" = INT ]; then
    ( cd "$TMP/repo" && exec python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$W" run "$t" --spec spec.md ) > "$TMP/out" 2>&1 & RUNNER=$!
  else
    ( cd "$TMP/repo" && exec "$W" run "$t" --spec spec.md ) > "$TMP/out" 2>&1 & RUNNER=$!
  fi
  for _ in $(seq 50); do [ -s "$WT/$t/.orchestra/loop.pid" ] && break; sleep 0.1; done
  kill -"$sig" $RUNNER; wait $RUNNER; rc=$?
  [ "$rc" = 130 ] && ok "SIG$sig: run exits 130" || { bad "SIG$sig: rc $rc"; sed 's/^/     /' "$TMP/out"; }
  sleep 0.5; alive "$(cat "$WT/$t/.orchestra/loop.pid" 2>/dev/null)" && bad "SIG$sig: worker survived" || ok "SIG$sig: worker stopped"
  [ ! -f "$WT/$t/.orchestra/run.json" ] && ok "SIG$sig: run state removed" || bad "SIG$sig: run.json left behind"
done
# 5. ORCHESTRA_MAX_CALLS: the cap that works on a FREE lane. Every local run costs $0.0000, so the cost cap can never
# trip there and a looping worker runs to the timeout. Same kill path, same exit 5; the card names which cap fired.
( cd "$TMP/repo" && ORCHESTRA_MAX_CALLS=abc "$W" run C1 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q "whole number of tool calls" "$TMP/out" && ok "a malformed call cap is refused" || bad "malformed call cap: rc $rc"
( cd "$TMP/repo" && ORCHESTRA_MAX_CALLS=0 "$W" run C2 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a zero call cap is refused (unset it for no cap)" || bad "zero call cap: rc $rc"
t0=$SECONDS
( cd "$TMP/repo" && LOOP_CALLS=1 ORCHESTRA_MAX_CALLS=2 ORCHESTRA_MAX_COST=5 "$W" run C3 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && ok "over the call limit exits 5" || { bad "call cap: rc $rc"; sed 's/^/     /' "$TMP/out" | tail -5; }
[ $((SECONDS - t0)) -lt 20 ] && ok "stopped well before the timeout" || bad "call cap took $((SECONDS - t0))s"
grep -q "over call limit: 3 > 2" "$TMP/out" && ok "progress says why it stopped" || bad "no over-call-limit line"
grep -q "OVER CALL LIMIT: stopped at ORCHESTRA_MAX_CALLS" "$TMP/out" && ok "the card names the CALL cap, not the cost cap" || bad "card names the wrong cap"
sleep 0.5; alive "$(cat "$WT/C3/.orchestra/loop.pid" 2>/dev/null)" && bad "the worker survived the call cap" || ok "the call cap kills the worker for real"
# The cost cap still names itself, so the two are distinguishable on the card.
( cd "$TMP/repo" && ORCHESTRA_MAX_COST=0.05 "$W" run C4 --spec spec.md ) > "$TMP/out" 2>&1
grep -q "OVER BUDGET: stopped at ORCHESTRA_MAX_COST" "$TMP/out" && ok "the cost cap still names itself" || bad "cost cap card wording changed"
# With progress off, the call cap still enforces and still speaks.
( cd "$TMP/repo" && LOOP_CALLS=1 ORCHESTRA_PROGRESS=0 ORCHESTRA_MAX_CALLS=2 ORCHESTRA_MAX_COST=5 "$W" run C5 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && grep -q "over call limit" "$TMP/out" && ok "the call cap enforces and speaks with progress off" || bad "quiet call cap: rc $rc"

# 6. ORCHESTRA_LOOP_TURNS: stop a worker stuck reading the same file turn after turn with no edit.
( cd "$TMP/repo" && ORCHESTRA_LOOP_TURNS=abc "$W" run L1 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q "ORCHESTRA_LOOP_TURNS must be a whole number" "$TMP/out" \
  && ok "a malformed loop guard is refused" || bad "malformed loop guard: rc $rc"
t0=$SECONDS
( cd "$TMP/repo" && LOOP_READ=1 ORCHESTRA_LOOP_TURNS=3 ORCHESTRA_MAX_COST=5 "$W" run L2 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && ok "a read-only loop exits 5" || { bad "loop guard: rc $rc"; sed 's/^/     /' "$TMP/out" | tail -5; }
[ $((SECONDS - t0)) -lt 20 ] && ok "loop guard stopped before the timeout" || bad "loop guard took $((SECONDS - t0))s"
grep -q "looping: 3 turns with no edit (1 file(s))" "$TMP/out" && ok "progress names the loop" || bad "no looping line: $(tail -3 "$TMP/out")"
grep -q "LOOPING: stopped reading the same file(s)" "$TMP/out" && ok "the card explains the loop stop" || bad "card lacks LOOPING"
sleep 0.5; alive "$(cat "$WT/L2/.orchestra/loop.pid" 2>/dev/null)" && bad "the worker survived the loop guard" || ok "the loop guard kills the worker for real"

# 7. The trace extension is a path INSIDE the jail. A path no bind can make visible is dropped with a warning: pi
# aborts on a missing extension file, and telemetry must never be the reason a run dies (measured 2026-12-15: every
# cloud profile failed in 0s because only the local profiles bound the worker-agent dir).
( cd "$TMP/repo" && ORCHESTRA_TRACE_BACKEND=langfuse ORCHESTRA_TRACE_ENDPOINT=http://127.0.0.1:4318 \
    ORCHESTRA_TRACE_EXT=/home/worker/.pi/agent/absent/telemetry.js ORCHESTRA_MAX_COST=0.05 \
    "$W" run B7 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && grep -q "warning: trace extension /home/worker/.pi/agent/absent/telemetry.js is not visible" "$TMP/out" \
  && ok "an invisible trace extension is dropped with a warning, and the run still starts" \
  || { bad "trace-ext guard: rc $rc"; tail -3 "$TMP/out" | sed 's/^/     /'; }

touch "$TMP/visible.js"
( cd "$TMP/repo" && ORCHESTRA_TRACE_BACKEND=langfuse ORCHESTRA_TRACE_ENDPOINT=http://127.0.0.1:4318 \
    ORCHESTRA_TRACE_EXT="$TMP/visible.js" ORCHESTRA_MAX_COST=0.05 \
    "$W" run B8 --spec spec.md ) > "$TMP/out" 2>&1; rc=$?
[ "$rc" = 5 ] && ! grep -q "warning: trace extension" "$TMP/out" \
  && ok "a reachable trace extension is kept, with no warning" || bad "visible ext: rc $rc, $(grep -c 'warning: trace' "$TMP/out") warning(s)"

echo "budget: $pass passed, $fail failed"
[ "$fail" = 0 ]
