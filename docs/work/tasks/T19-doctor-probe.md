---
id: T19
title: doctor --probe - one real turn per model, so a renamed alias cannot pass for a lane window
status: done
depends: T18
delegation: worker
wave: 1
---
## Goal
`orchestra-worker doctor --probe` makes one real 1-word turn per model in the profile — the primary and the fallback's
— and fails if the provider refuses it or answers with a different model. A model the provider renamed, removed or no
longer allows for the key now surfaces in one command instead of on a run's first turn, where it is indistinguishable
from a lane that is loaded with something else and where the fallback would quietly move every run to the other model.

## Decisions
- **Off by default.** It costs one small request per model and needs the network; `doctor` stays the offline check a
  preflight can call. `--probe` is the opt-in, `--nonsense` is a usage error (exit 2).
- **Which model answered, not the exit code.** pi answers with its *default* model when `--model` matches nothing (it
  only warns), and a failed turn still names the model it was addressed to, so neither exit status nor the event's model
  id proves the model works. The probe passes only on a `message_end` for an assistant turn of the requested model with
  no `errorMessage` and a `stop`/`toolUse` stop reason; otherwise it prints the provider's own text
  (`403 key_model_access ... the model name is invalid`), which is what tells the operator what to fix.
- **Both models.** If `ORCHESTRA_FALLBACK_PROFILE` is set, the fallback's model is resolved in a subshell that sees only
  the config files (the same trick `profile` uses) and probed too: a fallback nobody has ever called is exactly where a
  stale model hides.
- **A harness without a probe is a warning**, not a failure, so a non-pi adapter still gets a green doctor.
- Provider-qualified and bare ids both match, because a harness may report either.

## Owns
- `bin/orchestra-worker` (`probe_model`, the `--probe` flag, the two calls at the end of `cmd_doctor`; chained on T18)

## Touches
- `tests/doctor.sh`: three offline cases — `--probe` on a harness without a probe warns, a plain `doctor` never probes,
  and an unknown option exits 2.
- `README.md`: the `doctor` row names `--probe`.
- `docs/orchestrator-guide.md`: "Before a batch".
- `CHANGELOG.md`: one bullet.

## Acceptance
- proof: `bash tests/doctor.sh`
- proof: `bash tests/all.sh`
- proof: `bash tests/docs.sh`
- proof: `shellcheck -S warning bin/orchestra-worker tests/doctor.sh`
- Manual: `doctor --probe` on the live profile reports the primary and the fallback ("answered in 0-2s"); a model id the
  gateway does not know fails with the provider's 403.

## Out of scope
- Probing every model in `ORCHESTRA_ALLOWED_MODELS` (a profile's two is the surface a run touches).
- Retries, cost accounting or a probe for other harness adapters.
