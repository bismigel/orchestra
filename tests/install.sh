#!/usr/bin/env bash
# install.sh tests: offline, never touches the real home. Run from anywhere: tests/install.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

OUT=""; RC=0
run_install() {
  local home=$1 xdg=$2; shift 2
  if OUT=$(HOME="$home" XDG_CONFIG_HOME="$xdg" bash "$ROOT/install.sh" "$@" 2>&1); then
    RC=0
  else
    RC=$?
  fi
}

new_home() {
  local d="$TMP/$1"
  mkdir -p "$d/home" "$d/xdg"
  printf '%s\n' "$d"
}

case_dir() {
  new_home "$1"
}

# Default install: exactly the three non-ops skills, no ops skills, and the explanatory line.
D=$(case_dir default); mkdir -p "$D/home/.pi/agent/bin"; ln -s "$ROOT/bin/orchestra-worker" "$D/home/.pi/agent/bin/orchestra-worker"; run_install "$D/home" "$D/xdg"
S="$D/home/.claude/skills"
if [ "$RC" = 0 ]; then ok "default install succeeds"; else bad "default install failed (rc $RC): $OUT"; fi
got=$(find "$S" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort | tr '\n' ' ')
if [ "$got" = "orchestra orchestra-plan " ]; then
  ok "default links exactly orchestra and orchestra-plan"
else
  bad "default links are: $got"
fi
if grep -qF 'ops skills not installed (./install.sh --ops adds ops-change and ops-incident)' <<<"$OUT"; then
  ok "default install says how to add the ops skills"
else
  bad "default install lacks the ops-skills line"
fi
# The CLI is a stable copy, not a link into the checkout: a run must not execute a file another agent can edit.
SHARE="$D/home/.local/share/orchestra"
WLINK="$D/home/.local/bin/orchestra-worker"
case "$(readlink -f "$WLINK" 2>/dev/null)" in
  "$SHARE"/versions/*/bin/orchestra-worker) ok "the CLI points at the installed copy, not the checkout" ;;
  *) bad "the CLI link is: $(readlink -f "$WLINK" 2>/dev/null)" ;;
esac
if [ -f "$SHARE/current/.source" ] && grep -q '^commit=' "$SHARE/current/.source"; then
  ok "the installed copy records its source commit"
else
  bad "the installed copy has no .source"
fi
case "$(readlink -f "$D/home/.pi/agent/bin/orchestra-worker" 2>/dev/null)" in
  "$SHARE"/current/bin/orchestra-worker|"$SHARE"/versions/*/bin/orchestra-worker) ok "~/.pi/agent/bin is repointed at the copy" ;;
  *) bad "~/.pi/agent/bin points at: $(readlink -f "$D/home/.pi/agent/bin/orchestra-worker" 2>/dev/null)" ;;
esac
grep -qF 'pi bin: repointed: orchestra-worker' <<<"$OUT" && ok "install says it repointed the pi bin link" \
  || bad "install did not report the pi bin repoint"


# --ops: adds ops-change and ops-incident on top of the defaults.
D=$(case_dir with-ops); run_install "$D/home" "$D/xdg" --ops
S="$D/home/.claude/skills"
if [ "$RC" = 0 ]; then ok "--ops install succeeds"; else bad "--ops install failed (rc $RC): $OUT"; fi
got=$(find "$S" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort | tr '\n' ' ')
if [ "$got" = "ops-change ops-incident orchestra orchestra-plan " ]; then
  ok "--ops adds ops-change and ops-incident"
else
  bad "--ops links are: $got"
fi
if [ -L "$S/ops-change" ] && [ "$(readlink -f "$S/ops-change")" = "$ROOT/skills/claude-code/ops-change" ]; then
  ok "ops-change points at this checkout"
else
  bad "ops-change link is wrong"
fi
if grep -qF 'ops skills not installed' <<<"$OUT"; then bad "--ops still says ops skills are not installed"; else ok "--ops does not print the not-installed line"; fi

# A dangling link into this checkout (a deleted skill) is removed.
D=$(case_dir dangling); mkdir -p "$D/home/.claude/skills"
S="$D/home/.claude/skills"
[ ! -e "$ROOT/skills/claude-code/ops-review" ] || bad "fixture for deleted ops-review unexpectedly exists"
ln -s "$ROOT/skills/claude-code/ops-review" "$S/ops-review"
run_install "$D/home" "$D/xdg"
if [ ! -L "$S/ops-review" ] && [ ! -e "$S/ops-review" ]; then
  ok "dangling link into this checkout is removed"
else
  bad "dangling ops-review link was kept"
fi

# Links elsewhere and real directories are left alone.
D=$(case_dir foreign); mkdir -p "$D/home/.claude/skills" "$D/outside" "$D/home/.claude/skills/local-skill"
S="$D/home/.claude/skills"
echo keep > "$D/outside/SKILL.md"
echo keep > "$S/local-skill/SKILL.md"
ln -s "$D/outside" "$S/other-skill"
run_install "$D/home" "$D/xdg"
if [ -L "$S/other-skill" ] && [ "$(readlink "$S/other-skill")" = "$D/outside" ]; then
  ok "a link to another location is left alone"
else
  bad "a link to another location was removed or changed"
fi
if [ -d "$S/local-skill" ] && [ -f "$S/local-skill/SKILL.md" ]; then
  ok "a real directory in the skills dir is left alone"
else
  bad "a real directory in the skills dir was removed"
fi

# An existing ops link survives a later install without --ops.
D=$(case_dir keep-ops); run_install "$D/home" "$D/xdg" --ops
S="$D/home/.claude/skills"
run_install "$D/home" "$D/xdg"
if [ -L "$S/ops-change" ] && [ "$(readlink -f "$S/ops-change")" = "$ROOT/skills/claude-code/ops-change" ]; then
  ok "an existing ops-change link survives an install without --ops"
else
  bad "an existing ops-change link was removed by an install without --ops"
fi
if [ -L "$S/ops-incident" ]; then
  ok "an existing ops-incident link survives an install without --ops"
else
  bad "an existing ops-incident link was removed by an install without --ops"
fi

# --uninstall removes links into this checkout and keeps the config.
D=$(case_dir uninstall); mkdir -p "$D/home/.pi/agent/bin"; ln -s "$ROOT/bin/orchestra-worker" "$D/home/.pi/agent/bin/orchestra-worker"; run_install "$D/home" "$D/xdg" --ops
S="$D/home/.claude/skills"
CFG="$D/xdg/orchestra/config.env"
mkdir -p "$D/outside"; echo keep > "$D/outside/SKILL.md"; ln -s "$D/outside" "$S/other-skill"
echo 'kept-marker' >> "$CFG"
run_install "$D/home" "$D/xdg" --uninstall
if [ "$RC" = 0 ]; then ok "--uninstall succeeds"; else bad "--uninstall failed (rc $RC): $OUT"; fi
if [ -f "$CFG" ] && grep -q 'kept-marker' "$CFG"; then ok "--uninstall keeps the config"; else bad "--uninstall removed or changed the config"; fi
left=0
for l in "$S"/*; do
  [ -L "$l" ] || continue
  case "$(readlink "$l")" in "$ROOT"/skills/*) left=1 ;; esac
done
if [ "$left" = 0 ]; then ok "--uninstall removes links into this checkout"; else bad "--uninstall left links into this checkout"; fi
if [ -L "$S/other-skill" ]; then ok "--uninstall keeps a link pointing elsewhere"; else bad "--uninstall removed a link pointing elsewhere"; fi
if [ ! -e "$D/home/.local/bin/orchestra-worker" ]; then ok "--uninstall removes the CLI link"; else bad "--uninstall kept the CLI link"; fi
if [ ! -e "$D/home/.local/share/orchestra" ]; then ok "--uninstall removes the installed copy"; else bad "--uninstall kept the installed copy"; fi
if [ ! -e "$D/home/.pi/agent/bin/orchestra-worker" ]; then ok "--uninstall removes the pi bin link"; else bad "--uninstall kept the pi bin link"; fi

# Command links: all three when pi and agy config dirs exist, and re-running is idempotent.
D=$(case_dir commands); mkdir -p "$D/home/.pi/agent" "$D/home/.gemini"
run_install "$D/home" "$D/xdg"
CL="$D/home/.claude/commands/orchestra.md"
PI="$D/home/.pi/agent/prompts/orchestra.md"
AG="$D/home/.gemini/commands/orchestra.toml"
if [ "$RC" = 0 ]; then ok "install with pi and agy present succeeds"; else bad "install with pi and agy present failed (rc $RC): $OUT"; fi
if [ -L "$CL" ] && [ "$(readlink -f "$CL")" = "$ROOT/commands/claude-code/orchestra.md" ]; then
  ok "Claude Code command link points into this checkout"
else
  bad "Claude Code command link is missing or wrong"
fi
if [ -L "$PI" ] && [ "$(readlink -f "$PI")" = "$ROOT/commands/pi/orchestra.md" ]; then
  ok "pi command link points into this checkout"
else
  bad "pi command link is missing or wrong"
fi
if [ -L "$AG" ] && [ "$(readlink -f "$AG")" = "$ROOT/commands/agy/orchestra.toml" ]; then
  ok "agy command link points into this checkout"
else
  bad "agy command link is missing or wrong"
fi
cl_target=$(readlink "$CL"); pi_target=$(readlink "$PI"); ag_target=$(readlink "$AG")
run_install "$D/home" "$D/xdg"
if [ "$RC" = 0 ] && [ "$(readlink "$CL")" = "$cl_target" ] && [ "$(readlink "$PI")" = "$pi_target" ] && [ "$(readlink "$AG")" = "$ag_target" ]; then
  ok "re-running install leaves the command links unchanged"
else
  bad "re-running install failed or changed the command links"
fi

# Just Claude when no pi or agy config dir exists: never create ~/.pi or ~/.gemini.
D=$(case_dir bare); run_install "$D/home" "$D/xdg"
CL="$D/home/.claude/commands/orchestra.md"
if [ "$RC" = 0 ]; then ok "install with a bare home succeeds"; else bad "install with a bare home failed (rc $RC): $OUT"; fi
if [ -L "$CL" ] && [ "$(readlink -f "$CL")" = "$ROOT/commands/claude-code/orchestra.md" ]; then
  ok "a bare home still gets the Claude Code command link"
else
  bad "a bare home lacks the Claude Code command link"
fi
if [ ! -e "$D/home/.pi" ] && [ ! -e "$D/home/.gemini" ]; then
  ok "a bare home gets no ~/.pi or ~/.gemini"
else
  bad "install created ~/.pi or ~/.gemini for an absent harness"
fi

# --uninstall removes the command links into this checkout, keeps unrelated files and the config.
D=$(case_dir uninstall-commands); mkdir -p "$D/home/.pi/agent" "$D/home/.gemini"
run_install "$D/home" "$D/xdg"
CL="$D/home/.claude/commands/orchestra.md"
PI="$D/home/.pi/agent/prompts/orchestra.md"
AG="$D/home/.gemini/commands/orchestra.toml"
CFG="$D/xdg/orchestra/config.env"
echo keep > "$D/home/.claude/commands/unrelated.md"
echo 'kept-marker' >> "$CFG"
run_install "$D/home" "$D/xdg" --uninstall
if [ "$RC" = 0 ]; then ok "--uninstall with command links succeeds"; else bad "--uninstall with command links failed (rc $RC): $OUT"; fi
if [ ! -e "$CL" ] && [ ! -L "$CL" ] && [ ! -e "$PI" ] && [ ! -L "$PI" ] && [ ! -e "$AG" ] && [ ! -L "$AG" ]; then
  ok "--uninstall removes all three command links"
else
  bad "--uninstall left a command link behind"
fi
if [ -f "$D/home/.claude/commands/unrelated.md" ]; then
  ok "--uninstall keeps an unrelated command file"
else
  bad "--uninstall removed an unrelated command file"
fi
if [ -f "$CFG" ] && grep -q 'kept-marker' "$CFG"; then ok "--uninstall keeps the config with command links"; else bad "--uninstall removed or changed the config with command links"; fi

# The command files share the body and use each harness's argument syntax.
for f in "$ROOT/commands/pi/orchestra.md" "$ROOT/commands/claude-code/orchestra.md" "$ROOT/commands/agy/orchestra.toml"; do
  if grep -qF 'orchestra-worker profile' "$f" && grep -qF 'orchestra-worker doctor' "$f" && grep -qF 'orchestra-worker status' "$f" && ! grep -qF '!{' "$f"; then
    ok "$(basename "$(dirname "$f")") command names profile, doctor and status without shell injection"
  else
    bad "$(basename "$(dirname "$f")") command is missing a key line or injects shell"
  fi
done
if grep -qF '${@:-status}' "$ROOT/commands/pi/orchestra.md"; then ok "pi command uses \${@:-status}"; else bad "pi command lacks \${@:-status}"; fi
if grep -qF '$ARGUMENTS' "$ROOT/commands/claude-code/orchestra.md"; then ok "Claude command uses \$ARGUMENTS"; else bad "Claude command lacks \$ARGUMENTS"; fi
if grep -qF '{{args}}' "$ROOT/commands/agy/orchestra.toml" && grep -qF 'prompt =' "$ROOT/commands/agy/orchestra.toml"; then
  ok "agy command uses {{args}} in a prompt key"
else
  bad "agy command lacks {{args}} or a prompt key"
fi

# An unknown flag prints usage and exits 2.
D=$(case_dir bad-flag); run_install "$D/home" "$D/xdg" --ops --bogus
if [ "$RC" = 2 ]; then ok "an unknown flag exits 2"; else bad "unknown flag exited $RC, want 2"; fi
if grep -q 'usage:' <<<"$OUT"; then ok "an unknown flag prints usage"; else bad "unknown flag did not print usage: $OUT"; fi

printf 'install: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
