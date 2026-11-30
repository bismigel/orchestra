# Planning guide: `plan` and `refine`

For the orchestrating agent. Workers do better work from better specs; this is how specs get good. The why is in
[proposals/0001](proposals/0001-plan-and-refine.md). Templates are in [`templates/`](../templates/).

## `plan`: a new project (or a major new phase)
Lead a planning session with the human. Its output is a **planning pack** in the repository, which is also the state:
the session can stop at any checkpoint and resume from the files.

| Path | From template | Phase |
|---|---|---|
| `docs/plan/brief.md` | `brief.md` | Discover |
| `docs/plan/decisions.md` | `decisions.md` | Decide (and every phase after) |
| `docs/plan/scope.md` | `scope.md` | Decide |
| `docs/plan/architecture.md` | `architecture.md` | Decide |
| `docs/plan/wireframes/*.html` | `wireframe.html` | Design |
| `docs/work/BOARD.md`, `docs/work/tasks/Txx-*.md` | `task.md` | Decompose |
| `docs/work/board.json` | (forge mirror state) | Decompose/Check |
| `docs/work/lessons.md` | `lessons.md` | after every landed task |
| `AGENTS.md` (or `CLAUDE.md`) | | Check |
| `.orchestra/config.env` | `config/config.example.env` | Check |

### 1. Discover
Ask only what the human knows and the repository can't tell you. Rounds of **at most four questions**, each with a
recommended answer the human can just accept. Cover: who uses it and for what, what "working" looks like, budget and
deadline, hosting, data sensitivity (personal data? money?), hard constraints, what it must not do. Write
`brief.md`. **Checkpoint:** the human confirms the brief.

**Existing code? Map it before you ask.** When the Floorplan skill is installed (the Claude Code plugin, the pi
package, the Codex plugin), ask for a floorplan of the repository before the first round: `floorplan/` at the root, an
interactive map of the parts, files and endpoints that exist today, named in plain words, plus a **health check** of the
mistakes AI-built apps usually carry (keys in code or sent to the browser, tables and storage rules anyone can read,
endpoints with no sign-in, webhooks anyone can fake). Plan the phase against the map: what already exists goes into
`brief.md` as measured facts, and the parts `architecture.md` names come from it. Two rules. It is a reading aid, so
open the file behind a card before planning a change against it — a map that names a page does not prove what the page
does. And it is never committed: the folder ignores itself, and the pack states only that the map exists and what it
confirmed.

### 2. Decide
Propose, don't ask: the stack, the architecture, the data and security rules, the MVP cut line. Each becomes a row in
`decisions.md` (D1…Dn) with the reason and the rejected alternatives. Bring the human only the decisions that need
them (product, money, risk), with a recommendation each. Write `scope.md` and `architecture.md`; every rule in
architecture's "Hard rules" must be testable. **Checkpoint:** decisions approved; approved ones are frozen.

### 3. Design
One wireframe per MVP screen from `wireframe.html`: real content, empty and error states, phone width, both themes.
Number every element that matters and map each number to a story and any rule. APIs and CLIs get request/response or
command transcripts instead. **Checkpoint:** the human has looked at them (send the file path or a preview link).

**Blueprint the system, not only the screens.** With the pack's Decide phase approved and before you decompose, ask
Floorplan for a **blueprint** with the pack as its source (`docs/plan/brief.md`, `scope.md` and `architecture.md`, not a
paste of the chat): the same map, of the parts, files, endpoints and screens the plan will need, every card marked as a
plan. Its design review lists what the plan still leaves open — turn each one into a row in `decisions.md` (or an
explicit assumption in the brief) before Decompose, then ask it to redraw from the updated pack. The blueprint is
derived from the pack: when the two disagree, the pack wins. Wireframes stay the screen-level artifact; the blueprint is
the system-level one. Once tasks land, "update the floorplan" re-reads only what changed and marks the cards the wave
touched, which makes the next phase's Discover cheap.

### 4. Decompose
Turn stories into tasks of one worker run each (rule of thumb ≤ 8 files, ≤ 400 changed lines; a scout's `size`
estimate tells you when a draft is over). For each: delegation
class, Owns (disjoint unless chained), Touches with rules, decisions, worker-runnable acceptance, orchestrator checks,
out of scope. Group into waves; chain tasks that must edit the same file. Contracts (shared interfaces, schema,
deploy config) get their own tasks done by the orchestrator first.

Once the task files and `BOARD.md` exist, run `orchestra-worker board sync` to mirror them to the repository's forge:
issues + `orchestra`/`status:*`/`delegation:*` labels + `wave-<w>` milestones (Forgejo 17 has no projects/boards API;
a `/projects` kanban view is a human UI overlay you attach once). A context artifact is published only for visual
tasks: set `artifact: visual` (or reference a wireframe in the spec); text-only tasks get no artifact. Cite
decisions by id (D#/V#) in each spec so the bundle picks them up. The task files stay the source of truth and the forge
is a one-way mirror: `ORCHESTRA_BOARD=off`, no forge remote, no token or an unreachable forge keeps the local
markdown board only.

### 5. Check
Run `refine all`. Write `AGENTS.md`/`CLAUDE.md` from decisions and hard rules, and `.orchestra/config.env`. The pack
is done when the first wave is ready and `orchestra-task lint` passes.

## `refine`: make tasks ready
`refine <task>`, `refine <wave>` or `refine all`. Run it before launching workers, after any decision changes, and on a
task that came back with open questions.

1. Run `orchestra-task lint <ids>` and fix everything it reports (the mechanical half).
   Then **scout** each task beyond a few files: `orchestra-worker scout <id> --spec <task file>`. A read-only worker
   reads the spec against the code and reports where the things it names really live, files and tests the spec
   missed, the pattern to copy, whether the acceptance commands run, and the size, ending with a block to paste
   into Touches. This is the legwork behind the "paths", "tests" and "fits one run" checks below; delegating it costs
   cents, and you keep the judgment of what to accept.
2. For each task, check the judgment half of the **definition of ready**:
   - The goal states the **user-visible result** (what changes for the person using it), not only markup or code.
   - **Every decision** the task needs is written as a rule. Search the spec for "should", "maybe", "or", "decide",
     "appropriate": each is a judgment call to settle now.
   - `split` tasks: the risky cases are **test rows you wrote** (input, exact expected output), including negatives:
     what must not change.
   - **Paths hold what the spec says.** Open each one: the page, handler or test the spec means really lives there
     (a spec that names a page but not the file it lives in sends the worker somewhere else).
   - **Tests that assert behaviour this task changes** are listed in Touches (grep for the strings and markup it
     changes).
   - **Visual and live checks** are orchestrator checks, never worker acceptance.
   - The spec matches the **current base branch** (decisions or files changed since it was written?).
   - It fits one worker run; otherwise split it into chained tasks.
3. Read `docs/work/lessons.md` and apply every rule that fits.
4. Output per task: the rewritten spec, **ready / not ready**, and the decisions still needed, asked as questions with
   a recommended answer. Set `status: ready` only when it is.
5. After rewriting a spec, re-run `orchestra-worker board sync`: it updates the forge issue and, for visual tasks,
   its context artifact in place (an unchanged task makes no API writes).

## What workers can do during planning
Planning is judgment, but plenty of it is legwork a worker does for cents. Delegate:
- **Scouting** a draft spec (`orchestra-worker scout`): paths, call sites, affected tests, patterns, commands, size.
- **Filling task skeletons** from an outline you wrote: front matter, sections, Owns/Touches from the scout's
  paste block, test files for test rows you wrote (as a normal `worker` task on the task files).
- **Mechanical lint fixes** across many task files, BOARD.md updates, status docs.
Keep: the brief, decisions, scope and MVP line, classification, risky test rows, lessons.

## After each landed task
Set `status: done` in the task file and run `orchestra-worker board sync`: it closes the forge issue (when the forge
layer is on; otherwise the local board is unchanged).

Add a line to `docs/work/lessons.md` for every spec gap the review found: what the spec missed, and the rule that
would have caught it. `refine` reads that file, so the checklist grows from real misses.
