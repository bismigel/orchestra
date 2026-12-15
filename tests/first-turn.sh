#!/usr/bin/env bash
# first-turn: the pure retry decision for #85. A provider 400 OR 500 that names enable_thinking/reasoning_effort at
# the first turn is the only thing that may retry with thinking off; a tool run, an unrelated 400 and a 5xx that does
# not name the setting may not. The 500 half is the A4500 lane, which forces enable_thinking=false and raises inside
# its chat template (measured 2026-12-15).
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
classify() { python3 -I "$ROOT/lib/provider_error.py" "$1"; }
fields() { cut -f"$2" <<<"$1"; }

msg='Jinja Exception: Conflicting thinking settings: enable_thinking=false with reasoning_effort=low'
python3 -I - "$TMP/think.jsonl" "$msg" <<'PY'
import json, sys
path, msg = sys.argv[1:]
json.dump({"type": "message_end", "message": {"role": "assistant", "provider": "malunggay-ai",
           "model": "qwen4", "stopReason": "error", "errorMessage": "400 Bad Request: " + msg}},
          open(path, "w"))
PY
out=$(classify "$TMP/think.jsonl")
[ "$(fields "$out" 1)" = 400 ] && [ "$(fields "$out" 2)" = 1 ] && ok "a 400 naming the thinking conflict retries" \
  || bad "thinking conflict not classified: $out"

python3 -I - "$TMP/other.jsonl" <<'PY'
import json, sys
json.dump({"type": "message_end", "message": {"role": "assistant", "stopReason": "error",
           "errorMessage": "400 Bad Request: invalid tool schema"}}, open(sys.argv[1], "w"))
PY
out=$(classify "$TMP/other.jsonl")
[ "$(fields "$out" 1)" = 400 ] && [ "$(fields "$out" 2)" = 0 ] && ok "an unrelated 400 does not retry" \
  || bad "unrelated 400 classified as conflict: $out"

python3 -I - "$TMP/five.jsonl" "$msg" <<'PY'
import json, sys
json.dump({"type": "message_end", "message": {"role": "assistant", "stopReason": "error",
           "errorMessage": "500 Internal Server Error: " + sys.argv[2]}}, open(sys.argv[1], "w"))
PY
out=$(classify "$TMP/five.jsonl")
[ "$(fields "$out" 1)" = 500 ] && [ "$(fields "$out" 2)" = 1 ] \
  && ok "a 500 naming the thinking conflict retries (a lane that forces enable_thinking=false)" \
  || bad "500 thinking conflict not classified: $out"

python3 -I - "$TMP/five-other.jsonl" <<'PY'
import json, sys
json.dump({"type": "message_end", "message": {"role": "assistant", "stopReason": "error",
           "errorMessage": "500 Internal Server Error: CUDA error: out of memory"}}, open(sys.argv[1], "w"))
PY
out=$(classify "$TMP/five-other.jsonl")
[ "$(fields "$out" 1)" = 500 ] && [ "$(fields "$out" 2)" = 0 ] && ok "an unrelated 500 does not retry" \
  || bad "unrelated 500 classified as conflict: $out"

python3 -I - "$TMP/tool.jsonl" "$msg" <<'PY'
import json, sys
with open(sys.argv[1], "w") as f:
    json.dump({"type": "tool_execution_start", "toolName": "bash"}, f); f.write("\n")
    json.dump({"type": "message_end", "message": {"role": "assistant", "stopReason": "error",
               "errorMessage": "400 Bad Request: " + sys.argv[2]}}, f)
PY
out=$(classify "$TMP/tool.jsonl")
[ -z "$out" ] && ok "a run that already used a tool is not a first-turn death" || bad "tool run classified: $out"

python3 -I - "$TMP/neterr.jsonl" <<'PY'
import json, sys
json.dump({"type": "message_end", "message": {"role": "assistant", "stopReason": "error",
           "errorMessage": "Connection error.: unable to get local issuer certificate"}}, open(sys.argv[1], "w"))
PY
out=$(classify "$TMP/neterr.jsonl")
[ "$(fields "$out" 1)" = "" ] && [ "$(fields "$out" 2)" = 0 ] && ok "a transport error is reported but not retried" \
  || bad "transport error classified: $out"

printf 'first-turn: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]