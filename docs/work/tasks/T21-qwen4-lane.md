---
id: T21
title: Map the qwen4 lane, so a run on it neither evicts gemma nor believes another lane is loaded
status: done
depends: T18
delegation: worker
wave: 1
---
## Goal
`llm-qwen4` (Qwen4-35B-A3B, 3B active, 32768 ctx, q8_0 KV) is a lane like the others: `ORCHESTRA_LANE=qwen4` and
`--lane qwen4` resolve it, `doctor` reports it, and a run on it is refused rather than silently served by gemma or the
27B. The lane map ships in the example config, and the mapping is pinned by tests rather than by reading.

## Decisions
- `lane_loaded` maps `llm-qwen4` to `qwen4`. One config today, so the live-config column is not needed yet; the comment
  says what would make it needed (a second config on that Deployment, the way 131072 vs 65536 separates qwen27b from
  q27b-fast).
- `ORCHESTRA_LANE_MODELS` in the example config gains `qwen4=malunggay-ai/bakuran-qwen4-35b-a3b`, with the rest of the
  lanes on the same line, so `--lane qwen4` sets the model instead of leaving the profile's.
- **No default changes.** qwen4 is opt-in: 32 768 is the smallest context on the box and there is no measured
  second-slot or long-context behaviour, so a spec that reads a lot will not fit, and a worker profile implies both.
- The profile that exists (user config) names its lane and mirrors the other lane profiles: model, key command, the
  worker agent dir bind, 25 m timeout, fallback `qwen`.

## Owns
- `bin/orchestra-worker` (`lane_loaded`: the `llm-qwen4` arm; chained on T18)

## Touches
- `config/config.example.env`: `qwen4` in the `ORCHESTRA_LANE_MODELS` example, plus the shape of a lane profile.
- `tests/lane.sh`: `llm-qwen4 1 32768/q8_0` satisfies `--lane qwen4`; a gemma line does not, and refuses the eviction
  instead of reporting qwen4 loaded.

## Acceptance
- proof: `bash tests/lane.sh`
- proof: `bash tests/all.sh`
- proof: `bash tests/docs.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/lane.sh`
- Manual (read-only, no switch): `lane status` shows `llm-qwen4 1 32768/q8_0`; a 1-token call to the alias answers 200;
  `ORCHESTRA_MODEL_PROFILE=qwen4 orchestra-worker doctor` reports the lane loaded, and `--dry-run` says it would not
  switch.

## Out of scope
- Making qwen4 a default, benchmarking it against the other lanes, or adding a second config to that Deployment.
- The LiteLLM alias, ACL, manifest and lane script (the other agent's, verified working).
