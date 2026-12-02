---
description: Orchestra settings - worker model profile, status, doctor
argument-hint: "[profile [name] | doctor]"
---
Orchestra settings. Arguments: ${@:-status} (empty means status).
  - status: run `orchestra-worker profile` and `orchestra-worker status`; report the active model profile, its
    model, and any running workers in a few lines.
  - profile: run `orchestra-worker profile list` and show it (the active profile is marked `*`), then ask which one
    to switch to. In pi `/workermodel` opens that list as a picker instead.
  - profile <name>: run `orchestra-worker profile <name>`; report its output (old -> new and the model). Surface
    any environment-override note it prints.
  - doctor: run `orchestra-worker doctor`; summarize failures and warnings.
  - any other settings request (thinking, timeout, budget, gate, ...): edit ~/.config/orchestra/config.env for it,
    keep the ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-name} default line intact, and confirm with
    `orchestra-worker profile` or `orchestra-worker doctor`.
  Never print API keys or other secret values (refer to them by name). Do not launch workers
  (`orchestra-worker run`) from this command unless the user explicitly asks.
