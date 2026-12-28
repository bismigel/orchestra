# shellcheck shell=bash
# Harness adapter: Antigravity CLI (`agy`), headless stream-json mode.
# Provides harness_argv, harness_models_used, and harness_usage (docs/adding-a-harness.md).

harness_argv() {
  local -n _argv=$1; local _task=$2 state=$3 prompt=$4
  local agy_cmd=${ORCHESTRA_AGY_BIN:-agy}
  command -v "$agy_cmd" >/dev/null || die "agy not found on PATH (set ORCHESTRA_AGY_BIN)"
  local agy_bin; agy_bin=$(readlink -f "$(command -v "$agy_cmd")")
  local model=${ORCHESTRA_MODEL#agy/}
  local effort=""
  case "${ORCHESTRA_THINKING:-}" in
    off) effort=none ;;
    minimal) effort=low ;;
    low|medium|high|xhigh|max) effort=$ORCHESTRA_THINKING ;;
  esac
  local -a extra=()
  [ -n "$effort" ] && extra+=(--effort "$effort")
  # Resume an earlier conversation on --feedback runs when one exists in this task's state.
  local conv_id=""
  if [ -d "$state/runs" ]; then
    conv_id=$(python3 -I - "$state/runs" <<'PY'
import glob, json, os, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], "run-*.events.jsonl")), key=os.path.getmtime, reverse=True)
for path in files:
    try:
        with open(path, errors="replace") as f:
            for line in f:
                if '"init"' not in line:
                    continue
                ev = json.loads(line)
                cid = ev.get("conversation_id") or (ev.get("init") or {}).get("conversation_id")
                if isinstance(cid, str) and cid:
                    print(cid)
                    raise SystemExit(0)
    except Exception:
        continue
PY
    ) || conv_id=""
  fi
  [ -n "$conv_id" ] && extra+=(--resume "$conv_id")
  _argv=("$agy_bin" -p "$prompt" --output-format stream-json --mode auto
    --dangerously-skip-permissions --model "$model" "${extra[@]}")
}

harness_models_used() {
  python3 -I - "$1" <<'PY'
import json, sys
seen = set()
for line in open(sys.argv[1], errors="replace"):
    if '"init"' not in line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    if ev.get("event") == "init":
        m = (ev.get("init") or {}).get("model")
        if isinstance(m, str) and m:
            seen.add(m if "/" in m else f"agy/{m}")
print(" ".join(sorted(seen)))
PY
}

harness_usage() {
  python3 -I - "$1" <<'PY'
import json, sys
t = {"responses": 0, "input": 0, "output": 0, "cache_read": 0, "reasoning": 0, "cost": 0.0}
result_usage = None
result_turns = 0
for line in open(sys.argv[1], errors="replace"):
    if '"agent_response"' not in line and '"result"' not in line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    kind = ev.get("event")
    if kind == "step_update":
        su = ev.get("step_update") or {}
        if su.get("step_type") == "agent_response" and su.get("state") == "DONE":
            t["responses"] += 1
            u = su.get("usage") or {}
            t["input"] += u.get("input_tokens", 0) or 0
            t["output"] += u.get("output_tokens", 0) or 0
            t["cache_read"] += u.get("cache_read_tokens", 0) or 0
            t["reasoning"] += u.get("thinking_tokens", 0) or 0
    elif kind == "result":
        res = ev.get("result") or {}
        result_usage = res.get("usage") or {}
        result_turns = res.get("num_turns", 0) or 0
if isinstance(result_usage, dict):
    t["input"] = result_usage.get("input_tokens", t["input"]) or t["input"]
    t["output"] = result_usage.get("output_tokens", t["output"]) or t["output"]
    t["cache_read"] = result_usage.get("cache_read_tokens", t["cache_read"]) or t["cache_read"]
    t["reasoning"] = result_usage.get("thinking_tokens", t["reasoning"]) or t["reasoning"]
    if t["responses"] == 0 and result_turns:
        t["responses"] = result_turns
print(json.dumps(t))
PY
}
