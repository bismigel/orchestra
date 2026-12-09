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
  for one run. The switch happens on the workstation before any side effect, never in the sandbox, and a protected
  lane (another product's production model) is refused without `--evict-lane`. Refusing is free: milliseconds, no
  worktree, no claim. `/lane` in pi shows what is loaded.
- **Fallback**: `ORCHESTRA_FALLBACK_PROFILE` retries a run **once** on another profile when it times out, ends with no
  report, or the harness errors. A budget stop, a disallowed model, a usage error and Ctrl-C are decisions: never
  retried, and the card says which attempt it is.
- **Proof of a model**: `doctor --probe` makes one real turn per profile (primary and fallback), because a renamed or
  removed model is otherwise invisible — the only proof is *which* model answered.

## Seeing what is happening
```
$ orchestra-worker status
TASK     STATE    ELAPSED  RUN  TOOLS    COST  NOW
T41      running  6m12s    1       38  $0.041  edit internal/web/layout.templ
T44      running  2m03s    1       11  $0.012  quiet 2m10s · bash go test ./internal/web/ -run Notice
T39      stale    1h02m    1        -       -  process gone
```
While a run works it prints one line per tool call and a `quiet for` line after a minute; `watch` redraws the table
with each worker's last actions; `--json` feeds editor widgets ([examples/pi/workers.ts](examples/pi/workers.ts)).
When a run ends it prints a card: exit meaning, time, **the model that answered**, cost, blocking questions first, the
next command. `stale` means the process is gone — never wait on a stale run.

## Spending the right tokens
Worker tokens are cheap; **the orchestrator's are not**. Every run above cost $1.25 total while the strong model's
specs and reviews were the larger share, so orchestra is built to keep that attention on decisions.

| Where money goes | What keeps it small |
|---|---|
| reading code to write the spec | `scout`: real paths, call sites, affected tests, size — about $0.03 |
| reading a run's output | read only the end card (`sed -n '/^── /,$p'`), or go straight to `review` |
| reading a whole diff | `review` first: blocking questions, outside-paths, proofs, ranked stat |
| round two | `--feedback` continues the same session, and providers cache it: a second round cost *less* than the first |
| a looping worker | `ORCHESTRA_MAX_CALLS` and `ORCHESTRA_MAX_COST` (exit 5) and `ORCHESTRA_TIMEOUT` bound it; the fallback retries once. On a free local lane cost is always 0, so the call limit is the cap that fires |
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
| `orchestra-worker run <id> --spec <file>` | one worker run (`--feedback <file>` next round, `--prompt "<text>"` ad hoc, `--lane <name>`) |
| `orchestra-worker scout <id> --spec <draft>` | read-only check of a draft spec against the code (`--state` for a live snapshot) |
| `orchestra-worker status` / `orchestra-worker watch` | what is running, each worker's action and cost (`--json`, `--prune`) |
| `orchestra-worker review <id>` | one-screen digest of a finished run (`--json`) |
| `orchestra-worker diff <id>` | the review diff, generated files in the stat only (`--rendered` for `ORCHESTRA_RENDER_CMD`) |
| `orchestra-worker prove <id>` | the gate and the spec's `proof:` lines, bound to the exact code |
| `orchestra-worker land <id>` | rebase, squash, prove, push with `Proof:` trailers (`--pr` for protected branches) |
| `orchestra-worker summary <id>` / `orchestra-worker lessons <id>` | the end card for a finished run / draft lessons from what the spec missed |
| `orchestra-worker artifact <id>` | report, diff and proofs as a self-contained artifact (`--local`, `--open`) |
| `orchestra-worker board sync` / `orchestra-worker board context <id>` | mirror task files to forge issues / render a task's context |
| `orchestra-worker clean` / `orchestra-worker history` | archive and remove landed worktrees / every task's runs, tokens and cost |
| `orchestra-worker doctor [--probe]` | check the setup, optionally making one real turn per model |
| `orchestra-worker guide --list` / `orchestra-worker guide <name> --toc` | read a guide a piece at a time |
| `orchestra-worker profile [list \| <name>]` | show the active model profile, list every profile, or switch the default |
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