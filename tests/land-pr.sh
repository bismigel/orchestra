#!/usr/bin/env bash
# land --pr: the push step must report why it failed, and must not depend on guessing the right remote.
# Offline: a bare remote in $TMP, no network, no model calls. Fixture: one repo on main, one task
# worktree with a change, proven before each land.
#
# Cases:
#   1. ORCHESTRA_PR_PUSH_CMD explicit  -> used verbatim (and its output shown on failure).
#   2. no variable, base remote works  -> pushes to the remote the base names.
#   3. no variable, base remote broken -> falls back to origin and lands anyway.
#   4. the repository's pre-push hook refuses the tree -> the hook's own words reach the operator, and
#      the message does NOT blame ORCHESTRA_PR_PUSH_CMD (the 2026-12-09 misdiagnosis).
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
WORKER="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export XDG_CONFIG_HOME="$TMP/config"; mkdir -p "$XDG_CONFIG_HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
has()      { if grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3: '$1' lacks '$2'"; sed 's/^/     /' "$1"; fi; }
hasnt()    { if grep -qF -- "$2" "$1"; then bad "$3: '$1' has '$2'"; sed 's/^/     /' "$1"; else ok "$3"; fi; }

REPO="$TMP/repo"; WT="$TMP/repo-worktrees/P1"
REMOTE="$TMP/remote.git"; BROKEN="$TMP/broken.git"
# The fixture owns its hooks: this machine sets core.hooksPath globally (a PR-only guard), and a test
# that inherits it would be measuring that guard instead of orchestra's push step.
HOOKS="$TMP/hooks"; mkdir -p "$HOOKS"
git init -q --bare "$REMOTE"
git clone -q -c core.hooksPath="$HOOKS" "$REMOTE" "$REPO" 2>/dev/null
git -C "$REPO" config core.hooksPath "$HOOKS"
git -C "$REPO" commit -q --allow-empty -m init
git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" checkout -q -B main origin/main
mkdir -p "$REPO/docs/work/tasks"
cat > "$REPO/docs/work/tasks/P1-greet.md" <<'SPEC'
---
id: P1
title: Add greeting
status: ready
depends: none
delegation: worker
---
## Acceptance
- proof: `test -f greet.txt`

## Out of scope
- nothing
SPEC
git -C "$REPO" add -A && git -C "$REPO" commit -qm spec && git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" worktree add -q -b task/P1 "$WT" origin/main
printf 'hi\n' > "$WT/greet.txt"
mkdir -p "$WT/.orchestra/runs"; : > "$WT/.orchestra/runs/run-1.jsonl"

# The PR step is stubbed: it records what it was called with and succeeds.
cat > "$TMP/pr.sh" <<'PR'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "${ORCHESTRA_PR_HEAD:-}" "${ORCHESTRA_PR_BASE:-}" "${ORCHESTRA_PR_TITLE:-}" >> "$PR_LOG"
echo "stub PR: ${ORCHESTRA_PR_HEAD:-}"
PR
chmod +x "$TMP/pr.sh"

prove() {
  ( cd "$REPO" && ORCHESTRA_BASE=origin/main ORCHESTRA_GATE=true "$WORKER" prove P1 ) \
    >/dev/null 2>"$TMP/err" || { bad "prove failed"; sed 's/^/     /' "$TMP/err"; return 1; }
}

# land <base> [extra env...]: runs land --pr, capturing stdout+stderr into $TMP/out and the rc into rc.
land() {
  local base=$1; shift
  rc=1
  ( cd "$REPO" && env ORCHESTRA_BASE="$base" ORCHESTRA_GATE=true ORCHESTRA_PR_CMD="$TMP/pr.sh" \
      PR_LOG="$TMP/prlog" "$@" "$WORKER" land P1 --pr ) >"$TMP/out" 2>&1
  rc=$?
}

# 1. An explicit push command is used, and its failure output is shown.
export ORCHESTRA_PR_PUSH_CMD='sh -c "echo explicit-push-ran; exit 1"'
prove && land origin/main
[ "$rc" != 0 ] && ok "explicit push failure fails the land" || bad "explicit push failure did not fail the land"
has "$TMP/out" "explicit-push-ran" "the explicit command's output is shown, not swallowed"
unset ORCHESTRA_PR_PUSH_CMD

# 2. No variable: the remote the base names is used (origin/main -> origin).
prove && land origin/main
[ "$rc" = 0 ] && ok "land --pr succeeds with the default remote" || { bad "default push failed (rc=$rc)"; sed 's/^/     /' "$TMP/out"; }
git -C "$REMOTE" rev-parse -q --verify refs/heads/orchestra/P1 >/dev/null \
  && ok "the branch reached the remote the base names" || bad "branch orchestra/P1 is not on the remote"
has "$TMP/prlog" "orchestra/P1|main|" "the PR hook got the pushed branch and the base branch"

# 3. A base remote that fetches but refuses every push must not stop the land: it falls back to origin.
git init -q --bare "$BROKEN"
git -C "$BROKEN" config core.hooksPath "$BROKEN/hooks"   # else an inherited global hooksPath wins
git -C "$REPO" push -q "$BROKEN" HEAD:main
printf '#!/bin/sh\necho "this remote refuses pushes" >&2\nexit 1\n' > "$BROKEN/hooks/pre-receive"
chmod +x "$BROKEN/hooks/pre-receive"
git -C "$REPO" remote add forkjo "$BROKEN"
git -C "$REPO" fetch -q forkjo
prove && land forkjo/main
[ "$rc" = 0 ] && ok "a broken base remote falls back to origin" || { bad "no fallback to origin (rc=$rc)"; sed 's/^/     /' "$TMP/out"; }
has "$TMP/out" "this remote refuses pushes" "the failing attempt is reported before the fallback succeeds"
git -C "$REMOTE" rev-parse -q --verify refs/heads/orchestra/P1 >/dev/null \
  && ok "the fallback push reached origin" || bad "the fallback did not push to origin"

# 4. A pre-push hook refusing the tree: its message must reach the operator, and the failure must not be
#    attributed to ORCHESTRA_PR_PUSH_CMD.
cat > "$HOOKS/pre-push" <<'HOOK'
#!/bin/sh
echo "gate: internal/scoring does not build (Span redeclared)" >&2
exit 1
HOOK
chmod +x "$HOOKS/pre-push"
prove && land origin/main
[ "$rc" != 0 ] && ok "a refusing pre-push hook fails the land" || bad "the land ignored a failing pre-push hook"
has   "$TMP/out" "Span redeclared" "the hook's own message is shown"
hasnt "$TMP/out" "ORCHESTRA_PR_PUSH_CMD" "the failure is not blamed on ORCHESTRA_PR_PUSH_CMD"
has   "$TMP/out" "pre-push hook" "the message names the likely cause"

printf '\n  %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]