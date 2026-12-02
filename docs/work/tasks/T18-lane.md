---
id: T18
title: A worker profile names its GPU lane, and a run never evicts another product's production lane
status: done
depends: T17
delegation: worker
wave: 1
---
## Goal
A worker picks its lane the way it picks its model: `ORCHESTRA_LANE=<lane>` in a profile, or `--lane <lane>` for one
run. Orchestra resolves the lane on the **workstation** before anything is created — the worker sandbox has no
kubectl, no kubeconfig and no `~/.config/bakuran`, so a `/lane` inside the worker is the wrong layer — runs the lane
command (which blocks until the alias answers), and aborts the run with the lane's own message if it never does, with
no worktree, claim or state created. The default is to use a lane that already serves the model and to refuse to
evict a protected lane (another product's production) without an explicit opt-in.

## Decisions
- **One new profile key, one new flag, no new concept**: `ORCHESTRA_LANE` (set by a profile) and `--lane` (per run,
  model from `ORCHESTRA_LANE_MODELS`). `profile list` and the pi `/workermodel` picker then list lane profiles for
  free, which is the UX the owner asked for, without a second registry.
- **Resolution happens in `cmd_run`/`cmd_scout` right after the model is validated and before every side effect**
  (worktree, claim, state, spec copy). A failed switch is a config error: exit 2, no worktree.
- **`ORCHESTRA_LANE_CMD` gates the feature; empty means off.** Setting `ORCHESTRA_LANE` without it is a config error
  rather than a silent no-op — the run would otherwise 404 or hang on an unloaded model.
- **Idempotent by delegation, not by probing.** The lane command itself verifies the alias answers, so a run on an
  already-loaded lane costs one short call and changes nothing; orchestra does not parse deployment state to decide
  whether a switch is needed (the strata deployment serves two different lanes by env, so deployment state cannot
  answer it anyway).
- **Protected lanes**: `ORCHESTRA_LANE_PROTECTED` (default `gemma`) is matched against `lane status`'s ready
  replicas. If a protected lane is loaded and the profile wants another one, the run stops with
  `lane <x> would evict <p>, which is another product's production lane: rerun with --evict-lane ... or pick the <p>
  profile`. `--evict-lane` / `ORCHESTRA_LANE_EVICT=1` is the consent, logged as a warning, and it applies to that run.
- **`--dry-run` decides and reports, switches nothing** — including reporting a blocked eviction, so the guard can be
  checked without touching the GPU.
- `doctor` prints the lane, what is loaded now, the protected list and whether eviction is allowed; a lane without a
  lane command is a failure there, not a surprise at run time.

## Owns
- `bin/orchestra-worker` (`lane_loaded`, `resolve_lane`, `apply_lane_override`, the `--lane`/`--evict-lane` flags,
  the config keys, the two call sites, `doctor`; chained on T17)
- `tests/fixtures/fake-lane.sh`
- `tests/lane.sh`

## Touches
- `config/config.example.env`: the five lane keys, documented and off by default.
- `docs/orchestrator-guide.md`: a "A lane per run" section (resolution, protection, dry run).
- `README.md`: the `--lane` row in the commands table.
- `CHANGELOG.md`: one bullet.

## Acceptance
- proof: `bash tests/lane.sh`
- proof: `bash tests/docs.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/lane.sh tests/fixtures/fake-lane.sh`
- Manual: with `gemma` loaded and a `coder` profile, `--dry-run` refuses with the production line; `--evict-lane`
  passes the guard and (live) switches; a `gemma` profile dry-runs and a live scout runs on the gemma lane.

## Out of scope
- Choosing a lane by model name automatically, or measuring which lane is faster for a given prompt shape.
- Releasing the GPU (`lane off`), multi-lane parallelism, or switching lanes on a machine that has no lane command.
- Any kubectl/kubeconfig path into the worker sandbox.