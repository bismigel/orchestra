#!/usr/bin/env bash
# eval: the suite selection (README skipped, headings required) and the list mode. Offline: no worker runs.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

suite="$TMP/suite"; mkdir -p "$suite"
printf '# README\n\nThis is documentation, not a task.\n' > "$suite/README.md"
printf '# Task\n\n## Goal\nx\n' > "$suite/a-task.md"
printf 'no headings here\n' > "$suite/notes.md"

out=$(EVAL_LIST=1 "$ROOT/examples/eval.sh" "$suite" xtx 2>&1); rc=$?
[ "$rc" = 0 ] && ok "a suite lists its specs" || bad "eval --list rc $rc: $out"
grep -q 'a-task.md' <<<"$out" && ok "a task spec is listed" || bad "task missing: $out"
grep -q 'README' <<<"$out" && bad "README was listed as a spec: $out" || ok "README is not a spec"
grep -q 'notes.md' <<<"$out" && bad "a heading-less file was listed: $out" || ok "a heading-less file is not a spec"

only="$TMP/only"; mkdir -p "$only"
printf '# README\n' > "$only/README.md"
out=$(EVAL_LIST=1 "$ROOT/examples/eval.sh" "$only" xtx 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "no task specs" <<<"$out" && ok "a suite with only a README is an error" \
  || bad "empty suite rc $rc: $out"

printf 'eval: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]