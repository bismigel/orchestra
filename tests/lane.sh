#!/usr/bin/env bash
# lane: a worker profile can name a GPU lane (ORCHESTRA_LANE), and orchestra resolves it outside the sandbox before
# the run: never switch a lane that already serves the model, never evict a protected lane (another product's
# production) without an explicit opt-in, and fail the run before it starts if the lane cannot come up.
# Offline: tests/fixtures/fake-lane.sh pretends to be ~/.local/bin/lane.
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
rc_is() { if [ "$RC" = "$1" ]; then ok "$2"; else bad "$2: rc $RC, want $1"; printf '%s\n' "$OUT" | sed 's/^/     /'; fi; }
has()   { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1: output lacks '$2'"; printf '%s\n' "$OUT" | sed 's/^/     /'; fi; }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1: output contains '$2'"; printf '%s\n' "$OUT" | sed 's/^/     /'; else ok "$1"; fi; }
calls() { if [ -s "$FAKE_LANE_CALLS" ]; then wc -l < "$FAKE_LANE_CALLS" | tr -d ' \n'; else printf '0'; fi; }

# A throwaway repository with one commit and a spec.
REPO="$TMP/demo"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cp "$ROOT/examples/hello/spec.md" "$REPO/spec.md"
cd "$REPO" || exit 1

export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/gemma,fake/coder-lane
export ORCHESTRA_HARNESS="$ROOT/tests/fixtures/fake-harness.sh" ORCHESTRA_KEY_ENV=FAKE_API_KEY
export ORCHESTRA_SANDBOX=none ORCHESTRA_ALLOW_UNSANDBOXED=1 ORCHESTRA_TIMEOUT=60s FAKE_MODEL=fake/worker-1
export FAKE_LANE_CALLS="$TMP/lane.calls" FAKE_API_KEY="sk-lane-test-$RANDOM$RANDOM"
export ORCHESTRA_LANE_CMD="$ROOT/tests/fixtures/fake-lane.sh"

# A config whose profiles name lanes, the way a user's would.
cat > "$XDG_CONFIG_HOME/orchestra/config.env" <<'CONF'
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-plain}
ORCHESTRA_LANE_CMD="$ORCHESTRA_TEST_LANE_CMD"
ORCHESTRA_LANE_MODELS="coder=fake/coder-lane,gemma=fake/gemma"
ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/gemma,fake/coder-lane
case "$ORCHESTRA_MODEL_PROFILE" in
plain)  ORCHESTRA_MODEL=fake/worker-1 ;;
coder)  ORCHESTRA_MODEL=fake/coder-lane; ORCHESTRA_LANE=coder ;;
gemma)  ORCHESTRA_MODEL=fake/gemma;      ORCHESTRA_LANE=gemma ;;
nolane) ORCHESTRA_MODEL=fake/coder-lane; ORCHESTRA_LANE=coder ;;
esac
CONF
export ORCHESTRA_TEST_LANE_CMD="$ORCHESTRA_LANE_CMD"

run() { "$W" "$@" 2>&1; }

# 1. No lane on the profile: the lane command is never called, and nothing changes.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=plain "$W" run l1 --spec spec.md --dry-run 2>&1); RC=$?
rc_is 0 "a profile without a lane runs as before"
if [ "$(calls)" = 0 ]; then ok "a profile without a lane never calls the lane command"; else bad "the lane command ran for a lane-less profile"; fi

# 2. The profile's lane is already the loaded one: it is still ensured (idempotent), and it is not an eviction.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=gemma "$W" run l2 --spec spec.md --dry-run 2>&1); RC=$?
rc_is 0 "a gemma profile dry-runs"
has "the dry run says which lane it would ensure" "would ensure lane gemma is loaded"
if [ "$(calls)" = 0 ]; then ok "a dry run switches nothing"; else bad "a dry run called the lane command"; fi

# 3. Asking for coder while gemma is loaded is an eviction of another product's production: refused, loudly, unless
# the orchestrator opts in.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=coder "$W" run l3 --spec spec.md 2>&1); RC=$?
rc_is 2 "a lane switch that would evict gemma is refused"
has "the refusal names the protected lane" "would evict gemma"
has "the refusal says whose production it is" "another product's production lane"
has "the refusal says how to proceed" "--evict-lane"
if [ "$(calls)" = 0 ]; then ok "the refused switch never touched the lane"; else bad "the refused switch called the lane command"; fi

# 4. With the explicit flag, the switch happens and the run continues.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=coder "$W" run l4 --spec spec.md --evict-lane 2>&1); RC=$?
rc_is 0 "an explicit eviction proceeds"
if [ "$(calls)" = 1 ] && grep -qxF coder "$FAKE_LANE_CALLS"; then ok "the explicit eviction switched to coder once"
else bad "the explicit eviction did not switch to coder (calls: $(cat "$FAKE_LANE_CALLS" 2>/dev/null | tr '\n' ' '))"; fi
has "the eviction is logged as a warning" "evicting the protected gemma lane"

# 5. The lane never comes up: the run is refused before it starts, with the lane's own message.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 FAKE_LANE_RC=1 ORCHESTRA_MODEL_PROFILE=coder "$W" run l5 --spec spec.md --evict-lane 2>&1); RC=$?
rc_is 2 "a lane that never answers stops the run"
has "the run reports the lane failure" "did not come up (exit 1)"
has "the run says it was not started" "the run was not started"
if [ ! -d "$TMP/demo-worktrees/l5" ]; then ok "a failed lane switch creates no worktree"; else bad "a worktree was created despite the lane failure"; fi

# 6. A lane with nothing loaded: no protected lane is at risk, so it switches without the flag.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=none ORCHESTRA_MODEL_PROFILE=coder "$W" run l6 --spec spec.md 2>&1); RC=$?
rc_is 0 "a switch with nothing loaded needs no opt-in"
if [ "$(calls)" = 1 ]; then ok "the switch happened once"; else bad "the switch did not happen (calls: $(calls))"; fi

# 7. --lane picks a lane per run and takes the model from ORCHESTRA_LANE_MODELS.
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=plain "$W" run l7 --spec spec.md --lane gemma --dry-run 2>&1); RC=$?
rc_is 0 "--lane on a lane-less profile dry-runs"
has "--lane uses the model mapped to that lane" "fake/gemma"

# 8. One strata Deployment serves coder, coder256 and inkling, and its config column says which. Without reading it, a
# coder256 profile is satisfied by a 128k lane - the same trap as qwen27b/q27b-fast one column up.
OUT=$(env FAKE_LANE_LOADED=strata FAKE_LANE_CFG="coder/256k/p1" ORCHESTRA_MODEL_PROFILE=plain "$W" run l12 --spec spec.md --lane coder256 --dry-run 2>&1); RC=$?
rc_is 0 "strata at 256k satisfies --lane coder256"
has "the loaded config is reported, not the lane name" "loaded: coder256"
OUT=$(env FAKE_LANE_LOADED=strata FAKE_LANE_CFG="coder/128k/p1" ORCHESTRA_MODEL_PROFILE=plain "$W" run l13 --spec spec.md --lane coder256 --dry-run 2>&1); RC=$?
rc_is 0 "strata at 128k still plans the coder256 switch"
has "128k is not mistaken for 256k" "loaded: coder "
OUT=$(env FAKE_LANE_LOADED=strata FAKE_LANE_CFG="inkling-2-mini/64k/p16" ORCHESTRA_MODEL_PROFILE=plain "$W" run l14 --spec spec.md --lane inkling --dry-run 2>&1); RC=$?
rc_is 0 "strata running inkling is reported as inkling"
has "inkling is read from the config column" "loaded: inkling"
OUT=$(env FAKE_LANE_LOADED=strata FAKE_LANE_CFG="" ORCHESTRA_MODEL_PROFILE=plain "$W" run l15 --spec spec.md --lane coder --dry-run 2>&1); RC=$?
rc_is 0 "a lane command with no config column still works"
has "no column falls back to the plain lane name" "loaded: strata"

# 9. The Qwen4 lane: llm-qwen4 at 32768/q8_0 is qwen4, and gemma at 131072/q8_0 is not (the columns are unique
# today; a case here means a copy-paste of the gemma line cannot pass as the new lane).
OUT=$(env FAKE_LANE_LOADED=llm-qwen4 FAKE_LANE_CFG="32768/q8_0" ORCHESTRA_MODEL_PROFILE=plain "$W" run l16 --spec spec.md --lane qwen4 --dry-run 2>&1); RC=$?
rc_is 0 "llm-qwen4 at 32768/q8_0 satisfies --lane qwen4"
has "the loaded lane is reported as qwen4" "loaded: qwen4"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 FAKE_LANE_CFG="131072/q8_0" ORCHESTRA_MODEL_PROFILE=plain "$W" run l17 --spec spec.md --lane qwen4 --dry-run 2>&1); RC=$?
rc_is 2 "a gemma lane does not satisfy --lane qwen4 - it refuses the eviction instead"
has "the refusal names gemma as the loaded production lane" "lane qwen4 would evict gemma"
hasnt "nothing claims qwen4 is loaded" "loaded: qwen4"

# 10. ORCHESTRA_LANE without a lane command is a config error, not a silent no-op.
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=coder ORCHESTRA_LANE_CMD= "$W" run l8 --spec spec.md 2>&1); RC=$?
rc_is 2 "a lane without ORCHESTRA_LANE_CMD is refused"
has "the error says what to set" "needs ORCHESTRA_LANE_CMD"

# 9. One Deployment, two configs. llm-qwen38-27b serves 131072/q4_0 as qwen27b and 65536/q8_0 as q27b-fast; the
# lane command's config column is the only way to tell them apart, and a run must not believe the wrong one.
OUT=$(env FAKE_LANE_LOADED=llm-qwen38-27b FAKE_LANE_CFG=131072/q4_0+draft ORCHESTRA_MODEL_PROFILE=plain "$W" run l9 --spec spec.md --lane qwen27b --dry-run 2>&1); RC=$?
rc_is 0 "the 27B lane at 131072 dry-runs"
has "the 131072 config is seen as qwen27b" "loaded: qwen27b"

OUT=$(env FAKE_LANE_LOADED=llm-qwen38-27b FAKE_LANE_CFG=65536/q8_0+draft ORCHESTRA_MODEL_PROFILE=plain "$W" run l10 --spec spec.md --lane q27b-fast --dry-run 2>&1); RC=$?
rc_is 0 "the 27B lane at 65536 dry-runs"
has "the 65536 config is seen as q27b-fast" "loaded: q27b-fast"

OUT=$(env FAKE_LANE_LOADED=llm-qwen38-27b FAKE_LANE_CFG=65536/q8_0+draft ORCHESTRA_MODEL_PROFILE=plain ORCHESTRA_LANE_MODELS="q27b-fast=fake/coder-lane" "$W" run l11 --spec spec.md --lane q27b-fast --dry-run 2>&1); RC=$?
rc_is 0 "a lane mapped in ORCHESTRA_LANE_MODELS dry-runs"
has "the mapped model replaces the profile's model" "fake/coder-lane"

# 11. A lane-less profile must not inherit a lane from the parent shell. The lane belongs to the profile, and
# `--lane` is the explicit override: 2026-12-06 an inherited ORCHESTRA_LANE made a lane-less profile run a lane guard.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_LANE=coder ORCHESTRA_MODEL_PROFILE=plain "$W" run l13 --spec spec.md --dry-run 2>&1); RC=$?
rc_is 0 "an inherited ORCHESTRA_LANE does not fail a lane-less profile"
hasnt "the inherited lane is not used" "ensure lane coder"
has "the drop is said out loud" "ignoring ORCHESTRA_LANE=coder"
if [ "$(calls)" = 0 ]; then ok "a lane-less profile never calls the lane command, even with an inherited lane"; else bad "the inherited lane ran for a lane-less profile"; fi

# 13. The profile is usually chosen BY the config (`ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-plain}`), so
# the decision has to be made after the source, not before it: at capture time the environment has a lane and no
# profile, and only the config knows a profile is in play. Asserting the warning NAMES the config's profile proves the
# decision used the sourced value rather than the environment's (empty) one.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_LANE=coder "$W" run l15 --spec spec.md --dry-run 2>&1); RC=$?
rc_is 0 "a config-chosen profile still drops an inherited lane"
has "the warning names the profile the config chose" "profile 'plain' decides the lane"
if [ "$(calls)" = 0 ]; then ok "no lane guard for a lane-free profile chosen by the config"; else bad "the config-chosen lane-free profile ran the inherited lane"; fi

# 12. The lane line names the profile, so a lane nobody expected is explained in one word.
: > "$FAKE_LANE_CALLS"
OUT=$(env FAKE_LANE_LOADED=llm-gemma4 ORCHESTRA_MODEL_PROFILE=gemma "$W" run l14 --spec spec.md --dry-run 2>&1); RC=$?
rc_is 0 "a gemma profile dry-runs (profile in the lane line)"
has "the dry run names the profile that asked for the lane" "would ensure lane gemma is loaded (profile gemma"

printf 'lane: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]