---
id: T6
title: orchestra-worker profile - show or switch the model profile (model+key pair) in the user config
status: done
depends: none
delegation: worker
---
## Goal
One command switches the worker model+key pair from any harness or shell: `orchestra-worker profile` shows the
active model profile, `orchestra-worker profile <name>` makes `<name>` the default in the user config. Today the
only way is hand-editing `ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-<name>}` in
`~/.config/orchestra/config.env`; this command does that edit safely (validated, atomic, keys never printed).
A slash command calling it follows in T7 — out of scope here.

## Decisions
- New subcommand `profile` in `main()`'s case (`profile) cmd_profile "$here" "$@" ;;`), added to the
  unknown-command `try:` list, and one usage line in the header comment block (the help text is `sed -n '2,/^set -euo/p'`
  of the script): `orchestra-worker profile [name]   show or switch the model profile (model+key pair) in the user config`.
  This is the MODEL profile (`ORCHESTRA_MODEL_PROFILE`, e.g. deepseek|qwen) — not `ORCHESTRA_PROFILE` (dev|ops prompt
  profile), which is untouched.
- `cmd_profile` needs no git repository and no working model: capture `env_profile=${ORCHESTRA_MODEL_PROFILE:-}`
  FIRST (that is the environment override, if any), then
  `repo=$(git rev-parse --show-toplevel 2>/dev/null) || repo=""; ORCHESTRA_NEEDS_MODEL=0 load_config "${repo:-/nonexistent-orchestra}"`
  (the `cmd_doctor` pattern minus its repo requirement; inside a repo the repo config still applies, outside it the
  fallback path is guaranteed absent — an empty string would expand to `/.orchestra/config.env`).
- User config file: `g="${XDG_CONFIG_HOME:-$HOME/.config}/orchestra/config.env"`.
- **No argument**: exit 0 printing exactly two lines:
  `profile: <name>` and `model:   <ORCHESTRA_MODEL>` (three spaces after `model:`).
  `<name>` is `$ORCHESTRA_MODEL_PROFILE` after `load_config`; when empty print
  `profile: none (ORCHESTRA_MODEL is set directly)` and the model line (model may be `<unset>`).
  The model line ALWAYS reports the effective `ORCHESTRA_MODEL` after `load_config` (environment overrides
  included) — what a worker would actually run on, even if an exported `ORCHESTRA_MODEL` disagrees with the profile.
  When `env_profile` was non-empty, append ` (environment overrides the file)` to the profile line.
- **With `<name>`** (more than one argument: `die "usage: orchestra-worker profile [name]"`):
  0. `<name>` must match `^[A-Za-z0-9_-]+$` or die `invalid profile name '<name>'` — it is written into a shell
     file and a sed replacement, so anything else is refused before any file is read.
  1. `[ -f "$g" ]` or die `no user config at $g (copy config/config.example.env to start one)`; then
     `g=$(realpath "$g")` — a symlinked config (dotfiles) is edited at its target, never replaced by the rewrite.
  2. The file must contain exactly one line matching the regex
     `^ORCHESTRA_MODEL_PROFILE=\$\{ORCHESTRA_MODEL_PROFILE:-[A-Za-z0-9_-]+\}$` (grep -E). Zero or more than one:
     die `the ORCHESTRA_MODEL_PROFILE default line is missing or not the \${ORCHESTRA_MODEL_PROFILE:-name} form in $g; see the model-profiles block in config/config.example.env`.
     Extract `old` from that line (strip the fixed prefix and the trailing `}`).
  3. Validate the candidate in a subshell that sources ONLY the user config:
     `( unset ORCHESTRA_MODEL ORCHESTRA_ALLOWED_MODELS; export ORCHESTRA_MODEL_PROFILE="$name"; . "$g" >/dev/null 2>&1; printf '%s\n%s' "${ORCHESTRA_MODEL:-}" "${ORCHESTRA_ALLOWED_MODELS:-}" )`
     — the `unset` matters: without it an unknown profile inherits the parent's model and validates falsely.
     Read line 1 as `m`, line 2 as the allowlist; when the allowlist line is empty use `m` itself
     (mirrors `load_config`'s `ORCHESTRA_ALLOWED_MODELS=${ORCHESTRA_ALLOWED_MODELS:-$ORCHESTRA_MODEL}` default).
     `m` empty: die `unknown model profile '$name' (profiles are the case labels in $g)`.
     `m` not an exact comma-list member of the allowlist: die `profile '$name' produces model '$m', which is not in ORCHESTRA_ALLOWED_MODELS`.
     Validation is on the RESULTING MODEL, not on the case labels: a config whose `*)` fallback maps an unknown
     name to an allowed model is the config author's semantics, not this command's business.
  4. `old` = `name`: print `profile: <name> (already the default)` + the model line, exit 0, file untouched
     (still print the `note:` line below when `env_profile` is non-empty).
  5. Otherwise rewrite ONLY that line to `ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-<name>}`:
     sed to a `mktemp` file in the same directory, `chmod` it to the original file's mode (`stat -c %a`), `mv` over
     the original. Every other byte of the file is preserved.
  6. Print `profile: <old> -> <name>` and `model:   <m>`. When `env_profile` was non-empty, print one extra line:
     `note: ORCHESTRA_MODEL_PROFILE=<env_profile> in the environment still overrides this file`.
- Nothing the command prints may contain a key: it never runs `ORCHESTRA_KEY_CMD` and never echoes key variables.
- `config/config.example.env`: add a commented model-profiles block between the "Other examples" block and the
  "---- API key" section:
  ```
  # Model profiles: a case block keyed by ORCHESTRA_MODEL_PROFILE switches model+key together.
  # `orchestra-worker profile` shows the active one; `orchestra-worker profile <name>` switches the default.
  #   ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-deepseek}
  #   case "$ORCHESTRA_MODEL_PROFILE" in
  #   deepseek) ORCHESTRA_MODEL=deepseek/deepseek-flash; ORCHESTRA_KEY_ENV=DEEPSEEK_API_KEY ;;
  #   qwen)     ORCHESTRA_MODEL=qwen-token-plan/qwen3.8-flash; ORCHESTRA_KEY_ENV=QWEN_TOKEN_PLAN_API_KEY ;;
  #   esac
  # Every profile's model must also be in ORCHESTRA_ALLOWED_MODELS.
  ```
- README.md Commands table: one row after the `doctor / guide` row:
  `| \`orchestra-worker profile [name]\` | show or switch the model profile (model+key pair) in the user config |`
- CHANGELOG.md, top of `## 0.8.0 (unreleased)`: one bullet:
  `- **Model profiles** (\`orchestra-worker profile [name]\`): show the active model profile, or switch the default in the user config — the model+key pair defined by an \`ORCHESTRA_MODEL_PROFILE\` case block. Validates against \`ORCHESTRA_ALLOWED_MODELS\`, rewrites only the default line, never prints keys.`
- Board file: as the last step copy the provided spec (`.orchestra/spec.md`) to `docs/work/tasks/T6-profile.md`
  unchanged and include it in the commit.

## Owns
- `bin/orchestra-worker`
- `config/config.example.env`
- `tests/profile.sh` (new)
- `README.md` (the one table row)
- `CHANGELOG.md` (the one bullet)
- `docs/work/tasks/T6-profile.md` (new, copy of the spec)

## Touches
- `tests/doctor.sh`, `tests/run.sh`, `tests/status.sh` (read for the offline-test style: unset every `ORCHESTRA_*`
  first, throwaway `XDG_CONFIG_HOME`, `ok`/`bad`, exit 1 on any failure; do not change)
- `tests/all.sh` (runs every `tests/*.sh` automatically; do not change)
- `tests/docs.sh` (parses the commands from `main()`'s case and requires each in README or the orchestra skill —
  the README row satisfies it; must keep passing; do not change)

## Acceptance
New suite `tests/profile.sh`, offline, no git repo needed. Fixture user config in a throwaway `XDG_CONFIG_HOME`:
```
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
```
Cases (each checks exit code AND output/file content; a `fixture` helper writes a FRESH config before every case —
no case depends on another's mutations; `$W` is `bin/orchestra-worker` resolved from the suite's own location):
1. No argument: exit 0, output has `profile: a` and `model:   fake/worker-a`.
2. `profile b`: exit 0, output has `a -> b` and `fake/worker-b`; the default line is now `:-b}`; every other line
   byte-identical (diff the file with the default line filtered out, before vs after); file mode unchanged.
3. `profile bogus`: exit 2, message names the profile, file byte-identical.
4. `profile bad`: exit 2, message mentions `ORCHESTRA_ALLOWED_MODELS`, file byte-identical.
5. Config without any `ORCHESTRA_MODEL_PROFILE` line (plain `ORCHESTRA_MODEL=fake/worker-a`): `profile b` exits 2
   with a message mentioning `config.example.env`; no argument exits 0 with `profile: none`.
6. Environment override: with `ORCHESTRA_MODEL_PROFILE=b` exported, no-argument output shows `profile: b` and
   `environment overrides the file`; `profile a` exits 0, writes `:-a}` to the file, and prints the `note:` line.
7. Keys never printed: with `FAKE_SECRET=sk-profile-test-<random>` set, no-argument and a successful switch print
   nothing containing the secret.
8. Runs outside a git repository (cwd = the temp dir): no-argument exit 0.
9. `profile a b`: exit 2 usage.
10. `profile a` when `a` is already the default: exit 0, `already the default`, file byte-identical.
11. `profile 'a;rm -rf'`: exit 2 `invalid profile name`, file byte-identical.
12. Symlinked config: `$XDG_CONFIG_HOME/orchestra/config.env` is a symlink to a target file elsewhere in the temp
    dir; `profile b` exits 0, the TARGET's default line changes, the symlink is still a symlink.
Also: `$W --help` lists `profile`; `$W nosuchcmd` mentions `profile` in the try list.

proof: `bash tests/profile.sh`
proof: `bash tests/all.sh`
proof: `shellcheck -S warning bin/orchestra-worker tests/profile.sh`

## Out of scope
- T7: the `/orchestra` slash command, `install.sh`, per-harness command files.
- `ORCHESTRA_PROFILE` (dev|ops), `run`, `scout`, `review`, `land`, exit-code meanings, key fetching.
- docs/orchestrator-guide.md and the guides (the orchestrator updates those).