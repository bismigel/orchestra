#!/usr/bin/env bash
# context: the local planning-pack bundle (lib/context.py) and its run/scout materialization.
# Offline: stdlib fixtures and the fake/scout harnesses, no model calls, no network.
set -uo pipefail

main() {
  local _v; for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
  local root; root=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
  local W="$root/bin/orchestra-worker" CTX="$root/lib/context.py"
  local FAKE_H="$root/tests/fixtures/fake-harness.sh" SCOUT_H="$root/tests/fixtures/scout-harness.sh"
  local TMP; TMP=$(mktemp -d)
  export XDG_CONFIG_HOME="$TMP/cfg"; mkdir -p "$XDG_CONFIG_HOME"
  # shellcheck disable=SC2064  # expanded now on purpose: TMP is out of scope when the trap runs
  trap "rm -rf $(printf '%q' "$TMP")" EXIT
  local pass=0 fail=0

  ok()  { pass=$((pass+1)); echo "ok   $*"; }
  bad() { fail=$((fail+1)); echo "FAIL $*"; }
  check_rc() { local want=$1 name=$2 got=$3
    if [ "$got" = "$want" ]; then ok "$name (rc $got)"; else bad "$name: rc $got, want $want"; fi; }
  has() { local text=$1 needle=$2 name=$3
    if grep -qF -- "$needle" <<<"$text"; then ok "$name"; else bad "$name: missing '$needle'"; fi; }
  lacks() { local text=$1 needle=$2 name=$3
    if grep -qF -- "$needle" <<<"$text"; then bad "$name: has '$needle'"; else ok "$name"; fi; }
  file_has() { local file=$1 needle=$2 name=$3
    if grep -qF -- "$needle" "$file"; then ok "$name"; else bad "$name: '$file' lacks '$needle'"; fi; }
  file_lacks() { local file=$1 needle=$2 name=$3
    if grep -qF -- "$needle" "$file"; then bad "$name: '$file' has '$needle'"; else ok "$name"; fi; }

  # 1. A planning pack: hard rules, cited decisions, lessons and scout findings in one bundle.
  local PACK="$TMP/pack"
  mkdir -p "$PACK/docs/plan" "$PACK/docs/work/tasks" "$TMP/pack-worktrees/.scout/A1"
  cat > "$PACK/docs/plan/architecture.md" <<'ARCH'
# Architecture

Intro text.

## Overview

secret overview text

## Hard rules

- Hard rule one: keep the invariant.
- Hard rule two: never weaken the guard.

### Details

- A nested hard-rule detail.

## Unrelated

secret unrelated text
ARCH
  cat > "$PACK/docs/plan/decisions.md" <<'DEC'
# Decisions

| ID | Decision |
|----|----------|
| D1 | Use the existing helper. |
| D9 | Uncited table row. |

### V2

Version two heading block: reuse the parser.

More V2 text.

### D3

D3 heading only: keep headings as blocks.
DEC
  {
    echo '# Lessons'
    echo ''
    local i
    for i in $(seq -w 1 25); do
      echo "- lesson $i: a wrapped rule."
      if [ "$i" = "06" ]; then echo "  continuation for lesson $i wraps here."; fi
    done
  } > "$PACK/docs/work/lessons.md"
  cat > "$PACK/docs/work/tasks/A1-context.md" <<'SPEC'
---
id: A1
title: Context fixture
status: ready
depends: none
delegation: worker
---
## Goal

Cite D1 and V2 in this spec.

## Out of scope
- nothing
SPEC
  cat > "$PACK/docs/work/tasks/A1-heading.md" <<'SPEC'
---
id: A1
title: Heading decision fixture
status: ready
depends: none
delegation: worker
---
## Goal

Only D3 is cited here.

## Out of scope
- nothing
SPEC
  cat > "$TMP/pack-worktrees/.scout/A1/scout.json" <<'SCOUT'
{
  "task": "A1",
  "files_to_change": [
    {"path": "src/a.py", "why": "the new handler", "in_spec": false}
  ],
  "tests_affected": [
    {"path": "tests/test_a.py", "test": "TestHandler", "why": "the rendered text changes"}
  ],
  "patterns": [
    {"path": "lib/p.py", "what": "the helper to copy"}
  ]
}
SCOUT

  local out rc
  out=$(python3 -I "$CTX" --repo "$PACK" --task A1 2> "$TMP/err"); rc=$?
  check_rc 0 "a full planning pack bundles" "$rc"
  has "$out" "# Task context: A1 — Context fixture" "the header names the id and title"
  has "$out" "Bundled by orchestra from the planning pack; the task spec is separate. The repository's rules override this file." "the provenance is one line"
  has "$out" "## Hard rules" "hard rules section is present"
  has "$out" "Hard rule one: keep the invariant." "hard rules text appears"
  has "$out" "A nested hard-rule detail." "nested hard-rule lines stay in the section"
  lacks "$out" "secret overview text" "the unrelated architecture section is skipped"
  lacks "$out" "secret unrelated text" "the trailing architecture section is skipped"
  has "$out" "## Decisions" "decisions section is present"
  has "$out" "| D1 | Use the existing helper. |" "the cited D1 table row appears"
  has "$out" "### V2" "the cited V2 heading block appears"
  has "$out" "Version two heading block: reuse the parser." "the V2 block body appears"
  lacks "$out" "Uncited table row." "an uncited D9 row is skipped"
  has "$out" "## Lessons" "lessons section is present"
  has "$out" "lesson 25:" "the newest lesson appears"
  lacks "$out" "lesson 05:" "only the last 20 lessons are kept"
  has "$out" "continuation for lesson 06 wraps here." "a wrapped lesson keeps its continuation line"
  local lessons; lessons=$(grep -c '^- lesson' <<<"$out")
  [ "$lessons" = 20 ] && ok "exactly 20 lesson bullets are kept" || bad "lesson bullets: $lessons, want 20"
  has "$out" "## Scout" "scout section is present"
  has "$out" "src/a.py — the new handler" "scout files_to_change renders path — why"
  has "$out" "tests/test_a.py — TestHandler" "scout tests_affected renders path — test"
  has "$out" "lib/p.py — the helper to copy" "scout patterns renders path — what"
  local fl tl pl
  fl=$(grep -nF 'src/a.py —' <<<"$out" | head -1 | cut -d: -f1)
  tl=$(grep -nF 'tests/test_a.py —' <<<"$out" | head -1 | cut -d: -f1)
  pl=$(grep -nF 'lib/p.py —' <<<"$out" | head -1 | cut -d: -f1)
  if [ -n "$fl" ] && [ -n "$tl" ] && [ -n "$pl" ] && [ "$fl" -lt "$tl" ] && [ "$tl" -lt "$pl" ]; then
    ok "scout lines keep files, then tests, then patterns"
  else bad "scout line order: files=$fl tests=$tl patterns=$pl"; fi

  # 2. The cap includes the truncation marker.
  python3 -I "$CTX" --repo "$PACK" --task A1 --max-bytes 300 > "$TMP/capped" 2>/dev/null
  local bytes; bytes=$(wc -c < "$TMP/capped")
  [ "$bytes" -le 300 ] && ok "the capped bundle is at most 300 bytes ($bytes)" \
    || bad "capped bundle is $bytes bytes, want <= 300"
  file_has "$TMP/capped" '[context truncated at 300 bytes; see docs/plan/ and the scout report for the rest]' \
    "the exact truncation marker is present"

  # 3. Nothing to bundle: stdout empty, exit 0, and a pre-existing out file is removed.
  local EMPTY="$TMP/empty"; mkdir -p "$EMPTY"
  cat > "$EMPTY/spec.md" <<'SPEC'
---
id: Z1
title: Nothing to bundle
---
## Goal
No planning pack at all.
SPEC
  out=$(python3 -I "$CTX" --repo "$EMPTY" --task Z1 --spec "$EMPTY/spec.md" 2>/dev/null); rc=$?
  check_rc 0 "nothing to bundle exits 0" "$rc"
  [ -z "$out" ] && ok "nothing to bundle prints nothing" || bad "nothing to bundle printed: $out"
  printf 'stale context\n' > "$TMP/no-context.md"
  python3 -I "$CTX" --repo "$EMPTY" --task Z1 --spec "$EMPTY/spec.md" --out "$TMP/no-context.md" 2>/dev/null
  [ ! -e "$TMP/no-context.md" ] && ok "a pre-existing out file is removed" || bad "a stale out file survived"

  # 4. --out writes the bundle there and stdout stays empty.
  python3 -I "$CTX" --repo "$PACK" --task A1 --out "$TMP/bundle.md" > "$TMP/out" 2> "$TMP/err"; rc=$?
  check_rc 0 "--out exits 0" "$rc"
  [ -f "$TMP/bundle.md" ] && ok "--out writes the bundle" || bad "--out wrote no file"
  file_has "$TMP/bundle.md" "## Hard rules" "--out file has the hard rules"
  [ -s "$TMP/out" ] && bad "--out also wrote stdout" || ok "--out leaves stdout empty"

  # 5. A cited id that exists only as a heading block is extracted.
  out=$(python3 -I "$CTX" --repo "$PACK" --task A1 --spec "$PACK/docs/work/tasks/A1-heading.md" 2>/dev/null); rc=$?
  check_rc 0 "a heading-only decision bundles" "$rc"
  has "$out" "### D3" "the D3 heading block appears"
  has "$out" "D3 heading only: keep headings as blocks." "the D3 heading body appears"
  lacks "$out" "Use the existing helper." "an uncited D1 row is skipped"

  # Run fixture: a real repository with a planning pack and task-board specs.
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_ALLOWED_MODELS=fake/worker-1
  export ORCHESTRA_KEY_ENV=FAKE_API_KEY ORCHESTRA_KEY_CMD='printf %s "$FAKE_SECRET"'
  export FAKE_SECRET="sk-test-$RANDOM$RANDOM" FAKE_MODEL=fake/worker-1
  export ORCHESTRA_TIMEOUT=60s ORCHESTRA_SANDBOX=none ORCHESTRA_ALLOW_UNSANDBOXED=1
  export ORCHESTRA_TEST_ROOT="$root" ORCHESTRA_HARNESS="$FAKE_H"
  local IREPO="$TMP/irepo"
  mkdir -p "$IREPO/docs/plan" "$IREPO/docs/work/tasks" "$IREPO/src"
  cat > "$IREPO/docs/plan/architecture.md" <<'ARCH'
# Architecture

## Hard rules

- Integration hard rule: keep the invariant.
ARCH
  printf '# Lessons\n\n- Integration lesson: keep it.\n' > "$IREPO/docs/work/lessons.md"
  printf 'x\n' > "$IREPO/src/app.py"
  local id
  for id in R1 R2 S1 FB; do
    cat > "$IREPO/docs/work/tasks/$id-context.md" <<SPEC
---
id: $id
title: Context $id fixture
status: ready
depends: none
delegation: worker
---
## Goal

A fixture spec for $id.

## Out of scope
- nothing
SPEC
  done
  git init -q -b main "$IREPO"
  git -C "$IREPO" add -A
  git -C "$IREPO" commit -qm init

  # 6. run materializes .orchestra/context.md; ORCHESTRA_BOARD=off writes none.
  out=$(cd "$IREPO" && "$W" run R1 --spec docs/work/tasks/R1-context.md --skip-lint 2>&1); rc=$?
  check_rc 0 "run with a planning pack exits 0" "$rc"
  local R1WT="$TMP/irepo-worktrees/R1"
  if [ -f "$R1WT/.orchestra/notes.md" ]; then ok "run pre-creates the notes ledger"; else bad "run wrote no .orchestra/notes.md"; fi
  if [ -f "$R1WT/.orchestra/context.md" ]; then
    ok "run writes .orchestra/context.md"
    file_has "$R1WT/.orchestra/context.md" "Integration hard rule: keep the invariant." "the run bundle has the hard rules"
  else
    bad "run wrote no .orchestra/context.md"; sed 's/^/     /' "$out" | tail -10
  fi
  out=$(cd "$IREPO" && ORCHESTRA_BOARD=off "$W" run R2 --spec docs/work/tasks/R2-context.md --skip-lint 2>&1); rc=$?
  check_rc 0 "run with ORCHESTRA_BOARD=off exits 0" "$rc"
  # board=off writes no BUNDLE, but the file must still exist: the prompt tells the worker to read it, and a missing
  # file costs a tool call and an ENOENT (58 of them across 63 traces on 2026-12-15).
  if [ -f "$TMP/irepo-worktrees/R2/.orchestra/context.md" ]; then
    file_has "$TMP/irepo-worktrees/R2/.orchestra/context.md" "There is no bundle for this task" \
      "ORCHESTRA_BOARD=off writes a stub the worker can act on"
    file_lacks "$TMP/irepo-worktrees/R2/.orchestra/context.md" "Integration hard rule" \
      "ORCHESTRA_BOARD=off writes the stub only, not a leaked bundle"
  else
    bad "ORCHESTRA_BOARD=off wrote no .orchestra/context.md at all (the prompt tells the worker to read it)"
  fi

  # 7. scout materializes /home/worker/context.md (state/home/context.md on the host).
  out=$(cd "$IREPO" && ORCHESTRA_HARNESS="$SCOUT_H" "$W" scout S1 --spec docs/work/tasks/S1-context.md 2>&1); rc=$?
  check_rc 0 "scout with a planning pack exits 0" "$rc"
  local SCTX="$TMP/irepo-worktrees/.scout/S1/home/context.md"
  if [ -f "$SCTX" ]; then
    ok "scout writes home/context.md"
    file_has "$SCTX" "Integration hard rule: keep the invariant." "the scout bundle has the hard rules"
  else
    bad "scout wrote no home/context.md"; sed 's/^/     /' "$out" | tail -10
  fi

  # 8. A bogus ORCHESTRA_BOARD is a config error before any run.
  out=$(cd "$IREPO" && ORCHESTRA_BOARD=bogus "$W" run B1 --prompt x --dry-run 2>&1); rc=$?
  check_rc 2 "a bogus ORCHESTRA_BOARD is refused" "$rc"
  has "$out" "ORCHESTRA_BOARD must be auto, off, forgejo or github" "the error names the valid values"

  # 9. A dry run on an existing worktree writes no context file.
  git -C "$IREPO" worktree add -q -b task/D1 "$TMP/irepo-worktrees/D1" HEAD
  out=$(cd "$IREPO" && "$W" run D1 --spec docs/work/tasks/R1-context.md --dry-run --skip-lint 2>&1); rc=$?
  check_rc 0 "a dry run on an existing worktree exits 0" "$rc"
  [ ! -e "$TMP/irepo-worktrees/D1/.orchestra/context.md" ] && ok "a dry run writes no context file" \
    || bad "a dry run wrote .orchestra/context.md"

  # 10. A feedback round (no --spec) re-resolves the board spec and rewrites the context.
  git -C "$IREPO" worktree add -q -b task/FB "$TMP/irepo-worktrees/FB" HEAD
  mkdir -p "$TMP/irepo-worktrees/FB/.orchestra"
  printf 'stale context\n' > "$TMP/irepo-worktrees/FB/.orchestra/context.md"
  printf 'Please adjust the fixture.\n' > "$TMP/feedback.md"
  out=$(cd "$IREPO" && "$W" run FB --feedback "$TMP/feedback.md" 2>&1); rc=$?
  check_rc 0 "a feedback round exits 0" "$rc"
  if [ -f "$TMP/irepo-worktrees/FB/.orchestra/context.md" ]; then
    ok "a feedback round writes context.md"
    file_has "$TMP/irepo-worktrees/FB/.orchestra/context.md" "Integration hard rule: keep the invariant." \
      "the feedback bundle has the hard rules"
    file_lacks "$TMP/irepo-worktrees/FB/.orchestra/context.md" "stale context" "the feedback bundle replaced the stale file"
  else
    bad "a feedback round wrote no context.md"; sed 's/^/     /' "$out" | tail -10
  fi

  # 7. The ledger: a previous round's notes.md is bundled first, so a continuing round reads what the last one found
  # before it re-reads the architecture. GVS5H attributes its gain to decomposition and persistent context.
  local nd="$TMP/notes-state"; mkdir -p "$nd"
  printf -- '- **Tried:** the recursive form; disproven by the empty-input case.\n- **Keep:** the guard in lib/p.py.\n' > "$nd/notes.md"
  out=$(python3 -I "$CTX" --repo "$PACK" --task A1 --out "$nd/context.md" 2>/dev/null)
  file_has "$nd/context.md" "## Notes from the previous round" "the ledger is a section"
  file_has "$nd/context.md" "disproven by the empty-input case" "the ledger text appears"
  if python3 -c '
import sys
t = open(sys.argv[1]).read()
assert t.index("## Notes from the previous round") < t.index("## Hard rules"), "notes must come first"
' "$nd/context.md" 2>/dev/null; then ok "the ledger comes before the hard rules"
  else bad "the ledger is not the first section"; fi
  # Bounded: a worker that ignores the word limit cannot blow the bundle.
  python3 -c "print('- **Topic:** ' + 'x'*20000)" > "$nd/notes.md"
  python3 -I "$CTX" --repo "$PACK" --task A1 --out "$nd/context.md" --max-bytes 60000 2>/dev/null
  local nbytes; nbytes=$(python3 -c '
import sys,re
t=open(sys.argv[1]).read()
m=re.search(r"## Notes from the previous round\n\n(.*?)\n\n## ", t, re.S)
print(len(m.group(1)) if m else -1)' "$nd/context.md")
  [ "$nbytes" -le 6000 ] && [ "$nbytes" -gt 0 ] && ok "the ledger is capped at 6000 chars ($nbytes)" \
    || bad "ledger cap: $nbytes chars"
  rm -f "$nd/notes.md"
  python3 -I "$CTX" --repo "$PACK" --task A1 --out "$nd/context.md" 2>/dev/null
  file_lacks "$nd/context.md" "Notes from the previous round" "no notes file: no ledger section"

  echo "context: $pass passed, $fail failed"
  [ "$fail" = 0 ]
}

main "$@"
