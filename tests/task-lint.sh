#!/usr/bin/env bash
# task_lint's L12: a task's file count is a context budget. A cheap model that must read four unrelated areas before it may
# write compacts its context away and stops writing - a real 4-file task made 68 tool calls, compacted 14 times, wrote
# every file and never wrote the report. The rule warns rather than refuses: measured here, a first-try success owned four
# paths, so the count is evidence of risk, not proof of it.
set -uo pipefail
here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
root=$(dirname "$here")
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'ok   %s\n' "$*"; }
bad() { fail=$((fail+1)); printf 'FAIL %s\n' "$*"; }

REPO="$TMP/repo"; mkdir -p "$REPO/lib" "$REPO/docs/work/tasks"
git -C "$REPO" init -q -b main; git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
for f in a b c d e; do echo x > "$REPO/lib/$f.sh"; done
(cd "$REPO" && git add -A && git commit -qm init)

# one task, N owned paths and M acceptance bullets
mk() { # $1 id  $2 owns(list)  $3 acceptance lines
  {
    printf -- '---\nid: %s\ntitle: a test task\nstatus: ready\nsize: small\ndepends: none\ndelegation: worker\n---\n\n' "$1"
    printf '## Owns\n'; printf '%s\n' "$2"
    printf '\n## Touches\n\n## Out of scope\nnothing else\n\n## Acceptance\n%s\n' "$3"
  } > "$REPO/docs/work/tasks/$1-x.md"
}

lint() { (cd "$REPO" && python3 "$root/lib/task_lint.py" "$@" 2>&1); }

two="- \`lib/a.sh\`
- \`lib/b.sh\`"
six="- \`lib/a.sh\`
- \`lib/b.sh\`
- \`lib/c.sh\`
- \`lib/d.sh\`
- \`lib/e.sh\`"
acc2='- `./t` passes
- `./u` passes'

mk T1 "$two" "$acc2"
out=$(lint T1)
if grep -q "L12" <<<"$out"; then bad "two owned paths warned: $out"; else ok "two owned paths: no L12"; fi

mk T2 "- \`lib/a.sh\`
- \`lib/b.sh\`
- \`lib/c.sh\`" "$acc2"
if grep -q "L12 owns 3 paths" <<<"$(lint T2)"; then ok "three owned paths: warn, not an error"; else bad "three owned paths not warned"; fi

mk T3 "$six" "$acc2"
out=$(lint T3)
if grep -q "warn:.*L12 owns 5 paths" <<<"$out" && ! grep -q "error:.*L12" <<<"$out"; then
  ok "five owned paths: warn with the split hint, never an error"
else bad "five owned paths: $out"; fi

# A landed task in this repo has 15 acceptance bullets over two owned paths: the bullet count alone must not fire.
mk T4 "- \`lib/a.sh\`
- \`lib/b.sh\`" "$(for i in $(seq 1 15); do printf -- '- `./cmd%d` passes\n' "$i"; done)"
if grep -q "L12" <<<"$(lint T4)"; then bad "15 acceptance bullets over two paths warned"; else ok "15 acceptance bullets over two paths: no L12"; fi

# ... but many bullets over many owned paths is the same signal twice.
mk T5 "$six" "$(for i in $(seq 1 15); do printf -- '- `./cmd%d` passes\n' "$i"; done)"
if grep -q "really three" <<<"$(lint T5)"; then ok "many bullets over many paths: the second signal fires"; else bad "many bullets over many paths not warned"; fi

echo "task-lint: $pass passed, $fail failed"
[ "$fail" = 0 ]