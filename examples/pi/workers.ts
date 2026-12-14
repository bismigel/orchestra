// workers: show what orchestra is doing right now, in the footer and one widget, so an orchestrator never has to
// guess whether a worker is still running.
//
// It reads `orchestra-worker status --json` (orchestra 0.4.0; 0.5.0 adds tool calls, cost and the current action) —
// one call, no log parsing. The state file it reads
// is written by orchestra and removed on every exit path, so a run that died without cleaning up shows as `stale`
// instead of quietly looking alive. That distinction is the whole point: waiting on a dead run is the failure mode
// this exists to prevent.
//
// Cheap by construction: the poll is one short-lived process every 10s, and it stops as soon as no run is left.
// @ts-nocheck
import { execFile } from "node:child_process";

const POLL_MS = 10_000;
const BIN = "orchestra-worker";

function dur(s) {
  s = Math.max(0, Math.round(s));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60);
  if (h) return `${h}h${String(m).padStart(2, "0")}m`;
  if (m) return `${m}m${String(s % 60).padStart(2, "0")}s`;
  return `${s}s`;
}

function query(cwd) {
  return new Promise((resolve) => {
    execFile(BIN, ["status", "--json"], { cwd, timeout: 5000 }, (err, stdout) => {
      if (err) return resolve(null); // not a repo, orchestra missing, or no runs: silence is correct
      try {
        resolve(JSON.parse(stdout));
      } catch {
        resolve(null);
      }
    });
  });
}

// The worker model profiles come from `orchestra-worker profile list --json`, i.e. the case labels in the user's
// config file. There is no second list in the extension to keep in sync with it.
function profileList(cwd) {
  return new Promise((resolve) => {
    execFile(BIN, ["profile", "list", "--json"], { cwd, timeout: 5000 }, (err, stdout) => {
      if (err) return resolve(null);
      try {
        resolve(JSON.parse(stdout));
      } catch {
        resolve(null);
      }
    });
  });
}

function profileSwitch(cwd, name) {
  return new Promise((resolve) => {
    execFile(BIN, ["profile", name], { cwd, timeout: 5000 }, (err, stdout, stderr) => {
      resolve(err ? `could not switch: ${String(stderr || err.message).trim()}` : String(stdout).trim());
    });
  });
}

const TRACE_BACKENDS = [
  { name: "off", label: "off \u2014 no worker traces" },
  { name: "estate", label: "estate \u2014 forwarder :4318 \u2192 VictoriaTraces + Langfuse (LAN)" },
  { name: "langsmith", label: "langsmith \u2014 collector :4319 \u2192 LangSmith (direct comparison)" },
  { name: "langfuse", label: "langfuse \u2014 collector :4320 \u2192 Langfuse (direct, no estate)" },
];

function traceInfo(cwd) {
  return new Promise((resolve) => {
    execFile(BIN, ["trace", "--json"], { cwd, timeout: 5000 }, (err, stdout) => {
      if (err) return resolve(null);
      try {
        resolve(JSON.parse(String(stdout)));
      } catch {
        resolve(null);
      }
    });
  });
}

// Judges that are not pi profiles: agy (Antigravity) runs Claude or Gemini on the host with its own auth.
const JUDGE_EXTRAS = [
  { name: "claude", label: "claude       \u2014 Claude Opus 5.5 via Antigravity", model: "claude-opus-5-5" },
  { name: "gemini", label: "gemini       \u2014 Gemini 4 Neon via Antigravity", model: "gemini-4-neon" },
];

function judgeInfo(cwd) {
  return new Promise((resolve) => {
    execFile(BIN, ["judgemodel", "--json"], { cwd, timeout: 5000 }, (err, stdout) => {
      if (err) return resolve(null);
      try {
        resolve(JSON.parse(String(stdout)));
      } catch {
        resolve(null);
      }
    });
  });
}

function judgeSwitch(cwd, name) {
  return new Promise((resolve) => {
    execFile(BIN, ["judgemodel", name], { cwd, timeout: 5000 }, (err, stdout, stderr) => {
      resolve(err ? `could not switch: ${String(stderr || err.message).trim()}` : String(stdout).trim());
    });
  });
}

function traceSwitch(cwd, name) {
  return new Promise((resolve) => {
    execFile(BIN, ["trace", name], { cwd, timeout: 5000 }, (err, stdout, stderr) => {
      resolve(err ? `could not switch: ${String(stderr || err.message).trim()}` : String(stdout).trim());
    });
  });
}

export default function (pi) {
  let timer = null;
  let last = { runs: [], running: 0 };

  const render = (ctx) => {
    const running = last.runs.filter((r) => r.state === "running");
    const stale = last.runs.filter((r) => r.state === "stale");

    if (!running.length && !stale.length) {
      ctx.ui.setStatus("orchestra-workers", undefined);
      ctx.ui.setWidget("orchestra-workers", undefined);
      return;
    }

    const head = [
      running.length ? `⚡ ${running.length} running` : "",
      stale.length ? ctx.ui.theme.fg("warning", `${stale.length} stale`) : "",
    ].filter(Boolean).join(" · ");
    ctx.ui.setStatus(
      "orchestra-workers",
      ctx.ui.theme.fg(stale.length ? "warning" : "accent", `⚡ ${running.length}${stale.length ? `/!${stale.length}` : ""}`),
    );

    const lines = [ctx.ui.theme.fg("accent", `orchestra · ${head}`)];
    for (const r of running) {
      // orchestra 0.5: tool calls, cost so far and the current action (absent on older versions: shown as blanks).
      const task = r.kind === "scout" ? `${r.task}·scout` : r.task;
      const tools = r.tool_calls != null ? `${r.tool_calls} tools` : "";
      const cost = r.cost != null ? `$${r.cost.toFixed(3)}` : "";
      let now = r.last_action || "";
      // Context pressure: a run climbing towards overflow is the one that stops writing (68 tool calls, 14
      // compactions, every file written, no report). Absent on older orchestra: shown as nothing, not as zero.
      if (r.compactions) now = ctx.ui.theme.fg("warning", `${r.compactions} compact`) + (now ? ` · ${now}` : "");
      if (r.quiet_seconds != null && r.quiet_seconds >= 120) now = ctx.ui.theme.fg("warning", `quiet ${dur(r.quiet_seconds)}`) + (now ? ` · ${now}` : "");
      lines.push(`  ${task.padEnd(8)} ${dur(r.elapsed_seconds).padStart(7)}  ${tools.padStart(9)} ${cost.padStart(7)}  ${now.slice(0, 70)}`);
    }
    for (const r of stale) {
      lines.push(
        ctx.ui.theme.fg("warning", `  ${r.task.padEnd(6)} stale    the process is gone, run.json was not cleaned up`),
      );
    }
    if (stale.length) lines.push(ctx.ui.theme.fg("warning", `  review: orchestra-worker status`));
    ctx.ui.setWidget("orchestra-workers", lines, { placement: "belowEditor" });
  };

  const refresh = async (ctx) => {
    const d = await query(process.cwd());
    last = d || { runs: [], running: 0 };
    // render() touches ctx.ui, which throws if this ctx went stale during the await (a reload/replacement while
    // the subprocess ran). Catch it and stop the timer instead of letting the rejection crash pi; the new session
    // restarts the poll with a fresh ctx.
    try {
      render(ctx);
    } catch {
      stop();
    }
  };

  const start = (ctx) => {
    stop(); // in case a session_start arrives without a shutdown (defensive)
    refresh(ctx);
    timer = setInterval(() => refresh(ctx), POLL_MS);
    timer.unref?.();
  };

  const stop = () => {
    if (timer) clearInterval(timer);
    timer = null;
  };

  pi.on("session_start", async (_e, ctx) => start(ctx));
  // Session teardown: clear the timer BEFORE the old ctx goes stale. Holding ctx in the interval across
  // a reload is exactly the crash this avoids — the docs forbid using a captured ctx after replacement.
  pi.on("session_shutdown", () => { stop(); });
  // A finished tool call is the moment the picture can change; the interval covers everything else.
  pi.on("tool_execution_end", async (_e, ctx) => {
    if (last.running > 0 || /orchestra|worker/.test(String(_e?.toolName || ""))) refresh(ctx);
  });
  pi.registerCommand("workers", {
    description: "What orchestra is running now (calls `orchestra-worker status`)",
    handler: async (_args, ctx) => {
      await refresh(ctx);
      const running = last.runs.filter((r) => r.state === "running");
      const stale = last.runs.filter((r) => r.state === "stale");
      if (!running.length && !stale.length) return ctx.ui.notify("no orchestra runs", "info");
      for (const r of running)
        ctx.ui.notify(
          `${r.task} running ${dur(r.elapsed_seconds)} · run ${r.run} · ${r.model}` +
            (r.last_action ? ` · now: ${r.last_action}` : ""),
          "info",
        );
      for (const r of stale)
        ctx.ui.notify(`${r.task} STALE (pid ${r.pid} gone) — /workers clean removes these`, "warning");
    },
  });

  // /workermodel: the worker's model profile, picked from a list the way /model picks the session model.
  // A switch rewrites the one default line in the user config (orchestra-worker profile <name>), so it lasts for
  // later runs; a run already in flight keeps the model it started with, and a model outside
  // ORCHESTRA_ALLOWED_MODELS is shown as such instead of being offered as a normal choice.
  pi.registerCommand("workermodel", {
    description: "Pick the orchestra worker model profile (or /workermodel <name>)",
    getArgumentCompletions: async (prefix) => {
      const data = await profileList(process.cwd());
      if (!data || !Array.isArray(data.profiles)) return null;
      const items = [
        ...data.profiles.map((p) => ({ value: p.name, label: `${p.name} \u2014 ${p.model}` })),
        ...JUDGE_EXTRAS.map((e) => ({ value: e.name, label: e.label })),
      ];
      const hits = items.filter((i) => i.value.startsWith(String(prefix || "")));
      return hits.length ? hits : null;
    },
    handler: async (args, ctx) => {
      const cwd = process.cwd();
      const want = String(args || "").trim();
      const data = await profileList(cwd);
      if (!data || !Array.isArray(data.profiles) || !data.profiles.length)
        return ctx.ui.notify("no worker model profiles found (orchestra-worker profile list)", "error");

      if (want) {
        const hit = data.profiles.find((p) => p.name === want);
        if (!hit)
          return ctx.ui.notify(
            `no profile '${want}' — have: ${data.profiles.map((p) => p.name).join(", ")}`,
            "error",
          );
        return ctx.ui.notify(await profileSwitch(cwd, want), "info");
      }

      const line = (p) =>
        `${p.current ? "●" : " "} ${String(p.name).padEnd(12)} ${p.model}${p.allowed ? "" : "  (not in ORCHESTRA_ALLOWED_MODELS)"}`;
      if (!ctx.hasUI) {
        // Print mode / another host: the list is still useful, the picker is not.
        for (const p of data.profiles) ctx.ui.notify(line(p), "info");
        return;
      }
      const labels = data.profiles.map(line);
      const picked = await ctx.ui.select(
        `Worker model — current: ${data.current || "none"} (${data.profiles.length} profiles)`,
        labels,
      );
      if (!picked) return;
      const chosen = data.profiles[labels.indexOf(picked)];
      if (!chosen) return;
      if (chosen.current) return ctx.ui.notify(`${chosen.name} is already the worker model`, "info");
      const out = await profileSwitch(cwd, chosen.name);
      ctx.ui.notify(`${out}\n(runs already started keep the model they started with)`, "info");
    },
  });

  // /traces: worker tracing on/off and which collector, picked like /workermodel. A switch writes the user config
  // (orchestra-worker trace <backend>), so it lasts for later runs; a run already in flight keeps what it started
  // with. The collector owns the destination, so the worker never holds a backend credential.
  pi.registerCommand("traces", {
    description: "Pick worker tracing: off, langfuse, langsmith or both (or /traces <name>)",
    getArgumentCompletions: (prefix) => {
      const p = String(prefix || "");
      const hits = TRACE_BACKENDS.map((b) => ({ value: b.name, label: b.label })).filter((i) =>
        i.value.startsWith(p),
      );
      return hits.length ? hits : null;
    },
    handler: async (args, ctx) => {
      const cwd = process.cwd();
      const want = String(args || "").trim();
      const info = await traceInfo(cwd);
      if (!info)
        return ctx.ui.notify("could not read worker tracing (orchestra-worker trace --json)", "error");

      if (want) {
        if (!TRACE_BACKENDS.some((b) => b.name === want))
          return ctx.ui.notify(
            `no trace backend '${want}' — have: ${TRACE_BACKENDS.map((b) => b.name).join(", ")}`,
            "error",
          );
        return ctx.ui.notify(await traceSwitch(cwd, want), "info");
      }

      const line = (b) => `${b.name === info.backend ? "\u25cf" : " "} ${b.label}`;
      if (!ctx.hasUI) {
        for (const b of TRACE_BACKENDS) ctx.ui.notify(line(b), "info");
        return;
      }
      const labels = TRACE_BACKENDS.map(line);
      const picked = await ctx.ui.select(`Worker traces — current: ${info.backend}`, labels);
      if (!picked) return;
      const chosen = TRACE_BACKENDS[labels.indexOf(picked)];
      if (!chosen) return;
      if (chosen.name === info.backend) return ctx.ui.notify(`worker traces are already ${chosen.name}`, "info");
      const out = await traceSwitch(cwd, chosen.name);
      const note =
        chosen.name !== "off" && !info.ext
          ? "\nORCHESTRA_TRACE_EXT is empty: set it in ~/.config/orchestra/config.env, or nothing will be sent."
          : "";
      ctx.ui.notify(out + note + "\n(runs already started keep what they started with)", "info");
    },
  });

  // /judgemodel: the independent reviewer's model profile, picked like /workermodel. The judge should be a different
  // family from the worker; the picker marks the worker model so choosing it by accident is visible.
  pi.registerCommand("judgemodel", {
    description: "Pick the independent judge model profile (or /judgemodel <name>)",
    getArgumentCompletions: async (prefix) => {
      const data = await profileList(process.cwd());
      if (!data || !Array.isArray(data.profiles)) return null;
      const items = data.profiles.map((p) => ({ value: p.name, label: `${p.name} \u2014 ${p.model}` }));
      const hits = items.filter((i) => i.value.startsWith(String(prefix || "")));
      return hits.length ? hits : null;
    },
    handler: async (args, ctx) => {
      const cwd = process.cwd();
      const want = String(args || "").trim();
      const info = await judgeInfo(cwd);
      const data = await profileList(cwd);
      if (!info || !data || !Array.isArray(data.profiles))
        return ctx.ui.notify("could not read judge profiles (orchestra-worker judgemodel --json)", "error");

      if (want) {
        const names = [...data.profiles.map((p) => p.name), ...JUDGE_EXTRAS.map((e) => e.name)];
        if (!names.includes(want))
          return ctx.ui.notify(`no judge '${want}' — have: ${names.join(", ")}`, "error");
        return ctx.ui.notify(await judgeSwitch(cwd, want), "info");
      }

      const opts = [
        ...data.profiles.map((p) => ({ name: p.name, label: `${String(p.name).padEnd(12)} ${p.model}`, model: p.model })),
        ...JUDGE_EXTRAS,
      ];
      const line = (o) =>
        `${o.name === info.name ? "\u25cf" : " "} ${o.label}${o.model === info.worker_model ? "  (worker model)" : ""}`;
      if (!ctx.hasUI) {
        for (const o of opts) ctx.ui.notify(line(o), "info");
        return;
      }
      const labels = opts.map(line);
      const picked = await ctx.ui.select(`Judge model — current: ${info.name || "none"}`, labels);
      if (!picked) return;
      const chosen = opts[labels.indexOf(picked)];
      if (!chosen) return;
      if (chosen.name === info.name) return ctx.ui.notify(`${chosen.name} is already the judge`, "info");
      const out = await judgeSwitch(cwd, chosen.name);
      const note =
        chosen.model === info.worker_model
          ? "\nwarning: that is the worker model too; the judge is not independent"
          : "";
      ctx.ui.notify(out + note, "info");
    },
  });

  pi.registerCommand("workers clean", {
    description: "Remove stale orchestra run state files (runs whose process is gone)",
    handler: async (_args, ctx) => {
      execFile(BIN, ["status", "--prune"], { cwd: process.cwd(), timeout: 5000 }, async (err, _out, stderr) => {
        await refresh(ctx);
        if (err) return ctx.ui.notify("orchestra-worker status --prune failed", "error");
        ctx.ui.notify(String(stderr).trim() || "nothing to prune", "info");
      });
    },
  });
}
