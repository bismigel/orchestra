#!/usr/bin/env bash
# profile: show or switch the model profile in the user config. Offline, no model calls, no git repo needed.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
W="$ROOT/bin/orchestra-worker"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# Never read the developer's own config or an outer orchestra-worker's environment.
export XDG_CONFIG_HOME="$TMP/cfg"
for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
unset FAKE_SECRET || true
pass=0; fail=0
ok()   { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
rc_is() { if [ "$RC" = "$1" ]; then ok "$2"; else bad "$2: rc $RC, want $1"; printf '%s\n' "$OUT" | sed 's/^/     /'; fi; }
has()   { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1: output lacks '$2'"; printf '%s\n' "$OUT" | sed 's/^/     /'; fi; }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1: output contains '$2'"; printf '%s\n' "$OUT" | sed 's/^/     /'; else ok "$1"; fi; }
same_file() { if cmp -s "$1" "$2"; then ok "$3"; else bad "$3"; fi; }

CFG="$XDG_CONFIG_HOME/orchestra/config.env"
run() { ( cd "$TMP" && "$W" "$@" ); }

write_config() {
  local path=$1
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<'CONF'
# marker-before
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-a}
case "$ORCHESTRA_MODEL_PROFILE" in
a)   ORCHESTRA_MODEL=fake/worker-a; ORCHESTRA_KEY_CMD='printf %s "$FAKE_SECRET"' ;;
b)   ORCHESTRA_MODEL=fake/worker-b ;;
bad) ORCHESTRA_MODEL=fake/outside ;;
*)   echo "unknown profile" >&2 ;;
esac
ORCHESTRA_ALLOWED_MODELS=fake/worker-a,fake/worker-b
ORCHESTRA_KEY_ENV=FAKE_API_KEY
# marker-after
CONF
  chmod 640 "$path"
}
# fixture: a FRESH config before every case, so no case depends on another's mutations.
fixture() { rm -f "$CFG"; write_config "$CFG"; }
plain_fixture() {
  rm -f "$CFG"
  mkdir -p "$(dirname "$CFG")"
  cat > "$CFG" <<'CONF'
ORCHESTRA_MODEL=fake/worker-a
ORCHESTRA_ALLOWED_MODELS=fake/worker-a,fake/worker-b
CONF
  chmod 640 "$CFG"
}

# 1. No argument: the active profile and the effective model.
fixture
OUT=$(run profile 2>&1); RC=$?
rc_is 0 "no argument exits 0"
has "no argument shows the profile" "profile: a"
has "no argument shows the model" "model:   fake/worker-a"

# 2. A switch changes only the default line and keeps the file mode.
fixture
before_mode=$(stat -c %a "$CFG")
before_rest=$(grep -vE '^ORCHESTRA_MODEL_PROFILE=' "$CFG")
OUT=$(run profile b 2>&1); RC=$?
rc_is 0 "profile b exits 0"
has "a switch shows old -> new" "a -> b"
has "a switch shows the new model" "model:   fake/worker-b"
if grep -qxF 'ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-b}' "$CFG"; then
  ok "the default line is now :-b}"
else bad "the default line was not rewritten"; fi
after_rest=$(grep -vE '^ORCHESTRA_MODEL_PROFILE=' "$CFG")
if diff <(printf '%s\n' "$before_rest") <(printf '%s\n' "$after_rest") >/dev/null; then
  ok "every other line is byte-identical"
else bad "a line other than the default line changed"; fi
if [ "$(stat -c %a "$CFG")" = "$before_mode" ]; then ok "the file mode is unchanged"; else bad "the file mode changed"; fi

# 3. An unknown profile is refused and the file is untouched.
fixture; cp "$CFG" "$TMP/before"
OUT=$(run profile bogus 2>&1); RC=$?
rc_is 2 "profile bogus exits 2"
has "the refusal names the profile" "bogus"
same_file "$TMP/before" "$CFG" "profile bogus leaves the file byte-identical"

# 4. A profile whose model is outside the allowlist is refused.
fixture; cp "$CFG" "$TMP/before"
OUT=$(run profile bad 2>&1); RC=$?
rc_is 2 "profile bad exits 2"
has "the refusal mentions the allowlist" "ORCHESTRA_ALLOWED_MODELS"
same_file "$TMP/before" "$CFG" "profile bad leaves the file byte-identical"

# 5. A config with no profile block: switching explains where to look, showing does not fail.
plain_fixture
OUT=$(run profile b 2>&1); RC=$?
rc_is 2 "profile b without a profile line exits 2"
has "the refusal points at config.example.env" "config.example.env"
plain_fixture
OUT=$(run profile 2>&1); RC=$?
rc_is 0 "no argument without a profile line exits 0"
has "no profile is reported as none" "profile: none"

# 6. An environment override wins for showing, and the note explains it.
fixture
OUT=$(cd "$TMP" && env ORCHESTRA_MODEL_PROFILE=b "$W" profile 2>&1); RC=$?
rc_is 0 "environment override: no argument exits 0"
has "the environment profile is shown" "profile: b"
has "the environment override is explained" "environment overrides the file"
fixture
OUT=$(cd "$TMP" && env ORCHESTRA_MODEL_PROFILE=b "$W" profile a 2>&1); RC=$?
rc_is 0 "environment override: a switch exits 0"
if grep -qxF 'ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-a}' "$CFG"; then
  ok "the file still has :-a}"
else bad "the file lost :-a}"; fi
has "the switch prints the note" "note: ORCHESTRA_MODEL_PROFILE=b in the environment still overrides this file"

# 7. A key never reaches the output, on showing or on a successful switch.
SECRET="sk-profile-test-$RANDOM$RANDOM"
fixture
OUT=$(cd "$TMP" && env FAKE_SECRET="$SECRET" "$W" profile 2>&1); RC=$?
hasnt "showing prints no key" "$SECRET"
fixture
OUT=$(cd "$TMP" && env FAKE_SECRET="$SECRET" "$W" profile b 2>&1); RC=$?
hasnt "switching prints no key" "$SECRET"

# 8. No git repository needed.
fixture
mkdir -p "$TMP/not-a-repo"
OUT=$(cd "$TMP/not-a-repo" && "$W" profile 2>&1); RC=$?
rc_is 0 "no argument works outside a git repository"

# 9. More than one name is a usage error.
fixture
OUT=$(run profile a b 2>&1); RC=$?
rc_is 2 "profile a b exits 2"
has "more than one name is a usage error" "usage: orchestra-worker profile"

# 10. Switching to the current default is a no-op.
fixture; cp "$CFG" "$TMP/before"
OUT=$(run profile a 2>&1); RC=$?
rc_is 0 "profile a when already the default exits 0"
has "it says it is already the default" "already the default"
same_file "$TMP/before" "$CFG" "already the default leaves the file byte-identical"

# 11. A name is validated before any file is read: shell syntax is refused.
fixture; cp "$CFG" "$TMP/before"
OUT=$(run profile 'a;rm -rf' 2>&1); RC=$?
rc_is 2 "a shell-meta name exits 2"
has "the refusal says the name is invalid" "invalid profile name"
same_file "$TMP/before" "$CFG" "an invalid name leaves the file byte-identical"

# 12. A symlinked config is edited at its target and stays a symlink.
rm -f "$CFG"
target="$TMP/dotfiles/orchestra-config.env"
write_config "$target"
mkdir -p "$(dirname "$CFG")"
ln -s "$target" "$CFG"
OUT=$(run profile b 2>&1); RC=$?
rc_is 0 "a symlinked config switches"
if grep -qxF 'ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-b}' "$target"; then
  ok "the symlink target's default line changed"
else bad "the symlink target was not edited"; fi
[ -L "$CFG" ] && ok "the config is still a symlink" || bad "the symlink was replaced by a file"

# 13. profile list: every case label, the model each produces, the default marked, and an out-of-allowlist profile
# flagged instead of hidden. A listing never runs the key command.
fixture
OUT=$(run profile list 2>&1); RC=$?
rc_is 0 "profile list exits 0"
has "list shows a" "fake/worker-a"
has "list shows b" "fake/worker-b"
if grep -qE '^\*[[:space:]]+a[[:space:]]' <<<"$OUT"; then ok "list marks the default"; else bad "list does not mark the default"; fi
if grep -qE '^\*[[:space:]]+b[[:space:]]' <<<"$OUT"; then bad "list marks b as the default"; else ok "list does not mark b as the default"; fi
has "an out-of-allowlist profile is flagged" "(not in ORCHESTRA_ALLOWED_MODELS)"
OUT=$(run profile list --json 2>&1); RC=$?
rc_is 0 "profile list --json exits 0"
if printf '%s' "$OUT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
names = {p["name"]: p for p in d["profiles"]}
assert d["current"] == "a", d["current"]
assert names["a"]["allowed"] is True and names["a"]["current"] is True, names["a"]
assert names["b"]["current"] is False, names["b"]
assert names["bad"]["allowed"] is False, names["bad"]
'; then ok "the JSON lists every profile with current and allowed"; else bad "the JSON is wrong"; fi
SECRET="sk-list-leak-$RANDOM$RANDOM"
OUT=$(cd "$TMP" && env FAKE_SECRET="$SECRET" "$W" profile list 2>&1); RC=$?
if ! grep -qF "$SECRET" <<<"$OUT"; then ok "profile list never fetches or prints the key"; else bad "profile list printed the key"; fi
OUT=$(run profile list extra 2>&1); RC=$?
rc_is 2 "profile list with an extra argument exits 2"

# The command is discoverable.
OUT=$("$W" --help 2>&1); RC=$?
rc_is 0 "--help exits 0"
has "--help lists profile" "profile [name]"
OUT=$("$W" nosuchcmd 2>&1); RC=$?
rc_is 2 "an unknown command exits 2"
if grep -qE 'try:.*profile' <<<"$OUT"; then ok "the try list names profile"; else bad "the try list does not name profile"; fi

printf 'profile: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]