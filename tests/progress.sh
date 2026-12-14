#!/usr/bin/env bash
# progress: pi_progress.py and watch_tail.py, offline and without a model.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PROG="$ROOT/lib/harness/pi_progress.py"
WATCH="$ROOT/lib/watch_tail.py"
FIX="$ROOT/tests/fixtures/pi-progress.jsonl"
TMP=$(mktemp -d)
SPID=""
trap 'kill $SPID 2>/dev/null || true; rm -rf "$TMP"' EXIT
pass=0
fail=0
ok()   { pass=$((pass+1)); printf 'ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf 'FAIL %s\n' "$1"; }

# 1. snapshot on the fixture: exact counters, cost, last action, touched files.
out=$(python3 -I "$PROG" snapshot "$FIX" 2>"$TMP/snap.err")
rc=$?
if [ "$rc" != 0 ]; then
  bad "snapshot exits 0 on the fixture (rc $rc)"; sed 's/^/     /' "$TMP/snap.err"
elif python3 -I - "$out" "$FIX" <<'PY'
import json, os, sys
d = json.loads(sys.argv[1])
assert list(d) == ["tool_calls", "turns", "responses", "cost", "last_action", "last_activity", "files_touched",
                   "compactions", "compaction_reasons", "truncations"], list(d)
assert d["compactions"] == 0 and d["compaction_reasons"] == [] and d["truncations"] == 0, d
assert d["tool_calls"] == 8, d["tool_calls"]
assert d["turns"] == 2, d["turns"]
assert d["responses"] == 3, d["responses"]
assert isinstance(d["cost"], float) and abs(d["cost"] - 0.003) < 1e-9, d["cost"]
assert d["last_action"] == "read README.md", d["last_action"]
assert d["last_activity"] == int(os.path.getmtime(sys.argv[2])), d["last_activity"]
assert d["files_touched"] == ["internal/web/layout.templ", ".orchestra/report.json"], d["files_touched"]
PY
then
  ok "snapshot counts, cost, last action, files_touched (ignores message_update, non-JSON and a partial line)"
else
  bad "snapshot fixture values: $out"
fi

out=$(python3 -I "$PROG" snapshot "$TMP/no-such-log" 2>/dev/null)
rc=$?
if [ "$rc" = 1 ] && [ -z "$out" ]; then ok "snapshot: missing file exits 1 with no stdout"
else bad "snapshot: missing file rc $rc, out '$out'"; fi

# 2. Action text: bash whitespace collapses, a long bash command cuts to 72 chars ending in an ellipsis.
python3 -I - "$TMP/multi.jsonl" "$TMP/long.jsonl" <<'PY'
import json, sys
multi, long = sys.argv[1:]
with open(multi, "w") as f:
    f.write(json.dumps({"type": "session", "cwd": "/w"}) + "\n")
    f.write(json.dumps({"type": "tool_execution_start", "toolName": "bash",
                        "args": {"command": "echo one\n  echo two"}}) + "\n")
with open(long, "w") as f:
    f.write(json.dumps({"type": "session", "cwd": "/w"}) + "\n")
    f.write(json.dumps({"type": "tool_execution_start", "toolName": "bash",
                        "args": {"command": "x" * 100}}) + "\n")
PY
multi=$(python3 -I "$PROG" snapshot "$TMP/multi.jsonl")
long=$(python3 -I "$PROG" snapshot "$TMP/long.jsonl")
if python3 -I - "$multi" "$long" <<'PY'
import json, sys
m = json.loads(sys.argv[1])["last_action"]
l = json.loads(sys.argv[2])["last_action"]
assert m == "bash echo one echo two", m
command = l[len("bash "):]
assert len(command) == 72 and command.endswith("\u2026"), (len(command), command[-3:])
PY
then ok "bash action text: multi-line collapses, long command cuts to 72 with an ellipsis"
else bad "bash action text: multi '$multi' long '$long'"; fi

# 3. tail --lines 2 prints exactly the last two tool calls, oldest first.
expected=$(printf '#7 grep  foo\n#8 read  README.md')
out=$(python3 -I "$PROG" tail "$FIX" --lines 2)
if [ "$out" = "$expected" ]; then ok "tail --lines 2 prints exactly the last two tool calls"
else bad "tail --lines 2: got '$out', want '$expected'"; fi
out=$(python3 -I "$PROG" tail "$TMP/no-such-log" --lines 2 2>/dev/null)
rc=$?
if [ "$rc" = 1 ] && [ -z "$out" ]; then ok "tail: missing file exits 1"
else bad "tail: missing file rc $rc, out '$out'"; fi

# 4. follow: two complete tool lines, then a partial line, then SIGTERM.
log="$TMP/follow.log"
: > "$log"
python3 -I "$PROG" follow "$log" --task T41 --start "$(date +%s)" --poll 0.05 >"$TMP/follow.out" 2>&1 &
fp=$!
sleep 0.5
printf '%s\n' '{"type":"tool_execution_start","toolName":"bash","args":{"command":"echo one"}}' >>"$log"
printf '%s\n' '{"type":"tool_execution_start","toolName":"edit","args":{"path":"a.txt"}}' >>"$log"
printf '%s' '{"type":"tool_execution_start","toolName":"bash","args":{"command":"partial"}}' >>"$log"
sleep 0.5
kill -TERM "$fp" 2>/dev/null
wait "$fp"
frc=$?
follow_out=$(cat "$TMP/follow.out")
if [ "$frc" = 0 ]; then ok "follow exits 0 on SIGTERM"; else bad "follow SIGTERM rc $frc"; fi
if grep -q '#1 ' <<<"$follow_out" && grep -q '#2 ' <<<"$follow_out"; then ok "follow prints #1 and #2"
else bad "follow output lacks #1/#2: $follow_out"; fi
if grep -q '#3 ' <<<"$follow_out"; then bad "follow printed a partial line"; else ok "follow ignores the partial line"; fi
if [ "$(grep -c '■ done: 2 tool calls' <<<"$follow_out")" = 1 ]; then ok "follow prints exactly one done line"
else bad "follow done line count: $follow_out"; fi

# 5. follow exits by itself on agent_end, within 5 s.
log5="$TMP/agent-end.log"
{
  printf '%s\n' '{"type":"tool_execution_start","toolName":"read","args":{"path":"README.md"}}'
  printf '%s\n' '{"type":"agent_end"}'
} >"$log5"
out5=$(timeout 5 python3 -I "$PROG" follow "$log5" --task E1 --start "$(date +%s)" --poll 0.05)
rc5=$?
if [ "$rc5" = 0 ] && [ "$(grep -c '■ done: 1 tool calls' <<<"$out5")" = 1 ]; then
  ok "follow exits on agent_end with one done line"
else bad "follow agent_end: rc $rc5, out '$out5'"; fi

# 6. Heartbeat: a quiet line appears after 2 s with nothing to report.
log6="$TMP/quiet.log"
: > "$log6"
python3 -I "$PROG" follow "$log6" --task H1 --start "$(date +%s)" --heartbeat 1 --poll 0.05 >"$TMP/quiet.out" 2>&1 &
hp=$!
for _ in $(seq 1 40); do
  grep -q 'quiet for' "$TMP/quiet.out" && break
  sleep 0.1
done
kill -TERM "$hp" 2>/dev/null
wait "$hp"
if grep -q 'quiet for [1-9][0-9]*s' "$TMP/quiet.out"; then ok "follow --heartbeat prints a quiet line"
else bad "follow --heartbeat: $(cat "$TMP/quiet.out")"; fi

# 7. snapshot on a generated 15 MB log (mostly message_update) finishes in under 2 s.
python3 -I - "$TMP/big.jsonl" <<'PY'
import json, sys
payload = "x" * 100000
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "session", "cwd": "/w"}) + "\n")
    for _ in range(150):
        f.write(json.dumps({"type": "message_update", "message": {"content": payload}}) + "\n")
    for i in range(5):
        f.write(json.dumps({"type": "tool_execution_start", "toolName": "bash",
                            "args": {"command": f"echo {i}"}}) + "\n")
PY
big_bytes=$(wc -c <"$TMP/big.jsonl")
t0=$(date +%s%N)
big=$(python3 -I "$PROG" snapshot "$TMP/big.jsonl")
brc=$?
t1=$(date +%s%N)
ms=$(( (t1 - t0) / 1000000 ))
if [ "$brc" = 0 ] && [ "$ms" -lt 2000 ] && python3 -I - "$big" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["tool_calls"] == 5, d
PY
then ok "snapshot on a ${big_bytes}-byte log took ${ms} ms (< 2000 ms)"
else bad "snapshot on a large log: rc $brc, ${ms} ms, out '$big'"; fi

# 8. watch_tail: silent for a dead pid, a labelled block for a live one.
dead="$TMP/dead.json"
python3 -I - "$dead" "$FIX" "$PROG" <<'PY'
import json, sys
json.dump({"task": "T99", "pid": 999999, "kind": "run", "events": sys.argv[2], "progress": sys.argv[3]},
          open(sys.argv[1], "w"))
PY
out=$(python3 -I "$WATCH" "$dead" 2 2>/dev/null)
rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then ok "watch_tail prints nothing for a dead pid"
else bad "watch_tail dead pid: rc $rc, out '$out'"; fi

sleep 30 &
SPID=$!
live="$TMP/live.json"
python3 -I - "$live" "$FIX" "$PROG" "$SPID" <<'PY'
import json, sys
json.dump({"task": "T41", "pid": int(sys.argv[4]), "kind": "run", "events": sys.argv[2],
           "progress": sys.argv[3]}, open(sys.argv[1], "w"))
PY
out=$(python3 -I "$WATCH" "$live" 2 2>/dev/null)
rc=$?
if [ "$rc" = 0 ] && grep -q '^T41:$' <<<"$out" && grep -q '^  #8 read  README.md$' <<<"$out"; then
  ok "watch_tail prints the worker's last actions for a live pid"
else bad "watch_tail live pid: rc $rc, out '$out'"; fi

scout="$TMP/scout.json"
python3 -I - "$scout" "$FIX" "$PROG" "$SPID" <<'PY'
import json, sys
json.dump({"task": "T42", "pid": int(sys.argv[4]), "kind": "scout", "events": sys.argv[2],
           "progress": sys.argv[3]}, open(sys.argv[1], "w"))
PY
out=$(python3 -I "$WATCH" "$scout" 2 2>/dev/null)
if grep -q '^T42 (scout):$' <<<"$out"; then ok "watch_tail labels a scout run"
else bad "watch_tail scout label: '$out'"; fi

# 15. A reader never outlives its run. The worker kills the follower on its exit paths, but a SIGKILL, a cgroup kill
# or a crash runs no trap - so the follower must also notice it has been orphaned and leave. This was a real leak:
# three followers from earlier runs kept spinning for hours and took a laptop's load average to 146 (2026-12-07).
orphan_case() {  # $1 label, $2 how the run ends: exit | kill
  local log="$TMP/orphan-$2.jsonl" pidf="$TMP/orphan-$2.pid" wp fpid rc=1
  : > "$log"; rm -f "$pidf"
  bash -c 'python3 -I "$1" follow "$2" --task ORPH --start 0 --poll 0.05 --parent $$ >/dev/null 2>&1 & echo $! >"$3"; exec sleep 30' \
    _ "$PROG" "$log" "$pidf" &
  wp=$!
  for _ in $(seq 1 50); do [ -s "$pidf" ] && break; sleep 0.1; done
  fpid=$(cat "$pidf" 2>/dev/null || true)
  if [ -z "$fpid" ] || ! kill -0 "$fpid" 2>/dev/null; then
    bad "a follower was running before the run ended ($2)"; kill -9 "$wp" "$fpid" 2>/dev/null; return 0
  fi
  if [ "$2" = kill ]; then kill -9 "$wp" 2>/dev/null; else kill -TERM "$wp" 2>/dev/null; fi
  for _ in $(seq 1 60); do kill -0 "$fpid" 2>/dev/null || { rc=0; break; }; sleep 0.1; done
  if [ "$rc" = 0 ]; then ok "a follower exits when its run ends ($2)"
  else bad "a follower outlived its run ($2): pid $fpid still alive after 6 s"; kill -9 "$fpid" 2>/dev/null; fi
  wait "$wp" 2>/dev/null || true
}
orphan_case "run exits normally" exit
orphan_case "run is SIGKILLed, so no trap runs" kill

# 15b. Context pressure is already in the log - pi forwards every session event in --mode json - and nobody read it.
# Two real runs on one lane: 8 compactions and nothing written; 14 compactions, every file written, no report.
cat > "$TMP/compact.jsonl" <<'JSONL'
{"type":"session","cwd":"/w"}
{"type":"compaction_start","reason":"threshold"}
{"type":"tool_execution_start","toolName":"edit","args":{"path":"lib/a.sh"}}
{"type":"compaction_start","reason":"overflow"}
{"type":"message_end","message":{"role":"assistant","usage":{"cost":{"total":0.001}}}}
{"type":"agent_end"}
JSONL
out=$(python3 -I "$PROG" snapshot "$TMP/compact.jsonl" 2>/dev/null)
if python3 -I - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["compactions"] == 2, d
assert d["compaction_reasons"] == ["threshold", "overflow"], d
assert d["tool_calls"] == 1 and d["files_touched"] == ["lib/a.sh"], d
PY
then ok "snapshot counts compactions and keeps their reasons (overflow is not threshold)"
else bad "snapshot compactions: $out"; fi

# The follower says it live, so the orchestrator watching the pane sees the pressure during the run, not after it.
python3 -I "$PROG" follow "$TMP/compact.jsonl" --task T77 --start 0 --poll 0.05 --parent $$ > "$TMP/f.out" 2>&1
if grep -q 'context compacted (1, threshold)' "$TMP/f.out" && grep -q 'context compacted (2, overflow)' "$TMP/f.out" \
   && grep -q 'the model hit its context limit' "$TMP/f.out" && grep -q 'done: 1 tool calls, 2 compactions' "$TMP/f.out"; then
  ok "the follower reports each compaction live, and the done line carries the count"
else bad "follower compactions: $(cat "$TMP/f.out")"; fi

# An overflow is worth interrupting for even with progress turned off; a routine threshold is not.
python3 -I "$PROG" follow "$TMP/compact.jsonl" --task T77 --start 0 --poll 0.05 --parent $$ --quiet > "$TMP/q.out" 2>&1
if grep -q 'overflow' "$TMP/q.out" && ! grep -q 'threshold' "$TMP/q.out"; then
  ok "with --quiet an overflow still speaks, a routine compaction stays quiet"
else bad "quiet compactions: $(cat "$TMP/q.out")"; fi

# 15c. A turn cut off at the output limit lost work silently. GVS5H refuses to let a truncated reply overwrite the
# durable notes and tells the manager to prefer a simpler approach; the fact belongs where the orchestrator sees it.
cat > "$TMP/trunc.jsonl" <<'JSONL'
{"type":"session","cwd":"/w"}
{"type":"message_end","message":{"role":"assistant","stopReason":"length","usage":{"cost":{"total":0.001}}}}
{"type":"tool_execution_start","toolName":"edit","args":{"path":"lib/a.sh"}}
{"type":"message_end","message":{"role":"assistant","stopReason":"toolUse","usage":{"cost":{"total":0.001}}}}
{"type":"agent_end"}
JSONL
out=$(python3 -I "$PROG" snapshot "$TMP/trunc.jsonl" 2>/dev/null)
if python3 -I - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["truncations"] == 1, d
assert d["responses"] == 2, d
PY
then ok "snapshot counts only the turns cut off at the output limit"
else bad "snapshot truncations: $out"; fi

python3 -I "$PROG" follow "$TMP/trunc.jsonl" --task T77 --start 0 --poll 0.05 --parent $$ --quiet > "$TMP/t.out" 2>&1
if grep -q 'output truncated (1)' "$TMP/t.out" && grep -q 'work in that turn was lost' "$TMP/t.out"; then
  ok "a truncated turn speaks even with --quiet, and says work was lost"
else bad "follower truncation: $(cat "$TMP/t.out")"; fi

# 16. pi_log: the event log keeps events, not every token. pi writes one message_update per streaming delta - 169 MB in
# 13 minutes on a fast lane - and nothing downstream reads them (the card, usage, review and this reader all work from
# message_end and the tool events).
PLOG="$ROOT/lib/harness/pi_log.py"
{
  printf '%s\n' '{"type":"message_start"}'
  for i in $(seq 1 500); do printf '%s\n' "{\"type\":\"message_update\",\"i\":$i}"; done
  printf '%s\n' '{"type":"tool_execution_start","toolName":"read","args":{"path":"a"}}'
  printf '%s\n' '{"type":"message_end","message":{"role":"assistant"}}'
} > "$TMP/deltas.jsonl"
python3 -I "$PLOG" --out "$TMP/kept.jsonl" < "$TMP/deltas.jsonl" 2>"$TMP/plog.err"
rc=$?
if [ "$rc" = 0 ] && [ "$(wc -l < "$TMP/kept.jsonl")" = 3 ] \
   && grep -q '"message_start"' "$TMP/kept.jsonl" && grep -q '"message_end"' "$TMP/kept.jsonl" \
   && grep -q '"tool_execution_start"' "$TMP/kept.jsonl" && ! grep -q 'message_update' "$TMP/kept.jsonl" \
   && grep -q 'dropped 500 streaming delta' "$TMP/plog.err"; then
  ok "pi_log drops streaming deltas and keeps every other event"
else bad "pi_log deltas: rc $rc, $(wc -l < "$TMP/kept.jsonl") lines kept, $(cat "$TMP/plog.err")"; fi

python3 -I "$PLOG" --out "$TMP/kept2.jsonl" --keep-deltas 2 < "$TMP/deltas.jsonl" 2>/dev/null
if [ "$(grep -c 'message_update' "$TMP/kept2.jsonl")" = 2 ]; then ok "pi_log --keep-deltas keeps exactly that many"
else bad "pi_log --keep-deltas: $(grep -c 'message_update' "$TMP/kept2.jsonl") kept"; fi

python3 -c "
for i in range(4000): print('{\"type\":\"message_end\",\"n\":%d,\"pad\":\"%s\"}' % (i, 'x'*200))" \
  | python3 -I "$PLOG" --out "$TMP/capped.jsonl" --max-mb 0.1 2>/dev/null
if [ "$(stat -c %s "$TMP/capped.jsonl")" -le 110000 ] && grep -q '"log_truncated"' "$TMP/capped.jsonl"; then
  ok "pi_log stops at --max-mb and says it truncated"
else bad "pi_log cap: $(stat -c %s "$TMP/capped.jsonl") bytes, marker $(grep -c log_truncated "$TMP/capped.jsonl")"; fi

# 17. Loop guard: N consecutive turns that only read the same file(s) trip the flag; an edit resets the streak.
lflag="$TMP/loop.flag"; rm -f "$lflag"
logl="$TMP/loop.jsonl"; : > "$logl"
python3 -I "$PROG" follow "$logl" --task L1 --start "$(date +%s)" --poll 0.05 --loop-turns 3 --flag "$lflag" >"$TMP/loop.out" 2>&1 &
lpid=$!
sleep 0.3
python3 -I - "$logl" <<'PY'
import json, sys
with open(sys.argv[1], "a") as f:
    f.write(json.dumps({"type": "session", "cwd": "/w"}) + "\n")
    for i in range(4):
        f.write(json.dumps({"type": "tool_execution_start", "toolName": "bash",
                            "args": {"command": f"grep -n x internal/web/app.js | sed -n '{i}p'"}}) + "\n")
        f.write(json.dumps({"type": "turn_end"}) + "\n")
PY
sleep 1
kill -TERM "$lpid" 2>/dev/null; wait "$lpid" 2>/dev/null || true
if grep -q 'looping: 3 turns with no edit (1 file(s))' "$TMP/loop.out" && grep -qx 'loop 3 1' "$lflag"; then
  ok "follow stops a read-only streak on the same file and writes the loop flag"
else bad "loop guard: $(cat "$TMP/loop.out")"; fi

eflag="$TMP/noloop.flag"; rm -f "$eflag"
loge="$TMP/noloop.jsonl"; : > "$loge"
python3 -I "$PROG" follow "$loge" --task L2 --start "$(date +%s)" --poll 0.05 --loop-turns 3 --flag "$eflag" >"$TMP/noloop.out" 2>&1 &
epid=$!
sleep 0.3
python3 -I - "$loge" <<'PY'
import json, sys
with open(sys.argv[1], "a") as f:
    f.write(json.dumps({"type": "session", "cwd": "/w"}) + "\n")
    def read_turn():
        f.write(json.dumps({"type": "tool_execution_start", "toolName": "read", "args": {"path": "a.go"}}) + "\n")
        f.write(json.dumps({"type": "turn_end"}) + "\n")
    for _ in range(2): read_turn()
    f.write(json.dumps({"type": "tool_execution_start", "toolName": "edit", "args": {"path": "a.go"}}) + "\n")
    f.write(json.dumps({"type": "turn_end"}) + "\n")
    for _ in range(2): read_turn()
PY
sleep 1
kill -TERM "$epid" 2>/dev/null; wait "$epid" 2>/dev/null || true
if ! grep -q looping "$TMP/noloop.out" && [ ! -e "$eflag" ]; then
  ok "an edit resets the loop guard streak"
else bad "edit reset: $(cat "$TMP/noloop.out"), flag $(cat "$eflag" 2>/dev/null)"; fi

kill "$SPID" 2>/dev/null || true
wait "$SPID" 2>/dev/null || true
SPID=""

printf 'progress: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
