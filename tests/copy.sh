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

out=$("$CP/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "^source: $sha$" <<<"$out" && ok "the copy reports its source commit" \
  || bad "copy source rc $rc: $out"
grep -q "copy: up to date (checkout $sha)" <<<"$out" && ok "a matching copy is up to date" || bad "copy not up to date: $out"

printf '\n# a later change\n' >> "$SRC/bin/orchestra-worker"
out=$("$CP/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "copy: STALE (installed $sha, checkout $sha+dirty)" <<<"$out" \
  && ok "a changed checkout makes the copy STALE" || bad "stale copy rc $rc: $out"

# A PATH entry that shadows the copy must fail doctor, naming the shadowing path.
mkdir -p "$TMP/task" "$TMP/shadow" "$TMP/cfg"; git -C "$TMP/task" init -q -b main
git -C "$TMP/task" -c user.name=t -c user.email=t commit -q --allow-empty -m init
ln -s "$SRC/bin/orchestra-worker" "$TMP/shadow/orchestra-worker"
out=$(cd "$TMP/task" && PATH="$TMP/shadow:$PATH" XDG_CONFIG_HOME="$TMP/cfg" "$CP/bin/orchestra-worker" doctor 2>&1); rc=$?
[ "$rc" != 0 ] && grep -q "worker on PATH is shadowed: $TMP/shadow/orchestra-worker" <<<"$out" \
  && ok "doctor fails when a PATH entry shadows the copy" || bad "shadow doctor rc $rc: $out"
out=$(cd "$TMP/task" && PATH="$CP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" "$CP/bin/orchestra-worker" doctor 2>&1)
grep -q "worker on PATH: $CP/bin/orchestra-worker" <<<"$out" && ! grep -q "shadowed" <<<"$out" \
  && ok "doctor accepts the copy on PATH" || bad "copy PATH doctor: $out"

out=$("$ROOT/bin/orchestra-worker" source 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '^mode: checkout$' <<<"$out" && grep -q '^source: ' <<<"$out" \
  && ok "a checkout reports checkout mode and its commit" || bad "checkout source rc $rc: $out"

printf 'copy: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]