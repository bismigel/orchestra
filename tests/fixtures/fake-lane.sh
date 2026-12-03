# shellcheck shell=bash
# Test lane command: pretends to be ~/.local/bin/lane. No kubectl, no network.
#   FAKE_LANE_LOADED  the deployment with a ready replica (default llm-gemma4); "none" for nothing loaded
#   FAKE_LANE_CFG     the live-config column for that deployment (default empty: an older lane command)
#   FAKE_LANE_RC      exit code of a switch (default 0); non-zero simulates a lane that never comes up
#   FAKE_LANE_CALLS   file that records each switch (`<lane>`), so a test can assert one did or did not happen
case "${1:-status}" in
  status|"")
    if [ "${FAKE_LANE_LOADED:-llm-gemma4}" != none ]; then printf '%s 1 %s\n' "${FAKE_LANE_LOADED:-llm-gemma4}" "${FAKE_LANE_CFG:-}"; fi
    echo "gateway: up"
    exit 0 ;;
esac
if [ -n "${FAKE_LANE_CALLS:-}" ]; then printf '%s\n' "$1" >> "$FAKE_LANE_CALLS"; fi
rc=${FAKE_LANE_RC:-0}
if [ "$rc" != 0 ]; then echo "lane did not answer within ~5 min; check: kubectl -n inference get pods" >&2; exit "$rc"; fi
echo "switching to $1, waiting for the lane..."
echo "ready"
exit 0