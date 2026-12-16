#!/usr/bin/env bash
# orchestra tests: no model calls, no network. Run from anywhere: tests/run.sh
set -euo pipefail
main() {
  # Isolate from any outer orchestra-worker invocation (e.g. ORCHESTRA_PR_BRANCH during self-landing).
  local _v; for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
  local root; root=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
  export ORCHESTRA_TEST_ROOT=$root XDG_CONFIG_HOME
  XDG_CONFIG_HOME=$(mktemp -d)   # never read the developer's own config
  TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR" "$XDG_CONFIG_HOME"' EXIT
  local tmp=$TMP_DIR
  local W="$root/bin/orchestra-worker" pass=0 fail=0

  ok()   { pass=$((pass+1)); echo "ok   $*"; }
  bad()  { fail=$((fail+1)); echo "FAIL $*"; }
  expect_rc() { local want=$1 name=$2; shift 2; local rc=0; "$@" >"$tmp/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$name (rc $rc)"; else bad "$name: rc $rc, want $want"; sed 's/^/     /' "$tmp/out"; fi; }
  has() { if grep -q -- "$2" "$tmp/out"; then ok "$1"; else bad "$1: output lacks '$2'"; sed 's/^/     /' "$tmp/out"; fi; }
  hasnt() { if grep -q -- "$2" "$tmp/out"; then bad "$1: output contains '$2'"; else ok "$1"; fi; }

  # A throwaway repository with one commit.
  local repo="$tmp/demo"; git init -q -b main "$repo"
  git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  cp "$root/examples/hello/spec.md" "$repo/spec.md"
  cd "$repo"

  export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_ALLOWED_MODELS=fake/worker-1
  export ORCHESTRA_HARNESS="$root/tests/fixtures/fake-harness.sh" ORCHESTRA_KEY_ENV=FAKE_API_KEY
  export FAKE_SECRET="sk-test-$RANDOM$RANDOM" ORCHESTRA_KEY_CMD='printf %s "$FAKE_SECRET"' ORCHESTRA_TIMEOUT=60s

  # Parsers of the real pi adapter on a fixture.
  ( die() { echo "$*"; exit 2; }; . "$root/lib/harness/pi.sh"
    m=$(harness_models_used "$root/tests/fixtures/pi-events.jsonl"); u=$(harness_usage "$root/tests/fixtures/pi-events.jsonl")
    [ "$m" = "deepseek/deepseek-flash" ] && python3 -c 'import json,sys; u=json.loads(sys.argv[1]); assert u["responses"]==2 and u["input"]==300 and abs(u["cost"]-0.003)<1e-9' "$u" ) \
    && ok "pi adapter parses models and usage" || bad "pi adapter parsing"

  # Telemetry: the extension is loaded with -e only when ORCHESTRA_TRACE_EXT is set, and --no-extensions stays.
  # A stub pi: this is a test of the argv, and CI has no pi installed.
  mkdir -p "$tmp/bin"; printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/pi"; chmod +x "$tmp/bin/pi"
  ( die() { echo "$*"; exit 2; }; PATH="$tmp/bin:$PATH"; . "$root/lib/harness/pi.sh"
    export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_THINKING=off ORCHESTRA_TRACE_EXT=/x/trace.js ORCHESTRA_TRACE_BACKEND=langfuse
    argv=(); harness_argv argv t /tmp/s "p"
    case " ${argv[*]} " in *" -e /x/trace.js "*) exit 0 ;; *) exit 1 ;; esac ) \
    && ok "ORCHESTRA_TRACE_EXT loads the telemetry extension with -e" || bad "trace extension not loaded"
  ( die() { echo "$*"; exit 2; }; PATH="$tmp/bin:$PATH"; . "$root/lib/harness/pi.sh"
    unset ORCHESTRA_TRACE_EXT
    export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_THINKING=off ORCHESTRA_TRACE_BACKEND=off
    argv=(); harness_argv argv t /tmp/s "p"
    case " ${argv[*]} " in *" -e "*) exit 1 ;; *) exit 0 ;; esac ) \
    && ok "no -e without ORCHESTRA_TRACE_EXT" || bad "unexpected -e"

  # Config and usage errors.
  expect_rc 2 "rejects a model outside the allowlist" env ORCHESTRA_ALLOWED_MODELS=other/model "$W" run t1 --spec spec.md --dry-run
  expect_rc 2 "rejects a bad task id" "$W" run 'bad id' --spec spec.md --dry-run
  expect_rc 2 "a leftover ORCHESTRA_ROUTER_EXT is a config error" env ORCHESTRA_ROUTER_EXT=/x/router.ts "$W" run t1 --spec spec.md --dry-run
  has "the error says what to change" "ORCHESTRA_ROUTER_EXT was removed"
  expect_rc 2 "feedback needs an existing worktree" "$W" run nope --feedback spec.md

  # Dry run: shows the plan, never fetches or prints the key.
  if command -v bwrap >/dev/null; then
    expect_rc 0 "dry run (bwrap)" env FAKE_MODEL=fake/worker-1 "$W" run t1 --spec spec.md --dry-run
    has "dry run builds a bwrap sandbox" "bwrap"
    hasnt "dry run does not contain the key" "$FAKE_SECRET"
    expect_rc 0 "dry run with a worktree command" env FAKE_MODEL=fake/worker-1 ORCHESTRA_WORKTREE_CMD='touch "$PWD/CLAIMED"; git worktree add -q -b x/{task} ../demo-worktrees/{task} HEAD' "$W" run dry1 --spec spec.md --dry-run
    if [ ! -e "$repo/CLAIMED" ] && [ ! -d "$(dirname "$repo")/demo-worktrees/dry1" ]; then ok "dry run has no side effects"; else bad "dry run ran the worktree command"; fi
  else
    echo "skip bwrap tests: bubblewrap not installed"
  fi

  # Real runs with the fake harness, in every sandbox available.
  local modes="none"; command -v bwrap >/dev/null && bwrap --ro-bind / / true 2>/dev/null && modes="bwrap none"
  local sb
  for sb in $modes; do
    export ORCHESTRA_SANDBOX=$sb ORCHESTRA_ALLOW_UNSANDBOXED=1
    expect_rc 0 "[$sb] valid run" env FAKE_MODEL=fake/worker-1 "$W" run "ok-$sb" --spec spec.md
    hasnt "[$sb] key not printed" "$FAKE_SECRET"
    cp "$(dirname "$repo")/demo-worktrees/ok-$sb/.orchestra/runs/run-1.err" "$tmp/out"
    has "[$sb] key reached the harness" "key-present"
    hasnt "[$sb] key not in any command line" "KEY-IN-CMDLINE"
    hasnt "[$sb] key not in the harness log" "$FAKE_SECRET"
    has "[$sb] python3 on the worker PATH" "tool-python3-ok"
    has "[$sb] git on the worker PATH" "tool-git-ok"
    if [ -f "$(dirname "$repo")/demo-worktrees/ok-$sb/.orchestra/spec.md" ]; then ok "[$sb] uncommitted spec copied into the worktree"
    else bad "[$sb] uncommitted spec not copied into the worktree"; fi
    expect_rc 0 "[$sb] valid run (again, for the summary checks)" env FAKE_MODEL=fake/worker-1 "$W" run "ok2-$sb" --spec spec.md
    has "[$sb] cost summary" 'task total: \$0.0010'
    has "[$sb] the card names the model that answered" " · fake/worker-1 · 1 responses"
    expect_rc 3 "[$sb] a disallowed model fails the run" env FAKE_MODEL=fake/expensive "$W" run "model-$sb" --spec spec.md
    # A harness that answers but names no model cannot be checked: an empty list iterates zero times, so the allowlist
    # used to pass by silence (issue #78). It must refuse, and say why.
    expect_rc 3 "[$sb] a harness reporting no model is refused, not passed" env FAKE_MODEL=fake/expensive FAKE_NO_MODEL=1 "$W" run "nomodel-$sb" --spec spec.md
    has "[$sb] the refusal names the reason" "reported no answering model"
    expect_rc 3 "[$sb] no model reported is refused even when the report is valid" env FAKE_MODEL=fake/worker-1 FAKE_NO_MODEL=1 "$W" run "nomodel2-$sb" --spec spec.md
    # The checklist is built by the wrapper, not by the model: it must exist even though the fake harness never
    # reads the prompt, and it must end with the step that gets lost.
    local cl; cl="$(dirname "$repo")/demo-worktrees/ok-$sb/.orchestra/checklist.md"
    if [ -s "$cl" ] && grep -q '^- \[ \] write .orchestra/report.json' "$cl"; then
      ok "[$sb] the checklist is on disk before the harness runs, ending with the report step"
    else bad "[$sb] checklist missing or incomplete: $(cat "$cl" 2>/dev/null | tail -2)"; fi
    expect_rc 4 "[$sb] missing report fails the run" env FAKE_MODEL=fake/worker-1 FAKE_REPORT=none FAKE_COMPACT=3 "$W" run "norep-$sb" --spec spec.md
    # A run that exited without a report is finished, not died: the record names the case and carries the facts the log
    # already holds, so nobody has to grep a 20 MB log to find out what happened (T213).
    has "[$sb] the card says finished, not died" "finished, not died"
    has "[$sb] the card carries the compaction count" "3 compactions"
    local res; res="$(dirname "$repo")/demo-worktrees/norep-$sb/.orchestra/runs/run-1.result.json"
    if python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
assert d["report_missing"] is True, d
assert d["compactions"]==3, d
assert d["compaction_reasons"]==["overflow","threshold","threshold"], d
assert d["tool_calls"]==1 and d["files_touched"]==["lib/a.sh"], d
assert "status" not in d, "the record must not guess a status"
' "$res" 2>/dev/null; then ok "[$sb] result.json names report_missing with derived facts, no guessed status"
    else bad "[$sb] report_missing facts: $(cat "$res" 2>/dev/null)"; fi
    expect_rc 4 "[$sb] invalid report fails the run" env FAKE_MODEL=fake/worker-1 FAKE_REPORT=invalid "$W" run "badrep-$sb" --spec spec.md
    # A valid, truthful report with the wrong key names: the card must name the keys and the natural aliases, not just
    # "no valid report" (issue #83, measured on a real run that lost 14 minutes of finished work).
    expect_rc 4 "[$sb] a report with the wrong key names fails" env FAKE_MODEL=fake/worker-1 FAKE_REPORT=wrongkeys "$W" run "wrongkeys-$sb" --spec spec.md
    has "[$sb] the card names the missing keys" "report missing or wrong type: files_changed, checks"
    has "[$sb] and the alias the worker chose" "\`files\` is \`files_changed\`"
    has "[$sb] and says how to recover" "rewrite .orchestra/report.json with the keys the checklist names"
    hasnt "[$sb] an invalid report's status is not printed as fact" "status    done: none"
    # A claim that contradicts its own evidence is not a claim (GVS5H: the tests override the manager's "done").
    expect_rc 4 "[$sb] done with a failing check is refused" env FAKE_MODEL=fake/worker-1 FAKE_REPORT=contradict "$W" run "contra-$sb" --spec spec.md
    has "[$sb] the refusal names the failing check" "its own checks failed: ./t.sh"
    local cres; cres="$(dirname "$repo")/demo-worktrees/contra-$sb/.orchestra/runs/run-1.result.json"
    if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert "report_missing" not in d, d' "$cres" 2>/dev/null; then
      ok "[$sb] a contradictory report is not dressed as a missing one"
    else bad "[$sb] contradictory report marked report_missing: $(cat "$cres" 2>/dev/null)"; fi
    expect_rc 4 "[$sb] done with unmet acceptance is refused" env FAKE_MODEL=fake/worker-1 FAKE_REPORT=unmet "$W" run "unmet-$sb" --spec spec.md
    has "[$sb] the refusal names the unmet item" "acceptance is unmet"
    # Truncation: a turn cut off at the output limit lost work, and the card says so.
    expect_rc 0 "[$sb] a truncated turn still reports" env FAKE_MODEL=fake/worker-1 FAKE_TRUNC=1 "$W" run "trunc-$sb" --spec spec.md
    has "[$sb] the card names the truncated turns" "1 turn(s) hit the output limit"
    expect_rc 0 "[$sb] feedback round reuses the worktree" env FAKE_MODEL=fake/worker-1 "$W" run "ok-$sb" --feedback spec.md
    has "[$sb] second run counted" "run 2 exit 0"
    # The fake harness writes no files, so a feedback round leaves the tree identical: that is no progress, and the
    # card must say so rather than let a third round be spent on it (GVS5H stops the loop on a repeated task).
    has "[$sb] a round that changed nothing is named on the card" "NO PROGRESS the worktree is identical to run 1"
    if [ -s "$(dirname "$repo")/demo-worktrees/ok-$sb/.orchestra/report.json" ] && \
       ! git -C "$(dirname "$repo")/demo-worktrees/ok-$sb" status --short | grep -q orchestra; then
      ok "[$sb] state stays out of git status"; else bad "[$sb] .orchestra/ shows in git status"; fi
  done
  if [ "${modes%% *}" = none ]; then echo "skip bwrap run tests: bubblewrap cannot create namespaces here"; fi

  # The proof gate: the spec's own `proof:` commands run the moment the worker exits, and a failing one overrides a
  # "done" claim. Rows are recorded as prove_all records them, so a later `prove` does not run them twice.
  printf -- '---\nid: T7\ntitle: proofs\nstatus: ready\ndepends: none\ndelegation: worker\n---\n\n## Acceptance\n- `true` passes\n\n## Out of scope\nx\n\n## Checks\n- proof: `true`\n' > "$repo/pass-spec.md"
  printf -- '---\nid: T8\ntitle: proofs\nstatus: ready\ndepends: none\ndelegation: worker\n---\n\n## Acceptance\n- `false` passes\n\n## Out of scope\nx\n\n## Checks\n- proof: `false`\n' > "$repo/fail-spec.md"
  expect_rc 0 "a passing proof leaves the run ok" env FAKE_MODEL=fake/worker-1 "$W" run proofpass --spec pass-spec.md
  local pj; pj="$(dirname "$repo")/demo-worktrees/proofpass/.orchestra/proofs.jsonl"
  if [ -s "$pj" ] && python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; assert any(x["check"]=="true" and x["exit"]==0 for x in r), r' "$pj" 2>/dev/null; then
    ok "the proof row is recorded for this tree, so prove will not run it twice"
  else bad "no proof row: $(cat "$pj" 2>/dev/null)"; fi
  expect_rc 6 "a failing proof overrides a done claim" env FAKE_MODEL=fake/worker-1 "$W" run prooffail --spec fail-spec.md
  has "the card says the claim failed its proofs" "CLAIMED DONE, PROOFS FAIL"
  has "the card tells the orchestrator what to do" "do not land it"
  expect_rc 0 "ORCHESTRA_RUN_PROOF=0 skips the gate" env FAKE_MODEL=fake/worker-1 ORCHESTRA_RUN_PROOF=0 "$W" run proofskip --spec fail-spec.md

  # A spec COMMITTED in the repo is the normal case, and it is not copied to .orchestra/spec.md: the canonical path is
  # "$wt/$spec". Reading $state/spec.md instead built no checklist for every committed spec - a real run found this, the
  # fixture above (an uncommitted spec) could not.
  mkdir -p "$repo/docs/work/tasks"
  cp "$root/examples/hello/spec.md" "$repo/docs/work/tasks/T9-committed.md"
  git -C "$repo" add -A >/dev/null; git -C "$repo" -c user.email=t@t -c user.name=t commit -qm "committed spec"
  expect_rc 0 "a committed spec runs" env FAKE_MODEL=fake/worker-1 "$W" run committed --spec docs/work/tasks/T9-committed.md
  local ccl; ccl="$(dirname "$repo")/demo-worktrees/committed/.orchestra/checklist.md"
  if [ -s "$ccl" ] && grep -q '^- \[ \] write .orchestra/report.json' "$ccl"; then
    ok "a committed spec gets a checklist too (the canonical path, not the copied one)"
  else bad "committed spec: no checklist at $ccl"; fi
  if grep -q 'docs/work/tasks/T9-committed.md' "$ccl" 2>/dev/null; then
    ok "the checklist names the spec path the worker can actually read"
  else bad "checklist names the wrong spec path: $(grep 'The spec is' "$ccl" 2>/dev/null)"; fi

  # `summary` re-prints a card for a run it did not make, with no harness adapter loaded: it must still read the
  # model out of the run's own events, and say `?` only when those events record no model.
  expect_rc 0 "summary of a finished run" "$W" summary "ok2-none" --worktree "$(dirname "$repo")/demo-worktrees/ok2-none"
  has "the summary card names the model that answered" '── ok2-none · run 1 exit - · fake/worker-1 · '
  local nomodel; nomodel="$(dirname "$repo")/demo-worktrees/nomodel/.orchestra/runs"
  mkdir -p "$nomodel"; printf '{"type":"agent_end"}\n' > "$nomodel/run-1.jsonl"
  expect_rc 0 "summary of a run with no model in its events" "$W" summary nomodel \
    --worktree "$(dirname "$repo")/demo-worktrees/nomodel"
  has "the summary card prints ? when the events record no model" '── nomodel · run 1 exit - · ? · 0 responses'

  # Fallback: one retry on another model profile, and only for the endings another model could fix. The primary
  # attempt fails (FAKE_FAIL_CODE), the fallback attempt answers, and both attempts stay in the history.
  local fcfg="$XDG_CONFIG_HOME/orchestra/config.env"
  mkdir -p "$(dirname "$fcfg")"
  cat > "$fcfg" <<'CONF'
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-primary}
case "$ORCHESTRA_MODEL_PROFILE" in
primary) ORCHESTRA_MODEL=fake/worker-1 ;;
second)  ORCHESTRA_MODEL=fake/worker-2 ;;
CONF
  printf 'esac
ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/worker-2
' >> "$fcfg"
  export ORCHESTRA_HARNESS="$root/tests/fixtures/flaky-harness.sh" ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/worker-2
  local fbase; fbase=$(dirname "$repo")/demo-worktrees
  unset_model() { env -u ORCHESTRA_MODEL -u ORCHESTRA_ALLOWED_MODELS -u FAKE_MODEL "$@"; }
  expect_rc 0 "fallback: a timeout retries once on the fallback profile" \
    unset_model ORCHESTRA_SANDBOX=none FAKE_FAIL_CODE=124 ORCHESTRA_MODEL_PROFILE=primary ORCHESTRA_FALLBACK_PROFILE=second \
    "$W" run "fb-1" --spec spec.md
  has "fallback: the second attempt is run 2" "run 2 exit 0"
  has "fallback: the card names the attempt it replaced" "fallback  from primary (exit 124)"
  has "fallback: the card names the model that answered" " · fake/worker-2 · 1 responses"
  if grep -q '"model":"worker-2"' "$fbase/fb-1/.orchestra/runs/run-2.jsonl"; then ok "fallback: the second attempt used the fallback model"
  else bad "fallback: the second attempt did not use the fallback model"; fi
  if grep -q '"model":"worker-1"' "$fbase/fb-1/.orchestra/runs/run-1.jsonl"; then ok "fallback: the first attempt used the primary model"
  else bad "fallback: the first attempt did not use the primary model"; fi
  if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["fallback_from"]=={"profile":"primary","exit":124}, d' \
       "$fbase/fb-1/.orchestra/runs/run-2.result.json" 2>/dev/null; then ok "fallback: the result record says which attempt fell back"
  else bad "fallback: result.json does not record fallback_from"; fi
  if [ ! -e "$fbase/fb-1/.orchestra/runs/run-3.jsonl" ]; then ok "fallback: exactly one retry"
  else bad "fallback: a second retry happened"; fi

  expect_rc 0 "fallback: a harness error also retries" \
    unset_model ORCHESTRA_SANDBOX=none FAKE_FAIL_CODE=7 ORCHESTRA_MODEL_PROFILE=primary ORCHESTRA_FALLBACK_PROFILE=second \
    "$W" run "fb-2" --spec spec.md
  has "fallback: an error retry is run 2" "run 2 exit 0"

  expect_rc 7 "fallback: ORCHESTRA_FALLBACK_ON=timeout ignores an error" \
    unset_model ORCHESTRA_SANDBOX=none FAKE_FAIL_CODE=7 ORCHESTRA_MODEL_PROFILE=primary ORCHESTRA_FALLBACK_PROFILE=second \
    ORCHESTRA_FALLBACK_ON=timeout "$W" run "fb-3" --spec spec.md
  if [ ! -e "$fbase/fb-3/.orchestra/runs/run-2.jsonl" ]; then ok "fallback: no retry outside the allowed trigger set"
  else bad "fallback: retried a code ORCHESTRA_FALLBACK_ON excluded"; fi

  expect_rc 3 "fallback: a policy stop never falls back" \
    unset_model ORCHESTRA_SANDBOX=none ORCHESTRA_MODEL_PROFILE=primary ORCHESTRA_FALLBACK_PROFILE=second \
    FAKE_REPORT_MODEL=fake/other "$W" run "fb-4" --spec spec.md
  if [ ! -e "$fbase/fb-4/.orchestra/runs/run-2.jsonl" ]; then ok "fallback: exit 3 does not retry"
  else bad "fallback: exit 3 retried"; fi

  expect_rc 124 "no ORCHESTRA_FALLBACK_PROFILE: a failure stays a failure" \
    unset_model ORCHESTRA_SANDBOX=none FAKE_FAIL_CODE=124 ORCHESTRA_MODEL_PROFILE=primary \
    "$W" run "fb-5" --spec spec.md
  if [ ! -e "$fbase/fb-5/.orchestra/runs/run-2.jsonl" ]; then ok "fallback: off by default"
  else bad "fallback: retried without ORCHESTRA_FALLBACK_PROFILE"; fi
  # A scout falls back too, and its claim lives in the scout state dir (the same pid survives the exec, so the claim
  # must be released there as well - a bug the first cut of T17 had, found by a scout on the local lane).
  expect_rc 0 "fallback: a scout retries once on the fallback profile" \
    unset_model ORCHESTRA_SANDBOX=none FAKE_FAIL_CODE=124 FAKE_SCOUT=1 FAKE_MARKER="$tmp/flaked-scout" \
    ORCHESTRA_MODEL_PROFILE=primary ORCHESTRA_FALLBACK_PROFILE=second \
    "$W" scout fb-scout --prompt "say hi"
  has "fallback: the scout retry names the attempt it replaced" "fallback from primary after exit 4"
  has "fallback: the scout card names the model that answered" '^scout fb-scout · fake/worker-2 ·'
  has "fallback: the scout card names the attempt it replaced" '^   fallback  from primary (exit 4)$'
  hasnt "fallback: the scout retry does not hit a live claim" "already running"
  if grep -q '"model":"worker-2"' "$(dirname "$repo")/demo-worktrees/.scout/fb-scout/runs/run-2.jsonl"; then
    ok "fallback: the scout retry used the fallback model"
  else bad "fallback: the scout retry did not use the fallback model"; fi

  export ORCHESTRA_HARNESS="$root/tests/fixtures/fake-harness.sh" ORCHESTRA_ALLOWED_MODELS=fake/worker-1
  unset -f unset_model

  # The progress follower can exit on its own (it saw the end event) before the run kills it: the run must still
  # finish, write its usage and result files and print the card.
  expect_rc 0 "run survives a follower that already exited" env FAKE_MODEL=fake/worker-1 FAKE_END=1 ORCHESTRA_SANDBOX=none "$W" run "fend" --spec spec.md
  has "the card is printed after an early follower exit" "── fend · run 1 exit 0"
  has "progress lines were printed" "■ done"
  if [ -s "$(dirname "$repo")/demo-worktrees/fend/.orchestra/runs/run-1.result.json" ]; then ok "result file written"; else bad "no result file after an early follower exit"; fi

  # Profiles: the ops profile picks the ops worker prompt; dev keeps the default one.
  expect_rc 0 "ops profile dry run" env FAKE_MODEL=fake/worker-1 ORCHESTRA_PROFILE=ops "$W" run prof1 --spec spec.md --dry-run
  ( cd "$repo" && git worktree add -q -b orchestra/prof2 "$(dirname "$repo")/demo-worktrees/prof2" HEAD )
  expect_rc 0 "ops profile dry run on an existing worktree" env FAKE_MODEL=fake/worker-1 ORCHESTRA_PROFILE=ops "$W" run prof2 --spec spec.md --dry-run
  has "ops profile selects the ops worker prompt" "prompts/worker-ops.md"
  expect_rc 0 "dev profile dry run" env FAKE_MODEL=fake/worker-1 "$W" run prof2 --spec spec.md --dry-run
  has "dev profile keeps the default prompt" "prompts/worker.md"

  # orchestra-task lint on a fixture board: every rule must fire on the bad task and none on the good ones.
  local lrepo="$tmp/lintrepo"; mkdir -p "$lrepo/src" "$lrepo/docs/work/tasks"; git init -q -b main "$lrepo"
  echo x > "$lrepo/src/greet.py"; echo x > "$lrepo/README.md"; cp "$root"/tests/fixtures/board/*.md "$lrepo/docs/work/tasks/"
  git -C "$lrepo" add -A; git -C "$lrepo" -c user.email=t@t -c user.name=t commit -q -m init
  ( cd "$lrepo" && "$root/bin/orchestra-task" lint --base HEAD A1 A2 A3 A4 ) > "$tmp/out" 2>&1 && bad "lint passes a broken board" || ok "lint fails a broken board"
  has "lint: good task passes" "ok   A1"
  has "lint: chained task may share ownership" "ok   A3"
  has "lint: an unchained overlap fails both tasks" "FAIL A4"
  for rule in "L1 front matter missing" "L1 delegation must be" "L1 status must be" "L5 Owns" "L6 owns path \`nowhere" \
              "L6 touches path \`docs/missing.md\`" "L8 acceptance has no command" "L8 visual check not marked" \
              "L10 depends on unknown task A9" "L11 no 'Out of scope'"; do
    has "lint rule fires: $rule" "$rule"
  done
  hasnt "lint: marked new file is accepted" "new_module.py"
  ( cd "$lrepo" && "$root/bin/orchestra-task" lint --base HEAD --profile ops O1 ) > "$tmp/out" 2>&1 || true
  has "lint (ops): risk and rollback required" "L1 front matter missing: risk, rollback"
  ( cd "$lrepo" && "$root/bin/orchestra-task" lint --base HEAD O1 ) > "$tmp/out" 2>&1 && ok "lint (dev): no risk/rollback needed" || bad "lint (dev) wrongly needs risk/rollback"
  # A top-level # heading is a section too, and an unbackticked proof: line is a warning.
  cat > "$lrepo/docs/work/tasks/A5-hash.md" <<'TASK'
---
id: A5
title: Hash headings
status: ready
depends: none
delegation: worker
---
# Owns
- `src/hash_heading.py` (new)

# Acceptance
- `true`
- L8 proof: command must be in backticks

# Out of scope
Nothing.
TASK
  ( cd "$lrepo" && "$root/bin/orchestra-task" lint --base HEAD A5 ) > "$tmp/out" 2>&1 || true
  has "lint: # headings are sections" "ok   A5"
  has "lint: an unbackticked proof line warns" "proof: command must be in backticks"

  # A new worktree branches from ORCHESTRA_BASE, not from whatever HEAD a dirty checkout has. --prompt writes a spec.
  local brepo="$tmp/basebranch"; git init -q -b basebranch "$brepo"
  git -C "$brepo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  git -C "$brepo" checkout -q -b other
  echo other > "$brepo/other.txt"; git -C "$brepo" add -A
  git -C "$brepo" -c user.email=t@t -c user.name=t commit -qm other
  expect_rc 2 "run refuses --prompt with --spec" env -C "$brepo" ORCHESTRA_BASE=basebranch "$W" run bad --spec spec.md --prompt x
  expect_rc 0 "run --prompt on a worktree branched from ORCHESTRA_BASE" \
    env -C "$brepo" ORCHESTRA_BASE=basebranch ORCHESTRA_SANDBOX=none FAKE_MODEL=fake/worker-1 "$W" run base1 --prompt "Ad-hoc base test"
  local bwt="$tmp/basebranch-worktrees/base1"
  if [ -d "$bwt" ] && [ ! -e "$bwt/other.txt" ] && \
     [ "$(git -C "$bwt" rev-parse HEAD)" = "$(git -C "$brepo" rev-parse basebranch)" ]; then
    ok "the worktree starts at ORCHESTRA_BASE, not at the other local HEAD"; else
    bad "worktree was not branched from ORCHESTRA_BASE (HEAD $(git -C "$bwt" rev-parse HEAD 2>/dev/null))"; fi
  [ -f "$bwt/.orchestra/spec.md" ] && ok "run --prompt writes .orchestra/spec.md" || bad "no spec written for --prompt"
  grep -qx 'id: base1' "$bwt/.orchestra/spec.md" && ok "the prompt spec has the task id" || bad "prompt spec lacks the id"
  grep -qx 'title: Ad-hoc base test' "$bwt/.orchestra/spec.md" && ok "the prompt spec has a title" || bad "prompt spec lacks a title"
  grep -qx 'Ad-hoc base test' "$bwt/.orchestra/spec.md" && ok "the prompt spec keeps the prompt as the goal" || bad "prompt spec lacks the goal"


  # diff, prove, land: a bare remote, a task worktree, a gate and a spec proof line. No model involved.
  ( set -e
    local_r="$tmp/landing"; mkdir -p "$local_r"; cd "$local_r"
    git init -q --bare remote.git
    git clone -q remote.git repo 2>/dev/null; cd repo
    git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init; git push -q origin HEAD:main 2>/dev/null
    git fetch -q origin; git checkout -q -B main origin/main
    mkdir -p docs/work/tasks
    printf -- '---\nid: P1\ntitle: Add greeting\n---\n## Acceptance\n- proof: `test -f greet.txt`\n' > docs/work/tasks/P1-greet.md
    git add -A; git -c user.email=t@t -c user.name=t commit -qm spec; git push -q origin HEAD:main
    git worktree add -q -b task/P1 ../repo-worktrees/P1 origin/main
    cd ../repo-worktrees/P1; echo hi > greet.txt; echo gen > view_templ.go
    git -c user.email=t@t -c user.name=t commit -qm "claim P1" --allow-empty
  ) >/dev/null 2>&1 && ok "landing fixture" || bad "landing fixture"
  local LR="$tmp/landing/repo" LW="$tmp/landing/repo-worktrees/P1"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  ( cd "$LR" && ORCHESTRA_BASE=origin/main "$W" diff P1 ) > "$tmp/out" 2>&1
  has "diff shows the changed file" "greet.txt"
  has "diff lists generated files in the stat" "view_templ.go"
  if grep -q '^+gen$' "$tmp/out"; then bad "diff hides generated content"; else ok "diff hides generated content"; fi
  expect_rc 1 "prove fails when the gate fails" env -C "$LR" ORCHESTRA_GATE=false "$W" prove P1
  has "a failing check shows FAIL" "FAIL"
  expect_rc 0 "prove passes" env -C "$LR" ORCHESTRA_GATE=true "$W" prove P1
  has "the spec proof line runs" "test -f greet.txt"
  expect_rc 0 "an unchanged tree reuses its proof" env -C "$LR" ORCHESTRA_GATE=true "$W" prove P1
  has "proven checks are not run again" "(proven)"
  echo more > "$LW/greet.txt"
  expect_rc 0 "a change invalidates the proof" env -C "$LR" ORCHESTRA_GATE=true "$W" prove P1
  hasnt "a changed tree is not reported as proven" "(proven)  test -f"
  expect_rc 2 "diff --rendered needs ORCHESTRA_RENDER_CMD" env -C "$LR" ORCHESTRA_BASE=origin/main "$W" diff P1 --rendered
  expect_rc 0 "diff --rendered exits 0 even when the rendered outputs differ" \
    env -C "$LR" ORCHESTRA_BASE=origin/main ORCHESTRA_RENDER_CMD='if [ -f greet.txt ]; then cat greet.txt; else echo base; fi' \
    "$W" diff P1 --rendered
  has "rendered diff shows the base value" "-base"
  has "rendered diff shows the worktree value" "+more"
  expect_rc 0 "manual proof" env -C "$LR" "$W" prove P1 --manual "looked at it in a browser"
  expect_rc 2 "land refuses when a check fails" env -C "$LR" ORCHESTRA_GATE=false "$W" land P1
  expect_rc 0 "land" env -C "$LR" ORCHESTRA_GATE=true "$W" land P1
  git -C "$tmp/landing/remote.git" log -1 --format=%B main > "$tmp/out"
  has "landed as '<task>: <title>'" "P1: Add greeting"
  has "the commit carries a Proof trailer" "Proof: pass"
  has "the commit carries the manual proof" "Proof: manual: looked at it in a browser"
  if [ "$(git -C "$tmp/landing/remote.git" rev-list --count main)" = 3 ]; then ok "land squashes the claim commit away"; else bad "land did not squash (commits: $(git -C "$tmp/landing/remote.git" rev-list --count main))"; fi
  # A message written on the branch survives the squash (claim commits do not).
  ( cd "$LR" && git fetch -q origin && git worktree add -q -b task/P2 ../repo-worktrees/P2 origin/main && cd ../repo-worktrees/P2 &&
    git commit -qm "claim P2" --allow-empty && echo x > two.txt && git add -A && git commit -qm "P2: keep my words" -m "Body line." ) >/dev/null 2>&1
  expect_rc 0 "land keeps a written message" env -C "$LR" ORCHESTRA_GATE=true "$W" land P2
  git -C "$tmp/landing/remote.git" log -1 --format=%B main > "$tmp/out"
  has "the written subject is kept" "P2: keep my words"
  has "the written body is kept" "Body line."
  hasnt "no squash placeholder in the message" "squash P2"
  # land --pr: for a protected base. The proven commit goes to orchestra/<task>, a PR command runs, the base is untouched.
  ( cd "$LR" && git fetch -q origin && git worktree add -q -b task/P3 ../repo-worktrees/P3 origin/main && cd ../repo-worktrees/P3 &&
    echo three > three.txt && git add -A && git commit -qm "P3: via a pull request" ) >/dev/null 2>&1
  local main_before; main_before=$(git -C "$tmp/landing/remote.git" rev-parse main)
  expect_rc 0 "land --pr" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_PR_CMD='echo "https://forge.example/pr/7 head={branch} base={base} title={title}"' "$W" land P3 --pr
  has "land --pr reports the pull request" "pull request: https://forge.example/pr/7 head=orchestra/P3 base=main title=P3: via a pull request"
  if [ "$(git -C "$tmp/landing/remote.git" rev-parse main)" = "$main_before" ]; then ok "land --pr leaves the base alone"; else bad "land --pr pushed to the base"; fi
  git -C "$tmp/landing/remote.git" log -1 --format=%B orchestra/P3 > "$tmp/out" 2>&1
  has "the PR branch carries the Proof trailer" "Proof: pass"
  echo more > "$tmp/landing/repo-worktrees/P3/three.txt"
  expect_rc 0 "land --pr again updates the PR branch" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_PR_CMD='true' "$W" land P3 --pr
  if git -C "$tmp/landing/remote.git" show orchestra/P3:three.txt | grep -q more; then ok "the PR branch has the new commit"; else bad "PR branch not updated"; fi
  expect_rc 2 "land --pr refuses the base as the PR branch" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_PR_BRANCH=main "$W" land P3 --pr
  has "it refuses for the right reason" "ORCHESTRA_PR_BRANCH must not be the base branch"
  expect_rc 0 "a custom PR branch name is used exactly" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_PR_CMD=none ORCHESTRA_PR_BRANCH='review/{task}' "$W" land P3 --pr
  if git -C "$tmp/landing/remote.git" rev-parse -q --verify refs/heads/review/P3 >/dev/null; then ok "pushed to review/P3"; else bad "custom PR branch not pushed as review/P3"; fi
  # A title is worker-influenced text: it must reach the PR command as data, never as code.
  ( cd "$tmp/landing/repo-worktrees/P3" && echo evil > evil.txt && git add -A && git commit -qm 'P3: $(touch PWNED) `touch PWNED2`' ) >/dev/null 2>&1
  expect_rc 0 "land --pr with a hostile title" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_MESSAGE_KEEP=1 ORCHESTRA_PR_CMD='echo "title={title}"' "$W" land P3 --pr
  if [ -e "$tmp/landing/repo-worktrees/P3/PWNED" ] || [ -e "$tmp/landing/repo-worktrees/P3/PWNED2" ] || [ -e "$LR/PWNED" ]; then
    bad "a commit title ran as code in the PR command"; else ok "a hostile title is data, not code"; fi
  expect_rc 0 "land --pr with ORCHESTRA_PR_CMD=none just pushes" env -C "$LR" ORCHESTRA_GATE=true ORCHESTRA_PR_CMD=none "$W" land P3 --pr
  has "without a PR command it says what to do" "open a pull request into main"

  # land --pr pushes to the remote ORCHESTRA_BASE names (forgejo/main -> forgejo), not to origin.
  ( set -e
    cd "$tmp"; mkdir -p forgejo-land; cd forgejo-land
    git init -q --bare forgejo.git
    git init -q --bare origin.git
    git init -q -b main repo; cd repo
    git commit -q --allow-empty -m init
    git remote add forgejo "$tmp/forgejo-land/forgejo.git"
    git remote add origin "$tmp/forgejo-land/origin.git"
    git push -q forgejo HEAD:main
    git fetch -q forgejo
    git checkout -q -B main forgejo/main
    git worktree add -q -b task/F1 ../repo-worktrees/F1 forgejo/main
    cd ../repo-worktrees/F1
    echo one > one.txt; git add -A; git commit -qm "F1: via forgejo"
  ) >/dev/null 2>&1 && ok "forgejo land fixture" || bad "forgejo land fixture"
  local FL="$tmp/forgejo-land/repo"
  expect_rc 0 "land --pr derives the push remote from ORCHESTRA_BASE" \
    env -C "$FL" ORCHESTRA_BASE=forgejo/main ORCHESTRA_GATE=true ORCHESTRA_PR_CMD=none "$W" land F1 --pr
  if git -C "$tmp/forgejo-land/forgejo.git" rev-parse -q --verify refs/heads/orchestra/F1 >/dev/null; then
    ok "the PR branch was pushed to forgejo"; else bad "the PR branch was not pushed to forgejo"; fi
  if git -C "$tmp/forgejo-land/origin.git" rev-parse -q --verify refs/heads/orchestra/F1 >/dev/null 2>&1; then
    bad "the PR branch was pushed to origin instead"; else ok "origin was not used for the PR branch"; fi

  # land onto a local base: no remote at all. The base is moved with a compare-and-swap, a checkout of it is
  # fast-forwarded only when clean, and --pr is refused.
  ( set -e
    cd "$tmp"; mkdir local-land; cd local-land
    git init -q -b main repo; cd repo
    git commit -q --allow-empty -m init
    git branch plan/int
    for t in L1 L2 L3 L4; do
      git worktree add -q -b "task/$t" "../repo-worktrees/$t" plan/int
      ( cd "../repo-worktrees/$t"; echo "$t" > "$t.txt" )
    done
  ) >/dev/null 2>&1 && ok "local-land fixture" || bad "local-land fixture"
  local LL="$tmp/local-land/repo"
  # the base is not checked out anywhere: the ref moves, nothing is pushed
  expect_rc 0 "land onto a local base" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE=true "$W" land L1
  has "land says it landed on the local base" "landed L1 on local plan/int"
  if git -C "$LL" show plan/int:L1.txt >/dev/null 2>&1; then ok "the local base has the task's file"; else bad "the local base did not move"; fi
  if git -C "$LL" log -1 --format=%B plan/int | grep -q '^Proof: pass'; then ok "local land keeps Proof: trailers"; else bad "no Proof: trailer on the local base"; fi
  local before; before=$(git -C "$LL" rev-parse plan/int)
  expect_rc 2 "land --pr is refused on a local base" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE=true "$W" land L2 --pr
  has "the refusal names the reason" "needs a remote base"
  if [ "$(git -C "$LL" rev-parse plan/int)" = "$before" ]; then ok "a refused --pr leaves the local base alone"; else bad "a refused --pr moved the local base"; fi
  # the base moves while the task is being proven: compare-and-swap fails, land rebases, proves again, then lands
  cat > "$tmp/bump.sh" <<BUMP
[ -e "$tmp/bumped" ] && exit 0
touch "$tmp/bumped"
c=\$(git -C "$LL" commit-tree "\$(git -C "$LL" rev-parse 'plan/int^{tree}')" -p plan/int -m "someone else")
git -C "$LL" update-ref refs/heads/plan/int "\$c"
BUMP
  expect_rc 0 "land survives the local base moving mid-prove" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE="sh $tmp/bump.sh" "$W" land L4
  has "land says the base moved" "moved while proving"
  if git -C "$LL" log --format=%s plan/int | grep -q "someone else" && git -C "$LL" show plan/int:L4.txt >/dev/null 2>&1; then
    ok "both the other commit and the task are on the base"; else bad "the base lost a commit or the task"; fi
  # the base is checked out: clean -> fast-forward the checkout; dirty tracked file -> refuse, nothing moves
  git -C "$LL" checkout -q plan/int
  echo local-edit >> "$LL/L1.txt"
  before=$(git -C "$LL" rev-parse plan/int)
  expect_rc 2 "land refuses a dirty checkout of the base" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE=true "$W" land L2
  has "the refusal names the checkout" "uncommitted changes"
  if [ "$(git -C "$LL" rev-parse plan/int)" = "$before" ] && grep -q local-edit "$LL/L1.txt"; then
    ok "a refused land keeps the base and the uncommitted edit"; else bad "a refused land moved the base or lost the edit"; fi
  git -C "$LL" checkout -q -- L1.txt; echo scratch > "$LL/untracked.txt"
  expect_rc 0 "land fast-forwards a clean checkout of the base (untracked files allowed)" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE=true "$W" land L2
  if [ -f "$LL/L2.txt" ] && [ -f "$LL/untracked.txt" ] && [ -z "$(git -C "$LL" status --porcelain --untracked-files=no)" ]; then
    ok "the checkout has the task's file and stays clean"; else bad "the checkout was not fast-forwarded cleanly"; fi
  expect_rc 0 "land L3 on the checked-out base" env -C "$LL" ORCHESTRA_BASE=plan/int ORCHESTRA_GATE=true "$W" land L3
  if [ "$(git -C "$LL" rev-parse HEAD)" = "$(git -C "$LL" rev-parse plan/int)" ]; then ok "the checkout follows the base"; else bad "the checkout fell behind the base"; fi
  # a base that is neither a configured remote's branch nor a local branch still fails as before
  expect_rc 2 "land refuses a base that is neither remote nor local" env -C "$LL" ORCHESTRA_BASE=nope/x ORCHESTRA_GATE=true "$W" land L3
  echo "---"; echo "$pass passed, $fail failed"
  [ "$fail" = 0 ]
}
main "$@"
