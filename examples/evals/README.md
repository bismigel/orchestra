# A starter eval suite

Each `*.md` with a `##` heading is one task spec (this README is skipped). `examples/eval.sh` runs every spec under every profile and records one JSONL row
per run, so the suite can answer "did this model/lane change make us worse?" rather than "did this one run work?".

```sh
examples/eval.sh examples/evals deepseek frontier xtx
EVAL_RUNS=2 examples/eval.sh examples/evals frontier
EVAL_BASELINE=.orchestra/evals/<previous>.jsonl examples/eval.sh examples/evals frontier xtx
```

- Keep the set **fixed and small** (5–20 specs). A suite that changes every week cannot show a regression.
- `hello.md` is the bundled smoke test. Add real tasks from your repository's `docs/work/tasks` — the ones with a
  clear `Owns` and an acceptance command — and leave out the ones that need secrets or a live service.
- Rows are written to `.orchestra/evals/<utc>.jsonl` unless `EVAL_OUT` says otherwise; `EVAL_KEEP=1` keeps the
  worktrees for inspection.
