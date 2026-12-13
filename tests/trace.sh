#!/usr/bin/env bash
# trace: the worker tracing switch writes the user config, and the harness only loads the extension when a backend
# is on. Offline, no model calls, no collector.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
W="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export XDG_CONFIG_HOME="$TMP/cfg"
for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
mkdir -p "$XDG_CONFIG_HOME/orchestra"
CONF="$XDG_CONFIG_HOME/orchestra/config.env"
printf 'ORCHESTRA_MODEL=fake/worker-1\nORCHESTRA_ALLOWED_MODELS=fake/worker-1\n' > "$CONF"
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

REPO="$TMP/repo"; git init -q "$REPO"; cd "$REPO" || exit 1

out=$("$W" trace --json 2>/dev/null)
python3 -I - "$out" <<'PY' && ok "trace defaults to off" || bad "trace default: $out"
import json, sys
d = json.loads(sys.argv[1])
assert d["backend"] == "off" and d["endpoint"] == "", d
PY

"$W" trace langfuse >/dev/null 2>&1
grep -qx 'ORCHESTRA_TRACE_BACKEND=langfuse' "$CONF" && ok "trace langfuse writes the backend" || bad "backend not written"
grep -qx 'ORCHESTRA_TRACE_ENDPOINT=http://127.0.0.1:4320' "$CONF" && ok "trace langfuse writes the direct collector port" || bad "endpoint not written"
out=$("$W" trace 2>/dev/null)
grep -q '^trace: langfuse -> http://127.0.0.1:4320$' <<<"$out" && ok "trace shows the current backend and endpoint" || bad "trace output: $out"

"$W" trace estate >/dev/null 2>&1
grep -qx 'ORCHESTRA_TRACE_ENDPOINT=http://127.0.0.1:4318' "$CONF" && ok "estate uses the forwarder port" || bad "estate port wrong"

"$W" trace off >/dev/null 2>&1
grep -qx 'ORCHESTRA_TRACE_BACKEND=off' "$CONF" && grep -qx 'ORCHESTRA_TRACE_ENDPOINT=' "$CONF" \
  && ok "trace off clears the endpoint" || bad "off did not clear"

out=$("$W" trace bogus 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "unknown trace backend" <<<"$out" && ok "an unknown backend is a usage error" \
  || bad "unknown backend rc $rc: $out"

# The harness gate: an extension path alone is not enough; the backend must be on.
mkdir -p "$TMP/bin"; printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/pi"; chmod +x "$TMP/bin/pi"
( die() { echo "$*"; exit 2; }; PATH="$TMP/bin:$PATH"; . "$ROOT/lib/harness/pi.sh"
  export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_THINKING=off ORCHESTRA_TRACE_EXT=/x/t.js ORCHESTRA_TRACE_BACKEND=off
  argv=(); harness_argv argv t /tmp/s "p"
  case " ${argv[*]} " in *" -e "*) exit 1 ;; *) exit 0 ;; esac ) \
  && ok "backend off loads no extension even with a path set" || bad "extension loaded while off"
( die() { echo "$*"; exit 2; }; PATH="$TMP/bin:$PATH"; . "$ROOT/lib/harness/pi.sh"
  export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_THINKING=off ORCHESTRA_TRACE_EXT=/x/t.js ORCHESTRA_TRACE_BACKEND=langfuse
  argv=(); harness_argv argv t /tmp/s "p"
  case " ${argv[*]} " in *" -e /x/t.js "*) exit 0 ;; *) exit 1 ;; esac ) \
  && ok "backend on loads the extension" || bad "extension not loaded"

printf 'trace: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]