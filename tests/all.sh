#!/usr/bin/env bash
# Every offline test suite in tests/, one after another. Exit non-zero if any fails. No model calls, no network.
set -uo pipefail
# Hermetic git: the suites build throwaway repositories and push to them, so they must not inherit the
# operator's configuration. A machine that sets `core.hooksPath` globally (this estate installs a
# PR-only pre-push guard there) otherwise has that guard block the fixtures' pushes to main, and five
# suites fail for a reason that has nothing to do with orchestra. Each fixture sets its own identity,
# and the one suite that wants a hook installs it explicitly.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# ...and a throwaway cache: the worker's sandbox HOME lives under $XDG_CACHE_HOME/orchestra/sandbox-home, and a suite
# that inherited the operator's real cache left repo-*/demo-* homes behind in it (measured: 35 test homes and 538
# real ones had filled /mnt/dev to 100%, killing four workers with ENOSPC, 2026-12-21).
_sb_cache=$(mktemp -d); export XDG_CACHE_HOME="$_sb_cache"
trap 'chmod -R u+w "$_sb_cache" 2>/dev/null; rm -rf "$_sb_cache"' EXIT
here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
failed=""
for t in "$here"/*.sh; do
  [ "$(basename "$t")" = all.sh ] && continue
  echo "=== $(basename "$t")"
  # A cache per suite too: one suite's sandbox homes must not be visible to the next one's `clean` fixture.
  XDG_CACHE_HOME="$_sb_cache/$(basename "$t" .sh)" bash "$t" || failed="$failed $(basename "$t")"
done
[ -z "$failed" ] && { echo "all suites passed"; exit 0; }
echo "FAILED:$failed"; exit 1
