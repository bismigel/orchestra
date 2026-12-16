#!/usr/bin/env bash
# land (push path): a refused push must say WHY, and only a base that really moved may cost a second proof.
# Offline: bare remotes in $TMP, hooks owned by the fixture, no network and no model calls.
#
# Cases:
#   1. a pre-push hook refuses                       -> git's words shown, "did NOT move", ONE proof, exit != 0
#   2. the base really moved under the push          -> "moved; rebasing and proving again", a second proof, landed
#   3. a quiet repository                            -> lands on the first push, one proof
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
WORKER="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export XDG_CONFIG_HOME="$TMP/config"; mkdir -p "$XDG_CONFIG_HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
has()   { if grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3: '$1' lacks '$2'"; sed 's/^/     /' "$1"; fi; }
hasnt() { if grep -qF -- "$2" "$1"; then bad "$3: '$1' has '$2'"; sed 's/^/     /' "$1"; else ok "$3"; fi; }
proofs() { grep -c 'PASS' "$1" || true; }

REMOTE="$TMP/remote.git"; HOOKS="$TMP/hooks"; REPO="$TMP/repo"; WT="$TMP/repo-worktrees/P1"
mkdir -p "$HOOKS"; git init -q --bare "$REMOTE"
git clone -q -c core.hooksPath="$HOOKS" "$REMOTE" "$REPO" 2>/dev/null
git -C "$REPO" config core.hooksPath "$HOOKS"       # the machine's global PR-only hook must not decide this
git -C "$REPO" commit -q --allow-empty -m init
git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" checkout -q -B main origin/main
cat > "$REPO/P1.md" <<'SPEC'
---
id: P1
title: Land push refusal
---

## Goal

Write hi to greet.txt.

## Acceptance

- proof: `test -f greet.txt`
SPEC
git -C "$REPO" add -A && git -C "$REPO" commit -qm spec && git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" worktree add -q -b orchestra/P1 "$WT" origin/main
printf 'hi\n' > "$WT/greet.txt"

# prove, then land on this repository (a local base would use compare-and-swap; here it is a remote base).
land() {
  rm -rf "$WT/.orchestra/proofs.jsonl"
  ( cd "$REPO" && ORCHESTRA_BASE=origin/main ORCHESTRA_GATE=true "$@" "$WORKER" land P1 ) >"$TMP/out" 2>&1
  rc=$?
}
prep() {
  ( cd "$REPO" && ORCHESTRA_BASE=origin/main ORCHESTRA_GATE=true "$WORKER" prove P1 ) >/dev/null 2>&1
}

# 1. A pre-push hook refuses the push: this is NOT a moved base, and re-proving cannot help.
cat > "$HOOKS/pre-push" <<'HOOK'
#!/bin/sh
echo "pre-push: direct pushes to refs/heads/main are blocked - open a PR." >&2
exit 1
HOOK
chmod +x "$HOOKS/pre-push"
prep; land
[ "$rc" != 0 ] && ok "a refused push fails the land" || bad "the land ignored a refused push"
has   "$TMP/out" "pre-push: direct pushes to refs/heads/main are blocked" "git's own message reaches the operator"
has   "$TMP/out" "the base did NOT move" "the message says the base did not move"
hasnt "$TMP/out" "moved); rebasing" "it does not claim the base moved"
has   "$TMP/out" "not landed: the remote refused the push" "one clear verdict instead of 'land again when it is quiet'"
[ "$(proofs "$TMP/out")" = 1 ] && ok "the gate ran once, not twice" \
  || bad "the gate ran $(proofs "$TMP/out") time(s) for a refusal a retry cannot fix"

# 2. The base really moves during the push: that IS a rebase problem, and the retry must land.
rm -f "$HOOKS/pre-push"
git clone -q "$REMOTE" "$TMP/other" 2>/dev/null
git -C "$TMP/other" config core.hooksPath "$HOOKS"   # the machine's global hook must not decide this either
( cd "$TMP/other" && git -c core.hooksPath="$HOOKS" commit -q --allow-empty -m "concurrent push" && git push -q origin HEAD:main )
prep
export ORCHESTRA_PUSH_CMD="sh -c 'cd $TMP/other && git fetch -q origin && git reset -q --hard origin/main && git -c core.hooksPath=$HOOKS commit -q --allow-empty -m concurrent2 && git -c core.hooksPath=$HOOKS push -q origin HEAD:main; exit 1'"
land
unset ORCHESTRA_PUSH_CMD
has "$TMP/out" "moved); rebasing and proving again" "a real move is still reported as a move"
[ "$(proofs "$TMP/out")" = 2 ] && ok "the proof ran again after the rebase" \
  || bad "proofs after a real move: $(proofs "$TMP/out")"
git -C "$REMOTE" rev-parse -q --verify refs/heads/main >/dev/null && ok "the retry landed" || bad "the retry did not land"

# 3. A quiet repository lands on the first push.
prep; land
[ "$rc" = 0 ] && ok "a quiet repository lands" || { bad "clean land failed (rc=$rc)"; sed 's/^/     /' "$TMP/out"; }
has "$TMP/out" "landed P1:" "the land reports what it landed"
[ "$(proofs "$TMP/out")" = 1 ] && ok "one proof on the happy path" || bad "happy path proofs: $(proofs "$TMP/out")"

printf 'land-push: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
