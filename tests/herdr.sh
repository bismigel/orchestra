#!/usr/bin/env bash
# herdr: inside a herdr pane a run opens a watch pane and ends with a notification; outside a pane, with
# ORCHESTRA_HERDR=off, or with herdr failing, the run's own output and exit code are unchanged. Offline: a fake
# herdr and a fake harness.
set -uo pipefail
main() {
  # Isolate from any outer orchestra-worker invocation.
  local _v
  for _v in $(compgen -e | grep '^ORCHESTRA_' || true); do unset "$_v"; done
  for _v in $(compgen -e | grep '^HERDR_' || true); do unset "$_v"; done
  local root; root=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
  local W="$root/bin/orchestra-worker" pass=0 fail=0
  export ORCHESTRA_TEST_ROOT=$root
  TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
  local tmp=$TMP_DIR
  export XDG_CONFIG_HOME="$tmp/cfg"        # never read the developer's own config

  ok()  { pass=$((pass+1)); echo "ok   $*"; }
  bad() { fail=$((fail+1)); echo "FAIL $*"; }
  expect_rc() { local want=$1 name=$2; shift 2; local rc=0; "$@" >"$tmp/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$name (rc $rc)"; else bad "$name: rc $rc, want $want"; sed 's/^/     /' "$tmp/out"; fi; }
  has() { if grep -q -- "$2" "$tmp/out"; then ok "$1"; else bad "$1: output lacks '$2'"; sed 's/^/     /' "$tmp/out"; fi; }
  log_has() { if grep -q -- "$2" "$HERDR_LOG" 2>/dev/null; then ok "$1"; else bad "$1: herdr log lacks '$2'"; sed 's/^/     /' "$HERDR_LOG" 2>/dev/null; fi; }
  log_lacks() { if grep -q -- "$2" "$HERDR_LOG" 2>/dev/null; then bad "$1: herdr log has '$2'"; sed 's/^/     /' "$HERDR_LOG"; else ok "$1"; fi; }

  # A throwaway repository with one commit, and a spec for the scout.
  local repo="$tmp/demo"; git init -q -b main "$repo"
  git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  cp "$root/examples/hello/spec.md" "$repo/spec.md"

  # A fake herdr on PATH: it appends its arguments to $HERDR_LOG; pane split prints a pane id and pane get is
  # alive unless FAKE_PANE_ALIVE=0. FAKE_HERDR_FAIL=1 makes every call fail after logging, to prove a broken herdr
  # cannot break a run.
  local hbin="$tmp/herdrbin"; mkdir -p "$hbin"
  cat > "$hbin/herdr" <<'HERDR'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HERDR_LOG"
if [ "${FAKE_HERDR_FAIL:-0}" = 1 ]; then echo "not json{"; exit 1; fi
if [ "${1:-}" = pane ] && [ "${2:-}" = get ]; then
  if [ "${FAKE_PANE_ALIVE:-1}" = 1 ]; then printf '{"result":{"pane":{"pane_id":"%s"}}}\n' "${3:-}"; exit 0; fi
  exit 1
fi
if [ "${1:-}" = pane ] && [ "${2:-}" = split ]; then printf '%s\n' '{"result":{"pane":{"pane_id":"w1:p9"}}}'
else printf '%s\n' '{"result":"HERDR-LEAK"}'; echo "HERDR-LEAK on stderr" >&2; fi
exit 0
HERDR
  chmod +x "$hbin/herdr"
  export HERDR_LOG="$tmp/herdr.log" PATH="$hbin:$PATH"

  export FAKE_MODEL=fake/worker-1
  export ORCHESTRA_MODEL=fake/worker-1 ORCHESTRA_ALLOWED_MODELS=fake/worker-1
  export ORCHESTRA_HARNESS="$root/tests/fixtures/fake-harness.sh" ORCHESTRA_KEY_ENV=FAKE_API_KEY
  export FAKE_SECRET="sk-herdr-$RANDOM$RANDOM" ORCHESTRA_KEY_CMD='printf %s "$FAKE_SECRET"' ORCHESTRA_TIMEOUT=60s
  export ORCHESTRA_SANDBOX=none ORCHESTRA_ALLOW_UNSANDBOXED=1 ORCHESTRA_BASE=main

  # 1. Inside a herdr pane with the default config: ONE shared watch pane for all workers and a notification.
  local base marker
  base="$(dirname "$repo")/$(basename "$repo")-worktrees"
  marker="$base/.orchestra-watch"
  rm -f "$HERDR_LOG" "$marker"
  expect_rc 0 "run inside herdr exits 0" env -C "$repo" HERDR_ENV=1 "$W" run T1 --prompt x
  log_has "a split pane was opened below, unfocused" 'pane split --current --direction down.*--no-focus'
  log_has "the pane runs the shared watch for all workers and exits" 'pane run w1:p9 .*watch; exit'
  log_lacks "the pane does not watch a single task" 'watch T1'
  log_has "the run ends with a done notification" 'notification show .*orchestra run T1: exit 0.*--sound done'
  local n; n=$(grep -c 'notification show' "$HERDR_LOG" 2>/dev/null || true)
  [ "$n" = 1 ] && ok "exactly one notification per run" || bad "notifications: $n, want 1"
  local sn; sn=$(grep -c 'pane split' "$HERDR_LOG" 2>/dev/null || true)
  [ "$sn" = 1 ] && ok "exactly one split pane" || bad "pane splits: $sn, want 1"
  [ -s "$marker" ] && ok "the shared pane id is kept in a marker" || bad "no watch marker was written"
  if grep -q HERDR-LEAK "$tmp/out"; then bad "herdr output leaked into orchestra-worker's output"; else ok "herdr output never reaches orchestra-worker's output"; fi

  # 1b. A second run reuses the pane the first opened instead of splitting another: one shared view, not N panes.
  expect_rc 0 "a second run inside herdr exits 0" env -C "$repo" HERDR_ENV=1 "$W" run T1B --prompt x
  log_has "the second run still notifies" 'notification show .*orchestra run T1B: exit 0'
  local sn2; sn2=$(grep -c 'pane split' "$HERDR_LOG" 2>/dev/null || true)
  [ "$sn2" = 1 ] && ok "the shared watch pane is reused, not split again" || bad "pane splits after reuse: $sn2, want 1"
  local rn; rn=$(grep -c 'pane run w1:p9' "$HERDR_LOG" 2>/dev/null || true)
  [ "$rn" = 1 ] && ok "the reused pane is not told to watch again" || bad "pane runs after reuse: $rn, want 1"

  # 2. No HERDR_ENV: nothing changes.
  rm -f "$HERDR_LOG"
  expect_rc 0 "run outside herdr exits 0" env -C "$repo" -u HERDR_ENV "$W" run T2 --prompt x
  [ ! -s "$HERDR_LOG" ] && ok "no herdr calls outside a herdr pane" || { bad "herdr was called outside a pane"; sed 's/^/     /' "$HERDR_LOG"; }

  # 3. ORCHESTRA_HERDR=off: nothing.
  rm -f "$HERDR_LOG"
  expect_rc 0 "run with ORCHESTRA_HERDR=off exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=off "$W" run T3 --prompt x
  [ ! -s "$HERDR_LOG" ] && ok "off makes no herdr call" || { bad "off still called herdr"; sed 's/^/     /' "$HERDR_LOG"; }

  # 4. notify: the notification, no pane.
  rm -f "$HERDR_LOG"
  expect_rc 0 "run with ORCHESTRA_HERDR=notify exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=notify "$W" run T4 --prompt x
  log_has "notify still shows the notification" 'notification show .*orchestra run T4: exit 0'
  log_lacks "notify opens no pane" '^pane '

  # 5. A failing herdr never breaks the run or hides its end card.
  rm -f "$HERDR_LOG"
  expect_rc 0 "a failing herdr still exits 0" env -C "$repo" HERDR_ENV=1 FAKE_HERDR_FAIL=1 "$W" run T5 --prompt x
  has "the end card is still printed" '── T5 · run 1 exit 0'
  has "the end card names the model that answered" '· fake/worker-1 · 1 responses'

  # 6. A run that ends non-zero notifies with the exit and the request sound.
  rm -f "$HERDR_LOG"
  expect_rc 4 "a run with no report exits 4" env -C "$repo" HERDR_ENV=1 FAKE_REPORT=none "$W" run T6 --prompt x
  log_has "the failure is notified with its exit" 'notification show .*orchestra run T6: exit 4.*--sound request'

  # 7. A bad ORCHESTRA_HERDR is a config error (even on a dry run).
  expect_rc 2 "a bogus ORCHESTRA_HERDR is refused" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=bogus "$W" run T7 --prompt x --dry-run
  has "the error names the valid values" 'ORCHESTRA_HERDR must be auto, notify, batch or off'

  # 8. A dry run makes no herdr call.
  rm -f "$HERDR_LOG"
  expect_rc 0 "dry run inside herdr exits 0" env -C "$repo" HERDR_ENV=1 "$W" run T8 --prompt x --dry-run
  [ ! -s "$HERDR_LOG" ] && ok "dry run makes no herdr call" || { bad "dry run called herdr"; sed 's/^/     /' "$HERDR_LOG"; }

  # 9. A scout gets the same shared watch pane and notification.
  rm -f "$HERDR_LOG" "$marker"
  expect_rc 0 "scout inside herdr exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HARNESS="$root/tests/fixtures/scout-harness.sh" "$W" scout S1 --spec spec.md
  log_has "the scout pane runs the shared watch for all workers" 'pane run w1:p9 .*watch; exit'
  log_lacks "the scout pane does not watch a single task" 'watch S1'
  log_has "the scout ends with its notification" 'notification show .*orchestra scout S1: exit 0'

  # 10. doctor says whether this is a herdr pane.
  expect_rc 0 "doctor inside herdr exits 0" env -C "$repo" HERDR_ENV=1 "$W" doctor
  has "doctor reports the herdr pane" 'herdr: in a herdr pane (ORCHESTRA_HERDR=auto)'
  expect_rc 0 "doctor outside herdr exits 0" env -C "$repo" -u HERDR_ENV "$W" doctor
  has "doctor says herdr is optional" 'herdr: not in a herdr pane (optional)'

  # 11. batch: one run with no other worker alive opens the shared watch pane and sends exactly one "all workers
  # done" notification, never a per-task one. Starting state: no idle marker, no watch marker.
  rm -f "$HERDR_LOG" "$base/.orchestra-idle" "$marker"
  expect_rc 0 "run with ORCHESTRA_HERDR=batch exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=batch "$W" run TB1 --prompt x
  log_has "batch opens the shared watch pane for all workers" 'pane run w1:p9 .*watch; exit'
  log_lacks "batch does not watch a single task" 'watch TB1'
  log_has "batch notifies once when all workers are done" 'notification show orchestra: all workers done.*--sound done'
  log_lacks "batch sends no per-task notification" 'orchestra run TB1'
  local bn; bn=$(grep -c 'notification show' "$HERDR_LOG" 2>/dev/null || true)
  [ "$bn" = 1 ] && ok "batch makes exactly one notification" || bad "batch notifications: $bn, want 1"

  # 12. batch with another worker still alive: no notification. A fake worktree run.json names a live sleep.
  mkdir -p "$base/TB2/.orchestra"
  sleep 30 & local fake_pid=$!
  printf '{"task":"TB2","pid":%d,"run":1}\n' "$fake_pid" > "$base/TB2/.orchestra/run.json"
  rm -f "$HERDR_LOG"
  expect_rc 0 "batch run with another worker alive exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=batch "$W" run TB3 --prompt x
  log_lacks "batch stays quiet while a worker is still running" 'notification show'
  [ ! -e "$base/.orchestra-idle" ] && ok "a live worker leaves the idle marker unset" || bad "the idle marker was created while a worker was running"

  # 13. After that worker exits, the next finishing run notifies once; a further run removes the idle marker and can
  # notify again (re-arm).
  kill "$fake_pid" 2>/dev/null || true; wait "$fake_pid" 2>/dev/null || true
  rm -f "$base/TB2/.orchestra/run.json"
  rm -f "$HERDR_LOG"
  expect_rc 0 "batch run after the last other worker exits exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=batch "$W" run TB4 --prompt x
  log_has "batch notifies when the last worker finishes" 'notification show orchestra: all workers done'
  [ -e "$base/.orchestra-idle" ] && ok "the batch notification leaves the idle marker" || bad "the idle marker was not created"
  local an; an=$(grep -c 'notification show' "$HERDR_LOG" 2>/dev/null || true)
  [ "$an" = 1 ] && ok "the first all-done notification is not repeated" || bad "all-done notifications: $an, want 1"
  rm -f "$HERDR_LOG"
  expect_rc 0 "a new batch run after idle exits 0" env -C "$repo" HERDR_ENV=1 ORCHESTRA_HERDR=batch "$W" run TB5 --prompt x
  log_has "a new run re-arms the batch notification" 'notification show orchestra: all workers done'

  # 14. A stale marker (its pane was closed by hand) opens a fresh shared pane on the next run.
  printf '%s\n' 'w1:p3' > "$marker"
  rm -f "$HERDR_LOG"
  expect_rc 0 "run with a stale watch marker exits 0" env -C "$repo" HERDR_ENV=1 FAKE_PANE_ALIVE=0 "$W" run T14 --prompt x
  log_has "a stale pane is detected and a fresh pane is split" 'pane split --current --direction down.*--no-focus'
  log_has "the fresh pane runs the shared watch for all workers" 'pane run w1:p9 .*watch; exit'
  [ "$(cat "$marker" 2>/dev/null)" = 'w1:p9' ] && ok "the marker now names the fresh pane" || bad "the marker was not refreshed"

  echo "herdr: $pass passed, $fail failed"
  [ "$fail" = 0 ]
}

main "$@"
