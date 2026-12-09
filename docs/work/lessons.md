# Lessons

Spec gaps found in review, one line each: what the spec missed, and the rule that would have caught it.
Refining a task (`guide planning --section refine`) applies this file.

- 2026-11-25 T2: the spec said to change "the two" README phrases about history; a third occurrence (wrapped over a
  line break) existed, and the worker correctly left it alone. Rule: when a spec changes wording, give the exact
  `grep -n` that finds every occurrence (allowing for line wraps), not a count.
- 2026-11-25 T2: the worktree was made before a related PR merged, so `review` listed that PR's files as "outside
  paths" (the diff against the newer base shows them reversed). Rule: before reading OUTSIDE PATHS, check whether the
  base moved since the worktree was made; if it did, those entries are the base's changes, not the worker's.
- 2026-11-28 T4: Owns/Touches entries without backticks are not parsed as paths, so review flagged every owned file as
  outside the paths. Rule: write each Owns/Touches entry as a backticked path (`bin/orchestra-worker`).
- 2026-11-28 T4: a new check in front of `run` (pre-run lint) broke another suite whose fixture specs are minimal on
  purpose (tests/freshness.sh). Rule: a task that adds a gate to a command lists in Touches every suite that calls that
  command with a fixture spec (`grep -l 'run .*--spec' tests/*.sh`), and says how each should pass.
- 2026-11-28 T5: the spec said herdr output must never reach orchestra-worker's output, but no acceptance case
  checked it, and the worker silenced only stderr. Rule: every "never" or "must not" in Decisions gets its own
  acceptance case that would fail if it broke (here: a fake that prints a marker, and an assert the marker is absent).
- 2026-11-29 T6: the spec said "exact comma-list member" for the allowlist check, but the repo's `model_allowed`
  splits on commas AND spaces (`IFS=', '`); the worker matched the helper, not the spec's wording. Rule: a new check
  that duplicates existing semantics (allowlist membership, config paths, atomic writes) names the existing helper or
  pattern to reuse in Decisions, instead of restating it in possibly different words.
- 2026-11-29 T6: acceptance case 6 said "switch to a", but the fresh per-case fixture already defaulted to a, so the
  switch hit the already-default branch instead of the rewrite. Rule: every acceptance case that exercises a change
  states the fixture's starting state, and it must differ from the target state.
- 2026-12-06 stress test of `qwen4xtx`: my burst probe (50 requests) spent the same per-key budget the concurrent
  worker runs were being measured against, so the first post-raise result described the probe, not the lane (2 of 2 runs
  "fell back" on a budget I had already consumed; in a clean minute both were single-attempt clean). Rule: a load probe
  and the runs it validates go in separate rate windows, and a throughput or failure number is stated with the budget
  already spent beside it.
- 2026-12-06 T23: the spec's acceptance covered "the card" and the worker tested the end-of-run card; the card printed by
  `orchestra-worker summary` took a different code path (no harness adapter sourced) and printed `?` for a real run. Caught
  by running the card by hand, not by the suite. Rule: when a task changes a rendered output, its acceptance names every
  command that renders it (`run`, `summary`, `review`, the scout view) and asserts the new field from each.
- 2026-12-06 T23: the environment's global git pre-push hook breaks `tests/candidate.sh`, `tests/freshness.sh` and
  `tests/run.sh` (fixtures push to `main`); it fails identically on pristine `origin/main`. Rule: before reading a gate
  failure as the worker's, run the same suite on a clean `origin/main` worktree; record the environment override
  (`GIT_CONFIG_GLOBAL=/dev/null`) in the task report so the proof is reproducible.
- 2026-12-07 T25 attempt: the worker's own `tests/all.sh` left two progress followers spinning for hours (their harness
  never ends, and the follower only exits when told), and the load average reached 146 until they were killed. The
  follower now exits when its parent does, and the worker kills it on every exit path. Rule: a process a run spawns is
  the run's responsibility on every exit path - a timeout, a kill, a crash - and a test that starts a follower must
  assert it is gone afterwards.
- 2026-12-08 T207/T208 (easyshortlist): the sandbox HOME lived inside the worktree (`<wt>/.orchestra/home`), so their
  tree-walking size lint counted 5 314-line protobuf fixtures from the Go module cache and failed the gate with "a
  hand-written file is over budget" - true of the tree, a lie about the repository. Rule: anything a run writes that is
  not the repository's own artifact (caches, homes, downloads) lives outside the tree, because a gate is entitled to walk
  the tree it is given. T28.
