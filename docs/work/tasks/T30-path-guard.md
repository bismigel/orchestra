---
id: T30
title: A path guard that blocks out-of-scope writes while the worker runs
status: ready
depends: none
delegation: worker
wave: 3
---
## Goal
An out-of-scope edit is caught **before it happens**, not at review after a round has been spent. A pi extension blocks
`write` and `edit` whose target is outside the task's `Owns` ∪ `Touches`, and the block reason tells the worker to declare
the need under `out_of_scope_needed` — a field the report already has. A silent violation becomes a declared blocking item.

This is Claude Code's `PreToolUse` hook adapted to pi. pi's equivalent is `pi.on("tool_call", …)`, which
**can block**: `{ block: true, reason?: string, terminate?: boolean }` (pi `docs/extensions.md`, `#### tool_call`).

## Evidence
- `review` lists files changed outside the spec's paths today, and the orchestrator reads it **after** the run: the round
  is already spent, and the feedback has to undo work instead of preventing it.
- The worker prompt already says "if the spec limits which paths you may change, stay inside them" — an instruction, which
  is the same class of guard as "never push" and "write the report": it can be compacted away (T200/T213, 8 and 14
  compactions). A hook is code and cannot be.
- pi supports exactly the needed loading mode: `--extension, -e <path>` and `--no-extensions` "Disable extension discovery
  and built-in extensions (**explicit -e paths still work**)". So the guard loads without letting any of the operator's
  own extensions into the worker.
- `tests/pi-extension.sh` already has the offline route: copy the extension to a temp `.mjs`, stub `typebox`, import it
  with node, call `m.default(fakePi)` and drive the real hook. No pi runtime, no model.

## Decisions
- **The allowlist is computed outside the sandbox.** The worker's pi must not parse the spec or import orchestra's lib.
  T31 writes `.orchestra/paths.json`; this task only reads it. Shape, fixed:
  `{"root": "<absolute worktree>", "allow": ["lib/a.sh", "tests/"]}` — a trailing `/` means a directory prefix, anything
  else is an exact file. Paths are relative to `root`.
- **Only `write` and `edit` are guarded.** `bash` is not: a shell command's write targets cannot be recovered reliably
  from a string, and a guard that guesses would block legitimate work. The sandbox already makes only the worktree
  writable, so the residual risk is inside the worktree, which is what `review` still checks. Say this in the file's
  header comment so nobody assumes bash is covered.
- **`.orchestra/` is always allowed.** The worker writes its report, checklist, notes and sessions there; blocking those
  would break every run.
- **Block, never terminate.** `terminate: true` would end the run and lose the work already done. The worker must be able
  to continue, finish what it owns, and declare the rest.
- **The reason is actionable**, and names the constraint rather than scolding: the blocked path, the allowed paths (first
  six, then `…`), and the instruction to record the need under `out_of_scope_needed` in `.orchestra/report.json`. One
  sentence, no more — it goes into the model's context.
- **Resolve before comparing.** Join a relative path to `root`, collapse `..`, and compare the result: `lib/../secrets`
  must not pass because it starts with `lib/`. Compare on the normalized absolute path, and treat a symlinked target as
  its resolved path (`fs.realpathSync` on the deepest existing ancestor, then re-append the rest — the file may not exist
  yet). A path that escapes `root` entirely is blocked.
- **Log every block, and every fail-open.** Append one line per blocked call to `.orchestra/path-guard.log`
  (`<path> blocked`), which is inside the always-allowed `.orchestra/`. T31's card reads that file, so a blocked write the
  worker never declared is still visible to the orchestrator. If `paths.json` is missing or unreadable the guard blocks
  nothing and appends one line saying so. A guard bug must not kill a run; T31 makes the wrapper refuse up front when the
  spec names paths but the file is absent, so this branch is a backstop, not the normal case.
- **Export the decision as a pure function** — `export function decide(target, allow, root)` returning
  `{ block: boolean, reason: string }` — so the tests drive the real logic without a pi runtime, and the hook is a thin
  wrapper over it.
- **No new dependency.** `node:fs` and `node:path` only; `// @ts-nocheck` and the same import style as
  `examples/pi/orchestra.ts`. Do not import `isToolCallEventType` (it comes from the pi package, which the offline test
  cannot resolve): switch on `event.toolName` and read `event.input.path`.

## Owns
- `examples/pi/path-guard.ts` (new)
- `tests/path-guard.sh` (new)

## Touches
- `tests/all.sh` (it globs `tests/*.sh`, so a new suite is picked up with no edit — confirm, do not change it)

## Acceptance
- `bash tests/path-guard.sh` passes, and covers at least: an owned file allowed; a file under an owned directory allowed;
  a Touches path allowed; an unrelated file blocked; `.orchestra/report.json` allowed; `lib/../outside` blocked; an
  absolute path outside root blocked; a missing `paths.json` blocks nothing and logs; every block appends to
  `.orchestra/path-guard.log`; the reason names the path and
  `out_of_scope_needed`; `terminate` is never set.
- The suite drives the extension's **real `tool_call` hook** through `m.default(fakePi)`, not only `decide` — the wiring
  is part of what can break.
- Every case is mutation-checked: disabling the block, dropping the `..` normalization, and dropping the `.orchestra`
  exemption each make at least one case fail. Record the counts in the report.
- `bash tests/all.sh` passes with the new suite included.
- proof: `bash tests/path-guard.sh`
- proof: `bash tests/all.sh`

## Out of scope
- Writing `paths.json`, the `-e` flag, the sandbox bind, the refusal and the escape hatch: **T31**. This task's extension
  must work when the file is present and fail open when it is not; it does not change `bin/orchestra-worker` or
  `lib/harness/pi.sh`.
- Guarding `bash`, `read`, or MCP tools.
- Any change to `review`'s out-of-scope reporting: it stays, as the check on what the guard cannot see.

## Checks
- proof: `bash tests/path-guard.sh`
- proof: `bash tests/all.sh`