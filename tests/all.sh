#!/usr/bin/env bash
# Every offline test suite in tests/, one after another. Exit non-zero if any fails. No model calls, no network.
set -uo pipefail
# Hermetic git: the suites build throwaway repositories and push to them, so they must not inherit the
# operator's configuration. A machine that sets `core.hooksPath` globally (this estate installs a
# PR-only pre-push guard there) otherwise has that guard block the fixtures' pushes to main, and five
# suites fail for a reason that has nothing to do with orchestra. Each fixture sets its own identity,
# and the one suite that wants a hook installs it explicitly.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
failed=""
for t in "$here"/*.sh; do
  [ "$(basename "$t")" = all.sh ] && continue
  echo "=== $(basename "$t")"
  bash "$t" || failed="$failed $(basename "$t")"
done
[ -z "$failed" ] && { echo "all suites passed"; exit 0; }
echo "FAILED:$failed"; exit 1
