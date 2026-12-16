# shellcheck shell=bash
# Test harness: no model, no network. Emits one pi-style event naming $FAKE_MODEL and writes a report
# (FAKE_REPORT=valid|invalid|none). Settings are baked into the command because the sandbox clears the environment.
# It also reports whether the API key arrived (without printing it) and whether the key is visible in any process's
# command line inside the sandbox (it must not be).
harness_argv() {
  local -n _argv=$1; local task=$2
  _argv=(bash -c '
    task=$1 model=$2 report=$3 keyvar=$4 want=$5 compact=$6 trunc=$8   # want = sha256 of the key; never an argument
    secret=${!keyvar:-}
    printf "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"provider\":\"%s\",\"model\":\"%s\",\"usage\":{\"input\":10,\"output\":5,\"cost\":{\"total\":0.001}}}}\n" "${model%%/*}" "${model#*/}"
    # Context pressure and a tool call: real input for the compaction count and the report-missing facts.
    i=0; while [ "$i" -lt "${compact:-0}" ]; do
      printf "{\"type\":\"compaction_start\",\"reason\":\"%s\"}\n" "$([ "$i" = 0 ] && echo overflow || echo threshold)"
      i=$((i+1))
    done
    if [ "$8" != 0 ]; then
      printf "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"length\",\"provider\":\"%s\",\"model\":\"%s\",\"usage\":{\"input\":1,\"output\":1}}}\n" "${model%%/*}" "${model#*/}"
    fi
    if [ "${compact:-0}" -gt 0 ]; then
      printf "{\"type\":\"tool_execution_start\",\"toolName\":\"edit\",\"args\":{\"path\":\"lib/a.sh\"}}\n"
    fi
    if [ -n "$secret" ] && [ "$(printf %s "$secret" | sha256sum | cut -d" " -f1)" = "$want" ]; then echo "fake: key-present" >&2; fi
    if [ -n "$secret" ]; then for f in /proc/[0-9]*/cmdline; do if grep -qa -- "$secret" "$f" 2>/dev/null; then echo "fake: KEY-IN-CMDLINE $f" >&2; fi; done; fi
    for t in python3 git; do command -v "$t" >/dev/null && echo "fake: tool-$t-ok" >&2; done
    case "$report" in
      valid) printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok\",\"files_changed\":[],\"checks\":[],\"open_questions\":[]}" "$task" > .orchestra/report.json ;;
      invalid) echo "{not json" > .orchestra/report.json ;;
      # Valid JSON, wrong key names: the natural mistake, and the one issue #83 measured (T13: 14m34s of work lost).
      wrongkeys) printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok\",\"files\":[\"lib/a.sh\"],\"proof\":{\"t\":\"ok\"},\"open_questions\":[]}" "$task" > .orchestra/report.json ;;
      # A claim that contradicts its own evidence: done, with a failing check / an unmet acceptance item.
      contradict) printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok\",\"files_changed\":[],\"checks\":[{\"command\":\"./t.sh\",\"result\":\"fail\"}],\"open_questions\":[]}" "$task" > .orchestra/report.json ;;
      unmet) printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok\",\"files_changed\":[],\"checks\":[],\"open_questions\":[],\"acceptance\":[{\"item\":\"the card names the model\",\"met\":false}]}" "$task" > .orchestra/report.json ;;
    esac
    # FAKE_END=1: announce the end, then linger, so the progress follower exits before the run does (a race that
    # once aborted runs under set -e).
    if [ "$7" = 1 ]; then echo "{\"type\":\"agent_end\"}"; sleep 2; fi' fake "$task" "${FAKE_MODEL:?}" "${FAKE_REPORT:-valid}" "${ORCHESTRA_KEY_ENV:-}" "$(printf %s "${FAKE_SECRET:-}" | sha256sum | cut -d" " -f1)" "${FAKE_COMPACT:-0}" "${FAKE_END:-0}" "${FAKE_TRUNC:-0}")
}
# Event parsing is the real pi adapter's, so these tests cover it too.
# FAKE_NO_MODEL=1: a harness that answers but reports no model list. The allowlist must refuse it, not pass by silence
# (issue #78). This runs outside the sandbox, so it can read the environment directly.
harness_models_used() {
  [ "${FAKE_NO_MODEL:-0}" = 1 ] && return 0
  (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_models_used "$1")
}
harness_usage() { (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_usage "$1"); }
