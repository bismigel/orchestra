#!/usr/bin/env bash
# harnesses: offline contract tests for lib/harness/agy.sh + agy_progress.py and lib/harness/vibe.sh + vibe_progress.py.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

mkdir -p "$TMP/bin" "$TMP/state/runs"

# --- agy.sh + agy_progress.py ---
cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
echo '{"event":"init","conversation_id":"conv-123","init":{"model":"gemini-helium","cwd":"/tmp/wt"}}'
echo '{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/wt/main.go"}}}}'
echo '{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"replace_file_content","tool_info":{"name":"replace_file_content","parameters":{"TargetFile":"/tmp/wt/main.go"}}}}'
echo '{"event":"step_update","step_update":{"step_index":3,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":100,"output_tokens":20,"thinking_tokens":10,"cache_read_tokens":50}}}'
echo '{"event":"result","result":{"conversation_id":"conv-123","status":"SUCCESS","num_turns":1,"usage":{"input_tokens":100,"output_tokens":20,"thinking_tokens":10,"cache_read_tokens":50}}}'
STUB
chmod +x "$TMP/bin/agy"

# harness_argv strips agy/ prefix and maps thinking=off -> --effort none
args_out=$(
  die() { echo "$*" >&2; exit 2; }
  PATH="$TMP/bin:$PATH"
  ORCHESTRA_MODEL="agy/gemini-helium" ORCHESTRA_THINKING="off"
  # shellcheck disable=SC1091
  . "$ROOT/lib/harness/agy.sh"
  declare -a argv=()
  harness_argv argv "T1" "$TMP/state" "hello"
  printf '%s\n' "${argv[@]}"
)
grep -qx 'gemini-helium' <<<"$args_out" && grep -qx 'none' <<<"$args_out" \
  && ok "agy harness_argv strips prefix and maps off->none" || bad "agy harness_argv: $args_out"

# Execute stubbed argv -> run-1.events.jsonl, then verify resume + models_used + usage + progress
(
  die() { echo "$*" >&2; exit 2; }
  PATH="$TMP/bin:$PATH"
  ORCHESTRA_MODEL="agy/gemini-helium" ORCHESTRA_THINKING="low"
  . "$ROOT/lib/harness/agy.sh"
  declare -a argv=()
  harness_argv argv "T1" "$TMP/state" "hello"
  "${argv[@]}" > "$TMP/state/runs/run-1.events.jsonl"
)
models=$(
  . "$ROOT/lib/harness/agy.sh"
  harness_models_used "$TMP/state/runs/run-1.events.jsonl"
)
[ "$models" = "agy/gemini-helium" ] && ok "agy harness_models_used reports agy/gemini-helium" || bad "agy models: $models"

usage=$(
  . "$ROOT/lib/harness/agy.sh"
  harness_usage "$TMP/state/runs/run-1.events.jsonl"
)
python3 -I - "$usage" <<'PY' && ok "agy harness_usage aggregates tokens" || bad "agy usage: $usage"
import json, sys
u = json.loads(sys.argv[1])
assert u["responses"] == 1 and u["input"] == 100 and u["output"] == 20 and u["reasoning"] == 10 and u["cache_read"] == 50, u
PY

resume_args=$(
  die() { echo "$*" >&2; exit 2; }
  PATH="$TMP/bin:$PATH"
  ORCHESTRA_MODEL="agy/gemini-helium" ORCHESTRA_THINKING="low"
  . "$ROOT/lib/harness/agy.sh"
  declare -a argv=()
  harness_argv argv "T1" "$TMP/state" "follow-up"
  printf '%s\n' "${argv[@]}"
)
grep -qx -- '--resume' <<<"$resume_args" && grep -qx 'conv-123' <<<"$resume_args" \
  && ok "agy harness_argv resumes prior conversation" || bad "agy resume: $resume_args"

snap=$(python3 "$ROOT/lib/harness/agy_progress.py" snapshot "$TMP/state/runs/run-1.events.jsonl")
python3 -I - "$snap" <<'PY' && ok "agy_progress snapshot counts calls and edited files" || bad "agy snapshot: $snap"
import json, sys
d = json.loads(sys.argv[1])
assert d["tool_calls"] == 2 and d["turns"] == 1 and d["files_touched"] == ["main.go"], d
PY

# --- vibe.sh + vibe_progress.py ---
mkdir -p "$TMP/vstate/runs"
cat > "$TMP/bin/vibe" <<'STUB'
#!/usr/bin/env bash
out_dir=""
while [ $# -gt 0 ]; do
  case "$1" in
    --output-dir) out_dir=$2; shift 2 ;;
    *) shift ;;
  esac
done
echo '{"id":"m1","sessionId":"sid-999","type":"message","role":"user","content":[{"type":"text","text":"hi"}]}'
echo '{"id":"e1","sessionId":"sid-999","type":"effect","title":"file_system.read_file","detail":{"toolName":"file_system.read_file","input":{"filePath":"/tmp/wt/app.py"}}}'
echo '{"id":"e2","sessionId":"sid-999","type":"effect","title":"file_system.edit","detail":{"toolName":"file_system.edit","input":{"file_path":"/tmp/wt/app.py"}}}'
echo '{"id":"m2","sessionId":"sid-999","type":"message","role":"assistant","content":[{"type":"text","text":"done"}]}'
if [ -n "$out_dir" ]; then
  cat > "$out_dir/export.json" <<'JSON'
{"steps":1,"cost_usd":0.012,"usage":{"input_tokens":500,"output_tokens":45,"cached_input_tokens":100},"config":{"active_model":"mistral-5-0-nano"}}
JSON
fi
STUB
chmod +x "$TMP/bin/vibe"

(
  die() { echo "$*" >&2; exit 2; }
  PATH="$TMP/bin:$PATH"
  ORCHESTRA_MODEL="vibe/mistral-5-0-nano" ORCHESTRA_THINKING="minimal"
  . "$ROOT/lib/harness/vibe.sh"
  declare -a argv=()
  harness_argv argv "T2" "$TMP/vstate" "hello"
  "${argv[@]}" > "$TMP/vstate/runs/run-1.events.jsonl"
)
vmodels=$(
  . "$ROOT/lib/harness/vibe.sh"
  harness_models_used "$TMP/vstate/runs/run-1.events.jsonl"
)
[ "$vmodels" = "vibe/mistral-5-0-nano" ] && ok "vibe harness_models_used reports vibe/mistral-5-0-nano" || bad "vibe models: $vmodels"

vusage=$(
  . "$ROOT/lib/harness/vibe.sh"
  harness_usage "$TMP/vstate/runs/run-1.events.jsonl"
)
python3 -I - "$vusage" <<'PY' && ok "vibe harness_usage reads export.json summary" || bad "vibe usage: $vusage"
import json, sys
u = json.loads(sys.argv[1])
assert u["responses"] == 1 and u["input"] == 500 and u["output"] == 45 and u["cache_read"] == 100 and abs(u["cost"] - 0.012) < 1e-9, u
PY

vresume=$(
  die() { echo "$*" >&2; exit 2; }
  PATH="$TMP/bin:$PATH"
  ORCHESTRA_MODEL="vibe/mistral-5-0-nano" ORCHESTRA_THINKING="low"
  . "$ROOT/lib/harness/vibe.sh"
  declare -a argv=()
  harness_argv argv "T2" "$TMP/vstate" "follow-up"
  printf '%s\n' "${argv[@]}"
)
grep -q -- '--resume' <<<"$vresume" && grep -q 'sid-999' <<<"$vresume" \
  && ok "vibe harness_argv resumes prior sessionId" || bad "vibe resume: $vresume"

vsnap=$(python3 "$ROOT/lib/harness/vibe_progress.py" snapshot "$TMP/vstate/runs/run-1.events.jsonl")
python3 -I - "$vsnap" <<'PY' && ok "vibe_progress snapshot counts calls and edited files" || bad "vibe snapshot: $vsnap"
import json, sys
d = json.loads(sys.argv[1])
assert d["tool_calls"] == 2 and d["turns"] == 1 and d["responses"] == 1, d
PY

# loop guard trips on repeated read-only turns on one file
cat > "$TMP/loop.jsonl" <<'LOOP'
{"id":"e1","type":"effect","detail":{"toolName":"file_system.read_file","input":{"filePath":"only.py"}}}
{"id":"m1","type":"message","role":"assistant","content":[{"type":"text","text":"1"}]}
{"id":"e2","type":"effect","detail":{"toolName":"file_system.read_file","input":{"filePath":"only.py"}}}
{"id":"m2","type":"message","role":"assistant","content":[{"type":"text","text":"2"}]}
{"type":"orchestra_vibe_summary","model":"mistral-5-0-nano","steps":2,"usage":{},"cost_usd":0}
LOOP
python3 "$ROOT/lib/harness/vibe_progress.py" follow "$TMP/loop.jsonl" --task T2 --start 0 --loop-turns 2 --flag "$TMP/loop.flag" --quiet
grep -q '^loop 2 only.py$' "$TMP/loop.flag" && ok "stream_progress loop guard trips on read-only streak" \
  || bad "loop flag missing: $(cat "$TMP/loop.flag" 2>/dev/null)"

printf 'harnesses: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
