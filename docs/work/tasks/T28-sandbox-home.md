---
id: T28
title: The sandbox home lives outside the worktree, so a tree-walking lint sees the tree
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
The sandbox's `HOME` is not inside the worktree. A repository whose gate walks its own tree (size, secrets, licence, TODO
lints) sees the repository and nothing else — no downloaded Go modules, no package caches, no protobuf fixtures from a
dependency — and the same is true for `prove` and `land`, which run that gate on the worker's tree.

## Evidence
- `bin/orchestra-worker` sets `HOME="$state/home"` where `state` is `<worktree>/.orchestra`, so a run that uses the shared
  Go cache leaves it at `<worktree>/.orchestra/home/go/pkg/mod`.
- easyshortlist, 2026-12-08: `check-size.sh` walks the worktree for hand-written `.go` files and failed T207 and T208 on
  5 314-line protobuf test fixtures that are downloaded dependencies inside the run state. The failure reads *"a
  hand-written file is over budget"* — a lie about the tree. They patched their linter to prune `.orchestra`; the next
  repository with a size, secrets, licence or TODO lint pays the same tax.
- The same shape is open as issue **#42**: `prove` in a repo whose gate copies the tree dies on
  `.orchestra/home/go/pkg/mod/...` with *permission denied* (`pkg/mod` is 0555), 23 of 25 guard cases then report "wrong",
  and the gate never reaches the real checks.

## Decisions
- **Default home**: `${XDG_CACHE_HOME:-$HOME/.cache}/orchestra/home`, shared across tasks and repositories on purpose —
  a Go module or uv cache that is reused is the reason the mount exists. One directory, outside every git tree.
- **Override**: `ORCHESTRA_SANDBOX_HOME` in a profile sets it (an absolute path; a relative one is refused with exit 2,
  because a relative home is how the worktree got involved in the first place).
- **No migration of the old path.** If `<worktree>/.orchestra/home` exists it is ignored and left alone: honouring it "just
  once" would keep the bug alive in every repository that has it. `clean` reports the directory it is not removing, so a
  large one is visible rather than surprising.
- **`doctor` says where it is** (`home: /home/you/.cache/orchestra/home, shared`), because this is the kind of path a
  person needs once and should not have to grep for.
- **The worktree stays free of run state**: nothing under `.orchestra/` may hold caches, downloads or homes — it holds the
  claim, the log, the report, the proofs and the result, all orchestra's own.
- **Docs**: `docs/security.md` and the README's sandbox section name the home and say that a tree-walking lint no longer
  needs a prune rule (and that it did before this change).

## Owns
- `bin/orchestra-worker`: the sandbox `HOME`, the `ORCHESTRA_SANDBOX_HOME` key, `doctor`'s line, `clean`'s note.

## Touches
- `config/config.example.env`: the key, commented, beside the cache-mount block.
- `tests/egress.sh` or `tests/run.sh` (whichever asserts the sandbox's environment): the home is the configured path and
  is outside the worktree; a relative `ORCHESTRA_SANDBOX_HOME` is refused (exit 2).
- `tests/doctor.sh`: the home line.
- `docs/security.md`: where the home is and why it is not in the tree.
- `README.md`: the same, one line in the sandbox section.
- `docs/work/lessons.md`: one line — a path that a repository's gate walks must not be inside the repository.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/doctor.sh`
- proof: `bash tests/all.sh`
- Manual: in a scratch repo whose gate is `find . -name '*.go' | wc -l`, run a task with the Go cache warm; the count equals
  the repository's own files, and `find <worktree> -name pkg -path '*go*'` returns nothing.

## Out of scope
- Removing the old `<worktree>/.orchestra/home` directories that exist today (a `clean --all` follow-up, not this task).
- The sandbox's other mounts.
- Any per-repository prune advice: the point is that no repository needs one.