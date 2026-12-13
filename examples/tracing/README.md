# Tracing orchestra workers to Langfuse

Every worker run can export its agent trace: turns, tool calls, the model request/response with tokens and cost, and
compactions. The worker's `pi` posts OTLP to a **local collector**, and the collector holds the Langfuse credentials —
they never enter the worker sandbox.

```
worker pi  --OTLP/JSON-->  127.0.0.1:4318  --+-->  Langfuse
(no keys)                   otelcol (host)     (secret + project id)
```

## Why the collector

- the worker sandbox has no Langfuse secret;
- the collector can redact, sample and buffer;
- one worker config, any backend (Langfuse, LangSmith, Phoenix) later.

## Setup

1. Install the telemetry extension **into the worker's agent dir**, so it is inside the sandbox:

   ```sh
   cp examples/tracing/worker-settings.json "$HOME/.pi/worker-agent/settings.json"
   PI_CODING_AGENT_DIR=$HOME/.pi/worker-agent pi install --no-approve npm:@amaster.ai/pi-telemetry
   ```

   Copy the settings first, then install: `pi install` merges its package entry into the same file. Merge the
   `pi-telemetry` block if the file already exists. The path inside the sandbox is
   `/home/worker/.pi/agent/npm/node_modules/@amaster.ai/pi-telemetry/dist/index.js` (the worker agent dir is bound
   there).

2. Start the collector on the host:

   ```sh
   LANGFUSE_HOST=http://langfuse.lan \
   LANGFUSE_PROJECT_ID=<project id> \
   LANGFUSE_AUTH_HEADER="Basic $(printf '%s' "$PK:$SK" | base64 -w0)" \
   nix run nixpkgs#otelcol-contrib -- --config examples/tracing/collector.yaml
   ```

   `LANGFUSE_HOST` has no trailing slash. The exporter appends `/v1/traces` to `/api/public/otel`.
   `LANGFUSE_AUTH_HEADER` is the **whole** Authorization value because builds differ: current docs say
   `Bearer <secret>`, older builds use `Basic base64(<public>:<secret>)`. Both are a one-line env change, never a
   guess in the YAML. The estate keeps the keys in the BWS item `langfuse-otel` (`public-key`, `secret-key`,
   `project-id`); read them at start, do not copy them into a file.

3. Point the worker at the extension in `~/.config/orchestra/config.env`:

   ```sh
   ORCHESTRA_TRACE_EXT=/home/worker/.pi/agent/npm/node_modules/@amaster.ai/pi-telemetry/dist/index.js
   ```

4. Run a task. In Langfuse, filter traces by `serviceName = orchestra-worker`; the trace/session id is the task id
   (orchestra passes `--session-id "$task"`).

## What you get, and what to read it for

| signal | use |
|---|---|
| generation spans: model, tokens, cost, TTFT | compare frontier / cheap / local per task; find the slow model requests |
| tool spans: name, input, duration, result | tool hotspots; a run that is 80% `bash` is a spec problem |
| compactions | the run climbing towards overflow is the one that stops writing the report |
| session id = task | join a trace with `orchestra-worker history` / the exit code |

## Notes

- **Metadata only by default** (`includePayloads: false`): model, tokens, cost, timing, tool names — not prompts or
  code. Turn payloads on deliberately and use `redactFields`.
- The sandbox must reach `127.0.0.1:4318`. The default host network works; with `ORCHESTRA_EGRESS_ALLOW` the proxy
  blocks loopback, so tracing needs the host network or a loopback exception.
- `--no-extensions` does not block an explicit `-e`; that is exactly why `ORCHESTRA_TRACE_EXT` exists.
- The extension is loaded only for the worker. Interactive `pi` sessions need their own install (a user-level
  package); this file is about orchestra.
