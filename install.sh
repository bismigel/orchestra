#!/usr/bin/env bash
# Install orchestra for the current user: links the CLI, the Claude Code skills and a starter config.
#   ./install.sh            install (idempotent; installs a stable copy and points the CLI at it; re-run to update)
#   ./install.sh --ops      also link the ops skills (ops-change, ops-incident)
#   ./install.sh --uninstall
set -euo pipefail

usage() {
  cat <<'EOF'
usage: ./install.sh [--ops] [--uninstall]
  --ops        also install the ops skills (ops-change and ops-incident)
  --uninstall  remove the CLI and skill links that point into this checkout; keep the config
EOF
}

main() {
  local here; here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
  local bin="$HOME/.local/bin" cfg="${XDG_CONFIG_HOME:-$HOME/.config}/orchestra" skills="$HOME/.claude/skills"
  local share="$HOME/.local/share/orchestra"
  local ops=0 uninstall=0 arg
  for arg in "$@"; do
    case "$arg" in
      --ops) ops=1 ;;
      --uninstall) uninstall=1 ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  if [ "$uninstall" = 1 ]; then
    rm -f "$bin/orchestra-worker" "$bin/orchestra-task"
    local p l
    for p in orchestra-worker orchestra-task; do
      l="$HOME/.pi/agent/bin/$p"
      [ -L "$l" ] || continue
      case "$(readlink "$l")" in "$share"/*|"$here"/bin/*) rm -f "$l" ;; esac
    done
    rm -rf "$share"
    local l; for l in "$skills"/*; do
      [ -L "$l" ] && case "$(readlink "$l")" in "$here"/skills/*) rm -f "$l" ;; esac
    done
    for l in "$HOME/.claude/commands/orchestra.md" "$HOME/.pi/agent/prompts/orchestra.md" \
             "$HOME/.gemini/commands/orchestra.toml"; do
      [ -L "$l" ] && case "$(readlink "$l")" in "$here"/commands/*) rm -f "$l" ;; esac
    done
    echo "removed the CLI, skill and command links; your config in $cfg is kept"
    return
  fi
  mkdir -p "$bin" "$cfg" "$skills"
  # Drop dangling links left by removed skills, but only when they point into this checkout.
  local target
  for l in "$skills"/*; do
    [ -L "$l" ] || continue
    target=$(readlink "$l")
    case "$target" in
      "$here"/skills/*) [ -e "$l" ] || rm -f "$l" ;;
    esac
  done
  # A stable runtime copy. `bin/orchestra-worker` is a script that reads itself incrementally by byte offset, so a
  # worker must never execute a file another agent can edit mid-flight (a run was corrupted that way on 2026-12-14:
  # line 3096 on a 3095-line file). The copy is versioned, and `current` is swapped atomically, so a run that started
  # on an older version keeps it while the next run gets the new one. `~/.local/bin` points at the copy, never into
  # this checkout.
  local commit dirty=0 ver
  commit=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)
  if git -C "$here" status --porcelain -- bin lib prompts docs schemas config 2>/dev/null | grep -q .; then dirty=1; fi
  ver="$share/versions/${commit}-$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$ver"
  cp -a "$here/bin" "$here/lib" "$here/prompts" "$here/docs" "$here/schemas" "$here/config" "$ver/"
  printf 'repo=%s\ncommit=%s\ndirty=%s\n' "$here" "$commit" "$dirty" > "$ver/.source"
  ln -sfn "versions/$(basename "$ver")" "$share/current.tmp"
  mv -T "$share/current.tmp" "$share/current"
  ln -sfn "$share/current/bin/orchestra-worker" "$bin/orchestra-worker"
  ln -sfn "$share/current/bin/orchestra-task" "$bin/orchestra-task"
  # ~/.pi/agent/bin is FIRST on PATH on this workstation and held a symlink into the checkout: install.sh only
  # repointed ~/.local/bin, so the command agents actually ran was still the checkout. Repoint the links that exist
  # there too; never create them, and never point one into the checkout.
  local pib="" p
  for p in orchestra-worker orchestra-task; do
    if [ -L "$HOME/.pi/agent/bin/$p" ]; then
      ln -sfn "$share/current/bin/$p" "$HOME/.pi/agent/bin/$p"
      pib="$pib $p"
    fi
  done
  if [ -n "$pib" ]; then piline="repointed:$pib"; else piline="none under ~/.pi/agent/bin (none created)"; fi
  local d name names=""
  local -a linked=()
  for d in "$here"/skills/claude-code/*/; do
    [ -d "$d" ] || continue
    name=${d%/}; name=${name##*/}
    case "$name" in
      ops-*) [ "$ops" = 1 ] || continue ;;
    esac
    ln -sfn "${d%/}" "$skills/$name"
    linked+=("$name")
  done
  for name in "${linked[@]}"; do names="$names $name"; done
  # /orchestra settings command for each harness present on this machine.
  local cmd_lines=""
  mkdir -p "$HOME/.claude/commands"
  ln -sfn "$here/commands/claude-code/orchestra.md" "$HOME/.claude/commands/orchestra.md"
  cmd_lines="  Claude Code command: $HOME/.claude/commands/orchestra.md"
  if [ -d "$HOME/.pi/agent" ]; then
    mkdir -p "$HOME/.pi/agent/prompts"
    ln -sfn "$here/commands/pi/orchestra.md" "$HOME/.pi/agent/prompts/orchestra.md"
    cmd_lines="$cmd_lines
  pi command: $HOME/.pi/agent/prompts/orchestra.md"
  fi
  if [ -d "$HOME/.gemini" ]; then
    mkdir -p "$HOME/.gemini/commands"
    ln -sfn "$here/commands/agy/orchestra.toml" "$HOME/.gemini/commands/orchestra.toml"
    cmd_lines="$cmd_lines
  agy command: $HOME/.gemini/commands/orchestra.toml"
  fi
  if [ ! -f "$cfg/config.env" ]; then
    cp "$here/config/config.example.env" "$cfg/config.env"
    echo "wrote $cfg/config.env: set ORCHESTRA_MODEL, ORCHESTRA_KEY_ENV and ORCHESTRA_KEY_CMD"
  fi
  local missing=""
  for c in git python3 timeout; do command -v "$c" >/dev/null || missing="$missing $c"; done
  command -v bwrap >/dev/null || missing="$missing bwrap(bubblewrap)"
  command -v pi >/dev/null || missing="$missing pi(harness)"
  [ -z "$missing" ] || echo "missing:$missing"
  case ":$PATH:" in *":$bin:"*) ;; *) echo "add $bin to your PATH" ;; esac
  cat <<EOF
installed:
  $bin/orchestra-worker -> $share/current/bin/orchestra-worker
  $bin/orchestra-task   -> $share/current/bin/orchestra-task
  copy: $share/current -> $(basename "$ver") (source $here @ $commit$([ "$dirty" = 1 ] && echo +dirty))
  pi bin: $piline
  Claude Code skills in $skills:$names
$cmd_lines
To make every Claude Code session use it, add to ~/.claude/CLAUDE.md:
  - Delegate mechanical coding work with the orchestra skill: I decide (design, rules, risky test cases) and review;
    workers (orchestra-worker) only implement settled specs. Never delegate judgment calls.
Other orchestrators: point their instruction file at $share/current/docs/orchestrator-guide.md
Re-run ./install.sh after changing the checkout; 'orchestra-worker doctor' fails on a stale copy.
EOF
  if [ "$ops" = 0 ]; then
    echo 'ops skills not installed (./install.sh --ops adds ops-change and ops-incident)'
  fi
}
main "$@"
