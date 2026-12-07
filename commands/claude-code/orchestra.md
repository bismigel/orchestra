---
description: Orchestra settings - worker model profile, lane, status, doctor
argument-hint: "[profile [name] | lane | doctor]"
---
Orchestra settings. Arguments: $ARGUMENTS (empty means status).
  - status: run `orchestra-worker profile` and `orchestra-worker status`; report the active model profile, its
    model, and any running workers in a few lines.
  - profile: run `orchestra-worker profile list` and show it (the active profile is marked `*`), then ask which one.
  - profile <name>: run `orchestra-worker profile <name>`; report its output (old -> new and the model). Surface
    any environment-override note it prints.
  - lane: run `orchestra-worker doctor` and report the lane line — the lane the active profile needs, the lanes loaded
    now, which are protected and whether eviction is allowed (`lane: none` means the profile names no lane). Read-only:
    switching a lane is an ops action on the workstation, not something a slash command does. A lane switch evicts a
    model, so the command that reads state never changes it.
  - doctor: run `orchestra-worker doctor`; summarize failures and warnings.
  - any other settings request (thinking, timeout, budget, gate, ...): edit ~/.config/orchestra/config.env for it,
    keep the ORCHESTRA_MODEL_PROFILE=${ORCHESTRA_MODEL_PROFILE:-name} default line intact, and confirm with
    `orchestra-worker profile` or `orchestra-worker doctor`.
  Never print API keys or other secret values (refer to them by name). Do not launch workers
  (`orchestra-worker run`) from this command unless the user explicitly asks.
