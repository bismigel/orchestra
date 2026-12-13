#!/usr/bin/env bash
# bench.sh <spec> [profile...] — run one spec once per profile and tabulate what the end card reports.
#
#   examples/bench.sh examples/hello/spec.md deepseek frontier xtx a4500
#   BENCH_RUNS=3 examples/bench.sh examples/hello/spec.md deepseek xtx
#
# Compares a frontier model, a cheaper one and a local one on the SAME task. One run is an anecdote; three is a
# sample. A local run costs $0, so ORCHESTRA_MAX_COST never fires there - read exit, wall time and tokens instead.
# Each profile gets its own worktree (bench-<profile>-<n>) from the same base commit; it is removed after its row is
# read unless BENCH_KEEP=1. Nothing is committed, pushed or landed.
set -uo pipefail

spec=${1:?usage: bench.sh <spec> [profile...]}
shift
profiles=("$@")
[ ${#profiles[@]} -gt 0 ] || profiles=(deepseek frontier xtx)
runs=${BENCH_RUNS:-1}

repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "bench: run inside a git repository" >&2; exit 2; }
worker="$repo/bin/orchestra-worker"
[ -x "$worker" ] || worker=$(command -v orchestra-worker) || { echo "bench: orchestra-worker's binary is not on PATH" >&2; exit 2; }
spec=$(realpath "$spec")
[ -f "$spec" ] || { echo "bench: spec not found: $spec" >&2; exit 2; }
base="$(dirname "$repo")/$(basename "$repo")-worktrees"

echo "One run per profile is an ESTIMATE, not a measurement: wall time moves with machine load, and tokens move with"
echo "the model's own choices. Compare exit first, then wall time, then cost. Three runs make a sample."
echo
printf '%-10s %-3s %-44s %5s %7s %8s %8s %5s %5s %8s\n' \
  profile run model exit secs input output resp comp cost

for p in "${profiles[@]}"; do
  for i in $(seq 1 "$runs"); do
    task="bench-${p//[^A-Za-z0-9_-]/_}-$i"
    wt="$base/$task"
    log="/tmp/$task.log"
    # A previous bench run must not lend its edits to this one: same base commit every time.
    git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1
    git -C "$repo" branch -D "orchestra/$task" >/dev/null 2>&1

    # Pin the check when asked: otherwise a worker may run the whole repository gate (and a missing lint tool turns
    # a good task into exit 4). The same check must apply to every tier or the comparison is not one.
    ORCHESTRA_MODEL_PROFILE="$p" ORCHESTRA_CHECKS="${BENCH_CHECKS:-$ORCHESTRA_CHECKS}" \
      "$worker" run "$task" --spec "$spec" --local-worktree >"$log" 2>&1 || true

    python3 -I - "$p" "$i" "$wt" "$task" <<'PY'
import json, os, sys
profile, run, wt, task = sys.argv[1:5]
runs = os.path.join(wt, ".orchestra", "runs")
def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return {}
nums = []
try:
    for name in os.listdir(runs):
        if name.startswith("run-") and name.endswith(".result.json"):
            try:
                nums.append(int(name[4:-len(".result.json")]))
            except ValueError:
                pass
except OSError:
    pass
if not nums:
    print("%-10s %-3s %-44s %5s" % (profile, run, "(no run: /tmp/%s.log)" % task, "-"))
    raise SystemExit
n = max(nums)
res = load(os.path.join(runs, "run-%d.result.json" % n))
use = load(os.path.join(runs, "run-%d.usage.json" % n))
model = "?"
try:
    with open(os.path.join(runs, "run-%d.jsonl" % n)) as f:
        for line in f:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            msg = event.get("message") or {}
            if event.get("type") == "message_end" and msg.get("role") == "assistant" and msg.get("model"):
                model = msg["model"]
except OSError:
    pass
def v(key):
    value = use.get(key)
    return "-" if value is None else value
print("%-10s %-3s %-44s %5s %7s %8s %8s %5s %5s %8s" % (
    profile, run, model[:44], res.get("exit", "-"), res.get("secs", "-"),
    v("input"), v("output"), v("responses"), v("compactions"), "$%.4f" % (use.get("cost") or 0)))
PY

    if [ "${BENCH_KEEP:-0}" != 1 ]; then
      git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1
      git -C "$repo" branch -D "orchestra/$task" >/dev/null 2>&1
    fi
  done
done

echo
echo "exit 0 = the run reported; 3 = a disallowed model answered; 4 = no valid report; 6 = its own proofs failed; 124 = timeout."
echo "BENCH_KEEP=1 keeps the worktrees and /tmp/<task>.log."