---
id: T31
title: Wire the path guard into the run - allowlist, bind, refusal, and the card
status: ready
depends: T30, T29
delegation: worker
wave: 3
---
## Goal
Make T30's guard actually run: the wrapper computes the task's allowed paths **outside** the sandbox, the adapter loads the
extension into the worker's pi, and a run that cannot be guarded says so instead of pretending it was.

## Evidence
- The worker's pi starts with `--no-mcp --no-extensions --no-skills --no-prompt-templates --no-approve`
  (`lib/harness/pi.sh`). pi's help: `--no-extensions` disables discovery and built-in extensions, and **explicit `-e`
  paths still work**. So one guard loads and none of the operator's extensions do.
- The sandbox already binds a single orchestra file for exactly this pattern:
  `--ro-bind "$ORCHESTRA_HERE/lib/egress_forward.py" /run/orchestra-egress-forward.py`. The guard follows it.
- `task_lint.paths_in` already parses `Owns`/`Touches` with brace expansion and the `(new)` marker, and `expand_braces`
  handles `{a,b}`. Reusing it is the point: a second parser would drift from the lint that validates the same paths.
- A symlink inside a sandbox-bound directory dangles in the jail (2026-12-09: linking the worker's `models.json` made
  **every** run fail with "No models available", and `links --check` passed throughout). Bind the guard **file**, never a
  symlink to it, and verify with a real run — a dry run cannot see this.

## Decisions
- **The allowlist is `Owns` ∪ `Touches`, computed by the wrapper**, written to `.orchestra/paths.json` as
  `{"root": "<absolute worktree>", "allow": [...]}` before launch. Use `task_lint.paths_in` on both sections; keep a
  trailing `/` on directory entries so the guard prefix-matches them. `.orchestra/` is the guard's own exemption, not
  something the wrapper adds.
- **Refuse rather than run unguarded.** If the spec names any Owns or Touches path and `paths.json` cannot be written,
  `die` (exit 2) before the worktree is used for a run. A guard that silently does nothing is the failure mode this whole
  line of work exists to remove (issue #78, `ORCHESTRA_MAX_COST` on a free lane).
- **No paths named, no guard.** A spec with neither Owns nor Touches has nothing to enforce: skip the guard and log one
  line saying so. This is not an error.
- **`ORCHESTRA_PATH_GUARD=0` is the escape hatch**, for a task that legitimately writes broadly. When it is off, the card
  says `path guard off` — an unguarded run must be visible on the artifact, not only in a config file.
- **The card reports blocks.** T30's guard appends every block to `.orchestra/path-guard.log`; the card prints the count
  and the first few paths, and points at `out_of_scope_needed` in the report. A blocked write that the worker never
  declared is exactly what the orchestrator needs to see.
- **Bind the file, not a symlink**, read-only, at `/run/orchestra-path-guard.ts`, and only when the guard is on. Resolve
  with `readlink -f` on the orchestra side so a symlinked checkout still binds a real file.
- **The adapter adds the flag, the sandbox adds the bind.** `lib/harness/pi.sh` appends `-e /run/orchestra-path-guard.ts`
  only when `ORCHESTRA_PATH_GUARD` is not `0` **and** the file exists inside the jail; `build_sandbox` in
  `bin/orchestra-worker` adds the bind. Neither hardcodes the other's path: pass it through the same `ORCHESTRA_HERE`
  mechanism the egress forwarder uses.
- **Scout is unaffected.** The scout is read-only and writes only its own state; do not load the guard there.

## Owns
- `bin/orchestra-worker`
- `lib/harness/pi.sh`

## Touches
- `tests/run.sh`
- `tests/profile.sh`
- `docs/orchestrator-guide.md`
- `docs/security.md`
- `README.md`
- `CHANGELOG.md`
- `skills/claude-code/orchestra/SKILL.md`

## Acceptance
- `bash tests/run.sh` passes, and covers: `paths.json` written with Owns ∪ Touches and the worktree root; a brace-expanded
  Owns entry expanded; a spec with neither section runs with no guard and says so; `ORCHESTRA_PATH_GUARD=0` runs and the
  card says the guard is off; an unwritable `paths.json` with paths named refuses with exit 2 **before** a run starts.
- `bash tests/all.sh` passes.
- The dry run shows the `-e` flag and the read-only bind, and shows neither when the guard is off.
- **Orchestrator/Human**: one real run on a local lane whose spec owns one file, with feedback asking for an edit outside
  it — the write is blocked, the run still finishes what it owns, and the report declares the need under
  `out_of_scope_needed`. A fixture cannot prove this: the fake harness does not run pi, and the sandbox bind is only
  exercised by a real jail.
- Every new refusal is mutation-checked: removing the refusal, and removing the card's `path guard off` line, each make at
  least one case fail. Record the counts.
- proof: `bash tests/run.sh`
- proof: `bash tests/all.sh`

## Out of scope
- The extension itself and its offline tests: **T30**.
- Guarding `bash`, or changing `review`'s out-of-scope reporting.
- Loading the guard for `scout`, or for any harness other than pi.

## Checks
- proof: `bash tests/run.sh`
- proof: `bash tests/all.sh`