---
id: T23
title: The end card says which model produced the answer, and whether it was a fallback
status: ready
depends: none
delegation: worker
wave: 1
---
## Goal
Both cards — the run card and the scout card — name the model that actually answered, and name the fallback explicitly when
the report came from a retry. `── T5 · run 1 exit 0 · 6 responses · $0.0000 (task total: $0.0000)` becomes
`── T5 · run 1 exit 0 · malunggay-ai/bakuran-qwen4-xtx · 6 responses · $0.0000 (task total: $0.0000)`, and the scout card
(`scout T92 · 4 responses · $0.0000`) gains the same model field plus the `fallback from <profile> (exit N)` line the run
card already prints.

## Evidence (measured, 2026-12-06)
A two-concurrent-worker stress test: four of eight runs silently fell back to another model. The run card printed
`fallback from qwen4xtx` because the falling-back attempt carries `ORCHESTRA_FALLBACK_FROM`; the **scout** card printed no
model and no fallback, so `scout T92 · 4 responses · $0.0000` was indistinguishable from a clean run on the requested
model. Cost did not help: the fallback model is on a subscription plan, so both attempts cost $0.0000.

## Decisions
- **The model, not the profile.** The profile is what the operator asked for; the model is what answered. Print the model
  from the run's usage/result record, so a profile change shows up in the card without a profile listing.
- **Both cards, one source.** `print_summary` and the scout summary are already separate heredocs; factor the two lines
  (model, and the fallback when `ORCHESTRA_FALLBACK_FROM` is set) so they cannot drift.
- **No new line per run.** Keep the card the same height: the model goes on the header line, the fallback keeps its own
  line (already there for runs) and is added to the scout card.
- **Existing assertions keep passing.** `tests/run.sh:154`, `tests/herdr.sh:100` and `tests/pi-extension.sh:23` assert the
  header prefix `── T5 · run 1 exit 0`; the model field is appended after the exit and before `responses`, so a
  `sed -n '/^── /,$p'` consumer still sees the same shape.

## Owns
- `bin/orchestra-worker`: `print_summary` header line.
- `lib/scout_view.py`: the scout card line (`scout <task> · <n> responses · $<cost>`), which is where the scout card is
  actually rendered — not the heredoc in `bin/orchestra-worker`, as an earlier reading of this spec assumed.

## Touches
- `tests/run.sh`, `tests/herdr.sh`, `tests/scout.sh` (or wherever the scout card is asserted): assert the model appears
  and that a fallback run names both models.
- `docs/orchestrator-guide.md`: the card's fields, in the table that already documents it.
- `CHANGELOG.md`.

## Acceptance
- proof: `bash tests/run.sh`
- proof: `bash tests/herdr.sh`
- proof: `bash tests/pi-extension.sh`
- proof: `bash tests/scout.sh`
- proof: `bash tests/all.sh`
- Manual: one run card and one scout card pasted into the report, each showing the model; and a scout card produced with
  `ORCHESTRA_FALLBACK_FROM` set showing the `fallback from <profile>` line.

## Out of scope
- Where a throttle is retried (T22), and any change to the usage/cost accounting.
- The gateway side: the model id in the card comes from the run's own record.