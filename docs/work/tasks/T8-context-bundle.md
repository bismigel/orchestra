---
id: T8
title: Worker context bundle - lib/context.py + run/scout materialize .orchestra/context.md
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
A worker (and a scout) reads one bundled context file alongside its spec: the architecture **Hard rules**, the
**decisions the spec cites**, the **lessons**, and the **scout's** files/tests/patterns. Today that context lives in
`docs/plan/*` and `docs/work/lessons.md` which the worker was never told to open, so every run misses it or re-derives
it. This is the local, no-network half of proposal 0005 (`docs/proposals/0005-forge-board.md`); the forge mirror and
the linked artifact are T9/T10. When done, `orchestra-worker run`/`scout` write `.orchestra/context.md` (scout:
`/home/worker/context.md`) and the prompts tell the agent to read it. `ORCHESTRA_BOARD=off` restores today's behaviour
exactly (no context file).

## Decisions
- New `lib/context.py`, stdlib only, run as `python3 -I "$here/lib/context.py"`. Reuse the existing front-matter /
  section parser: `sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))` then `import task_lint` and call
  `task_lint.parse(path)` (returns `(fm, sections)`, sections keyed by lowercased `##` heading). Do NOT write a second
  front-matter parser (lesson T6: reuse the existing helper). `python3 -I` drops the script dir from `sys.path`, so
  the explicit insert is required.
- CLI: `--repo R` (required, the main checkout — the planning pack lives there, not in the worktree), `--task ID`
  (required), `--spec F` (optional; default: `sorted(glob(<R>/<tasks-dir>/<ID>-*.md))[0]` — sorted, first match,
  deterministic; tasks dir from `ORCHESTRA_TASKS_DIR` env, default `docs/work/tasks`), `--out F` (optional; default
  stdout), `--max-bytes N` (optional, default 6000). Exit 0 on success including "nothing to bundle"; exit 2 only on a
  usage error. CLI/exit-code style: copy `lib/artifact.py`'s `main(argv)` argparse shape.
- Bundle = a Markdown document, sections in this fixed order, each included ONLY when its source exists and yields
  content:
  1. `## Hard rules` — from `<R>/docs/plan/architecture.md`: the section whose heading matches `^#{2,3}\s+.*hard rules`
     (case-insensitive), body up to the next heading of the same or higher level. Raw-line extraction (not
     `task_lint.parse`, which only captures `#{1,2}`). No match → skip.
  2. `## Decisions` — from `<R>/docs/plan/decisions.md`: every id matching `\b([DV]\d+)\b` found anywhere in the SPEC
     text; for each cited id include its table row (`^\|\s*<id>\s*\|...`) OR its heading block (`^#{2,4}\s+<id>\b...`
     up to the next heading of the same or higher level), in file order, deduplicated. No cited id present → skip.
  3. `## Lessons` — from `<R>/docs/work/lessons.md`: entries are `- ` bullets WITH their indented continuation lines
     (the real file wraps bullets over lines), plus `|` table data rows (skip the header row and `|---` separators,
     for a template-generated pack). Keep the LAST 20 entries only.
  4. `## Scout` — from `<dirname(R)>/<basename(R)>-worktrees/.scout/<ID>/scout.json` (the scout state dir cmd_scout
     uses): compact lines from `files_to_change` (`path — why`), then `tests_affected` (`path — test`), then `patterns`
     (`path — what`), in that order, taking lines until 30 total (drop the tail). Missing/invalid JSON → skip. Copy
     the defensive JSON loading + compact rendering style of `lib/scout_view.py`.
- Header (always, even when only one section survives): `# Task context: <ID> — <title>` (title from spec front
  matter, else ID), blank line, then the provenance sentence as ONE line: `Bundled by orchestra from the planning
  pack; the task spec is separate. The repository's rules override this file.` then a blank line before the sections.
- Cap: the FINAL output INCLUDING the marker is ≤ `--max-bytes`. Assemble the whole bundle, encode UTF-8; if longer
  than the cap, reserve the marker's length, cut the body at the last line boundary that fits in (cap − marker), and
  append exactly `\n[context truncated at <N> bytes; see docs/plan/ and the scout report for the rest]\n`.
- Nothing to bundle (no spec found, or none of the four sources yields content) → print nothing to stdout; with
  `--out`, write nothing AND remove a pre-existing out file (no stale context). Exit 0.
- Pure local read: no network, no subprocess, no git. Never writes outside `--out`.
- `bin/orchestra-worker` `load_config`: add `ORCHESTRA_BOARD=${ORCHESTRA_BOARD:-auto}` with validation
  `case "$ORCHESTRA_BOARD" in auto|off|forgejo|github) ;; *) die "ORCHESTRA_BOARD must be auto, off, forgejo or github (got '$ORCHESTRA_BOARD')" ;; esac`
  (mirror the ORCHESTRA_JEV/ORCHESTRA_HERDR validation lines). T9 adds the forge vars; T8 adds only this one.
- `cmd_run`: after the spec is resolved and `state="$wt/.orchestra"` exists (after the `mkdir -p "$state/..."` line,
  before `jev_auto`), materialize host-side, guarded so a dry run changes nothing and a feedback round (where `$spec`
  is empty) does not pass a directory as the spec:
  ```
  if [ "$dry" = 0 ] && [ "${ORCHESTRA_BOARD:-auto}" != off ]; then
    local -a cargs=(--repo "$repo" --task "$task" --out "$state/context.md")
    [ -z "$spec" ] || cargs+=(--spec "$wt/$spec")
    python3 -I "$here/lib/context.py" "${cargs[@]}" 2>/dev/null || log "warning: context bundle failed (continuing)"
  fi
  ```
  (`$spec` is worktree-relative here; `"$wt/$spec"` is the resolved file. On feedback `$spec` is empty → context.py
  falls back to the tasks dir.) Non-fatal: a bundle failure never blocks a run.
- `cmd_scout`: after `cp "$spec" "$state/home/spec.md"` (and the prompt_spec branch), before the prompt is built:
  `if [ "${ORCHESTRA_BOARD:-auto}" != off ]; then python3 -I "$here/lib/context.py" --repo "$repo" --task "$task" --spec "$state/home/spec.md" --out "$state/home/context.md" 2>/dev/null || true; fi`
- `prompts/worker.md` and `prompts/worker-ops.md`: after the "Read first, in this order…" paragraph add one sentence:
  "Task context: `.orchestra/context.md` (when present) bundles the hard rules, cited decisions, lessons and scout
  findings for this task — read it with the spec; the repository's rules still override." Do not change the report
  schema or any other prompt rule.
- `prompts/scout.md`: in "Read first" add `/home/worker/context.md` (when present) as bundled task context. The path is
  fixed (like SPEC/OUT), so NO new `{{...}}` placeholder and no change to the substitution loop in cmd_scout.
- `CHANGELOG.md`: add ONE bullet under the existing `## 0.8.0 (unreleased)` section noting the worker context bundle
  (`.orchestra/context.md`) and the new `ORCHESTRA_BOARD=auto|off|forgejo|github` key (default auto; off restores the
  previous behaviour). CONTRIBUTING requires new ORCHESTRA_* keys to be named in the changelog. T9/T10 extend it.
- No new config.example.env block, no guide/skill edits, no forge code, no artifact code (T9/T10).

## Owns
- `lib/context.py` (new)
- `tests/context.sh` (new)

## Touches
- `bin/orchestra-worker`: ONLY the ORCHESTRA_BOARD default+validation in load_config, the cmd_run materialization
  block, the cmd_scout materialization block. No other command, no usage-header change (no new subcommand in T8).
- `prompts/worker.md`: one added sentence in Read first.
- `prompts/worker-ops.md`: the same one sentence.
- `prompts/scout.md`: one added clause in Read first.
- `CHANGELOG.md`: one added bullet under `## 0.8.0 (unreleased)`.
- Read-only, must stay green (they call `run`/`scout` with fixture specs that have no docs/plan, so context.py emits
  nothing and writes no file): `tests/run.sh`, `tests/scout.sh`, `tests/prerun.sh`, `tests/freshness.sh`,
  `tests/herdr.sh`, `tests/decide.sh`, `tests/budget.sh`, `tests/egress.sh`. Do NOT edit them; if one fails, the wiring
  is wrong (lesson T4: a new step in front of run must leave every fixture-spec suite passing). Use `--skip-lint` in
  any new run fixture whose spec is minimal (the tests/freshness.sh `run_w` pattern).
- `tests/docs.sh`: read-only — it greps prompts for `orchestra-worker <word>`; the added sentences must NOT introduce
  a new command word (they name no orchestra-worker command).

## Acceptance
- proof: `bash tests/context.sh`
- proof: `bash tests/all.sh`
- proof: `shellcheck -S warning bin/orchestra-worker`
- proof: `python3 -I lib/context.py --repo . --task T8 | grep -q '## Lessons'` (this repo has docs/work/lessons.md and
  no docs/plan, so the bundle is lessons-only and must still render)
- Orchestrator: read the rendered bundle for a real task; confirm hard rules + cited decisions appear and uncited ones
  do not; confirm a worker run with ORCHESTRA_BOARD=off writes no context.md.

`tests/context.sh` must cover (offline, stdlib fake fixtures, the tests/artifact.sh ok/bad style):
1. Fixture repo with `docs/plan/architecture.md` (a `## Hard rules` section + an unrelated section),
   `docs/plan/decisions.md` (a `| D1 | … |` table row AND a `### V2` heading block, plus an uncited `| D9 |` row),
   `docs/work/lessons.md` (25 bullets), a spec citing `D1` and `V2`, and a scout.json fixture → bundle contains the
   hard-rules text, the D1 row, the V2 block, ≤20 lessons bullets, scout lines; does NOT contain D9 or the unrelated
   architecture section.
2. `--max-bytes 300` → output ≤ ~360 bytes and contains the exact truncation marker.
3. No planning pack (empty repo, spec only) → stdout empty, exit 0; a pre-existing `--out` file is removed.
4. `--out F` writes the bundle to F.
5. Decisions cited only via a `### D3` heading block (no table) are extracted.
6. Run integration (reuse tests/run.sh's fake-harness env: ORCHESTRA_HARNESS=tests/fixtures/fake-harness.sh,
   ORCHESTRA_MODEL=fake/worker-1, fake key): a fixture repo WITH a planning pack → after `run`, the worktree has
   `.orchestra/context.md` containing the hard rules; with `ORCHESTRA_BOARD=off` → no `.orchestra/context.md`.
7. Scout integration (tests/fixtures/scout-harness.sh): a fixture repo with a planning pack → after `scout`,
   `<state>/home/context.md` exists.
8. `ORCHESTRA_BOARD=bogus` → load_config dies (exit 2) before any run (the tests/herdr.sh bogus-value pattern).
9. Dry run on an EXISTING worktree (fixture repo with a planning pack) → no `.orchestra/context.md` written.
10. Feedback round (`run <id> --feedback f.md`, dry=0, fixture repo with a planning pack, spec resolved from the tasks
    dir) → `.orchestra/context.md` is (re)written and contains the hard rules.

## Out of scope
- Forge mirror, board.json, issues/labels/milestones, `board` subcommand (T9).
- Context artifact publishing and the issue link (T10).
- config.example.env board block, planning/orchestrator guide and skill edits, CHANGELOG (T9/T10).
- Any sandbox, egress, key-handling or report-schema change.
