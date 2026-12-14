#!/usr/bin/env bash
# eval.sh <suite-dir> [profile...] — run every spec in a suite under every profile, record JSONL, compare a baseline.
#
#   examples/eval.sh examples/evals deepseek frontier xtx
#   EVAL_RUNS=2 examples/eval.sh examples/evals frontier
#   EVAL_BASELINE=old.jsonl examples/eval.sh examples/evals frontier xtx
#
# This is the regression view bench.sh does not give you: a fixed set of specs, every result appended to one JSONL,
# and a per-profile summary (pass rate, median wall time, cost, tokens). Point EVAL_BASELINE at a previous run and
# it prints the regressions: fewer passes, or a median more than 1.5x slower.
#
# Same rules as bench.sh: a fresh worktree per (spec, profile, run) from the same base commit, removed after its row
# is read unless EVAL_KEEP=1; nothing is committed, pushed or landed.
set -uo pipefail

suite=${1:?usage: eval.sh <suite-dir> [profile...]}
shift
[ -d "$suite" ] || { echo "eval: not a directory: $suite" >&2; exit 2; }
profiles=("$@")
[ ${#profiles[@]} -gt 0 ] || profiles=(deepseek frontier xtx)
runs=${EVAL_RUNS:-1}
# A suite is *.md files with at least one section heading, minus the README. A README in the suite directory is
# documentation, not a task; without this it is run as a spec and fails with exit 4.
shopt -s nullglob
specs=()
for spec in "$suite"/*.md; do
  case "$(basename "$spec")" in README*|readme*|INDEX*|index*) continue ;; esac
  grep -q '^## ' "$spec" || continue
  specs+=("$spec")
done
shopt -u nullglob
[ ${#specs[@]} -gt 0 ] || { echo "eval: no task specs in $suite (need *.md with a ## heading, README skipped)" >&2; exit 2; }
if [ "${EVAL_LIST:-0}" = 1 ]; then
  printf '%s\n' "${specs[@]}"
  exit 0
fi

repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "eval: run inside a git repository" >&2; exit 2; }
worker="$repo/bin/orchestra-worker"
[ -x "$worker" ] || worker=$(command -v orchestra-worker) || { echo "eval: cannot find the worker binary on PATH" >&2; exit 2; }
base="$(dirname "$repo")/$(basename "$repo")-worktrees"
out=${EVAL_OUT:-$repo/.orchestra/evals/$(date -u +%Y%m%dT%H%M%SZ).jsonl}
mkdir -p "$(dirname "$out")"

printf '%-10s %-24s %-3s %-44s %5s %7s %8s %8s %8s\n' profile spec run model exit secs input output cost

for p in "${profiles[@]}"; do
  for spec in "${specs[@]}"; do
    name=$(basename "$spec" .md)
    for i in $(seq 1 "$runs"); do
      task="eval-${name//[^A-Za-z0-9_-]/_}-$i"
      wt="$base/$task"
      log="/tmp/$task.log"
      git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1
      git -C "$repo" branch -D "orchestra/$task" >/dev/null 2>&1

      ORCHESTRA_MODEL_PROFILE="$p" ORCHESTRA_CHECKS="${EVAL_CHECKS:-$ORCHESTRA_CHECKS}" \
        "$worker" run "$task" --spec "$(realpath "$spec")" --local-worktree >"$log" 2>&1 || true

      python3 -I - "$p" "$name" "$i" "$wt" "$task" "$out" <<'PY'
import json, os, sys
profile, spec, run, wt, task, out = sys.argv[1:7]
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
row = {"profile": profile, "spec": spec, "run": int(run), "task": task,
       "exit": None, "secs": None, "input": None, "output": None, "cost": 0.0, "model": "?"}
if nums:
    n = max(nums)
    res = load(os.path.join(runs, "run-%d.result.json" % n))
    use = load(os.path.join(runs, "run-%d.usage.json" % n))
    row.update({"exit": res.get("exit"), "secs": res.get("secs"), "input": use.get("input"),
                "output": use.get("output"), "cost": use.get("cost") or 0.0})
    try:
        with open(os.path.join(runs, "run-%d.jsonl" % n)) as f:
            for line in f:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                msg = event.get("message") or {}
                if event.get("type") == "message_end" and msg.get("role") == "assistant" and msg.get("model"):
                    row["model"] = msg["model"]
    except OSError:
        pass
else:
    row["model"] = "(no run: %s)" % task
with open(out, "a") as f:
    f.write(json.dumps(row) + "\n")
print("%-10s %-24s %-3s %-44s %5s %7s %8s %8s %8s" % (
    profile, spec[:24], run, str(row["model"])[:44], row["exit"] if row["exit"] is not None else "-",
    row["secs"] if row["secs"] is not None else "-", row["input"] if row["input"] is not None else "-",
    row["output"] if row["output"] is not None else "-", "$%.4f" % row["cost"]))
PY

      if [ "${EVAL_KEEP:-0}" != 1 ]; then
        git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1
        git -C "$repo" branch -D "orchestra/$task" >/dev/null 2>&1
      fi
    done
  done
done

echo
echo "results: $out"
python3 -I - "$out" "${EVAL_BASELINE:-}" <<'PY'
import json, statistics, sys
path, baseline_path = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else ""
rows = [json.loads(line) for line in open(path) if line.strip()]
by = {}
for r in rows:
    by.setdefault(r["profile"], []).append(r)
print("%-10s %6s %6s %7s %9s %10s" % ("profile", "tasks", "pass", "pass%", "median s", "cost"))
for profile, rs in by.items():
    passed = sum(1 for r in rs if r.get("exit") == 0)
    secs = [r["secs"] for r in rs if r.get("secs") is not None]
    cost = sum(r.get("cost") or 0 for r in rs)
    print("%-10s %6d %6d %6.0f%% %9s %10s" % (
        profile, len(rs), passed, 100.0 * passed / len(rs),
        ("%.1f" % statistics.median(secs)) if secs else "-", "$%.4f" % cost))
if not baseline_path:
    raise SystemExit(0)
try:
    old = [json.loads(line) for line in open(baseline_path) if line.strip()]
except OSError:
    print("baseline: cannot read %s" % baseline_path)
    raise SystemExit(0)
old_by = {}
for r in old:
    old_by.setdefault(r["profile"], []).append(r)
print()
for profile, rs in by.items():
    prev = old_by.get(profile)
    if not prev:
        print("baseline %s: no previous row" % profile)
        continue
    now_pass = sum(1 for r in rs if r.get("exit") == 0)
    old_pass = sum(1 for r in prev if r.get("exit") == 0)
    now_secs = [r["secs"] for r in rs if r.get("secs") is not None]
    old_secs = [r["secs"] for r in prev if r.get("secs") is not None]
    note = []
    if now_pass < old_pass:
        note.append("REGRESSION %d -> %d passes" % (old_pass, now_pass))
    if now_secs and old_secs:
        now_med, old_med = statistics.median(now_secs), statistics.median(old_secs)
        if now_med > old_med * 1.5:
            note.append("SLOWER median %.1fs -> %.1fs" % (old_med, now_med))
    print("baseline %s: %s" % (profile, "; ".join(note) if note else "no regression"))
PY