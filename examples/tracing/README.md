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

## Toggle it: `/traces`, or `orchestra-worker trace`

The worker reads two config values: `ORCHESTRA_TRACE_BACKEND` and `ORCHESTRA_TRACE_ENDPOINT`. The pi picker `/traces`
(writes the config the same way `/workermodel` picks a model) and the CLI set both:

| backend | collector port | collector file |
|---|---|---|
| `off` | — | — |
| `estate` (alias `both`) | 4318 | `collector-estate.yaml` — host forwarder to the estate collector |
| `langsmith` | 4319 | `collector-langsmith.yaml` — direct, for the comparison |
| `langfuse` | 4320 | `collector.yaml` — direct, when there is no estate collector |
| — | 4330 | `collector-both.yaml` — local fan-out, only if there is no estate collector |

```
/traces                 # picker: off / langfuse / langsmith / both
/traces both            # or one word
orchestra-worker trace  # show the current backend, endpoint and extension path
```

A switch applies to runs started after it; a run in flight keeps what it started with. Run the collector for the
port you pick — the worker posts to it and the collector owns the credentials.

**The estate path is `estate`.** The host forwarder (`collector-estate.yaml`) posts to the estate OTel collector on
the LAN with the ingestion token; the estate collector fans out to VictoriaTraces and Langfuse (or whichever of the
two the owner keeps — the worker does not care). `run-estate-forwarder.sh` reads the token from BWS and starts it, so
a restart is one command (and a user service can exec it). Two details:

- the estate's inbound auth is **HTTP Basic** (`orchestra:<token>`), not Bearer — the collector validates with its
  `basicauth` extension; `OTEL_AUTH_HEADER` carries the whole header, so it is still one env var;
- the authed receiver is a **separate port** from the in-cluster 4318, so set `ESTATE_OTLP_BASE` from the endpoint
  homelab proves (loadBalancer IP, 401 unauthenticated, 200 authenticated) rather than guessing a port.

That token is **not** the Langfuse secret: it gates ingestion into the estate, and the collector holds the Langfuse
key and project id for its own hop. The worker never sees either, which is why there is a forwarder instead of
pointing the worker at the LAN collector.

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
   nix run nixpkgs#opentelemetry-collector-contrib -- --config examples/tracing/collector.yaml
   ```

   `LANGFUSE_HOST` has no trailing slash. The exporter appends `/v1/traces` to `/api/public/otel`.
   `LANGFUSE_AUTH_HEADER` carries the **whole** Authorization value. On the estate's Langfuse 3.174.0 the working
   scheme is **Basic** `base64(<public-key>:<secret-key>)`; **Bearer returns 401** (measured three ways; an earlier
   note saying Bearer was wrong for this build). The env indirection is only so a different build is one line, not a
   YAML edit. The estate keeps the keys in the BWS item `langfuse-otel` (`public-key`, `secret-key`, `project-id`);
   read them at start, do not copy them into a file. Through the estate collector none of this reaches the worker:
   the collector holds the header.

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

## Two Langfuse requirements the collector cannot invent

- **A root span per trace.** Langfuse will not render a trace correctly without one. The pi telemetry extension
  creates a root span per prompt/run, so do not filter it out in the collector.
- **`langfuse.session.id` on every span.** Filtering and grouping by session (our task id) needs the attribute on
  all spans, not just the root. The extension puts the Pi session id on every span; orchestra passes
  `--session-id "$task"`. If a trace ever appears ungrouped, add a collector `transform` that copies
  `session.id`/`gen_ai.conversation.id` to `langfuse.session.id` on every span rather than changing the worker.

If the estate's collector already fans out to VictoriaTraces and Langfuse, point `ORCHESTRA_TRACE_ENDPOINT` at that
collector instead of running one of these; the worker only needs one OTLP base URL. The estate collector chooses by
`service.name`: `orchestra-worker` goes to both stores, everything else stays in VictoriaTraces.

## What Langfuse shows, and the one gap

Confirmed on the estate's Langfuse 3.174.0 for a traced run: 12 GENERATION, 13 SPAN and 17 TOOL observations from one
`orchestra-worker` trace; the generations carry input/output/cache/reasoning token details. The estate collector
maps only what it recognises, so a run that sent 100 spans can land as ~40 observations; VictoriaTraces keeps every
span, so nothing is lost.

Two gaps measured in the 2026-12-14 trace review (21 traces, 2,675 observations):

- **Cost.** Langfuse prices a generation from its model table, and a local model such as `local-auto` is not in it, so
  every generation shows `totalCost: 0`. Fixed on the Langfuse/collector side (register a price, or send
  `langfuse.observation.cost_details`), not by changing the worker. Do not mistake a zero cost for a free model in the
  dashboard; use `usageDetails` instead — it carries `input`, `output`, `cache_read_input_tokens`,
  `cache_creation_input_tokens` and `total` per generation even when the model is unpriced.
- **Compaction model is `unknown`.** `pi-telemetry` 0.1.47 publishes compaction as an auxiliary generation with
  `model: {provider: unknown, model: unknown}`; the real session model is in `modelParameters.sessionModel` (e.g.
  `local-auto`) and the observation name is `Compaction [#N]`. The token counts are complete, so a dashboard can still
  chart compactions; to show the model, map `sessionModel` to the model name with a collector transform (or fix it in
  `pi-telemetry`). The four compactions in that review (T103, T104, T105×2) all show this.

Keep **`service.name=orchestra-worker`** stable: the estate collector's fan-out keys on it. Renaming it silently
stops the Langfuse half while VictoriaTraces keeps working.

## Notes

- **Metadata only by default** (`includePayloads: false`): model, tokens, cost, timing, tool names — not prompts or
  code. Turn payloads on deliberately and use `redactFields`.
- The sandbox must reach `127.0.0.1:4318`. The default host network works; with `ORCHESTRA_EGRESS_ALLOW` the proxy
  blocks loopback, so tracing needs the host network or a loopback exception.
- `--no-extensions` does not block an explicit `-e`; that is exactly why `ORCHESTRA_TRACE_EXT` exists.
- The extension is loaded only for the worker. Interactive `pi` sessions need their own install (a user-level
  package); this file is about orchestra.
