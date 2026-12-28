#!/usr/bin/env bash
# judge: the independent reviewer resolves a profile, assembles the prompt, and refuses an unknown profile.
# Offline: --dry-run never calls a model.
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

cat > "$XDG_CONFIG_HOME/orchestra/config.env" <<'CONF'
ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-plain}
case "$ORCHESTRA_MODEL_PROFILE" in
plain)    ORCHESTRA_MODEL=fake/worker-1 ;;
frontier) ORCHESTRA_MODEL=fake/judge ;;
glm)      ORCHESTRA_MODEL=fake/glm ;;
esac
ORCHESTRA_ALLOWED_MODELS=fake/worker-1,fake/judge,fake/glm
CONF

REPO="$TMP/repo"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
WT="$TMP/repo-worktrees/T01"
git -C "$REPO" worktree add -q -b orchestra/T01 "$WT" HEAD
mkdir -p "$WT/.orchestra"
cat > "$WT/.orchestra/spec.md" <<'SPEC'
---
id: T01
title: judge fixture
---
## Owns
- `hello.txt`
## Acceptance
- `hello.txt` exists
SPEC
printf '{"task":"T01","status":"done","summary":"ok","files_changed":["hello.txt"],"checks":[],"open_questions":[]}\n' > "$WT/.orchestra/report.json"
printf 'hello\n' > "$WT/hello.txt"   # untracked, so it must appear in the judge's diff

cd "$REPO" || exit 1
out=$("$W" judge T01 --dry-run 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: frontier (pi: fake/judge)" <<<"$out" && ok "judge resolves the frontier profile" \
  || bad "judge dry-run rc $rc: $out"
grep -qE "prompt: [1-9][0-9]* bytes" <<<"$out" && ok "judge assembles a non-empty prompt" || bad "no prompt size: $out"

out=$("$W" judge T01 --profile nope --dry-run 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "judge profile 'nope' is not defined" <<<"$out" && ok "an unknown judge profile is refused" \
  || bad "unknown profile rc $rc: $out"

# A stub pi: exercise the post-call path (parse the verdict, write judge.json) without a model. This is the path
# that failed once with "Argument list too long" when the whole event stream was passed to python3 as argv.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/pi" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"{\"verdict\":\"block\",\"blocking\":[\"hello.txt is not tested\"],\"findings\":[\"minor\"]"}]}}'
STUB
chmod +x "$TMP/bin/pi"
out=$(PATH="$TMP/bin:$PATH" ORCHESTRA_JUDGE_TIMEOUT=5 "$W" judge T01 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: block" <<<"$out" && grep -q "BLOCKING  hello.txt is not tested" <<<"$out" \
  && ok "judge parses a truncated verdict and writes it" || bad "judge stub rc $rc: $out"
python3 -I - "$WT/.orchestra/judge.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["verdict"] == "block" and d["blocking"] == ["hello.txt is not tested"], d
PY
[ $? = 0 ] && ok "judge.json carries the verdict" || bad "judge.json wrong"

# A stub agy: the Antigravity path, including the JSON envelope, without a model.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"status":"SUCCESS","response":"{\"verdict\":\"approve\",\"findings\":[\"ok\"]}"}'
STUB
chmod +x "$TMP/bin/agy"

# judgemodel: show, switch (pi profile and agy backend) and validate.
out=$("$W" judgemodel 2>&1)
grep -q "judge: frontier (pi: fake/judge)" <<<"$out" && ok "judgemodel shows the current judge" || bad "judgemodel: $out"
out=$("$W" judgemodel glm 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: glm (pi: fake/glm)" <<<"$out" && grep -qx 'ORCHESTRA_JUDGE_PROFILE=glm' "$XDG_CONFIG_HOME/orchestra/config.env" \
  && ok "judgemodel switches a pi profile" || bad "judgemodel glm rc $rc: $out"
out=$("$W" judgemodel --json 2>&1)
python3 -I - "$out" <<'PY' && ok "judgemodel --json names the pi model and the worker model" || bad "judgemodel --json: $out"
import json, sys
d = json.loads(sys.argv[1])
assert d["name"] == "glm" and d["backend"] == "pi" and d["model"] == "fake/glm" and d["worker_model"] == "fake/worker-1", d
PY
out=$(PATH="$TMP/bin:$PATH" "$W" judgemodel claude 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: claude (agy: claude-opus-5-5)" <<<"$out" \
  && grep -qx 'ORCHESTRA_JUDGE_BACKEND=agy' "$XDG_CONFIG_HOME/orchestra/config.env" \
  && grep -qx 'ORCHESTRA_JUDGE_MODEL=claude-opus-5-5' "$XDG_CONFIG_HOME/orchestra/config.env" \
  && ok "judgemodel selects claude through agy" || bad "judgemodel claude rc $rc: $out"
out=$(PATH="$TMP/bin:$PATH" "$W" judgemodel --json 2>&1)
python3 -I - "$out" <<'PY' && ok "judgemodel --json names the agy backend" || bad "judgemodel agy json: $out"
import json, sys
d = json.loads(sys.argv[1])
assert d["name"] == "claude" and d["backend"] == "agy" and d["model"] == "claude-opus-5-5", d
PY
out=$(PATH="$TMP/bin:$PATH" "$W" judgemodel gemini 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: gemini (agy: gemini-4-neon)" <<<"$out" && ok "judgemodel selects gemini through agy" \
  || bad "judgemodel gemini rc $rc: $out"
out=$("$W" judgemodel frontier 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: frontier (pi: fake/judge)" <<<"$out" && grep -qx 'ORCHESTRA_JUDGE_BACKEND=pi' "$XDG_CONFIG_HOME/orchestra/config.env" \
  && ok "judgemodel can return to a pi profile" || bad "judgemodel frontier rc $rc: $out"
out=$("$W" judgemodel nope 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "unknown model profile 'nope'" <<<"$out" && ok "judgemodel refuses an unknown profile" \
  || bad "judgemodel nope rc $rc: $out"

# The agy backend end to end (stub): JSON envelope -> answer -> verdict.
out=$(PATH="$TMP/bin:$PATH" "$W" judge T01 --backend agy --model gemini-4-neon 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: approve (agy: gemini-4-neon)" <<<"$out" && ok "judge runs the agy backend" \
  || bad "judge agy rc $rc: $out"
python3 -I - "$WT/.orchestra/judge.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["verdict"] == "approve" and d["backend"] == "agy: gemini-4-neon", d
PY
[ $? = 0 ] && ok "agy verdict is written" || bad "agy judge.json wrong"
out=$(PATH="$TMP/bin:$PATH" "$W" judge T01 --backend agy --model claude-opus-5-5 --dry-run 2>&1)
grep -q "judge: claude (agy: claude-opus-5-5)" <<<"$out" && ok "agy dry-run names the model" || bad "agy dry-run: $out"

# helium alias + vibe backend (stub).
cat > "$TMP/bin/vibe" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '[{"role":"user","content":[{"type":"text","text":"hi"}]},{"role":"assistant","content":[{"type":"text","text":"{\"verdict\":\"approve\",\"findings\":[\"vibe ok\"]}"}]}]'
STUB
chmod +x "$TMP/bin/vibe"
out=$(PATH="$TMP/bin:$PATH" "$W" judgemodel helium 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: helium (agy: gemini-helium)" <<<"$out" && ok "judgemodel selects helium" \
  || bad "judgemodel helium rc $rc: $out"
out=$(PATH="$TMP/bin:$PATH" "$W" judgemodel mistral-flash 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: mistral-flash (vibe: mistral-5-0-flash)" <<<"$out" \
  && grep -qx 'ORCHESTRA_JUDGE_BACKEND=vibe' "$XDG_CONFIG_HOME/orchestra/config.env" \
  && ok "judgemodel selects mistral-flash through vibe" || bad "judgemodel mistral-flash rc $rc: $out"
out=$(PATH="$TMP/bin:$PATH" "$W" judge T01 --backend vibe --model mistral-5-0-flash 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "judge: approve (vibe: mistral-5-0-flash)" <<<"$out" && ok "judge runs the vibe backend" \
  || bad "judge vibe rc $rc: $out"

printf 'judge: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]