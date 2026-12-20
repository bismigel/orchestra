#!/usr/bin/env bash
# examples/pi/orchestra.ts: offline tests for the direct-edit nudge, through the extension's real tool_result hook.
# No pi runtime and no model: typebox is stubbed, the extension is imported by node from a temporary copy.
set -uo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/node_modules/typebox"
printf '{"name":"typebox","type":"module","main":"index.js"}\n' > "$TMP/node_modules/typebox/package.json"
cat > "$TMP/node_modules/typebox/index.js" <<'JS'
const any = (...a) => ({ stub: a });
export const Type = new Proxy({}, { get: () => any });
JS
cp "$ROOT/examples/pi/orchestra.ts" "$TMP/orchestra.mjs"
# A repository that uses orchestra, and one that does not.
mkdir -p "$TMP/repo/.git" "$TMP/repo/.orchestra" "$TMP/repo/docs/work/tasks" "$TMP/repo/src" "$TMP/plain/.git"
: > "$TMP/repo/.orchestra/config.env"
# A stub worker: status answers empty, run prints a card line and then ignores SIGTERM for 30 s.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/orchestra-worker" <<'STUB'
#!/usr/bin/env bash
# With STUB_ECHO_PROFILE=1 the worker only reports the profile it was started with ("" = none came from the parent).
if [ "${STUB_ECHO_PROFILE:-0}" = 1 ]; then
  printf '%s profile=%s\n' "${1:-}" "${ORCHESTRA_MODEL_PROFILE-}"
  exit 0
fi
case "$1" in
  status) printf '{"runs":[],"running":0}\n'; exit 0 ;;
  run) echo "── ${2:-T?} · run 1 exit 0 (stub)" >&2
       # exit: replace the shell so SIGTERM ends the process (the kill path); ignore: survive it (the detach path)
       if [ "${STUB_ON_TERM:-ignore}" = exit ]; then exec sleep 30; fi
       trap '' TERM; sleep 30 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$TMP/bin/orchestra-worker"
export EXT="$TMP/orchestra.mjs" REPO="$TMP/repo" PLAIN="$TMP/plain" WORK="$TMP" PATH="$TMP/bin:$PATH"
out=$(cd "$TMP" && node --input-type=module - <<'JS' 2>&1
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
const m = await import(pathToFileURL(process.env.EXT).href);
const { REPO, PLAIN, WORK: TMP } = process.env;
let pass = 0, fail = 0;
const t = async (name, fn) => {
  try { await fn(); pass++; console.log("ok   " + name); } catch (e) { fail++; console.log("FAIL " + name + ": " + (e && e.message)); }
};
const eq = (a, b, what) => assert.deepEqual(a, b, `${what}: got ${JSON.stringify(a)}, want ${JSON.stringify(b)}`);

// Load the extension against a fake pi and drive its tool_result hook.
function load(env) {
  const saved = process.env.ORCHESTRA_DIRECT_EDIT_WARN;
  if (env == null) delete process.env.ORCHESTRA_DIRECT_EDIT_WARN; else process.env.ORCHESTRA_DIRECT_EDIT_WARN = env;
  const handlers = {}; const tools = []; const defs = {};
  m.default({
    on: (ev, fn) => { handlers[ev] = fn; },
    registerTool: (d) => { tools.push(d.name); defs[d.name] = d; },
    registerCommand: () => {},
  });
  if (saved == null) delete process.env.ORCHESTRA_DIRECT_EDIT_WARN; else process.env.ORCHESTRA_DIRECT_EDIT_WARN = saved;
  const call = (toolName, input, cwd = REPO, isError = false) =>
    handlers.tool_result({ toolName, input, isError, content: [{ type: "text", text: "done" }] }, { cwd });
  return { handlers, tools, defs, call };
}
const noted = (r) => !!r && r.content.some((c) => /\[orchestra\]/.test(c.text));

await t("no reminder below the threshold, one at it, and the original content is kept", () => {
  const x = load();
  eq(noted(x.call("edit", { path: "src/a.go" })), false, "1st");
  eq(noted(x.call("edit", { path: "src/b.go" })), false, "2nd");
  const r = x.call("write", { path: REPO + "/src/c.go" });
  eq(noted(r), true, "3rd fires");
  eq(r.content[0].text, "done", "tool output first");
  eq(noted(x.call("edit", { path: "src/d.go" })), false, "4th quiet until the next multiple");
});
await t("the same file edited again does not count twice", () => {
  const x = load();
  for (let i = 0; i < 5; i++) eq(noted(x.call("edit", { path: "src/a.go" })), false, "edit " + i);
});
await t("specs, docs, Markdown and .orchestra are ignored", () => {
  const x = load("1");
  for (const p of ["docs/work/tasks/T9.md", "docs/design.html", "README.md", ".orchestra/feedback.txt", "/elsewhere/x.go"]) {
    eq(noted(x.call("edit", { path: p })), false, p);
  }
  eq(noted(x.call("edit", { path: "src/x.go" })), true, "a source file still counts");
});
await t("failed edits and other tools are ignored", () => {
  const x = load("1");
  eq(noted(x.call("edit", { path: "src/a.go" }, REPO, true)), false, "error");
  eq(noted(x.call("read", { path: "src/a.go" })), false, "read");
  eq(noted(x.call("bash", { command: "sed -i s/a/b/ src/a.go" })), false, "bash");
});
await t("orchestra_run resets the count", () => {
  const x = load("2");
  x.call("edit", { path: "src/a.go" });
  x.call("orchestra_run", { task: "T1" });
  eq(noted(x.call("edit", { path: "src/b.go" })), false, "count restarted");
  eq(noted(x.call("edit", { path: "src/c.go" })), true, "fires again at 2");
});
await t("decide mark ... split orchestrator silences the session", () => {
  const x = load("1");
  x.call("bash", { command: "orchestra-worker decide mark T7 split orchestrator" });
  eq(noted(x.call("edit", { path: "src/a.go" })), false, "quiet");
});
await t("ORCHESTRA_DIRECT_EDIT_WARN=0 turns it off; repositories without orchestra are left alone", () => {
  const off = load("0");
  for (const p of ["src/a.go", "src/b.go", "src/c.go"]) eq(noted(off.call("edit", { path: p })), false, "off " + p);
  const plain = load("1");
  eq(noted(plain.call("edit", { path: "src/a.go" }, PLAIN)), false, "no orchestra here");
});
await t("the orchestra tools are still registered", () => {
  const x = load();
  eq(["orchestra_scout", "orchestra_run", "orchestra_review", "orchestra_prove", "orchestra_land"].every((n) => x.tools.includes(n)), true, "tools");
});

// A run must be able to say which model profile it wants without switching the session's default: the profile reaches
// the child's environment, and nothing reaches it when the parameter is absent (the ambient default still wins).
await t("orchestra_run and orchestra_scout pass profile to the child, and nothing when it is absent", async () => {
  process.env.STUB_ECHO_PROFILE = "1";
  delete process.env.ORCHESTRA_MODEL_PROFILE;
  const x = load();
  const call = (tool, input) => x.defs[tool].execute("t", { cwd: REPO, ...input }, undefined, undefined, { cwd: REPO });
  const line = async (tool, input) => {
    const text = (await call(tool, input)).content.map((c) => c.text).join("\n");
    return text.split("\n").find((l) => /profile=/.test(l)) || "(no profile line)";
  };
  try {
    eq(await line("orchestra_run", { task: "T1", profile: "qwen4xtx" }), "run profile=qwen4xtx", "run passes it");
    eq(await line("orchestra_scout", { task: "T2", prompt: "look", profile: "qwen4xtx" }), "scout profile=qwen4xtx", "scout passes it");
    eq(await line("orchestra_run", { task: "T1" }), "run profile=", "absent: no ORCHESTRA_MODEL_PROFILE in the child");
    eq(await line("orchestra_scout", { task: "T2", prompt: "look", profile: "  " }), "scout profile=", "blank counts as absent");
    eq(process.env.ORCHESTRA_MODEL_PROFILE, undefined, "process.env is not mutated");
  } finally {
    delete process.env.STUB_ECHO_PROFILE;
  }
});

// An aborted orchestra_run must never answer with nothing: the model cannot tell "interrupted" from "no report", so it
// either waits on a dead run or re-runs finished work.
const textOf = (r) => r.content.map((c) => c.text).join("\n");
await t("an aborted orchestra_run returns a card and leaves the worker running by default", async () => {
  const x = load();
  const ac = new AbortController();
  const p = x.defs.orchestra_run.execute("t", { task: "T1", cwd: REPO }, ac.signal, undefined, { cwd: REPO });
  setTimeout(() => ac.abort(), 400);
  const r = await p;
  const text = textOf(r);
  eq(text.length > 0, true, "not empty");
  eq(/still running/.test(text), true, "says the worker is still running");
  eq(/status/.test(text), true, "says how to poll it");
  eq(r.details.detached, true, "details mark it detached");
});
await t("ORCHESTRA_ABORT_ON_SESSION_END=1 stops it and reports the interruption", async () => {
  process.env.ORCHESTRA_ABORT_ON_SESSION_END = "1";
  process.env.STUB_ON_TERM = "exit";
  const x = load();
  const ac = new AbortController();
  const p = x.defs.orchestra_run.execute("t", { task: "T2", cwd: REPO }, ac.signal, undefined, { cwd: REPO });
  setTimeout(() => ac.abort(), 400);
  const r = await p;
  const text = textOf(r);
  eq(/interrupted/.test(text), true, "says interrupted");
  eq(/stopped by SIGTERM|exit 143|exit 130/.test(text), true, "names how it stopped");
  eq(text.includes("(no output)"), false, "no empty result");
  delete process.env.ORCHESTRA_ABORT_ON_SESSION_END;
  delete process.env.STUB_ON_TERM;
});
// A run that outlives the call keeps going while the agent is idle; when it ends the session must be woken, or the
// orchestrator simply stops. The watcher is driven here through real files and a fake pi.
await t("a finished run wakes the idle session, once, with the exit and the next command", async () => {
  const { mkdirSync, writeFileSync, rmSync, existsSync } = await import("node:fs");
  const wt = `${TMP}/wt-wake`;
  const runs = `${wt}/.orchestra/runs`;
  mkdirSync(runs, { recursive: true });
  writeFileSync(`${wt}/.orchestra/run.json`, "{}");
  writeFileSync(`${runs}/run-1.result.json`, JSON.stringify({ exit: 0, secs: 75 }));
  const said = [];
  const fakePi = { sendUserMessage: (t) => said.push(t) };
  const stop = m.watchFinishedRun(fakePi, { task: "T9", worktree: wt, run: 1, intervalMs: 40, cwd: TMP });
  await new Promise((r) => setTimeout(r, 120));
  eq(said.length, 0, "quiet while the state file is there");
  rmSync(`${wt}/.orchestra/run.json`);
  await new Promise((r) => setTimeout(r, 200));
  eq(said.length, 1, "one wake after it ends");
  eq(/T9 finished: exit 0 \(ok\) after 1m15s/.test(said[0]), true, "names the exit and the time: " + said[0]);
  eq(/orchestra_review T9/.test(said[0]), true, "says the next command");
  eq(existsSync(`${runs}/run-1.announced`), true, "the announcement is claimed on disk");
  stop();
  // A second session that adopts the same run must not say it again.
  const again = [];
  m.watchFinishedRun({ sendUserMessage: (t) => again.push(t) }, { task: "T9", worktree: wt, run: 1, intervalMs: 20, cwd: TMP });
  await new Promise((r) => setTimeout(r, 120));
  eq(again.length, 0, "no second announcement for the same run");
});

await t("a failed run says so, and an unknown exit still wakes", async () => {
  const { mkdirSync, writeFileSync, rmSync } = await import("node:fs");
  const wt = `${TMP}/wt-wake2`;
  const runs = `${wt}/.orchestra/runs`;
  mkdirSync(runs, { recursive: true });
  writeFileSync(`${runs}/run-2.result.json`, JSON.stringify({ exit: 4, secs: 30 }));
  writeFileSync(`${runs}/run-2.err`, "line one\nno report written\n");
  writeFileSync(`${wt}/.orchestra/run.json`, "{}");
  const said = [];
  m.watchFinishedRun({ sendUserMessage: (t) => said.push(t) }, { task: "T8", worktree: wt, run: 2, intervalMs: 20, cwd: TMP });
  await new Promise((r) => setTimeout(r, 60));
  rmSync(`${wt}/.orchestra/run.json`);
  await new Promise((r) => setTimeout(r, 150));
  eq(said.length, 1, "one wake");
  eq(/exit 4 \(NO VALID REPORT\)/.test(said[0]), true, "names the meaning: " + said[0]);
  eq(/no report written/.test(said[0]), true, "carries the last line of the run's error");
  eq(/with feedback/.test(said[0]), true, "says how to continue a failure");
});

await t("ORCHESTRA_WAKE_MS=0 and a missing state file mean no watcher at all", async () => {
  const { mkdirSync } = await import("node:fs");
  const wt = `${TMP}/wt-nowake`;
  mkdirSync(`${wt}/.orchestra/runs`, { recursive: true });
  const said = [];
  const stop = m.watchFinishedRun({ sendUserMessage: (t) => said.push(t) }, { task: "T7", worktree: wt, run: 1, intervalMs: 0, cwd: TMP });
  stop();
  eq(said.length, 0, "no state file, no watcher");
});

// A run started by someone else (a plain `bash orchestra-worker run &`, or the previous session) still wakes this one:
// adoption polls status --json instead of trusting only the calls this session made.
await t("adoption picks up a run this session did not start", async () => {
  const { mkdirSync, writeFileSync, rmSync } = await import("node:fs");
  const wt = `${TMP}/wt-adopt`;
  const runs = `${wt}/.orchestra/runs`;
  mkdirSync(runs, { recursive: true });
  writeFileSync(`${runs}/run-3.result.json`, JSON.stringify({ exit: 0, secs: 12 }));
  writeFileSync(`${wt}/.orchestra/run.json`, "{}");
  // The stub worker reports one running run whose worktree is the one above.
  const bin = `${TMP}/bin`;
  writeFileSync(
    `${bin}/orchestra-worker`,
    `#!/usr/bin/env bash
case "$1" in
  status) printf '{"runs":[{"task":"A1","state":"running","run":3,"worktree":"${wt}"}],"running":1}\n' ;;
  *) exit 0 ;;
esac
`,
  );
  const { chmodSync } = await import("node:fs");
  chmodSync(`${bin}/orchestra-worker`, 0o755);
  const said = [];
  const fakePi = { sendUserMessage: (t) => said.push(t) };
  const stop = m.adoptRuns(fakePi, TMP, 40);
  await new Promise((r) => setTimeout(r, 150));
  eq(said.length, 0, "quiet while the run is going");
  rmSync(`${wt}/.orchestra/run.json`);
  await new Promise((r) => setTimeout(r, 300));
  eq(said.length, 1, "one wake for an adopted run");
  eq(/A1 finished: exit 0/.test(said[0]), true, "names the adopted task: " + said[0]);
  stop();
});

// pi's sendUserMessage is fire-and-forget: a busy session rejects a message without deliverAs asynchronously, so a
// synchronous fake can never show the bug. This fake behaves like pi: busy, it rejects a bare message on a later tick.
await t("a wake reaches a busy session as a follow-up", async () => {
  const queued = [];
  const errors = [];
  const busyPi = {
    sendUserMessage: (text, opts) => {
      Promise.resolve()
        .then(() => {
          if (!opts?.deliverAs) throw new Error("Agent is already processing.");
          queued.push({ text, as: opts.deliverAs });
        })
        .catch((e) => errors.push(e.message));
    },
  };
  eq(m.wake(busyPi, "[orchestra] T1 finished"), true, "wake says it delivered");
  await new Promise((r) => setTimeout(r, 20));
  eq(errors.length, 0, "no 'already processing' error: " + errors.join("; "));
  eq(queued.length, 1, "the message is queued");
  eq(queued[0]?.as, "followUp", "as a follow-up, not a steer that would cut into the current turn");
});

console.log(`pi-extension: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
JS
); rc=$?
printf '%s\n' "$out"
[ "$rc" = 0 ]
