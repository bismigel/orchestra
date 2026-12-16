#!/usr/bin/env python3
"""Build the run's checklist from the spec, before the harness starts.

A worker's context is compacted away; a file is not. Two real runs on one lane in one evening: a 4-file task made 91 tool
calls, compacted 8 times, wrote nothing and died; another wrote every file, compacted 14 times, and never wrote the report
- `report.json` appears 19 times in its log, so it knew. The instruction survived in the prompt and not in the run, because
by the end the only copy of "what is left" was inside a context that had been summarised away.

Asking the model to create the checklist has the same weakness as asking it to write the report: it is an instruction that
can be compacted away before it is carried out. So the wrapper builds the file from the spec's Acceptance section, and the
model's job shrinks to ticking a line. The file exists even if the model never reads the prompt.

  checklist.py <spec.md> <out.md> [spec-path-as-the-worker-sees-it]

Never overwrites: on a feedback round the previous ticks are evidence of what was already done.
"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import task_lint  # noqa: E402  (same directory; shares the spec parser so the two cannot drift)

MAX_ITEMS = 12          # a memory aid, not a plan; more than this is an L12 signal, not a longer checklist
REPORT_STEP = "write .orchestra/report.json (valid JSON) and stop"
# The worker is told to write the report and never sees the schema: it lives in check_report (bin/orchestra-worker) and
# in docs/, neither of which the worker opens. Measured 2026-07 (jiffleyrealms T13): a complete, truthful report with
# `files`/`proof` instead of `files_changed`/`checks` was rejected as "no valid report" after 14m34s of finished work.
# The keys go in the one file the worker actually reads.
REPORT_SCHEMA = """\
```json
{
  "task": "the task id, exactly",
  "status": "done | partial | blocked",
  "summary": "one or two sentences: what changed and how you know",
  "files_changed": ["every file you changed"],
  "checks": [{"command": "what you ran", "result": "pass | fail"}],
  "open_questions": ["anything the orchestrator must decide (empty list if none)"],
  "assumptions": ["optional: calls you made that the spec did not settle"],
  "acceptance": [{"item": "the spec bullet", "met": true}]
}
```
Use those key names exactly (`files_changed`, not `files`; `checks`, not `proof`): the run is rejected as
"no valid report" and its work is not reviewed when a key is missing or the wrong type."""


def bullet_text(line):
    """The item's text without its list marker, an existing checkbox, or trailing whitespace."""
    s = re.sub(r"^\s*(?:[-*]|\d+\.)\s+", "", line)
    s = re.sub(r"^\[[ xX]\]\s*", "", s)
    return re.sub(r"\s+", " ", s).strip()


def build(spec_path, spec_label=""):
    fm, sec = task_lint.parse(spec_path)
    acc = sec.get("acceptance", "")
    items = [bullet_text(l) for l in acc.splitlines() if re.match(r"^\s*(?:[-*]|\d+\.)\s+\S", l)]
    items = [i for i in items if i]
    owns = [p for p, _ in task_lint.paths_in(sec.get("owns", ""))]
    task = fm.get("id") or os.path.basename(spec_path).split("-")[0]

    out = [f"# {task} - checklist",
           "",
           "Tick each line as you finish it. After any context compaction, re-read this file before doing anything",
           "else and resume at the first unticked line. The spec is `%s`; this file is only the steps."
           % (spec_label or "the task file named in your prompt"),
           ""]
    if owns:
        out += ["Files this task owns: " + ", ".join(f"`{p}`" for p in owns[:8]), ""]
    shown = items[:MAX_ITEMS]
    for i in shown:
        out.append(f"- [ ] {i[:160]}")
    if len(items) > MAX_ITEMS:
        out.append(f"- [ ] ... {len(items) - MAX_ITEMS} more acceptance items in `.orchestra/spec.md` (read them)")
    out += ["", REPORT_SCHEMA, ""]
    out.append(f"- [ ] {REPORT_STEP}")
    return "\n".join(out) + "\n", len(items)


def main(argv):
    if len(argv) not in (3, 4):
        sys.stderr.write("usage: checklist.py <spec.md> <out.md> [spec-path]\n")
        return 2
    spec_path, out_path = argv[1], argv[2]
    spec_label = argv[3] if len(argv) == 4 else ""
    if os.path.exists(out_path):
        sys.stderr.write(f"checklist: keeping the existing {out_path} (its ticks are evidence)\n")
        return 0
    try:
        text, n = build(spec_path, spec_label)
    except OSError as e:
        sys.stderr.write(f"checklist: cannot read {spec_path}: {e}\n")
        return 1
    if n == 0:
        sys.stderr.write("checklist: the spec has no acceptance bullets; wrote the report step only\n")
    try:
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(text)
    except OSError as e:
        sys.stderr.write(f"checklist: cannot write {out_path}: {e}\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))