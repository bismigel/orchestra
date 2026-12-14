#!/usr/bin/env bash
# Start the host forwarder to the estate collector. The worker posts OTLP to 127.0.0.1:4318 with no credential; this
# adds the estate's Basic auth and forwards to the LAN collector. Nothing is printed; the token stays in this process.
#
#   examples/tracing/run-estate-forwarder.sh
#   ESTATE_OTLP_BASE=http://192.168.10.87:4318 examples/tracing/run-estate-forwarder.sh
#
# BWS access: $BWS_ACCESS_TOKEN, or ~/.config/bws/access-token. The item is `otel-ingest-token`; the value is either
# the token or a JSON object with a `token` field. That token is NOT the Langfuse secret.
set -euo pipefail

if [ -z "${BWS_ACCESS_TOKEN:-}" ]; then
  BWS_ACCESS_TOKEN=$(cat "${HOME}/.config/bws/access-token")
  export BWS_ACCESS_TOKEN
fi
id=$(bws secret list --output json | python3 -c '
import json, sys
for s in json.load(sys.stdin):
    if s.get("key") == "otel-ingest-token":
        print(s["id"]); break')
[ -n "$id" ] || { echo "no BWS item named otel-ingest-token" >&2; exit 2; }
token=$(bws secret get "$id" --output json | python3 -c '
import json, sys
v = json.load(sys.stdin).get("value", "")
try:
    print(json.loads(v).get("token", v))
except Exception:
    print(v)')
[ -n "$token" ] || { echo "otel-ingest-token is empty" >&2; exit 2; }
export OTEL_AUTH_HEADER="Basic $(printf '%s' "orchestra:${token}" | base64 -w0)"
export ESTATE_OTLP_BASE="${ESTATE_OTLP_BASE:-http://192.168.10.87:4318}"

exec nix run nixpkgs#opentelemetry-collector-contrib -- --config "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/collector-estate.yaml"
