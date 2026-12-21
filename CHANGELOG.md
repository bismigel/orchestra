# Changelog

## 0.8.0 (unreleased)
- **A sandbox HOME whose task worktree is gone is cache and now gets removed.** Nothing ever deleted `$XDG_CACHE_HOME/orchestra/sandbox-home/<repo>-<task>`, so 538 of them had grown to 16 G and filled `/mnt/dev` to 100%: four workers died mid-run with `ENOSPC: no space left on device` (2026-12-21). `run` now sweeps this repository's dead homes (`lib/clean.py --sweep-sandbox`), `clean` lists them as class `sandbox` and removes them with `--yes`, and the read-only Go module files inside are made writable first. A live task's home and another repository's are never touched. `tests/all.sh` also stops leaking: a suite that inherited the operator's `XDG_CACHE_HOME` wrote `repo-*`/`demo-*` homes into the real cache; it now gets a throwaway cache, one per suite.
- **Doctor refuses a CA bundle that would break a cloud model.** The jail exports `SSL_CERT_FILE=ORCHESTRA_CA_BUNDLE`, and `SSL_CERT_FILE` *replaces* the trust store instead of adding to it, so a bundle holding only the homelab gateway's CA makes every metered model answer `UNABLE_TO_GET_ISSUER_CERT_LOCALLY` before the first turn (issue #84, 2026-12-10). `doctor` now reads the bundle: for a non-local model it fails when the bundle holds no public root, and prints the certificate count either way; an unreadable bundle fails for every model. The card half of #84 was already in place and is covered by a fixture: a first-turn transport error is named on the card (`provider error: … unable to get local issuer certificate`) with "died before the first turn".
- **The checklist now carries the report schema, and a rejected report says why.** The generated `.orchestra/``checklist.md` ended at "write .orchestra/report.json (valid JSON) and stop" - the only description of the artifact the worker ever sees, while the key names live in `check_report` and `docs/`, neither of which it opens. A complete, truthful report using `files`/`proof` was therefore rejected as "no valid report" after 14m34s of finished work (jiffleyrealms T13, issue #83). The checklist now prints the schema as JSON (with the two keys a worker invents called out by name), the end card repeats `check_report`'s own message and the alias it guessed (`files` is `files_changed`), tells the reader how to recover, and no longer prints a rejected report's `status` as if it were a record.
- **`land` no longer blames the base for a refused push.** Every push failure used to print `push rejected ($ORCHESTRA_BASE moved); rebasing and proving again`, with git's own message thrown away by `>/dev/null 2>&1`, and then re-ran the gate for a retry that could not succeed. In a PR-only repository the frequent case is the pre-push hook refusing `main`: measured 2026-12-16, the operator saw "the base moved" twice and "land again when origin/main is quiet" for a push that never touched the base. The refusal now fetches the base and compares the commit: a real move still rebases and re-proves, anything else dies immediately with git's last lines and what each message means (#120).
- **A finished run wakes the orchestrator instead of leaving it stopped.** A run that outlives the tool call keeps working while the session goes idle, and nothing said it had finished, so the agent sat there until a person looked (measured 2026-12-16, several waves). The `orchestra` pi extension now watches a detached run from the call that started it: when the CLI removes the run's state file, it calls `pi.sendUserMessage` with one line (exit, meaning, duration, last error line, the next command), which starts a turn on an idle session and queues as a follow-up on a busy one. `run-N.announced` on disk makes it once per run across sessions, `session_start` adopts runs started by a session that was replaced, and a 30 s poll of `status --json` adopts runs it did not start at all (a plain `bash orchestra-worker run &`), so a run nobody is waiting for still wakes the agent; `session_shutdown` stops the watchers and the poll. `ORCHESTRA_WAKE_MS` sets the poll (default 15 s, 0 disables). Proven end to end: an idle interactive pi session woken by a timer answered on its own, and the watcher's own tests drive real files. A headless `pi -p` session cannot be woken - it has already exited, and a replaced one is adopted instead.
- **`.orchestra/context.md` always exists now, and the prompt stops sending workers after files that are not there.** The stub was written only when the board was on, so a `board=off` repository paid a tool call and an ENOENT on every single run: the 2026-12-15 Langfuse review counted **70** ENOENT reads across 100 traces, **58 of them `context.md`** in 63 traces, plus workers opening `AGENTS.md`/`CLAUDE.md` the repository does not have (the harness already loads those before the first turn). The stub now says there is no bundle, and the prompt says so too. Same review: 31 `edit`-could-not-find-the-text failures in 100 runs, so the prompt now asks for a re-read of the region after an edit in the same file. Context pressure is the other number: 14 compactions and 420k tokens in the day's 100 traces, with the heavy tasks at 130-193 tool calls.
- **A thinking conflict that arrives as a 500 also retries.** #85 retried once with `thinking=off` when the first turn was a **400** naming `enable_thinking`/`reasoning_effort`. A lane whose chat template forces `enable_thinking=false` cannot serve any thinking level, and llama.cpp raises inside the template, so the gateway reports `500 ... Jinja Exception: Conflicting thinking settings` (measured 2026-12-15 on the A4500, where `none`/`off` answer 200 and `minimal` 400s with `supported levels: low, high, xhigh`). The retry now fires for a 5xx whose body names the setting, and still not for a 5xx that does not. The `a4500` profile also pins `ORCHESTRA_THINKING=off`: that lane is thinking-off only, so our own runs never hit it. That pin only works because the shared config's global line became `${ORCHESTRA_THINKING:-low}` — as a plain `=low` it silently overwrote every profile's level (measured 2026-12-15: the a4500 profile said `off`, the run logged `thinking low` and died with the 500).
- **`qwencloud`, a provider that only lists models that answer.** pi ships `qwen-token-plan` as a snapshot of the plan's catalog, and it goes stale in both directions: it still offered `kimi-k2.5/2.6/2.7-code`, `MiniMax-M2.5`, `qwen3.6-plus` and `deepseek-v4.1-flash-1017` (all `404 model_not_found` on the plan, so a picker choice failed at the first turn) while missing `glm-5.4` and `deepseek-v4.1-flash-1214`. `pi/models.json` now defines `qwencloud` on the same base URL with the eight chat models that answer, and the `qwen`/`glm`/`qwenmax` profiles use it. `glm-5.4` refuses thinking off (`enable_thinking is restricted to True`), so that profile pins `ORCHESTRA_THINKING=high`.
- **A trace extension the sandbox cannot see no longer kills the run.** `ORCHESTRA_TRACE_EXT` names a path *inside* the jail, and pi aborts on a missing file before the first turn, so the run ended in 0s with 0 tool calls. Measured 2026-12-15: every cloud profile (deepseek, frontier, qwen, glm, qwenmax), because the worker-agent bind that carries the npm telemetry is only set on the local profiles. The extension is now dropped with a warning when no bind makes it reachable, and the cloud profiles in the example config bind the worker-agent dir like the local ones do.
- **`ORCHESTRA_LOOP_TURNS`** stops a run after N consecutive turns with no edit/write that only read the same 1-2 files (exit 5, same kill path as the caps). From the Langfuse review: T105 spent 116 consecutive bash turns on one file. `.orchestra/notes.md` is pre-created and `run` always writes a `context.md` placeholder when bundling is on, so the prompt's first reads do not hit ENOENT; the worker prompt also says not to run writing git commands in the sandbox and to pass `edit` an array of objects.
- **`ORCHESTRA_MAX_CALLS`** stops a run after N tool calls (exit 5, the same kill path as the cost cap). Adapted from
  Claude Code's headless turn limit, for a reason specific to this estate: **every local lane costs `$0.0000`**, so
  `ORCHESTRA_MAX_COST` can never trip there and a looping worker ran to the timeout. The card names which cap fired.
- **A claim is tested, not taken** (from [GVS5H](https://arxiv.org/abs/2608.26480), whose ledger-based self-orchestration
  takes a locally served Qwen3.8-27B from 66.8% to 92.4% on LiveCodeBench Hard):
  - `status: done` with a failing check or an unmet acceptance item in the same report is refused (exit 4).
  - `status: done` runs the spec's `proof:` commands the moment the worker exits; a failure is **exit 6, claimed done,
    proofs fail**. Rows are recorded as `prove` records them, so they are not run twice for the same tree.
    `ORCHESTRA_RUN_PROOF=0` skips it.
  - A feedback round whose worktree tree is identical to the previous round's prints `NO PROGRESS` on the card.
  - Truncated turns (`stopReason: length`) are counted, reported live even with progress off, and named on the card:
    work in those turns was lost.
  - The worker keeps a ledger, `.orchestra/notes.md` — rewritten whole each round, ~800 words, deleting what is
    superseded — and it is bundled first into the next round's `context.md`.
- **The same signals reach every harness.** `review` (and the artifact, and pi's `orchestra_review`) now name exit 4's two
  cases: `finished, no report` prints the tool calls, files touched, compactions and last action derived from the log, and
  points at `.orchestra/checklist.md`; an invalid report keeps its own wording. `status` and the pi widget carry live
  `compactions`, so context pressure is visible while a run is going, not only on its card. The shared skill (Claude Code
  and agy) and the orchestrator guide teach the same three things: the file-count budget, the compaction signal, and that
  a missing report is never evidence that nothing was done.
- **A run's state survives its context.** Two real runs on one lane in one evening: a 4-file task made 91 tool calls,
  compacted 8 times, wrote nothing and died; another wrote every file, compacted 14 times and never wrote the report
  (`report.json` appears 19 times in its log, so it knew). The instruction survived in the prompt and not in the run.
  Three changes, one principle — the durable parts are produced by code, and context pressure is visible:
  - `.orchestra/checklist.md` is built by the wrapper from the spec's acceptance items before the harness starts
    (`lib/checklist.py`), ending with the report step. Asking the model to create it has the same weakness as asking it
    to write the report. The prompt now says to tick it and to re-read it after any compaction. A re-run never overwrites
    it: the previous ticks are evidence.
  - Compactions are counted and reported live (`compaction_start`, which pi already forwards in `--mode json`): the
    progress line says `context compacted (3, overflow)`, the done line and `usage.json` carry the count, and an
    `overflow` speaks even with `ORCHESTRA_PROGRESS=0`. `threshold` and `overflow` are kept apart.
  - A run that exited without a report is **finished, not died**: `result.json` gets `report_missing: true` with the
    facts the log already holds (tool calls, files touched, compactions, last action) and never a guessed status, and the
    card says so and points at the checklist.
- **The profile, the lane and the fallback reach the harnesses.** Until now all three existed only in
  `orchestra-worker`: a pi-driven run could not name a model at all (it could only inherit `ORCHESTRA_MODEL_PROFILE`),
  and neither `/orchestra` command showed a lane. `orchestra_run` and `orchestra_scout` take an optional `profile`
  that is passed to the worker as `ORCHESTRA_MODEL_PROFILE` **in the child's environment only** — one run, not a
  switching the session (that is `orchestra-worker profile <name>`), and an absent parameter still lets the ambient
  default decide. The skill gains one section before its launch step: how a run's model is chosen, how a lane is
  (`ORCHESTRA_LANE` on a profile, `--lane` per run, a protected lane refused without `--evict-lane` — and refusing is
  free: no worktree, no claim), what the fallback retries (one retry on `timeout`, `no-report` or a harness error, never
  on budget, model policy, usage or Ctrl-C) and why `doctor --probe` exists (a provider that silently answers with
  another model: the only proof is which model answered). `/orchestra lane` is **read-only** in Claude Code and agy:
  it reports the profile's lane and whether it is loaded, because switching a lane evicts a model and the command that
  reads state must not be the one that evicts. `tests/pi-extension.sh` gains a stub-worker case: the profile reaches the
  child, and nothing reaches it when the parameter is absent.
- **Both end cards name the model that answered.** The run card and the scout card carry the model that actually
  replied (`── T5 · run 1 exit 0 · 3s · malunggay-ai/bakuran-qwen4-xtx · 6 responses · $0.0000`), read from the run's
  own events, and the scout card gains the `fallback  from <profile> (exit N)` line the run card already prints. A
  two-concurrent-worker stress test moved four of eight runs to another model and the scout card said nothing: with
  both models on a subscription plan the cost was `$0.0000` either way, so a silent fallback was indistinguishable
  from a clean run. The profile is what you asked for; the card now shows what answered. The model field goes on the
  header line (no new line per run) and both cards build the two fields from one place, so they cannot drift.
- **An aborted pi tool call reports instead of resolving with nothing.** `orchestra_run` and `orchestra_scout` used to
  SIGTERM the worker on abort and resolve with an empty result, which pi showed as "No result provided": no exit code, no
  card, and no way to tell *interrupted* from *no report* — a caller could wait an hour on a run that had been killed.
  Now an abort leaves the run going (the child is spawned detached) and returns a card in the usual shape: `still running
  after 0m2s (this session stopped waiting, the worker did NOT stop, pid N)`, the transcript path, the last three progress
  lines, and what to do next; `ORCHESTRA_ABORT_ON_SESSION_END=1` restores the stop, and then the card reports
  `interrupted (stopped by SIGTERM)`. An empty result can no longer be returned at all. The rule it rests on is in the
  orchestra skill, so Claude Code and agy get it too: silence is not a verdict, `orchestra-worker status` is — a run that
  is really gone shows as **stale**.
- **`doctor --probe`.** One real 1-word turn per model in the profile — the primary and the fallback's — so a model the
  provider has renamed, removed or no longer allows for the key is caught before a run instead of on its first turn. pi
  answers with its default model when a pattern matches nothing, so the probe checks *which model answered*, not the exit
  code, and prints the provider's own reason on failure (a `403 key_model_access` names the model). Off by default: it
  costs one small request per model and needs the network. A harness without a probe is a warning, not a failure. It
  skips a model whose lane is not loaded (the lane line already says so), warns instead of reporting a healthy lane for a
  profile that cannot run, and `ORCHESTRA_PROBE_TIMEOUT` (default `45s`) covers a gateway alias that answers only after
  its own bounded wait.
- **A worker profile can name its GPU lane.** `ORCHESTRA_LANE=<lane>` in a profile (or `--lane <lane>` per run,
  with the model from `ORCHESTRA_LANE_MODELS`) makes `run` and `scout` run the lane command on the **workstation**
  before the run — `lane <name>`, which blocks until the alias answers — and abort the run with the lane's own message
  if it never comes up. It never runs inside the sandbox, which has no kubectl, kubeconfig or `~/.config/bakuran`, and
  a failed switch creates no worktree, claim or state. Safety: a lane listed in `ORCHESTRA_LANE_PROTECTED` (default
  `gemma`, another product's production) is never evicted without `--evict-lane` / `ORCHESTRA_LANE_EVICT=1`, and the
  refusal names whose production it interrupts; a lane that already serves the model is simply re-verified, not
  switched. `--dry-run` decides and reports (including a blocked eviction) without switching anything, and `doctor`
  prints the lane, what is loaded now and whether eviction is allowed. New `tests/lane.sh` with a fake lane command:
  no lane on the profile calls nothing, a protected lane is refused then allowed with the flag, a lane that never
  answers stops the run before any worktree, and `--lane` takes the model from the map.
- **Scouts fall back too.** The fallback released the run claim only for `run`, so a `scout` retry died on its own
  live claim (`exec` keeps the pid) and silently never happened. `cmd_scout` now records the state dir the same way, and
  `tests/run.sh` retries a scout through the flaky harness. Found by a worker on the local lane reviewing the fallback
  code — the egress-log and `egress_stop` concerns it also raised do not apply (the log is per attempt and
  `egress_stop` already runs before the function returns).
- **One fallback attempt on another model.** `ORCHESTRA_FALLBACK_PROFILE=<profile>` retries a `run` or `scout` once
  under that profile when the attempt ends in a way another model could fix: a timeout (124), no valid report (4), or
  a harness/transport error (any other nonzero code). A budget stop (5), a model-policy stop (3), a usage error (2) and
  Ctrl-C (130) never fall back — retrying those spends money without changing the answer. `ORCHESTRA_FALLBACK_ON`
  picks the kinds (default `timeout,no-report,error`). The retry is a normal run in the same worktree, so both attempts
  stay in `history`, `run.result.json` records `fallback_from`, and the end card prints
  `fallback  from <profile> (exit <rc>)`. Empty by default: a failed run stays failed.
- **Floorplan in planning.** `guide planning` (and the `orchestra-plan` skill) now says when to use the optional
  [Floorplan](https://github.com/haydenschmitty/floorplan) skill: in Discover, a map of the code you already have
  (parts, files, endpoints in plain words, plus a health check of the usual AI-built-app holes), and after Decide a
  **blueprint** of the system the plan will build, whose open design questions become `decisions.md` rows before
  Decompose. The pack stays the source of truth, the map is never committed, and without the skill nothing changes.
- **Pick the worker model from a list.** `orchestra-worker profile list [--json]` prints every profile with the model
  it produces, marks the active one and flags a profile whose model is outside `ORCHESTRA_ALLOWED_MODELS`; it never
  runs the key command. In pi, `/workermodel` opens that list as a picker (up/down, enter switches, esc cancels) and
  completes names for `/workermodel <name>`, so switching the worker model no longer means typing an exact profile
  name. `profile` alone still shows the active profile, and `/orchestra profile` now reads the same list.
- **One shared herdr watch pane.** The herdr watch pane is now a single shared view of all running workers (auto and
  batch), reused across runs, instead of one pane per task; it closes itself when the last worker finishes and the
  next run opens a fresh one.
- **Context artifacts are opt-in for visual tasks.** `board sync` publishes a context artifact only when the task sets `artifact: visual` (or another truthy flag) or its spec references an existing `docs/plan/wireframes/*.html`; the artifact contains only those wireframes (inert, escaped `iframe`; no spec or context bundle), and a text-only task gets no artifact, no local copy and a `(not published)` Context line. `artifact: none` opts out, and a task that becomes text-only loses any stale artifact fields on the next sync.
- **Worker context bundle.** `run` and `scout` write `.orchestra/context.md` (a scout writes `/home/worker/context.md`) with the architecture hard rules, the decisions the task spec cites, the latest lessons and the scout findings, and the prompts tell the agent to read it. New `ORCHESTRA_BOARD=auto|off|forgejo|github` key (default `auto`; `off` restores the previous behaviour, with no context file).
- **Forge task board** (`orchestra-worker board sync|status|context`). `sync` mirrors each task file to one forge issue (compact body, `orchestra`/`status:`/`delegation:` labels, an optional `wave-<w>` milestone, closed when the task is done) and records issue numbers plus content hashes in the committed `docs/work/board.json`, so an unchanged re-sync makes zero forge writes; `status` reads the whole board in one issue list call (or the local files) and `context` wraps the T8 context bundle. A visual task also links one **context artifact** on the Artifact Server: the referenced wireframes as one HTML page (visual-only; the spec and context bundle are not duplicated there), published `account_required` and updated **in place** (`new_version`) so the `Context:` link is stable; `board.json` stores the URL and a context hash, so an unchanged re-sync uploads nothing and writes no issue. A publish failure only warns and falls back to the local copy. `sync --no-artifact` skips artifact work entirely. `sync` is the only forge write; local markdown stays the source of truth. New keys: `ORCHESTRA_FORGE_URL` (API origin override), `ORCHESTRA_FORGE_TOKEN_CMD` (prints the token; never stored or printed; GitHub defaults to `gh auth token`) and `ORCHESTRA_BOARD_REPO` (owner/repo override). Forgejo has no projects API, so the board is issues + labels + milestones. New `lib/board.py`, `tests/board.sh` and `tests/fixtures/fake-forge-server.py`.
- **/orchestra settings command** for pi, Claude Code and agy: `install.sh` links `commands/<harness>/orchestra.*` into each harness present. `/orchestra profile [name]` shows or switches the worker model profile (via `orchestra-worker profile`); bare `/orchestra` reports profile and running workers; `/orchestra doctor` summarizes the setup check.
- **Model profiles** (`orchestra-worker profile [name]`): show the active model profile, or switch the default in the user config — the model+key pair defined by an `ORCHESTRA_MODEL_PROFILE` case block. Validates against `ORCHESTRA_ALLOWED_MODELS`, rewrites only the default line, never prints keys.
- **Optional herdr support** (`ORCHESTRA_HERDR=auto|notify|off`, default `auto`). Inside a herdr pane, `run` and
`scout` open a sibling pane with `orchestra-worker watch <task>` that closes itself when the run ends, and show a
notification with the exit. `ORCHESTRA_HERDR=batch` notifies once when all workers are done instead of per worker.
Outside herdr nothing changes; herdr output never reaches orchestra-worker's output and a herdr failure never
changes an exit code. `doctor` reports whether it is active.
- **Fewer skills.** `orchestra-land` is folded into the `orchestra` skill and the orchestrator guide's Landing section
(`guide orchestrator --section landing`), and `orchestra-refine` into `orchestra-plan` (refine stays documented in
`guide planning --section refine`). `install.sh` installs `orchestra` and `orchestra-plan` (plus the two ops skills
with `--ops`) and drops links to the removed skills. The `land` guide name is gone.
- **Removed the `orchestra/auto` router** (`examples/pi/orchestra-router.ts`, `docs/router.md`, `tests/router.sh`)
and `ORCHESTRA_ROUTER_EXT`. On Claude Code and Antigravity it could only set the level once per user turn, on Claude
there is no `off` to save with, and its own benchmark showed a fixed `low` as cheap as routing for workers. Workers
run a real model at a fixed level (`ORCHESTRA_MODEL=deepseek/deepseek-flash`, `ORCHESTRA_THINKING=low`). A config
that still sets `ORCHESTRA_ROUTER_EXT` stops with a message saying what to change.
- **Pre-run lint and local worktrees** (#29). `run` lints a spec from the task board before it creates anything and
refuses on failure (`--skip-lint`); `scout` warns. `run --local-worktree` / `ORCHESTRA_WORKTREE_LOCAL=1` skip
`ORCHESTRA_WORKTREE_CMD`, so nothing is pushed before `land`.
- **Progressive disclosure.** `orchestra-worker guide --list`, `guide <name> --toc`, `guide <name> --section <n|text>`
and `--cat` print guides a piece at a time (pi: the `orchestra_guide` tool); the orchestra skill is now the loop
only, with pointers into the guides.
- **Direct-edit nudge (pi).** In a repository that uses orchestra, the pi extension appends one reminder when the
orchestrator has edited `ORCHESTRA_DIRECT_EDIT_WARN` (default 3) source files itself since the last worker run.
`orchestra-worker decide mark <id> split orchestrator` silences it; `0` turns it off.
- **Jev, an advisory second opinion** (`ORCHESTRA_JEV=off|shadow|advise`, off by default; [docs/jev.md](docs/jev.md)).
`orchestra-worker decide split|ready|triage` asks a classifier model (Jev on Cloudflare Workers AI, or any endpoint
speaking the same body) three typed questions from `config/decisions.json`: worker, split or orchestrator for a spec;
five yes/no readiness checks; clean, look or block for a finished run. `run --spec` asks `split` and `ready`, text
`review` asks `triage`. Jev can only ask for a closer look: `triage` has a deterministic floor from the review facts,
and a verdict below it is never shown. State is whitelisted, redacted and capped; the token comes from
`ORCHESTRA_JEV_KEY_CMD`, never a file, log or output; a failure is logged and never changes an exit code. Answers go
to `<git dir>/orchestra/decisions.jsonl`; `decide mark` records your call and `decide report` compares the two.
New: `lib/decide.py`, `config/decisions.json`, `tests/decide.sh`, `orchestra-worker guide jev`.
- **`prove` records a candidate snapshot** in `.orchestra/candidate.json`: task, run, base and the commit it resolved
to, the tree hash the proofs bound to, the spec and its blob hash, and the time. `review` shows a `candidate:` line,
and both `review` (text and `--json`) and `land` report `candidate drift` with a stat when the worktree changed since.
`land` still re-proves the tree it publishes and leaves a fresh candidate; writing the record never invalidates the
proof (`.orchestra/` is excluded from the tree hash). `review --json` gains `candidate` (null, or the record plus
`drift` and `drift_stat`). New offline suite: `tests/candidate.sh`.
- **`history` and the ledger keep tokens**: every run record gains `input`, `output`, `cache_read`, `reasoning` and
  `tokens` (input + output + cache reads), and every task and scout a `tokens` total, so `clean` archives them too.
  `history` adds a `TOKENS` column and a token total; rows archived before this show `-` and are counted as
  "without token data".
- **`land` onto a local base**: `ORCHESTRA_BASE` may name a local branch (an integration branch, or a forge you cannot
  reach). `land` skips the fetch, proves as usual, then moves the branch with a compare-and-swap (rebasing and
  proving again if it moved), fast-forwards a checkout of it only when that checkout is clean, and refuses `--pr`.
  `doctor` reports a local base as ok instead of warning "land needs one". Skills, the guide and pi's land tool and
  prompt describe it.
- **Skills:** a new `orchestra-land` skill for Claude Code (the pi `/land` prompt's steps, plus landing onto a base
  that is not on a remote), and the `orchestra` skill now tells the orchestrator about `candidate:` and
  `candidate drift:` in review and land.

## 0.7.0 (2026-11-23)
Why: [proposals/0004](docs/proposals/0004-skill-gaps.md).
- **Bug (0.6.0 and earlier): stopping `orchestra-worker` left the worker running** until its timeout. The worker is
  now a supervised background job; SIGTERM and SIGINT stop it and clean up (exit 130).
- **One run per task**: a run or scout on a task whose run is alive is refused (exit 2); stale state is cleared.
- **`ORCHESTRA_MAX_COST`**: stops a run whose responses cost more (exit 5, `OVER BUDGET` on the card).
- **`orchestra-worker doctor`**: checks config, model, harness, sandbox (and private network namespaces), the key
  (length and fingerprint only), base, gate, dev environment, binds, budget and stale state.
- **`clean` archives before it deletes**, to a ledger in the git directory; **`orchestra-worker history`** shows every
  task's runs, cost and outcome, cleaned-up ones included, with the project total.
- **`orchestra-worker lessons <id>`** drafts lessons-file lines from a run's spec gaps; `review` shows
  `lessons N spec gap(s)` and its JSON gains `spec_gaps`. **Lint** warns when a task has no `proof:` line
  (`--strict` fails on warnings).
- **`land --pr`** (`ORCHESTRA_LAND=pr`) for protected bases: push the proven commit to `orchestra/<task>` and open a
  pull request (`ORCHESTRA_PR_CMD`, default `gh`); placeholders expand as variables, so titles are data.
- **`orchestra-worker guide <name>`** prints a guide's real path; skills use it instead of relative paths.
  `tests/docs.sh` keeps docs and CLI in step.
- **pi**: `examples/pi/orchestra.ts` (scout, run, status, review, prove, land tools; the model gets the end card and
  the review digest, progress goes to the tool view) and `examples/pi/prompts/land.md`.
- `--help` prints the whole header. Offline suites: 15, 500+ checks.

## 0.6.0 (2026-11-23)
- **Egress allowlist** (`ORCHESTRA_EGRESS_ALLOW`, issue #2): the sandbox gets a private network (loopback only, no
  DNS) whose only way out is orchestra's proxy outside the sandbox, which allows `CONNECT` to listed hosts only and
  logs each attempt (`runs/run-N.egress.log`; the finish card counts them). Fails closed; needs bwrap. See
  [docs/security.md](docs/security.md). Verified with a real pi worker on DeepSeek.
- **Stale worktree check** (issue #1): before a first run, a worktree with no work is rebased onto the base, and one
  with work whose spec changed on the base is refused unless `--allow-stale`.
- Fix: a run whose worker ended quickly could abort before writing its usage, result and card (the progress
  follower had already exited; 0.5.0 only).
- `review`/`prove`: a spec `proof:` line that repeats the gate runs once.
- Offline suites: 9, 315 checks (`tests/egress.sh`, `tests/freshness.sh` new).

## 0.5.0 (2026-11-23)
Why: [proposals/0003](docs/proposals/0003-scout-review-progress.md) (evidence from 19 production runs).
- **`orchestra-worker scout <id> --spec <draft>`**: a read-only worker checks a draft spec against the code and
  reports real paths, files and tests the spec missed, patterns, broken commands and size, with a block to paste
  into Touches. The checkout and git are mounted read-only; its output is `<repo>-worktrees/.scout/<id>/scout.json`.
- **`orchestra-worker review <id>`**: one-screen digest of a run: exit meaning, blocking questions, assumptions,
  files outside the spec's Owns/Touches, worker checks, proofs for the exact tree, ranked diff stat. `--json`
  gives the same digest as one object for editor widgets.
- **Report**: optional `assumptions` (small calls the worker made); `open_questions` now means blocking only.
- **Live progress**: one line per tool call while a run works, a quiet line after a minute, a finish card with
  blocking questions first. `status` shows tool calls, cost so far and the current action; `watch` redraws it every
  2 s. Harnesses opt in with `lib/harness/<name>_progress.py` (pi has one). `ORCHESTRA_PROGRESS=0` turns it off.
- **`orchestra-worker clean [--yes] [--include-squashed]`**: removes worktrees of landed tasks (merged, rebased or
  cherry-picked); never dirty or running ones, never forced, never a branch.
- **Ops**: two skills (`ops-change`, `ops-incident`) instead of eight; `install.sh --ops` installs them, and every
  install removes dangling skill links left by deleted skills.
- Runs write `runs/run-N.result.json` (exit, seconds); `run.json` records the event log and progress reader.
- `tests/all.sh` runs every suite; CI now runs all of them (it ran only `tests/run.sh` before).

## 0.4.0 (2026-11-23)
- **`orchestra-worker status` (alias `ps`)**: what is running right now, and what *was* running and died.
  `run` writes `<worktree>/.orchestra/run.json` (task, pid, run, model, harness, profile, start time) and removes it
  on every exit path; `status` checks the pid, so a killed or crashed run is reported **stale** instead of looking
  alive. `--json` for editor plugins and scripts; `--worktree` to ask about one task.
  The failure this prevents: an orchestrator waiting on a worker that is already gone.
- Offline suite: 93 checks (`tests/status.sh` adds 7: live pid, dead pid, elapsed formatting, the stderr hint, the
  JSON shape, and both empty cases).

## 0.3.0 (2026-11-23)
- **Proofs** ([docs/proofs.md](docs/proofs.md)): `orchestra-worker prove` runs the landing gate
  (`ORCHESTRA_GATE`) and the spec's `proof:` lines in the worktree, without a model, and records one line per check
  bound to a hash of the exact code; a change makes the proof stale. Manual proofs with `--manual`.
- **`orchestra-worker land`**: rebase, squash (claim and wip commits dropped, a written message kept), prove the
  result, push with `Proof:` trailers; refuses on any failing check; retries once if the base moved.
- **`orchestra-worker diff`**: the review diff without generated files (`ORCHESTRA_GENERATED`; still in the stat).
- Offline suite: 86 checks.

## 0.2.0 (2026-11-22)
- **Planning**: `orchestra-plan` and `orchestra-refine` skills, `docs/planning-guide.md`, templates (brief, scope,
  decisions, architecture, task, wireframe, lessons). Proposal 0001.
- **`orchestra-task lint`**: the mechanical half of the definition of ready (front matter, ownership overlaps unless
  chained, paths on the base branch with shorthand resolution, runnable acceptance, dependencies, out of scope).
- **Ops profile** (`ORCHESTRA_PROFILE=ops`): `prompts/worker-ops.md`, `risk`/`rollback` task fields, `docs/ops-guide.md`
  and eight `ops-*` skills. Proposal 0002.
- `install.sh` links every skill and `orchestra-task`. Offline suite: 63 checks.

## 0.1.1 (2026-11-22)
- `--dry-run` has no side effects: it no longer runs `ORCHESTRA_WORKTREE_CMD` or creates state for a new task; it
  prints the sandbox plan with the paths it would use.
- Offline suite: 41 checks.

## 0.1.0 (2026-11-22)
First public version, extracted from a production pilot.
- `orchestra-worker run|summary`; exit codes 0/2/3/4/124.
- pi harness adapter; harness may also be a path to a custom adapter.
- Model allowlist enforced from the event log; per-run and per-task cost.
- bubblewrap sandbox: worktree read-write, shared git objects read-only, cleared environment, PATH derived from
  yours; API key on a file descriptor; harness stdin closed.
- Specs outside the worktree are copied in; reports validated against the schema's required fields.
- Orchestrator guide, design notes, security model, Claude Code skill, installer, offline test suite (39 checks).

- The event log keeps events, not every token: pi's per-token `message_update` deltas are dropped by a filter outside the
  sandbox (`lib/harness/pi_log.py`, `ORCHESTRA_LOG_FILTER=1` to turn it off, `ORCHESTRA_LOG_MAX_MB` default 64 as a hard
  cap). A 13-minute run on a fast lane wrote 169 MB of them and the progress reader following that file took a laptop to a
  load average of 146; nothing downstream reads a delta (`message_end` and the tool events carry everything the card,
  usage, review and the progress reader need).
