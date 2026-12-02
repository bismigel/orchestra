# shellcheck shell=bash
# Test harness that fails its first attempt and succeeds afterwards, so a fallback can be exercised end to end.
# FAKE_FAIL_CODE (default 124) is the first attempt's exit code. The model named in the event is $ORCHESTRA_MODEL, the
# model this attempt was launched with, so the two attempts are distinguishable in the event log;
# FAKE_REPORT_MODEL names a different model in the event, which is how the model-policy exit (3) is reached.
harness_argv() {
  local -n _argv=$1; local task=$2
  _argv=(bash -c '
    task=$1 model=$2 code=$3 shown=$4
    printf "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"provider\":\"%s\",\"model\":\"%s\",\"usage\":{\"input\":10,\"output\":5,\"cost\":{\"total\":0.001}}}}\n" "${shown%%/*}" "${shown#*/}"
    if [ ! -e .orchestra/flaked ]; then : > .orchestra/flaked; exit "$code"; fi
    printf "{\"task\":\"%s\",\"status\":\"done\",\"summary\":\"ok after a fallback\",\"files_changed\":[],\"checks\":[],\"open_questions\":[]}" "$task" > .orchestra/report.json' \
    fake "$task" "${ORCHESTRA_MODEL:-fake/worker-1}" "${FAKE_FAIL_CODE:-124}" "${FAKE_REPORT_MODEL:-${ORCHESTRA_MODEL:-fake/worker-1}}")
}
# Event parsing is the real pi adapter's, so the fallback tests cover it too.
harness_models_used() { (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_models_used "$1"); }
harness_usage() { (. "$ORCHESTRA_TEST_ROOT/lib/harness/pi.sh"; harness_usage "$1"); }