---
name: orchestra
description: Orchestrate cheap worker agents (orchestra-worker) on well-specified coding tasks. Use when the user asks to delegate, "run a worker", "send it to DeepSeek/the workers", work a task board with workers, or review a worker's run. Claude decides and reviews; workers only implement settled specs.
---

# orchestra: you decide, workers type

You are the orchestrator. Workers are cheap models running `orchestra-worker` in a sandbox; they implement settled
specs and never commit. This page is the loop. Details load on demand, one section at a time:
`orchestra-worker guide --list`, then `guide <name> --toc` and `guide <name> --section <n>` (in pi: the
`orchestra_guide` tool). Never `read` a guide by path outside the workspace. New repository or anything odd:
`orchestra-worker doctor` first; `orchestra-worker source` says which commit the installed copy is.

**Before you launch, three things a run needs to name.** *Model*: `orchestra-worker profile list` shows the profiles
(the active one is marked `*`) and `orchestra-worker profile <name>` switches the default; for one run use
`ORCHESTRA_MODEL_PROFILE=<name> orchestra-worker run …` (in pi: the `profile` parameter on `orchestra_run`, or
`/workermodel`), which is one run, not a switch. *Tracing*: `orchestra-worker trace [off|langfuse|langsmith|both]`
(in pi: `/traces`) picks a collector for worker traces; off by default, and it does not change the run. *Lane*: a profile may name `ORCHESTRA_LANE=<lane>`, and `--lane`
overrides it for one run. Switching lanes is an ops action on the workstation: ask for a lane with `--lane`, never run
the lane command yourself, it evicts a model.
*Fallback*: on `timeout` (124), `no-report` (4) or a harness error the run is retried once
on `ORCHESTRA_FALLBACK_PROFILE` in the same worktree; a budget stop, a model-policy stop, a usage error and Ctrl-C are
decisions and never retry. The card names the model that answered and the attempt a fallback replaced, so a retry is
never silent. `orchestra-worker judge <id>` runs one read-only reviewer on `ORCHESTRA_JUDGE_PROFILE` (default `frontier`) or through agy (`--backend agy --model claude-opus-5-5|gemini-4-neon`, in pi: `/judgemodel`) over the
spec, report and diff — advisory, not a gate; use it for security, migrations and broad multi-file changes.
`orchestra-worker doctor --probe` exists for the one failure a run cannot tell apart from a bad lane: a
provider that answers with a different model than you asked for (renamed, removed, not allowed for the key) — the only
proof is *which* model answered, so probe it when a lane, key or model list changed.

1. **Classify**: `worker` (the spec settles everything) · `split` (you write the judgment-heavy rules and the risky
   test rows, or the core; the worker does the rest) · `orchestrator` (do it yourself). If unsure: `split`. Data,
   privacy, auth, money, contracts, schema and security are never left to a worker's judgment, but a multi-file
   refactor in such an area is still `split`. Several native edits in a row on source files means you skipped the
   spec.
2. **Spec**: goal, Owns/Touches paths, decisions, acceptance the worker can run with `proof:` lines, out of scope.
   Write the risky test rows yourself, negatives included. **A task's file count is a context budget**: the lint's L12
   warns above two `Owns` paths and louder above three (`Touches` is not counted) — a cheap model that must read four
   unrelated areas before it may write compacts its context away and stops writing. Split it, or tighten what it must
   read (`.orchestra/context.md`, line ranges instead of whole files). Beyond a few files, scout the draft first:
   `orchestra-worker scout <id> --spec <draft>` (read-only, cents). Then `orchestra-task lint <id> --strict`.
3. **Launch** in the background: `orchestra-worker run <id> --spec <file>` (later rounds: `--feedback <file>`). At
   most 2-3 workers. Model, key and sandbox come from config: never put a key on the command line. Read only the
   end card (`sed -n '/^── /,$p' <log>`). Exit 2 = refused (lint failed, already running, or a stale spec:
   `--allow-stale` if intended); exit 5 = over `ORCHESTRA_MAX_COST`, find out why first.
   If the worktree command would push a branch you may not push yet: `run --local-worktree`.
   `orchestra-worker status` shows what is running; `orchestra-worker board status` is the cheap read of the board.
   **Context pressure is visible while it runs**: `⟳ context compacted (2, overflow)` in the progress output means the
   model hit its context limit (`threshold` is routine). Repeated overflows predict a lost report — the answer is a
   smaller task, not a longer timeout.
   **Silence is not a verdict.** If a log or a tool call ends without a card, ask `orchestra-worker status`: a run that
   is really gone shows as **stale**, and one that is still going shows there too. In pi, an aborted `orchestra_run`
   leaves the worker running and returns a card saying so (`ORCHESTRA_ABORT_ON_SESSION_END=1` stops it instead).
4. **Review** every run: `orchestra-worker review <id>` (decide each **blocking** question, skim **assumed** calls,
   check files outside the paths). **Exit 4 has two cases**: `finished, no report` means the run exited and skipped the
   report — the work is in the worktree, and review prints the derived facts and points at `.orchestra/checklist.md`
   (built from the spec before the run, so it survives compaction); recover with `--feedback` for what is left, do not
   re-run the task. A missing report is never evidence that nothing was done. **A claim is tested, not taken**:
   `done` with a failing check or unmet acceptance is refused, `done` runs the spec's `proof:` commands as the worker
   exits (**exit 6 = claimed done, proofs fail** — do not land it), and a round whose worktree is identical to the last
   one prints `NO PROGRESS`: finish it yourself or change the approach, do not spend a third round. Then `orchestra-worker diff <id>`, `orchestra-worker prove <id>` (a report is a
   claim, a proof is evidence) and your own probes on anything risky. → `guide orchestrator --section review`
5. **Feedback** as a table of failing cases (input, actual, required) plus the rule; after ~3 rounds finish it
   yourself. → `guide orchestrator --section feedback`
6. **Land** a reviewed task: `orchestra-worker land <id>` (`--pr` on a protected base), then `orchestra-worker board
   sync` closes the issue. Tell the user what landed, the rounds and the cost (`orchestra-worker summary <id>`), then
   append the spec gaps from `orchestra-worker lessons <id>` to the lessons file.
   → `guide orchestrator --section landing`

**When orchestra itself is wrong** (a bug, a misleading message, a missing guard in `orchestra-worker`, a skill or the
pi extension; not a spec gap, which goes to lessons): open an issue on `bismigel/orchestra` right away, without
asking, with a replication and a possible fix. → `orchestra-worker guide orchestrator --section "orchestra itself"`

On demand, not by default: `orchestra-worker guide jev` (the `decide` second opinion), `guide ops`
(infrastructure), `guide planning` (plan and refine a board).
