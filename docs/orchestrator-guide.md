# Orchestrator guide

Instructions for the orchestrating agent (any agent: Claude Code, Codex, opencode, …). Point your agent at this file
from its instruction file (`AGENTS.md`, `CLAUDE.md`) or install the bundled skill. Read `design.md` once for the why.

## Before delegating a task
1. **Classify it**: `worker`, `split` or `orchestrator` (design.md). If unsure, it is `split`. A multi-file refactor
   in a sensitive area (auth, sessions, headers) is `split`, not `orchestrator`: you settle the invariants and the
   risky test rows, the worker makes the edits across the call sites, generated code and tests.
2. **Write the decisions down.** Every judgment call the task contains becomes a rule in the spec. For `split` tasks,
   write the required test rows (input → exact expected output) for the risky cases yourself, especially the
   negatives: what must *not* change.
3. **Make the acceptance runnable by the worker.** Name test commands and test names. Screenshots and manual steps
   are yours, listed separately as orchestrator checks.
4. **Limit the scope.** Name the paths the worker may change and anything it must not touch.
5. **Scout it** (anything bigger than a few files): `orchestra-worker scout <id> --spec <draft>`. A read-only worker
   (the checkout is mounted read-only) checks the draft against the code: where each named thing really lives, the
   files and tests the spec missed, the pattern to copy, whether the acceptance commands run, and the size. It costs
   cents and ends with an "add to the spec" block you can paste. You still decide what goes in; the scout only
   reports. In the first production pilot most open questions were a spec pointing at the wrong file, which is
   exactly what this catches.
6. **Read the board.** Before a wave, `orchestra-worker board status` is one compact call (the forge when configured,
   else a local scan; a forge failure falls back to local with a warning). For visual tasks, open a task's Context
   artifact link to see its referenced wireframes; the spec, rules and lessons stay in the spec file and context
   bundle.

## Launching
```sh
orchestra-worker run <task-id> --spec path/to/spec.md            # first run
orchestra-worker run <task-id> --feedback review.md              # next round, same session
orchestra-worker summary <task-id>                               # status, report and cost so far
orchestra-worker status [--json]                                  # what is running now, and what died silently
```
The worker gets `.orchestra/context.md` (scout: `/home/worker/context.md`) automatically: architecture hard rules,
the decisions the spec cites (D#/V#), the last 20 lessons and the scout findings, capped at about 6 KB, materialized
host-side. Workers read it with the spec; no credentials or network enter the sandbox. Re-run
`orchestra-worker board sync` after refining a spec so its forge issue and, for visual tasks, its context artifact
stay current.
A first run from a spec in the tasks directory (`ORCHESTRA_TASKS_DIR`, with front matter) runs `orchestra-task lint`
on it before anything is spent, and refuses (exit 2) when lint fails; `--skip-lint` overrides. `scout` only warns.
When `ORCHESTRA_WORKTREE_CMD` pushes a claim branch you may not push yet, `run --local-worktree` (or
`ORCHESTRA_WORKTREE_LOCAL=1`) creates a plain local worktree instead; the push waits for `land`. Never fall back to a
hand-made `git worktree add`: it skips lint and the worker.

**Inside herdr** (https://herdr.dev, `HERDR_ENV=1`), `run` and `scout` open a small pane below yours with
`orchestra-worker watch <task>` that closes itself when the run ends, and show a herdr notification with the exit.
herdr is optional: outside a herdr pane nothing changes, and a herdr failure never changes an exit code.
`ORCHESTRA_HERDR=notify` keeps only the notification, `off` turns both off. Do not open your own watch pane.

Guides load a piece at a time: `orchestra-worker guide --list`, `guide <name> --toc`, `guide <name> --section <n>`,
or `--cat` for the whole text (pi: the `orchestra_guide` tool). They print text, so a harness that guards paths
outside its workspace never has to read the skill's symlink target. The skill you installed carries the same three
things a run needs to name — model profile, lane, fallback — in one section before its launch step; this guide is the
long form.

Before a first run, `run` compares the worktree with `ORCHESTRA_BASE`: a worktree with no work yet is rebased onto
it automatically, while one with work is refused (exit 2) when the task's spec changed on the base, so the worker
cannot silently read an old spec. Pass `--allow-stale` to go ahead against the older code instead. `--feedback`
rounds skip the check.
Run it as a background command if your agent supports that, so you are notified when it exits, and keep 2-3 workers
going at most: your review is the bottleneck. Each run is capped by `ORCHESTRA_TIMEOUT`.

A run prints one line per tool call while it works (`T41 03:12 #14 edit internal/web/layout.templ`), a `quiet for`
line when nothing happened for a minute, and a card when it ends: exit meaning, time, the **model that answered**, cost,
blocking questions first. The model is what replied, not the profile you asked for, so a run that fell back to another
model says so on the card: the model field changes and a `fallback  from <profile> (exit N)` line names the attempt it
replaced. The scout card carries the same two fields. You do not need to read that output while it runs; the person
watching does. When it ends, read only the card
(`sed -n '/^── /,$p' <output>`), or go straight to `review`: the progress lines would cost you tokens for nothing. `ORCHESTRA_PROGRESS=0` turns the
lines off.

Before the run starts, it can refuse (exit 2): **the task is already running** (two runs would share one worktree,
session and report), or **the worktree is stale**: the spec changed on the base since the worktree was made and the
worktree already has work, so the worker would read the old spec. Rebase it, or pass `--allow-stale` when the old
spec is what you want. A worktree with no work yet is simply rebased.

**Call limit.** `ORCHESTRA_MAX_CALLS=60` stops a run after that many tool calls: exit 5, same kill path. **This is the
cap that works on a free lane** — every local run costs `$0.0000`, so `ORCHESTRA_MAX_COST` can never trip there and a
looping worker would run to the timeout. The card names which cap fired (`OVER CALL LIMIT` vs `OVER BUDGET`). Claude
Code's headless runs take a turn limit for the same reason.

**Loop guard.** `ORCHESTRA_LOOP_TURNS=20` (default; 0 disables) stops a worker that spends that many consecutive turns
reading the same one or two files with no `edit`/`write` in between — measured on a real run that walked one file line
by line with `grep | sed -n` for 116 turns, burning ~7M cache-read context tokens and needing two compactions. Exit 5,
same kill path; the card says `LOOPING`.

**Budget.** `ORCHESTRA_MAX_COST=0.50` (dollars per run) stops a run whose responses add up to more: exit 5, and the
card says `OVER BUDGET`. It is the guard against a looping worker; the timeout only bounds time. Stopping
`orchestra-worker` itself (Ctrl-C, or your agent stopping the background command) stops the worker too (exit 130) —
with one exception: pi's `orchestra_run` tool treats an aborted call as "this session stopped waiting", leaves the run
going and returns a card that says so, so a session replacement does not throw away ten minutes of work. Set
`ORCHESTRA_ABORT_ON_SESSION_END=1` to have the abort stop the worker as well.

## Is it still running?
`orchestra-worker status` answers that, and nothing else should be used to guess: it reads a per-run state file and
checks the pid, so a worker that was killed, OOM-ed or timeout-ed shows as **stale** rather than as a run that is
quietly still going. For a live run it also shows tool calls, cost so far and what the worker is doing now (`quiet
5m` when no event arrived for a while: a long command, or stuck). `orchestra-worker watch` is the same view, redrawn
every two seconds with each worker's last actions, for a person to keep open in a terminal. `--json` feeds editor
widgets ([examples/pi/workers.ts](../examples/pi/workers.ts)).

### Context pressure, while it runs
A cheap model's context is a budget, and spending it is visible: the progress output says
`T81 00:12 ⟳ context compacted (2, overflow) - the model hit its context limit`. `threshold` is the routine
auto-compaction; `overflow` means the model hit the wall, and it is printed even with `ORCHESTRA_PROGRESS=0`.
The count is on the done line and in `usage.json` (`compactions`, `compaction_reasons`). Repeated overflows predict
the failure this exists for: a real 4-file task made 68 tool calls, compacted 14 times, wrote every file and never
wrote the report. When you see that climbing, the answer is a smaller task or a tighter context bundle
(`.orchestra/context.md`), not a longer timeout. `orchestra-task lint` warns about it before the run: L12 counts
`Owns` (never `Touches`) and says a task over three paths is likely two tasks.

## Before a batch
`orchestra-worker doctor --probe` makes one real turn per model — the profile's and its fallback's — and fails if the
provider answers with a different model or refuses it. That is the case a run cannot tell apart from a bad lane: a
renamed alias and an unloaded lane both look like a failed first turn, and the fallback would quietly move every run to
the other model. Costs two small requests; run it when a lane, key or model list changed, not on every run.

## A lane per run
On a host with one GPU serving several models, a profile may name its lane: `ORCHESTRA_LANE=coder` in the profile, or
`--lane gemma` for one run. `run` and `scout` resolve it on the workstation before anything is created — the worker
sandbox has no kubectl, no kubeconfig and no `~/.config/bakuran` — by running `ORCHESTRA_LANE_CMD <lane>`, which must
block until the alias answers. A lane that never comes up stops the run with the lane's own message and no worktree.

A lane that already holds the model is re-verified, not switched, and `--dry-run` reports the decision without
touching the GPU. A lane switch evicts whatever was loaded: that is an ops action, and the orchestrator decides it.

## Reviewing a finished run
Exit codes: `0` ran and reported · `3` a disallowed model answered, or the harness named no model: discard the run ·
`4` no valid report, or a report that contradicts its own evidence · **`6` claimed done and the spec's own proofs fail** ·
`124` timed out · other: the harness failed (read `.orchestra/runs/run-N.err`).

**A claim is tested, not taken.** Three gates run before you ever read the report, all from
[GVS5H](https://arxiv.org/abs/2608.26480)'s finding that the tests must override the manager's "done":
- `status: done` with a **failing check** or an **unmet acceptance item** in the same report is refused (exit 4). A
  claim that contradicts its own evidence is not a claim.
- `status: done` runs the spec's **`proof:` commands** on the worktree the moment the worker exits (exit 6 on failure).
  Rows are recorded exactly as `prove` records them, so a later `prove` skips them for that tree — the work moves
  earlier, it is not done twice. `ORCHESTRA_RUN_PROOF=0` skips the gate; the repository gate still runs at `prove`/`land`.
- A feedback round whose **worktree tree is identical** to the previous round's prints `NO PROGRESS` on the card. No
  progress is a fact, not a judgment: finish it yourself or change the approach, do not spend a third round on it.

Two facts the card now carries that used to be invisible: **`truncated N turn(s)`** (a turn hit the output limit and
lost work — prefer a smaller task or a different approach over another round of the same) and **`N compactions`**.
The worker also keeps a **ledger**, `.orchestra/notes.md`: rewritten whole each round, ~800 words, deleting what is
superseded or disproven. It is bundled first into the next round's `context.md`, so a continuing round reads what the
last one found instead of re-deriving it.

**Exit 4 has two cases, and they need different answers.** `finished, no report` means the run exited normally and
skipped the report: the work is usually in the worktree, and `review` prints the tool calls, files touched, compactions
and last action it derived from the log, plus `recover: read .orchestra/checklist.md`. That checklist was built from the
spec's acceptance items *before* the harness started, so it survives the compaction that ate the instruction; read it,
look at the diff, and send `--feedback` for what is left rather than re-running the whole task. `no valid report` without
that line means the report was written and is not valid JSON, or the run died — `orchestra-worker status` tells you which.
Never read a missing report as "the worker did nothing": the artifacts differ, and one `ls` says which case you are in.

If the exit is one a different model could fix (`124`, `4`, a harness error) and `ORCHESTRA_FALLBACK_PROFILE` is set,
that is the exit of the **first** attempt: the card after it names the attempt it replaced, and the run that matters is
the next one (`run 2`), because the retry continues in the same worktree. A budget stop, a policy stop and Ctrl-C
never retry, so those exits are final.

Then, in this order:
1. `orchestra-worker review <task>`: one screen with how the run ended, **blocking** questions (decide each one),
   **assumed** calls (skim: small choices the worker made where the spec was silent), files changed **outside** the
   spec's Owns/Touches, the worker's claimed checks, which proofs hold for this exact code, and a ranked diff stat.
   Start here instead of reading the report, the diff and the proofs separately. When a prove passed, it also shows
   a `candidate:` line (the run, base and tree the proofs bound to). If you changed the worktree yourself, or
   rebased it, it adds `candidate drift:` with the stat of the difference, so you see exactly what moved since the
   proof ([docs/proofs.md](proofs.md)).
2. Read the whole diff: `orchestra-worker diff <task>` (generated files appear only in the stat). Every file the
   review listed as outside the paths needs a reason.
3. Run the checks yourself: `orchestra-worker prove <task>`. Do not reuse the worker's results: its report is a
   claim, a proof is evidence ([docs/proofs.md](proofs.md)).
4. **Probe.** For anything touching data, privacy, security or money, write a throwaway test with your own inputs,
   especially ones the worker's tests don't cover, and look at the actual outputs. This is where bugs are found.
5. Decide: land it, fix a small decided issue yourself, or send feedback.

## Writing feedback
Concrete beats general. Give a table of failing cases (input, the worker's output, the required output), the rule
that makes them fail, and the test rows to add. Keep the rules you set non-negotiable ("always", "never") where they
protect data. After about three rounds, take the task over.

## Landing
Land only a reviewed task: `review` shows no unanswered BLOCKING question, a reason for every file outside the
task's paths, and a `candidate:` line from a passing prove (on `candidate drift:`, prove again first). Never push by
hand, never force the base, never `git reset --soft` from a stale worktree. Afterwards set the task's `status: done`,
run `orchestra-worker board sync` to close the forge issue (when the forge layer is on), and report the commit or
pull request, the proofs, the rounds and the cost.

Workers cannot commit. `orchestra-worker land <task>` does it for you: it commits what is left, rebases onto
`ORCHESTRA_BASE`, squashes (claim and wip commits are dropped; a message written on the branch is kept), proves the
result, and pushes with `ORCHESTRA_PUSH_CMD` only if every check passes, adding `Proof:` trailers. If the worktree
changed since the last proof, it prints `candidate drift:` with the stat before it re-proves, and the fresh proof is
what counts. Record the task's cost from `orchestra-worker summary` if you track it.

**Protected base branch** (pull requests required): `orchestra-worker land <task> --pr`, or `ORCHESTRA_LAND=pr`.
Everything up to the proven, squashed commit is the same; then it pushes that commit to `orchestra/<task>`
(`ORCHESTRA_PR_BRANCH`) and opens a pull request with `ORCHESTRA_PR_CMD` (default: `gh pr create` when `gh` is
installed; `none` to only push). Placeholders `{branch}`, `{base}`, `{title}`, `{body}` expand as variables, so put
them in double quotes; a title is data, never code.

**Local base** (an integration branch, or a forge you cannot reach yet): set `ORCHESTRA_BASE` to the local branch
name (`plan/x` counts as local when `plan` is not a configured remote). `land` then skips the fetch, rebases, squashes
and proves as usual, and moves the branch with a compare-and-swap: if the branch moved while proving, it rebases and
proves again. When the branch is checked out somewhere, that checkout is fast-forwarded, and only if it has no
uncommitted changes to tracked files; otherwise land refuses and nothing moves. `--pr` is refused (there is no
remote). `doctor` says which kind of base you have. Publish the integration branch itself later, normally.

**Record what the spec missed.** `orchestra-worker lessons <task>` turns the run's blocking questions, files outside
the paths and assumptions into dated draft lines for the lessons file. Keep the ones that would change a future spec,
write the rule each one needs, and append them: `refine` applies that file to every later task. A lessons file that
stays empty means every spec gap gets rediscovered by a worker, at review time.

Worktrees of landed tasks are clutter. `orchestra-worker clean` lists them with the reason (landed, squash-landed,
dirty, running, open); `--yes` removes the landed ones with `git worktree remove` (never forced, never a branch).
Squash-merged tasks (landed through a pull request) need `--include-squashed`; a worktree with uncommitted work or a
live run is never removed. Before removing anything, `clean --yes` archives each task (runs, exit codes, cost,
questions, denied egress) to a ledger in the git directory; `orchestra-worker history` shows live and archived tasks
with their runs, tokens and cost, and the project's total spend.

## Setup check
`orchestra-worker doctor` before the first run in a repository, and whenever runs fail in odd ways: config files,
model and allowlist, harness, sandbox (and whether private network namespaces work, for `ORCHESTRA_EGRESS_ALLOW`),
the key (length and fingerprint only, never the value), base, gate, dev environment, bind mounts, budget and stale
run state. It also echoes the board and context-artifact config. `ORCHESTRA_BOARD=off` (user config, a model-profile
case block, the repository's `.orchestra/config.env` or the environment) turns the forge layer off and keeps the local
markdown board. It exits 1 on anything that would break a run.

**Squash by rebasing, never by resetting a stale worktree.** A worktree is a snapshot of when the task started; a
`git reset --soft origin/main` from it silently reverts every file that changed on `main` since. `land` rebases
first, then squashes onto the base it just rebased on, which is safe. (This happened in the first production pilot
before `land` existed: a squash reverted unrelated docs.)

## When orchestra itself is wrong
A bug in `orchestra-worker`, `orchestra-task`, a prompt, a skill or the pi extension (a crash, a wrong exit code, a
misleading message, a guard that let something through, a test that flakes) is reported where it can be fixed: an
issue on `bismigel/orchestra`. A spec gap is not an orchestra bug; it goes to the lessons file. Open the issue as
soon as you have the evidence, without asking first, then carry on with the task (work around it if you can, and say
so in the issue).

1. **Check for a duplicate**: `gh issue list --repo bismigel/orchestra --state all --search "<words>"`. If one exists,
   add your replication as a comment (`gh issue comment <n>`) instead of opening a new issue.
2. **Replicate it in a throwaway repository**, not in the user's: `git init` a temp dir, the smallest spec or command
   that shows the problem, and the fake harness (`ORCHESTRA_HARNESS=<orchestra>/tests/fixtures/fake-harness.sh`) when
   no model is needed. If it only shows in a real run, quote the commands and the relevant output lines instead.
3. **Find a possible fix**: the file and line, why it happens, and a short diff or a description of the change, with
   the test that would catch it (`tests/<suite>.sh`).
4. **Redact**: the repository is public. No secrets or tokens, no private hostnames, IPs, repository or customer
   names, personal data or file contents from the user's project. Use placeholders (`<repo>`, `example.com`).
5. **Open it**: `gh issue create --repo bismigel/orchestra --label bug --title "<what is wrong, in one line>"
   --body-file <file>`, with these parts:

~~~markdown
**What happened**
One paragraph: what you ran, what you expected, what you got.

**Replication**
orchestra <git -C <orchestra> rev-parse --short HEAD>, harness <pi version>, OS
```sh
<commands from an empty temp dir to the failure>
```
Output (trimmed): ...

**Possible fix**
`<file>:<line>`: why it happens, and the change (a short diff). Test: `tests/<suite>.sh` case "<name>".

**Workaround**
What you did meanwhile, if anything.
~~~

Tell the user the issue URL in your next message. Fixing it is a separate task (a pull request), not part of filing.

