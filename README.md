# orchestra

**A strong model decides. Cheap models type.**

orchestra lets an orchestrating agent (Claude Code, pi, Codex, opencode, or you) hand well-specified coding tasks to
cheap worker models in a sandbox, then review what they did before anything lands. The orchestrator keeps every
judgment call — design, data rules, the tests that pin them; workers implement the settled remainder and report back.
A typical task costs a few cents.

```mermaid
flowchart LR
    you(["You"]) --> orch["Orchestrator<br/>strong model<br/><i>decides, specs, reviews</i>"]
    orch -- "scout: draft spec" --> scout["Scout<br/>read-only worker"]
    scout -- "real paths, missed files,<br/>broken commands, size" --> orch
    orch -- "run: settled spec" --> worker["Worker<br/>cheap model, sandboxed,<br/>own git worktree"]
    worker -- "report = a claim" --> review{"review + prove<br/><i>evidence on the exact code</i>"}
    review -- "feedback: failing cases" --> worker
    review -- "land: rebase, squash,<br/>prove, push or PR" --> main[("main")]
    review -. "lessons: what the spec missed" .-> orch
```

- **Any model, one per run**: whatever your harness supports (DeepSeek, OpenAI, Anthropic, Qwen, a local model).
  Enforced from the event log: a model outside `ORCHESTRA_ALLOWED_MODELS` fails the run.
- **Sandboxed** (bubblewrap): a worker sees its own worktree and nothing else from your home. No commits, no pushes.
  Its key arrives on a file descriptor, never on a command line or on disk; with `ORCHESTRA_EGRESS_ALLOW` the only
  way out is a host allowlist ([docs/security.md](docs/security.md)).
- **Harness-pluggable**: [pi](https://github.com/earendil-works/pi) today, any other in three bash functions
  ([docs/adding-a-harness.md](docs/adding-a-harness.md)).
- **Cheap by design**: a spend cap per run, one retry on another model when a run dies, and a review flow that keeps
  the expensive model's tokens for decisions.

Real numbers: 19 production runs on 18 tasks of a privacy-sensitive web app cost **$1.25 total** on DeepSeek Flash
(median $0.063). orchestra builds itself: most of 0.5–0.7 came from its own workers, about **$0.05 per task**.

## Quick start
Linux with [bubblewrap](https://github.com/containers/bubblewrap), `git`, `python3`, `timeout`, and a harness
([pi](https://github.com/earendil-works/pi)).

```sh
git clone https://github.com/bismigel/orchestra && cd orchestra
./install.sh                              # CLI into ~/.local/bin, skills/commands for Claude Code, pi and agy
$EDITOR ~/.config/orchestra/config.env    # worker model, how to fetch its key, spend cap
orchestra-worker doctor                   # sandbox, harness, key (never printed), model, gate
tests/all.sh                              # offline self-tests, no model calls
```

Minimal config:
```sh
ORCHESTRA_MODEL=deepseek/deepseek-flash
ORCHESTRA_ALLOWED_MODELS=deepseek/deepseek-flash
ORCHESTRA_KEY_ENV=DEEPSEEK_API_KEY
ORCHESTRA_KEY_CMD='pass show api/deepseek-workers'   # any command that prints the key
ORCHESTRA_MAX_COST=0.50                              # stop a run that spends more (exit 5)
ORCHESTRA_MAX_CALLS=60                               # stop a looping worker on a FREE lane, where cost is always 0
ORCHESTRA_LOOP_TURNS=20                              # stop a worker stuck reading the same file(s) with no edit
```
More providers, local models, dev shells, cache mounts and the network allowlist:
[config/config.example.env](config/config.example.env). Try it on the bundled example — well under one cent:
`orchestra-worker run hello --spec /path/to/orchestra/examples/hello/spec.md`.

## The loop
1. **Classify**: `worker` (the spec settles everything), `split` (you write the risky rules and test rows first), or
   `orchestrator` (do it yourself). Never delegate judgment calls.
2. **Write the spec**: goal, paths, decisions, acceptance the worker can run, out of scope. Beyond a few files,
   **scout** the draft first (`orchestra-worker scout <id> --spec draft.md`) — cents, and it finds what you missed.
3. **Launch** in the background: `orchestra-worker run <id> --spec spec.md`. Two or three at a time, not ten.
4. **Review**: `orchestra-worker review <id>` — how it ended, blocking questions, assumed calls, files outside the
   spec's paths, claimed checks, proofs for the exact code, ranked diff stat. Then `prove <id>` and your own probes.
5. **Feedback** (`--feedback review.md`, same session, cached) or **land** (`land <id>` rebases, squashes, proves the
   exact code and pushes with `Proof:` trailers; `--pr` for protected branches). A report is a claim; a proof is a
   check orchestra ran itself ([docs/proofs.md](docs/proofs.md)).
6. **Learn**: `lessons <id>` drafts what the spec missed; `clean` archives landed worktrees; `history` shows every
   task's runs, tokens and cost.

The full procedure is [docs/orchestrator-guide.md](docs/orchestrator-guide.md); the reasoning
[docs/design.md](docs/design.md).

## Choosing the model
A *profile* is a model, its key and its bounds. `orchestra-worker profile list` shows them with the active one marked,
`profile <name>` switches the default, and `ORCHESTRA_MODEL_PROFILE=<name> orchestra-worker run …` picks one for a
single run (pi: the `profile` parameter on `orchestra_run`, or `/workermodel`).

- **Lane**: on a machine where one GPU holds one model, a profile may name `ORCHESTRA_LANE`; `--lane <name>` overrides
  for one run. The switch happens on the workstation before any side effect, never in the sandbox. A lane switch evicts
  whatever was loaded, so it is an ops action; `/lane` in pi shows what is loaded.
- **Fallback**: `ORCHESTRA_FALLBACK_PROFILE` retries a run **once** on another profile when it times out, ends with no
  report, or the harness errors. A budget stop, a disallowed model, a usage error and Ctrl-C are decisions: never
  retried, and the card says which attempt it is.
- **Proof of a model**: `doctor --probe` makes one real turn per profile (primary and fallback), because a renamed or
  removed model is otherwise invisible — the only proof is *which* model answered.
- **Two workers, and only when disjoint**: `ORCHESTRA_MAX_PARALLEL` (default 2) refuses a third run, and a run whose
  spec's `Owns` paths overlap a running task's is refused even below the cap. Worktrees isolate files, not two writers
  on the same path. `--allow-parallel` is the one-run override and says so in the log.
- **Escalate a failed proof**: `ORCHESTRA_ESCALATE_PROFILE` retries **once** on a stronger profile when the run fails
  its own `proof:` checks (exit 6) — same worktree, a new run number, real money. A loop is impossible: the escalated
  run carries `ORCHESTRA_ESCALATE_FROM` and cannot escalate again.

### Local models
A local reader should not be named by the model it happens to serve: on a host whose lanes change, scope the alias by
**host** and let the gateway (and its routing) decide the reader. The estate this was built on uses three:

| profile | model | what it is |
|---|---|---|
| `auto` | `malunggay-ai/local-auto` | the gateway decides: a semantic router picks the class, then a least-busy pool picks the host |
| `xtx` | `malunggay-ai/local-xtx` | the RX 7900 XTX host: Qwen4-35B-A3B IQ4R v4, 126,976 ctx per request |
| `a4500` | `malunggay-ai/local-a4500` | the A4500: Qwen4-35B-A3B IQ3_XXS, 126,976 ctx per request, 2 slots |

A model or lane swap is then one line in the gateway config and no client change: set and forget. On this estate the
pool was measured (2026-12-13): least-busy spreads only under load · six sequential requests all took the XTX, six
concurrent split 3/3 · with the A4500 lane cut, 4/4 still returned 200 from the XTX · 80 routing cases, 0.00%
misroute, p95 14.1 ms after the swap.

Both members now serve the **same model**: Qwen4-35B-A3B, IQ4R v4 on the XTX and IQ3_XXS on the A4500, 126,976 per
request on both — **six request slots** across the two hosts (XTX 4, A4500 2). That is homogeneous **at the model
level, not the reader level** — a different quant is a different reader, so the output is not bit-identical; the model
policy, however, is meaningful rather than nominal, because no member can be a different family. A pooled run still
records `local-auto`, so the card cannot say which host answered, and least-busy cannot be asked for a member: a caller
gets whichever host is free.

The A4500's KV is **q4_0** where the XTX's is **q8_0**: same model and context, different KV precision, so the A4500 is
the lane that degrades first if a long-context or retrieval workload is routed through `local-auto`. That is the price
of two slots on a 20,470 MiB card — 17.2 GB of weights plus 2 × 126,976 of q8_0 KV does not fit, while q4_0 loads at
18,699 MiB with two parallel requests finishing in 2.8 s rather than ~5 s serialised.

The swap itself was not free: IQ3_XXS (28.7 GB) rather than the Q3_K_XL already on disk — 19.36 GB of weights plus
1.3 GB of KV at one slot does not fit 20,470 MiB — the 11.5 GB Engram shard on CPU (`-ot per_layer_token_embd=CPU`),
and `NVIDIA_VISIBLE_DEVICES=0` (without the pin the pod takes the 6 GB 1660 Super and dies with `cudaMalloc failed`,
which reads as "model too big" and is actually "wrong card"). Screening stays pinned to `local-xtx` for one quant;
pooling it would need the 18-case eval per member.

## Benchmarking: frontier, cheap, local
One spec, several profiles, same base commit — that is the comparison that decides which model a task deserves:

```
examples/bench.sh examples/hello/spec.md deepseek frontier xtx a4500
BENCH_RUNS=3 examples/bench.sh examples/hello/spec.md deepseek xtx
```

It prints one row per run: the model that answered, exit, wall time, input/output tokens, responses, compactions and
cost. Read it as: did it report (exit 0), and how much wall time and context did it take. A local row's cost is $0
by construction, so cost only separates the cloud tiers. One run is an anecdote; three is a sample.

An eval suite is the regression view: `examples/eval.sh <suite-dir> <profile...>` runs every spec under every
profile, appends one JSONL row per run, and prints pass rate, median wall time, cost and tokens per profile.
`EVAL_BASELINE=<previous.jsonl>` adds regressions — fewer passes, or a median 1.5x slower. Keep the suite fixed and
small; [examples/evals](examples/evals/README.md) has the format and a starter.

One measured sample (the bundled `hello` task, one run each, 2026-12-13). **This is an estimate, not a benchmark
result**: one run per tier, one task, one machine at one moment. Wall time in particular moves with cache warmth and
who else is on the card; tokens move with the model's own choices. Compare exit codes first — a faster wrong answer is
not a win.

| profile | reader (where) | exit | wall | in | out | responses | cost |
|---|---|---|---|---|---|---|---|
| `deepseek` | deepseek-flash (cloud) | 0 | 179s | 5.7k | 2.9k | 12 | $0.0057 |
| `frontier` | deepseek-v4-pro (cloud) | 0 | 29s | 7.9k | 2.3k | 9 | $0.0222 |
| `xtx` | **local-xtx**: Qwen4-35B-A3B IQ4R v4 on the RX 7900 XTX, 126,976 ctx per request | 0 | 8s | 9.1k | 1.3k | 5 | $0.00 (local) |
| `a4500` | **local-a4500**: the A4500 lane — 126,976 ctx per request when loaded (gemma-4-26B at measurement) | — | — | — | — | — | lane off: 503 |
| `neon` † | Gemini 4 Neon low (Antigravity, subscription) | 0 | ~17s | 19.1k | 0.9k | 3 calls | $0 marginal; ~$0.023–0.049 metered |

All three worker rows finished. In this one sample the local lane was the fastest and free, the frontier spent 4x the
cheap model's dollars to finish in a sixth of its wall time, and the cheap model took the longest. Read that as an
indication, not a ranking: a task that needs the stronger reader is not one the local lane can do at any speed, and
one run cannot separate a model from a cold cache.

† **The Neon row is a baseline, not a worker row.** It was run through `AskAntigravity` in a scratch repository with
the same spec — no sandbox, worktree, checklist or proof gate — so its wall time and token count are not directly
comparable to the three worker rows. Its tokens are agy's own ACP estimate (`usageEstimate: "estimate"`); the
subscription makes the marginal cost zero, and the metered range is those tokens priced at $1–2 in / $5–12 out per
million. To make the number exact, set `modelOverrides.<id>.cost` in pi's `models.json`.

Neon cannot be an orchestra row at all: it comes from a pi extension, and a worker runs `pi --no-extensions`.

Pin the check when comparing tiers (`BENCH_CHECKS='python3 -m unittest discover -s hello -v'`). Without it a worker
may run the whole repository gate, and a missing lint tool turns a good task into exit 4 — a difference in the
environment measured as a difference in the model.

**A CA bundle belongs to the local profile, never to the top of the file.** An internal gateway needs
`ORCHESTRA_CA_BUNDLE`; a global value replaces the public roots, and every cloud call then fails with
`unable to get local issuer certificate` while the local lane keeps working — the exact trap this benchmark walked
into. Put it in `auto` / `xtx` / `a4500`, not beside `ORCHESTRA_HARNESS`.

## Seeing what is happening
```
$ orchestra-worker status
TASK     STATE    ELAPSED  RUN  MODEL            TOOLS    COST  NOW
T41      running  6m12s    1    local-xtx           38  $0.041  edit internal/web/layout.templ
T44      running  2m03s    1    deepseek-flash      11  $0.012  quiet 2m10s · bash go test ./internal/web/ -run Notice
T39      stale    1h02m    1    gemma-4-26b          -       -  process gone
```
The MODEL column is the reader that run actually started with, not the profile's current default — a profile switch
does not rewrite a run already in flight. While a run works it prints one line per tool call and a `quiet for` line
after a minute; `watch` redraws the table with each worker's last actions and a legend for `edit` / `diff` / `review` /
`stop`; `--json` feeds editor widgets ([examples/pi/workers.ts](examples/pi/workers.ts)).
`orchestra-worker edit <task>` opens the files the run touched in `$ORCHESTRA_EDITOR` / `$VISUAL` / `$EDITOR` (and
prints them when there is no editor or no terminal); `orchestra-worker stop <task>` sends SIGINT, so the run card still
prints and the claim is released.
When a run ends it prints a card: exit meaning, time, **the model that answered**, cost, blocking questions first, the
next command. `stale` means the process is gone — never wait on a stale run.

## Tracing (optional)
A worker can export its turns, tool calls and model calls to an OpenTelemetry collector. The worker runs
`pi --no-extensions`, so the telemetry extension is loaded explicitly with `-e` from `ORCHESTRA_TRACE_EXT`; the
collector holds the backend credentials, which never enter the sandbox. Metadata-only by default (tokens, cost,
timing, tool names — not prompts or code). See [examples/tracing](examples/tracing/README.md) for a Langfuse
collector and the four-step setup.

## Spending the right tokens
Worker tokens are cheap; **the orchestrator's are not**. Every run above cost $1.25 total while the strong model's
specs and reviews were the larger share, so orchestra is built to keep that attention on decisions.

| Where money goes | What keeps it small |
|---|---|
| reading code to write the spec | `scout`: real paths, call sites, affected tests, size — about $0.03 |
| reading a run's output | read only the end card (`sed -n '/^── /,$p'`), or go straight to `review` |
| reading a whole diff | `review` first: blocking questions, outside-paths, proofs, ranked stat |
| round two | `--feedback` continues the same session, and providers cache it: a second round cost *less* than the first |
| a looping worker | `ORCHESTRA_MAX_CALLS`, `ORCHESTRA_LOOP_TURNS` and `ORCHESTRA_MAX_COST` (exit 5) and `ORCHESTRA_TIMEOUT` bound it; the fallback retries once. On a free local lane cost is always 0, so the call limit and the read-only loop guard are the caps that fire |
| the same spec gap twice | `lessons` turns review findings into rules the next spec is refined against |
| a task too big for one run | keep to about 8 files or 400 lines; the scout's size line says when to split |

Three habits: do the small decided fix yourself; run 2–3 workers, not 10 (your review is the bottleneck); plan once,
carefully — `orchestra-plan` front-loads the decisions, and specs that leave none open come back right the first time.

## Planning, refining, and ops
- **`plan`** (skill `orchestra-plan`): a planning session for a new project — brief, numbered decisions, scope and MVP
  line, architecture, HTML wireframes, and a board of worker-ready tasks. Checkpoints you approve; the pack in the
  repository is the state ([docs/planning-guide.md](docs/planning-guide.md), [templates/](templates/)). With the
  [Floorplan](https://github.com/haydenschmitty/floorplan) skill it also maps the code you already have.
- **`refine`**: brings tasks to the definition of ready — mechanical half in `orchestra-task lint` (front matter,
  ownership overlaps, paths, runnable acceptance, `proof:` lines, dependencies, out of scope), legwork by `scout`,
  judgment by you.
- **`ops`**: `ORCHESTRA_PROFILE=ops` in a repo's `.orchestra/config.env` gives workers a stricter prompt (no
  credentials, validators, rendered-diff report) and requires `risk` and `rollback`; skills `ops-change` and
  `ops-incident` install with `./install.sh --ops` ([docs/ops-guide.md](docs/ops-guide.md)).

## Commands
| Command | What it does |
|---|---|
| `orchestra-worker run <id> --spec <file>` | one worker run (`--feedback <file>` next round, `--prompt "<text>"` ad hoc, `--lane <name>`, `--allow-parallel`) |
| `orchestra-worker scout <id> --spec <draft>` | read-only check of a draft spec against the code (`--state` for a live snapshot) |
| `orchestra-worker status` / `orchestra-worker watch` | what is running, its model, action and cost (`--json`, `--prune`) |
| `orchestra-worker edit <id> [file...]` | open the files the run touched in `$ORCHESTRA_EDITOR`/`$VISUAL`/`$EDITOR` (`--all`: the worktree) |
| `orchestra-worker stop <id>` / `orchestra-worker stop --all` | SIGTERM a running worker; the card still prints and the claim is released |
| `orchestra-worker review <id>` | one-screen digest of a finished run (`--json`) |
| `orchestra-worker judge <id> [--profile <name>] [--backend agy --model <m>]` | an independent read-only reviewer (pi or Antigravity/agy: claude-opus-5-5, gemini-4-neon) reviews the spec, report and diff (`--json`, `--dry-run`); advisory, not a gate |
| `orchestra-worker judgemodel [claude\|gemini\|<profile>]` | show or set the judge (pi profile, or Claude/Gemini through agy; in pi: `/judgemodel`); warns when it is the worker model too |
| `orchestra-worker diff <id>` | the review diff, generated files in the stat only (`--rendered` for `ORCHESTRA_RENDER_CMD`) |
| `orchestra-worker prove <id>` | the gate and the spec's `proof:` lines, bound to the exact code |
| `orchestra-worker land <id>` | rebase, squash, prove, push with `Proof:` trailers (`--pr` for protected branches) |
| `orchestra-worker summary <id>` / `orchestra-worker lessons <id>` | the end card for a finished run / draft lessons from what the spec missed |
| `orchestra-worker artifact <id>` | report, diff and proofs as a self-contained artifact (`--local`, `--open`) |
| `orchestra-worker board sync` / `orchestra-worker board context <id>` | mirror task files to forge issues / render a task's context |
| `orchestra-worker clean` / `orchestra-worker history` | archive and remove landed worktrees / every task's runs, tokens and cost |
| `orchestra-worker doctor [--probe]` | check the setup, optionally making one real turn per model |
| `orchestra-worker source` | the commit this worker is, and whether the installed copy is up to date |
| `orchestra-worker guide --list` / `orchestra-worker guide <name> --toc` | read a guide a piece at a time |
| `orchestra-worker profile [list \| <name>]` | show the active model profile, list every profile, or switch the default |
| `orchestra-worker trace [off\|langfuse\|langsmith\|both]` | show or set worker tracing (the pi `/traces` picker does the same) |
| `orchestra-task lint` | the mechanical half of the definition of ready |

Exit codes: `0` ok · `2` refused or misconfigured · `3` a disallowed model answered · `4` no valid report ·
`5` over budget · `124` timed out · `130` stopped.

## In your harness
`install.sh` links the `orchestra` skill and the `/orchestra` settings command into every harness present:
`~/.claude/commands/orchestra.md`, `~/.pi/agent/prompts/orchestra.md` (pi: `/reload` afterwards),
`~/.gemini/commands/orchestra.toml` (agy). Bare `/orchestra` reports the profile and running workers,
`/orchestra profile [name]` shows or switches it, `/orchestra lane` reports the lane read-only, `/orchestra doctor`
checks the setup. To make delegation the default in Claude Code, one line in `~/.claude/CLAUDE.md`:

```
- Delegate mechanical coding work with the orchestra skill: I decide and review; workers only implement settled specs.
```

pi: link [examples/pi/orchestra.ts](examples/pi/orchestra.ts) and
[examples/pi/workers.ts](examples/pi/workers.ts) into `~/.pi/agent/extensions/`.
Inside [herdr](https://herdr.dev) a run gets a live watch pane and an end notification with nothing to configure
(`ORCHESTRA_HERDR=auto|notify|off`); herdr is never required. An optional classifier (`orchestra-worker decide`, off by
default) flags specs that may not be settled ([docs/jev.md](docs/jev.md)). Other orchestrators: point their `AGENTS.md`
at [docs/orchestrator-guide.md](docs/orchestrator-guide.md).

## Status
Early and evolving: the commands, the report schema and the config keys are meant to stay stable while the inside
improves. Planned: more harness adapters ([#3](https://github.com/bismigel/orchestra/issues/3)), macOS sandboxing, and
an optional long-running service for unattended queues. Ideas and adapters are welcome.

## Contributing
See [CONTRIBUTING.md](CONTRIBUTING.md), and run `tests/all.sh` before opening a pull request.

## License
[MIT](LICENSE)