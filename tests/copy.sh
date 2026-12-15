#!/usr/bin/env bash
# copy: the installed-copy decision. A stable copy reports its source commit and stays "up to date" while it matches
# the checkout; once the checkout changes, `source` says STALE and names both. Offline.
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

SRC="$TMP/src"; mkdir -p "$SRC"
cp -a "$ROOT/bin" "$ROOT/lib" "$ROOT/prompts" "$SRC/"
git -C "$SRC" init -q -b main
git -C "$SRC" add -A
git -C "$SRC" -c user.name=t -c user.email=t commit -q -m "source"
sha=$(git -C "$SRC" rev-parse --short HEAD)

HOME="$TMP/home"; export HOME
CP="$HOME/.local/share/orchestra/versions/v1"; mkdir -p "$CP"
cp -a "$SRC/bin" "$SRC/lib" "$SRC/prompts" "$CP/"
printf 'repo=%s\ncommit=%s\ndirty=0\n' "$SRC" "$sha" > "$CP/.source"
ln -s versions/v1 "$HOME/.local/share/orchestra/current"

out=$("$CP/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "^source: $sha$" <<<"$out" && ok "the copy reports its source commit" \
  || bad "copy source rc $rc: $out"
grep -q "copy: up to date (checkout $sha)" <<<"$out" && ok "a matching copy is up to date" || bad "copy not up to date: $out"

# A PATH entry that shadows the copy must fail doctor, naming the shadowing path.
mkdir -p "$TMP/task" "$TMP/shadow" "$TMP/cfg2/orchestra"; printf 'ORCHESTRA_MODEL=x\n' > "$TMP/cfg2/orchestra/config.env"
git -C "$TMP/task" init -q -b main
git -C "$TMP/task" -c user.name=t -c user.email=t commit -q --allow-empty -m init
ln -s "$SRC/bin/orchestra-worker" "$TMP/shadow/orchestra-worker"
out=$(cd "$TMP/task" && PATH="$TMP/shadow:$PATH" XDG_CONFIG_HOME="$TMP/cfg2" ORCHESTRA_BASE=main "$CP/bin/orchestra-worker" doctor 2>&1); rc=$?
[ "$rc" != 0 ] && grep -q "worker on PATH is shadowed: $TMP/shadow/orchestra-worker" <<<"$out" \
  && ok "doctor fails when a PATH entry shadows the copy" || bad "shadow doctor rc $rc: $out"

# The real #108 state: the checkout is FIRST on PATH, so doctor itself runs from the shadow. That must still fail
# (the excuse is "no installed copy", not "doctor is running from a checkout"). Then repoint the link like
# install.sh does and doctor must pass, both invoked as plain `orchestra-worker`.
out=$(cd "$TMP/task" && PATH="$TMP/shadow:$CP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg2" ORCHESTRA_BASE=main orchestra-worker doctor 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "worker on PATH is shadowed: $TMP/shadow/orchestra-worker -> $SRC/bin/orchestra-worker" <<<"$out" \
  && ok "doctor fails when the shadow is first on PATH (doctor runs from the shadow)" || bad "shadow-first rc $rc: $out"
ln -sfn "$HOME/.local/share/orchestra/current/bin/orchestra-worker" "$TMP/shadow/orchestra-worker"
# Assert on the PATH verdict, NOT on doctor's exit code. doctor checks the whole setup (harness, model, key, base,
# sandbox, jev, herdr); a CI runner has no `pi` on PATH, so it exits 1 for a reason that has nothing to do with the
# copy. Measured 2026-12-15: this case passed locally and failed on every CI run with "pi is not on PATH", which made
# main red for a test that only held on a developer machine.
out=$(cd "$TMP/task" && PATH="$TMP/shadow:$CP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg2" ORCHESTRA_BASE=main orchestra-worker doctor 2>&1)
grep -q "worker on PATH: $TMP/shadow/orchestra-worker -> ~/.local/share/orchestra/versions/v1/bin/orchestra-worker" <<<"$out" \
  && ! grep -q shadowed <<<"$out" && ok "repointed PATH link passes the PATH check" || bad "repointed PATH: $out"
out=$(cd "$TMP/task" && PATH="$CP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg2" ORCHESTRA_BASE=main "$CP/bin/orchestra-worker" doctor 2>&1)
grep -q "worker on PATH: $CP/bin/orchestra-worker" <<<"$out" && ! grep -q "shadowed" <<<"$out" \
  && ok "doctor accepts the copy on PATH" || bad "copy PATH doctor: $out"

# A machine that never installed has nothing to shadow: the checkout on PATH is fine.
out=$(cd "$TMP/task" && HOME="$TMP/nocopy" PATH="$TMP/shadow:$PATH" XDG_CONFIG_HOME="$TMP/cfg2" ORCHESTRA_BASE=main \
  "$SRC/bin/orchestra-worker" doctor 2>&1)
grep -q "worker on PATH: $TMP/shadow/orchestra-worker (checkout; no installed copy to shadow)" <<<"$out" \
  && ok "no installed copy: a checkout on PATH is not a shadow" || bad "no-copy PATH: $out"

printf '\n# a later change\n' >> "$SRC/bin/orchestra-worker"
out=$("$CP/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "copy: STALE (installed $sha, checkout $sha+dirty)" <<<"$out" \
  && ok "a changed checkout makes the copy STALE" || bad "stale copy rc $rc: $out"

out=$("$ROOT/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '^mode: checkout$' <<<"$out" && grep -q '^source: ' <<<"$out" \
  && ok "a checkout reports checkout mode and its commit" || bad "checkout source rc $rc: $out"

printf 'copy: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]