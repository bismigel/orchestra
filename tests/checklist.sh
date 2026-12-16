#!/usr/bin/env bash
# The run's checklist is built by the wrapper from the spec, not by the model: an instruction to "write a checklist" can be
# compacted away before it is carried out, exactly like the instruction to write the report. These cases pin the shape, the
# report step, and the rule that a re-run never destroys the previous ticks.
set -uo pipefail
here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
root=$(dirname "$here")
CL="$root/lib/checklist.py"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'ok   %s\n' "$*"; }
bad() { fail=$((fail+1)); printf 'FAIL %s\n' "$*"; }

cat > "$TMP/spec.md" <<'SPEC'
---
id: T77
title: a task
status: ready
depends: none
delegation: worker
---

## Owns
- `lib/a.sh`
- `lib/b.sh`

## Acceptance
- `./tests/a.sh` passes
- [ ] the card names the model
- `./tests/b.sh` passes with 3 tests

## Out of scope
nothing else
SPEC

python3 -I "$CL" "$TMP/spec.md" "$TMP/checklist.md" 2>"$TMP/err"
if [ -s "$TMP/checklist.md" ] && [ "$(grep -c '^- \[ \]' "$TMP/checklist.md")" = 4 ]; then
  ok "one checkbox per acceptance item, plus the report step"
else bad "checkbox count: $(grep -c '^- \[ \]' "$TMP/checklist.md" 2>/dev/null)"; fi

if tail -1 "$TMP/checklist.md" | grep -q '^- \[ \] write .orchestra/report.json'; then
  ok "the last line is the step that gets lost"
else bad "last line: $(tail -1 "$TMP/checklist.md")"; fi

# The worker never opens bin/orchestra-worker or docs/, so the schema has to be in the file it does read. Measured
# (jiffleyrealms T13): a complete report with `files`/`proof` was rejected after 14m34s of finished work.
if grep -q '"files_changed"' "$TMP/checklist.md" && grep -q '"checks"' "$TMP/checklist.md" \
   && grep -q '"open_questions"' "$TMP/checklist.md" && grep -q '"status"' "$TMP/checklist.md"; then
  ok "the checklist names the report schema the harness actually accepts"
else bad "the checklist does not name the report keys: $(grep -c 'files_changed' "$TMP/checklist.md") found"; fi
if grep -q '`files_changed`, not `files`' "$TMP/checklist.md"; then
  ok "and names the two keys a worker invents instead"
else bad "no hint for the natural wrong key names"; fi
if awk '/^```json/{j=1;next} j&&/^```$/{j=0} j' "$TMP/checklist.md" | python3 -c 'import json,sys; d=json.load(sys.stdin); raise SystemExit(0 if set(d)>= {"task","status","summary","files_changed","checks","open_questions"} else 1)'; then
  ok "the schema block is valid JSON with the required keys"
else bad "the schema block is not parseable JSON"; fi

if grep -q '^- \[ \] `./tests/a.sh` passes' "$TMP/checklist.md" \
   && grep -q '^- \[ \] the card names the model' "$TMP/checklist.md"; then
  ok "an item that is already a checkbox is not doubled, and markers are stripped"
else bad "item text: $(grep '^- \[ \]' "$TMP/checklist.md")"; fi

if grep -q '`lib/a.sh`, `lib/b.sh`' "$TMP/checklist.md"; then ok "the owned files are named, for re-orientation after a compaction"
else bad "owns header missing"; fi

if grep -q 're-read this file' "$TMP/checklist.md"; then ok "the file itself says to re-read it after a compaction"
else bad "no re-read instruction in the file"; fi

# A feedback round must not destroy the ticks: they are evidence of what was already done.
sed -i 's/^- \[ \] `\.\/tests\/a\.sh`/- [x] `.\/tests\/a.sh`/' "$TMP/checklist.md"
before=$(sha256sum < "$TMP/checklist.md")
python3 -I "$CL" "$TMP/spec.md" "$TMP/checklist.md" 2>"$TMP/err2"
if [ "$(sha256sum < "$TMP/checklist.md")" = "$before" ] && grep -q 'keeping the existing' "$TMP/err2"; then
  ok "an existing checklist is kept byte for byte, and says so"
else bad "existing checklist was overwritten"; fi

# A spec with no bullets still gets the report step, and says why it is short.
printf -- '---\nid: T78\ntitle: t\nstatus: ready\ndepends: none\ndelegation: worker\n---\n\n## Acceptance\n`./t` passes\n\n## Out of scope\nx\n' > "$TMP/bare.md"
python3 -I "$CL" "$TMP/bare.md" "$TMP/bare-check.md" 2>"$TMP/err3"
if [ "$(grep -c '^- \[ \]' "$TMP/bare-check.md")" = 1 ] && grep -q 'no acceptance bullets' "$TMP/err3"; then
  ok "no bullets: the report step alone, and a note on stderr"
else bad "bare spec: $(cat "$TMP/bare-check.md")"; fi

# Many items: a memory aid, not a plan - capped, with a pointer at the spec for the rest.
{ printf -- '---\nid: T79\ntitle: t\nstatus: ready\ndepends: none\ndelegation: worker\n---\n\n## Acceptance\n'
  for i in $(seq 1 20); do printf -- '- `./cmd%d` passes\n' "$i"; done
  printf '\n## Out of scope\nx\n'; } > "$TMP/many.md"
python3 -I "$CL" "$TMP/many.md" "$TMP/many-check.md" 2>/dev/null
if [ "$(grep -c '^- \[ \]' "$TMP/many-check.md")" = 14 ] && grep -q '8 more acceptance items' "$TMP/many-check.md"; then
  ok "20 items are capped at 12 plus the report step, with a pointer at the spec"
else bad "cap: $(grep -c '^- \[ \]' "$TMP/many-check.md") lines"; fi

# A missing spec is an error the caller can log, never a crash that takes the run with it.
if python3 -I "$CL" "$TMP/nope.md" "$TMP/x.md" 2>"$TMP/err4"; then bad "a missing spec exited 0"
elif grep -q 'cannot read' "$TMP/err4"; then ok "a missing spec is a named error, not a traceback"
else bad "missing spec: $(cat "$TMP/err4")"; fi

echo "checklist: $pass passed, $fail failed"
[ "$fail" = 0 ]