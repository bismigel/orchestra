# shellcheck shell=bash
# Harness adapter: Mistral Vibe CLI (`vibe`), headless streaming JSON mode.
# Provides harness_argv, harness_models_used, and harness_usage (docs/adding-a-harness.md).

_vibe_find_bin() {
  if [ -n "${ORCHESTRA_VIBE_BIN:-}" ]; then
    [ -x "$ORCHESTRA_VIBE_BIN" ] || die "ORCHESTRA_VIBE_BIN is not executable ($ORCHESTRA_VIBE_BIN)"
    printf '%s' "$ORCHESTRA_VIBE_BIN"
    return 0
  fi
  if command -v vibe >/dev/null 2>&1; then
    readlink -f "$(command -v vibe)"
    return 0
  fi
  local candidate
  for candidate in "$HOME/.local/share/uv/tools/mistral-vibe/bin/vibe" /home/*/.local/share/uv/tools/mistral-vibe/bin/vibe; do
    if [ -x "$candidate" ]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  die "vibe not found on PATH or uv tools (set ORCHESTRA_VIBE_BIN, or bind ~/.local/share/uv)"
}

harness_argv() {
  local -n _argv=$1; local task=$2 state=$3 prompt=$4
  local vibe_bin; vibe_bin=$(_vibe_find_bin)
  local model=${ORCHESTRA_MODEL#vibe/}
  local thinking=""
  case "${ORCHESTRA_THINKING:-}" in
    minimal) thinking=low ;;
    off|low|medium|high|xhigh|max) thinking=$ORCHESTRA_THINKING ;;
  esac
  local -a extra=()
  [ -n "$thinking" ] && extra+=(--thinking "$thinking")

  # Resume an earlier Vibe session for the same task when one exists; otherwise start with a deterministic UUID5.
  local sid="" resume=0
  if [ -d "$state/runs" ]; then
    sid=$(python3 -I - "$state/runs" <<'PY'
import glob, json, os, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], "run-*.events.jsonl")), key=os.path.getmtime, reverse=True)
for path in files:
    try:
        with open(path, errors="replace") as f:
            for line in f:
                if '"sessionId"' not in line:
                    continue
                ev = json.loads(line)
                s = ev.get("sessionId")
                if isinstance(s, str) and s:
                    print(s)
                    raise SystemExit(0)
    except Exception:
        continue
PY
    ) || sid=""
  fi
  if [ -n "$sid" ]; then
    resume=1
    extra+=(--resume "$sid")
  else
    sid=$(python3 -I -c 'import sys,uuid; print(uuid.uuid5(uuid.NAMESPACE_DNS, "orchestra:" + sys.argv[1]))' "$task")
    extra+=(--session-id "$sid")
  fi

  local out_dir="$state/vibe-out"
  # Wrap vibe so we emit one summary line from export.json (usage/cost/model) on exit, including SIGTERM.
  local runner
  runner='
    vibe_bin=$1; out_dir=$2; shift 2
    mkdir -p "$out_dir"
    rm -f "$out_dir/export.json"
    "$vibe_bin" --workdir "$PWD" "$@" &
    child=$!
    trap '\''kill -TERM "$child" 2>/dev/null || true'\'' TERM INT
    rc=0
    wait "$child" || rc=$?
    if [ -f "$out_dir/export.json" ]; then
      python3 -I - "$out_dir/export.json" <<'\''PY'\''
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
    print(json.dumps({
        "type": "orchestra_vibe_summary",
        "model": (d.get("config") or {}).get("active_model") or "",
        "steps": d.get("steps") or 0,
        "usage": d.get("usage") or {},
        "cost_usd": d.get("cost_usd") or 0.0,
    }))
except Exception:
    pass
PY
    fi
    exit "$rc"
  '
  local -a vibe_args=(-p "$prompt" --output streaming --model "$model"
    --auto-approve --output-dir "$out_dir")
  if [ "$resume" = 0 ]; then
    vibe_args+=("${extra[@]}")
  else
    vibe_args+=(--resume "$sid")
  fi
  _argv=(bash -c "$runner" _ "$vibe_bin" "$out_dir" "${vibe_args[@]}")
}

harness_models_used() {
  python3 -I - "$1" <<'PY'
import json, sys
seen = set()
for line in open(sys.argv[1], errors="replace"):
    if '"orchestra_vibe_summary"' not in line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    if ev.get("type") == "orchestra_vibe_summary":
        m = ev.get("model")
        if isinstance(m, str) and m:
            seen.add(m if "/" in m else f"vibe/{m}")
print(" ".join(sorted(seen)))
PY
}

harness_usage() {
  python3 -I - "$1" <<'PY'
import json, sys
t = {"responses": 0, "input": 0, "output": 0, "cache_read": 0, "reasoning": 0, "cost": 0.0}
summary = None
for line in open(sys.argv[1], errors="replace"):
    if '"assistant"' in line or '"orchestra_vibe_summary"' in line:
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if ev.get("type") == "message" and ev.get("role") == "assistant":
            t["responses"] += 1
        elif ev.get("type") == "orchestra_vibe_summary":
            summary = ev
if isinstance(summary, dict):
    u = summary.get("usage") or {}
    t["input"] = u.get("input_tokens", 0) or 0
    t["output"] = u.get("output_tokens", 0) or 0
    t["cache_read"] = u.get("cached_input_tokens", 0) or 0
    t["cost"] = float(summary.get("cost_usd") or 0.0)
    if t["responses"] == 0 and summary.get("steps"):
        t["responses"] = int(summary["steps"])
print(json.dumps(t))
PY
}
