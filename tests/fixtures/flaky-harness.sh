# shellcheck shell=bash
# Test harness that fails its first attempt and succeeds afterwards, so a fallback can be exercised end to end.
# FAKE_FAIL_CODE (default 124) is the first attempt's exit code. The event names $ORCHESTRA_MODEL — the model this
# attempt was launched with — so the two attempts are distinguishable in the event log; FAKE_REPORT_MODEL names a
# different model, which is how the model-policy exit (3) is reached. FAKE_SCOUT=1 writes a scout report into the
# worker's own home instead of a worker report into the worktree. FAKE_MARKER overrides where the "already flaked"
# marker lives: everything is baked into the command, because the sandbox clears the environment.
harness_argv() {
  local -n _argv=$1; local task=$2
  local model=${ORCHESTRA_MODEL:-fake/worker-1}
  _argv=(bash -c '
    task=${1#scout-} model=$2 code=$3 shown=$4 scout=$5 marker=$6   # scouts get "scout-<task>" as their harness id
    printf "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"provider\":\"%s\",\"model\":\"%s\",\"usage\":{\"input\":10,\"output\":5,\"cost\":{\"total\":0.001}}}}\n" "${shown%%/*}" "${shown#*/}"
    if [ ! -e "$marker" ]; then mkdir -p "$(dirname "$marker")"; : > "$marker"; exit "$code"; fi
    if [ "$scout" = 1 ]; then
      printf "{\"task\":\"%s\",\"summary\":\"ok after a fallback\",\"findings\":[]}" "$task" > "$HOME/scout.json"
    else
      printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok after a fallback\",\"files_changed\":[],\"checks\":[],\"open_questions\":[]}" "$task" > .orchestra/report.json
    fi' fake "$task" "$model" "${FAKE_FAIL_CODE:-124}" "${FAKE_REPORT_MODEL:-$model}" "${FAKE_SCOUT:-0}" "${FAKE_MARKER:-.orchestra/flaked}")
}
# Event parsing is the real pi adapter's, so the fallback tests cover it too.
harness_models_used() { (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_models_used "$1"); }
harness_usage() { (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_usage "$1"); }