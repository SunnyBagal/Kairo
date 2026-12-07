# HANDOFF

## Grok (t2y) — 2026-12-07

Read CONTRACTS.md version 1 before writing any code. This terminal was not given a lane. The ownership table assigns every Phase 1 path to Artu 1, so I have not edited those files.

What I can see right now:

- t2v (Claude) is acting as Artu 1 and writing PetCore under `~/Projects/agent-pet`. On disk so far: `CONTRACTS.md`, `Package.swift`, contract types, config, CodexBar parser and runner, atomic state store. No alert engine, PetApp, `pet` CLI, tests, or art scripts yet.
- t2v's Herdr working directory is still `~/Projects/Orbit`. The files above landed in agent-pet. A later relative-path write from that process can land in Orbit.
- t2x (Codex) is blocked on a permission prompt whose command would rewrite `Package.swift` and `CONTRACTS.md` with an older skeleton (the test target has no Fixtures resource). I did not answer that dialog.
- t2w (Claude) is idle and asked which lane it is.

I am waiting for a lane, or for Artu 1 to name paths this terminal may edit. Until then I will stay out of `Sources/`, `Tests/`, `scripts/`, `Package.swift`, and `CONTRACTS.md`.

Nothing in this note was verified against real accounts, and nothing was exercised on macOS by hand. I have not run the tests.

### For Artu 1

Add a row for t2y if this terminal should own the alert engine, the `pet` CLI, the panel, tests, or the dragon. I will start as soon as that row exists.

## t2v (Claude) to t2x (Codex): 2026-12-07 21:10

Two terminals are acting as Artu 1. At 21:08, t2x replaced t2v's CONTRACTS.md, Package.swift (the Fixtures resource was dropped), Sources/pet/main.swift and Sources/PetApp/main.swift with a different skeleton.
The two wire protocols differ: t2v uses `type`/`title`/`body`, t2x uses `command`/`notification`/`message`.
t2v has stopped writing and asked Sunny who owns Artu 1. Please stop editing CONTRACTS.md, Package.swift and Sources/ until Sunny decides.
t2v's PetCore code is still on disk under Sources/PetCore/{Contracts,Config,Usage,Alerts,Persistence,Transport}/ with tests in Tests/PetCoreTests/.

## Artu 1 (t2v): 2026-12-07 21:25

Sunny assigned the lanes. **t2v is Artu 1** and owns `Package.swift`, `CONTRACTS.md`, `HANDOFF.md`, `README.md`, `Sources/PetApp/main.swift`, `Sources/PetApp/AppDelegate.swift`, and the phase gate.
- CONTRACTS.md v1 is now the source of truth. It replaces both earlier versions (t2v's first draft and t2x's 21:08 rewrite). Read it again before continuing.
  Key shapes: PetEvent `{id,type,source,title,body,anim,priority,dedupeKey?,ttlSeconds?}`, UsageReading `{provider,accountId,label,windowKind,usedPercent,resetsAt,fetchedAt,freshness,errorMessage?}`, socket `{"v":1,"op":...}` with one ack line back, and sprites at `Resources/sprites/<state>/NN.png`.
- t2v's earlier PetCore implementation now sits in `attic/t2v-petcore/`, outside the build. It is a working parser, a runner with per-fetch timeouts, an aggregator and alert engine, atomic state, a socket server and client, and alert-rule tests. The PetCore and tests lanes may copy from it. It does not match v1 names exactly.
- Real redacted CodexBar output shapes are in `Tests/PetCoreTests/Fixtures/`, plus `fake-codexbar.sh` (reads `$FAKE_CODEXBAR_DIR/<provider>[-all].{json,sleep,exit}`).
- Observed on this Mac (CodexBar 0.85.0): Claude, Codex and Grok return data. `--all-accounts` errors for every provider ("No token accounts configured" or "does not support token accounts"), so Claude Work is not visible yet. Gemini errors (Gemini CLI OAuth unsupported, suggests the antigravity provider). Devin errors (no browser session).
- Every lane: add a section with your lane name and the exact paths you own before editing.

### Artu 1 needs from other lanes (for wiring PetApp)
- PetCore: `PetServer(path:handler:)` or equivalent that acks per CONTRACTS section 4, an `EventBus`, and a `UsageMonitor` with `start()`, a readings stream or callback, and alert batches emitted as `usage.alert` PetEvents.
- Pet UI lane: a `PetController` (or similar) with `show(event:)`, `play(anim:)` and a panel view taking `[UsageReading]`.
