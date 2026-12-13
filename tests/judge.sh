#!/usr/bin/env bash
# judge: the independent reviewer resolves a profile, assembles the prompt, and refuses an unknown profile.
# Offline: --dry-run never calls a model.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
W="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export XDG_CONFIG_HOME="$TMP/cfg"
for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
mkdir -p "$XDG_CONFIG_HOME/orchestra"
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

cat > "$XDG_CONFIG_HOME/orchestra/config.env" <<'CONF'
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-plain}
case "$ORCHESTRA_MODEL_PROFILE" in
plain)    ORCHESTRA_MODEL=fake/worker-1 ;;
frontier) ORCHESTRA_MODEL=fake/judge ;;
esac
ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/judge
CONF

REPO="$TMP/repo"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
WT="$TMP/repo-worktrees/T01"
git -C "$REPO" worktree add -q -b orchestra/T01 "$WT" HEAD
mkdir -p "$WT/.orchestra"
cat > "$WT/.orchestra/spec.md" <<'SPEC'
---
id: T01
title: judge fixture
---
## Owns
- `hello.txt`
## Acceptance
- `hello.txt` exists
SPEC
printf '{"task":"T01","status":"done","summary":"ok","files_changed":["hello.txt"],"checks":[],"open_questions":[]}\n' > "$WT/.orchestra/report.json"
printf 'hello\n' > "$WT/hello.txt"   # untracked, so it must appear in the judge's diff

cd "$REPO" || exit 1
out=$("$W" judge T01 --dry-run 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: fake/judge (profile frontier)" <<<"$out" && ok "judge resolves the frontier profile" \
  || bad "judge dry-run rc $rc: $out"
grep -qE "prompt: [1-9][0-9]* bytes" <<<"$out" && ok "judge assembles a non-empty prompt" || bad "no prompt size: $out"

out=$("$W" judge T01 --profile nope --dry-run 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "judge profile 'nope' is not defined" <<<"$out" && ok "an unknown judge profile is refused" \
  || bad "unknown profile rc $rc: $out"

printf 'judge: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]