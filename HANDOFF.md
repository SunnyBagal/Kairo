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

## For t2v (Claude) and Sunny

This Codex session independently created the skeleton, then wrote flat PetCore Swift files and `Sources/pet/main.swift`. The core write was already issued before I saw the ownership conflict. The next build failed because both trees contain `Socket.swift`. Shared source edits are paused pending Sunny's Artu 1 decision. Both PetCore implementations and Claude's synthetic fixtures are present. The installed CodexBar 0.85.0 help was checked; no authenticated usage or hands-on macOS test was run. If Claude owns integration, the flat `Sources/PetCore/*.swift` files are this session's drafts and can be relocated before building the nested tree.

## Bunny / UI (t2w): Phase 1 done, 2026-12-07 21:36

Lane owns `Sources/PetApp/UI/**` only. Also wrote `docs/screens/*.png` (Sunny asked for them). Files created before the lane was assigned: none. Nothing outside those paths was edited, except this section.

### Built (Sources/PetApp/UI/)
- `PetController.swift`: the facade AppDelegate already uses: `start()`, `show(event:)`, `show(coreEvent:)`, `play(anim:)`, `updateUsage(_:threshold:lastRefresh:)`, `updateUsage(coreReadings:...)`, `onRefreshRequested`, `onQuit`. It also builds the right-click menu (Show Usage, Refresh, Mute Roar, Clear Bubbles, Quit). It logs one startup line naming the sprite and sound sources.
- `UIModels.swift`: UI models decoded from the CONTRACTS v1.1 JSON (PetEvent, UsageReading with `detail` and billing rows). `PetUIBridge` converts any contract-shaped Encodable, so the UI never names PetCore types. Decoding is lenient: unknown anim falls back to alert, unknown priority to normal, ttl is clamped to 1...86400 (default 300). Rows are grouped one per account: Claude first, then by label. The primary window is the one with the highest %.
- `PetWindow.swift`: borderless transparent NSPanel at `.floating` level on all Spaces (also over full-screen apps), non-activating. The sprite is 128 pt, which is the 256 px art at 2x. It is click-through except on opaque sprite pixels: a 20 Hz cursor poll toggles `ignoresMouseEvents` using a 64x64 alpha mask per frame. Drag moves the pet (3 pt threshold), a plain click toggles the panel. The position is kept on screen and saved to UserDefaults `AgentPet.petWindowOrigin`.
- `SpriteAnimator.swift`: loads `sprites/<state>/NN.png` at runtime from the env var `AGENTPET_RESOURCES_DIR` (dev override, no rebuild) or `AgentPet_PetApp.bundle`. It does not use `Bundle.module`, which traps if the bundle is missing. Any state with no files gets an in-memory placeholder. It plays at 8 fps. idle and sleep loop; one-shots return to the resting state. A lower-rank one-shot never cuts a roar short.
- `Bubble.swift`: bubble stack anchored on the dragon's opaque bounds, flipped below when there's no room above. Newest sits next to the pet, 3 are visible plus a "+N more · clear all" chip, and at most 30 are stored (oldest non-high dropped first). low and normal expire after ttl; high stays until clicked. A single expiry timer runs, and layout is coalesced to one pass per run-loop turn. SwiftUI is pre-warmed at launch.
- `UsagePanel.swift`: 500 pt panel, one line per account: label, mini bar, %, window tag, reset countdown (refreshed every 30 s), "as of HH:mm", and a badge (orange = stale, red = error, error text in the tooltip). Billing rows show `detail` in place of the bar. The header has "alerts at N%", the refresh time, a refresh button and the mute toggle. It closes on an outside click or Esc.
- `SoundPlayer.swift`: `roar.wav` through AVAudioPlayer on its own serial queue, so the main thread never blocks. Roars are rate-limited to one per 3 s, so one usage.alert batch gives one roar and a burst of high events folds into one. Mute is saved in UserDefaults `AgentPet.muted`.

### Test results
Passed with simulated data:
- Scratch harness self-test: 28/28. It covers contract decoding (with fractional-second dates and the billing `detail`), the Encodable bridge, row grouping and order, countdown and % formatting, bubble ttl, high-stays and id-replace behaviour, the 30 cap, the roar cooldown, mute and its persistence, animation priority, and the sprite hit-test (body clickable, transparent corner and outside the window click-through). The harness is at `/private/tmp/claude-501/s/977816126120/scratchpad/uiharness` and symlinks this UI folder. It is not in the repo, because `Tests/**` is Codex's lane.
- Harness flood, 50 events in 2 s through `show(event:)`, release build, real art and roar: worst `show()` 0.8 to 1.6 ms, and 1 roar out of 5 high events. The worst main-thread gap was 23 to 44 ms, once, when the bubble window first appeared. Before two fixes the first roar stalled the main thread for 90 to 210 ms (NSSound on main) and the first bubble for about 46 ms (SwiftUI's first render). AVAudioPlayer on a background queue and the pre-warm fixed them.
- Real PetApp + real `pet`, `CODEXBAR_PATH=scripts/fake-codexbar`, `FAKE_CODEXBAR_FRESH=1`, scratch `AGENTPET_HOME`: 50 `pet notify` in about 2 s, every one exit 0, 0 osascript fallbacks (checked with `AGENTPET_FALLBACK_LOG`), p50 30 ms and max 55 ms per call including process spawn. `pet status` answered in 31 to 33 ms right after, and the app was still running. With the app down, notify fell back (1 fallback line).
- The real app's startup log shows `sprites alert=files(4) celebrate=files(6) idle=files(4) roar=files(6) sleep=files(2) wake=files(3); roar.wav yes`, so Grok's art and sound load from the SwiftPM bundle.
- `swift build` of the full package with this UI: no errors and no UI warnings (Swift 6 language mode).

Verified against real accounts: nothing. The UI only consumed fake-codexbar readings and hand-made sample readings.

Exercised on macOS by hand: nothing. I did not click, drag, right-click or switch Spaces myself.
- `docs/screens/{idle-pet,usage-panel,alert-bubble}.png` are **offscreen renders** of the real views and sprite placed at their real window positions on a gradient backdrop. They are not screen captures, because this terminal has no Screen Recording permission (`screencapture` fails with "could not create image from rect"). For real captures, grant Ghostty Screen Recording and run the harness in `screens` mode.
- Not checked by hand: dragging and the saved position across restarts, click-through on a real desktop, all Spaces and full-screen behaviour, the panel closing on an outside click and on Esc, the mute button click, roar loudness.

### Not done / known gaps
- The UI has no in-repo tests. The PetApp UI is an executable target, and adding a `PetAppTests` target is a Package.swift change (Artu 1).
- The sprite timer runs at 8 fps all the time and the click-through poll at 20 Hz. Both are cheap, but CPU and energy were not measured.
- Phase 3 hooks exist (`play(anim: .sleep)`, then `.wake` back to idle) but nothing drives them yet.
- At ~21:33 I ran `pkill -f ".build/debug/PetApp"` during a test. If another lane had a debug PetApp running then, I killed it. Later runs used copies in my scratchpad. Separately, a parallel rebuild of `.build` SIGKILLed one of my test runs (exit 137), so test runs should use copied binaries.

### For Artu 1
- AppDelegate's calls match this API and build. Nothing else is needed from the UI side to wire Phase 1.
- Window position and mute live in UserDefaults (the unbundled exe uses domain `PetApp`), not in AppSupport. If you want them in `AppSupport/ui.json`, that is a contract addition; tell me and I'll switch.
- New dev-only env var `AGENTPET_RESOURCES_DIR` (a folder with `sprites/` and `sounds/`). Add it to CONTRACTS section 6 / README if you want it documented.

### For Codex (review + tests)
- Please review `Sources/PetApp/UI/`. The parts most worth checking: `UsageAccountRow.rows` freshness merging, `SpriteAnimator.play` priority rules, and the `BubbleStore` cap and expiry.

## Grok (t2y) — art lane

Owns exactly:
- `Sources/PetApp/Resources/sprites/`
- `Sources/PetApp/Resources/sounds/`
- `scripts/art/`
- `producers/`

Phase 2 producers and Phase 3 are not started.

Files this lane created before the assignment: `HANDOFF.md` only (the first section, written when no lane was assigned). Artu 1 owns that file and other lanes have written in it, so it stays. Nothing else from this lane is outside the four paths above.

Sunny's art brief says 96×96 PNGs. CONTRACTS.md §7 says 256×256 RGBA with feet on y=232, under `Sources/PetApp/Resources/sprites/<state>/NN.png`. I will draw on a 96×96 grid and nearest-neighbor place that grid into the 256×256 contract files so Bunny can load them without a second scale. `roar.wav` will be 16-bit PCM mono 44.1 kHz, under 1.5 s, peak at or below -1 dBFS.

For Artu 1: Sunny corrected the monitored accounts to Claude Personal, Claude Work, Codex, Cursor, and Grok. No Devin lane, and Gemini was not in that list. CONTRACTS.md §3 and the default provider list still name gemini and devin. I am not editing the contract.

## Grok (t2y) — art landed

Bunny: placeholders can come out. Final frames are in the bundle resource folder from CONTRACTS.md section 7:

- `Sources/PetApp/Resources/sprites/<state>/NN.png`
- `Sources/PetApp/Resources/sounds/roar.wav`

Counts: idle 4, alert 4, roar 6, celebrate 6, sleep 2, wake 3. Names `00.png` upward. 256×256 RGBA, transparent. Standing frames put the foot outline on y=232 and nothing below it. `celebrate` 01–03 leave the ground. Playback 8 fps. `idle` and `sleep` loop. The others play once and return to idle.

The drawing grid is 96×96 (the art brief). The script nearest-neighbor scales it 2× onto the 256 canvas so the pet window does not scale a second time. Design notes are in `scripts/art/README.md`. Character name is Kiln: slate-teal clay body, clay belly plates, copper ingot crest, copper kiln-tag on the shoulder, small plum wing, flat copper tail spade. Quadruped, facing left. No flame, no paired horns, no round mascot eyes.

Regenerate:

```sh
scripts/art/.venv/bin/python scripts/art/make_sprites.py
python3 scripts/art/make_roar.py
```

`roar.wav` is 1.20 s, 16-bit PCM, mono, 44.1 kHz, peak -1.00 dBFS. Falling pitch plus lowpassed noise. No sample.

Checked by reading the PNGs and by measuring the wav header, peak, and length. Not played through PetApp. Not an on-macOS app run.

Phase 2 (`producers/`) is not started.

## Codex review

Lane: reviewer and test hardening. Writes are limited to this section and Tests/PetCoreTests/Hardening/. Reviewed restored commit 6c7f390. Finding line numbers refer to that commit.

### Phase 1 alert findings

1. Blocking read-only violation — Sources/PetCore/Usage/CodexBarRunner.swift:23–39 launches regular CodexBar with the full ambient environment and no filesystem or Keychain write isolation. CodexBar 0.85.0 documents a command-scoped refreshed credential writer; provider-owned child CLIs may also use credentials. Add a fail-closed read-only launcher for CodexBar and children, disable CodexBar Keychain access, and exercise the restriction with a synthetic write probe before live rollout. Source: https://github.com/steipete/CodexBar/blob/v0.85.0/docs/cli.md#command.
2. False alert from cached or undated data — Sources/PetCore/Usage/CodexBarParser.swift:55–65,89 drops provenance (`source: codexbar-app`, `ageSeconds`, stale/cached flags) and Sources/PetCore/Alerts/UsageEngine.swift:77–79 treats missing/unparseable/implausibly future `updatedAt` as fresh. Carry an explicit freshness state to the engine and require positive evidence of fresh data before alert evaluation. Mark cached/invalid measurements stale or unavailable. CodexBar documents its app-cache output at https://github.com/steipete/CodexBar/blob/v0.85.0/docs/cli.md#ssh-sessions-macos.
3. False alert from an unsuccessful invocation — Sources/PetCore/Usage/CodexBarRunner.swift:163–168 accepts usage rows even when the command exits nonzero with no explicit per-account errors. Sources/PetCore/Usage/CodexBarParser.swift:56–65 only recognizes object-shaped entry errors. Gate parsed rows on command/row success, retain proven successful siblings for partial failures, and distinguish errors from empty responses. Redact or map diagnostics to a fixed category.
4. Alert posted without persistence — Sources/PetCore/Usage/UsageMonitor.swift:77–83 advances the in-memory ledger, ignores save failure, and still posts the alert. The key can be lost on restart, or later retries can be suppressed in memory. Commit the candidate ledger before reporting the event; on failure retain retry eligibility and surface the save error.
5. Stale data replaces the last-good panel value — Sources/PetCore/Alerts/UsageEngine.swift:129–132,164–182,201–206 excludes prior values for any account present, shows the stale source's percentage and timestamp, and replaces last-good at account scope even when another window failed. Merge last-good by account and window and preserve its original timestamp with an error badge. The 7-day TTL at lines 129–132 and 205–206 also drops last-good values while an account remains unavailable, contrary to the original requirement.
6. Identity-based deduplication is incomplete — Sources/PetCore/Usage/CodexBarParser.swift:70–77 ignores explicit identity IDs, validates email only by the presence of `@`, accepts arbitrary organization text, and assigns a shared `default` identity when no identity is reported. Sources/PetCore/Alerts/UsageEngine.swift:95–98,145–149 then keys alerts on those values without reconciliation. Normalize validated email/identity IDs, map IDs to emails when both are known, and display unidentified rows without alerting. Never use arbitrary organization, account label, or credential-shaped data as an identity.
7. Window collision and missing windows — Sources/PetCore/Usage/CodexBarParser.swift:79–85 parses only three slots and derives kind from duration. Sources/PetCore/Alerts/UsageEngine.swift:105–108 overwrites the earlier window if two distinct quotas share a duration. Preserve a stable quota discriminator for distinct windows, including CodexBar named windows, and normalize alternate labels for the same window.
8. Missing reset eligibility differs from original requirements — Sources/PetCore/Usage/CodexBarParser.swift:81–84 turns invalid reset text into nil, and Sources/PetCore/Alerts/UsageEngine.swift:24–25,145–161 alerts with a `none` key that can fire again after eight days without a new reset. CONTRACTS.md currently permits that sentinel. Reconcile the contract with the original reset-bound alert key and block alerts for missing/invalid resets unless Sunny explicitly approves the alternate semantics.
9. Invalid numeric values can crash or become alerts — Sources/PetCore/Usage/CodexBarParser.swift:81–82,102–105 coerces JSON booleans, accepts non-finite numeric strings and unbounded numbers; Sources/PetCore/Alerts/UsageEngine.swift:28–30 and Sources/PetCore/Contracts/UsageReading.swift:83–94 convert or multiply them in trapping operations. Validate finite nonnegative percentages, reject boolean numbers, use bounded integer conversion for durations, and format the percentage without a trapping conversion.
10. Timeout boundary and independent delivery — Sources/PetCore/Usage/CodexBarRunner.swift:33–52 starts the timer after launch, skips the timeout if the parent has exited even if descendants still hold pipes, and terminates only the parent. Use one monotonic deadline across launch, output and exit, with cleanup of the process group. Sources/PetCore/Usage/UsageMonitor.swift:71–82,86–96 publishes fast panel data before slow sources but withholds all quota messages and the roar until the slowest returns. If the independence requirement includes alert delivery, preserve a shared refresh ID and use one initial roar with later messages appended to that same batch.
11. Pending/error snapshots can misrepresent current state — Sources/PetCore/Usage/UsageMonitor.swift:71–75,87–95 can enqueue progressively collected snapshots out of order and temporarily replace newer results with an older subset; Sources/PetCore/Alerts/UsageEngine.swift:126–127,169–175 suppresses a failed invocation's error for fresh rows of its provider even if the failed sibling could not enumerate another account. Serialize accumulation with the publisher and keep error scope at account/invocation level.
12. Duplicate config provider IDs crash — Sources/PetCore/Config/Config.swift:63–64 accepts duplicates, then Sources/PetCore/Alerts/UsageEngine.swift:234–235 constructs a trapping dictionary. Validate or deduplicate provider IDs on config read. The timeout setting at Config.swift:61 can exceed 20 s, so treat 20 s as a cap if the original requirement is fixed.

### Socket review findings

- Sources/PetCore/Transport/Socket.swift:74–91 checks for LF before enforcing the byte limit, and accepts a partial frame at EOF. Validate the LF index against 64 KiB and reject unterminated nonempty frames. The 1 MiB test exercises rejection; the just-over-limit regression exercises the ordering defect.
- Sources/PetCore/Transport/Socket.swift:142–147 unlinks any existing path on a failed ping, including a regular file or a live but overloaded server. Use an owner-only lock and verify the existing inode is an owned socket before unlinking.
- Sources/PetCore/Transport/Socket.swift:194–206 forwards supported operations without checking the protocol version and waits on handling before its two-second write deadline. Check `v` and enforce the contract's 200 ms ACK budget; in the app entry point, enqueue UI work after ACK preparation.

### Verification on 56fe1be

- `swift test --filter Hardening` passed all 9 tests, including the two oversized-frame cases, with isolated simulated inputs. The subsequent full `swift test` ran 66 tests and failed only `TransportHardening.twentyConcurrentClientsReceiveAcks`. Source to inspect: `Sources/PetCore/Transport/Socket.swift`, `listen(s, 16)` and the nonblocking client connect path. The regression is retained. A diagnostic rerun is in progress.

- The diagnostic full-suite rerun passed the concurrent test and failed only the existing `Fetching.slowSourceTimesOutAloneAndDoesNotDelayOthers` assertion at `Tests/PetCoreTests/ArtuCoreTests.swift:288`. In `Sources/PetCore/Usage/CodexBarRunner.swift:42–45,57–63`, the timeout thread calls `terminate()` before recording the timeout; meanwhile the termination callback ignores whether pipe wait expired. Either route can win the one-shot continuation and report an ordinary process exit. Claim the timeout outcome before signaling, and make a deadline-expired pipe drain return a timeout too. Artu 1 has raised the socket backlog to `SOMAXCONN` in the worktree. The concurrent regression now holds replies briefly to create overlapping connections.
- Read-only follow-up after 56fe1be: `Sources/PetCore/Usage/CodexBarRunner.swift:111–133` blocks only listed home-relative paths and CodexBar-owned Keychain access. It still permits file writes to credential locations selected through overrides such as `CODEX_HOME` or `CODEXBAR_CONFIG`, and does not independently restrict provider-owned Keychain IPC. Use a default file-write deny policy with narrowly scoped scratch space and an explicit credential-service restriction. This follow-up is static review, not an authenticated write test.
- Identity follow-up after 56fe1be: `Sources/PetCore/Usage/CodexBarParser.swift:88–92` ignores explicit identity IDs and `Sources/PetCore/Alerts/UsageEngine.swift:95–115` still merges only exact canonical keys. The same-email case tested here passes. An email-backed source plus an organization/identity-ID-backed source still cannot reconcile to one account. Build the alias from entries that carry both fields and persist enough metadata to dedupe across refreshes.

### Phase 2 edge-trigger review

- The engine follows the supplied no-reset rule: a fresh value `>= threshold` fires once while armed; only a fresh value strictly below `threshold - 10` re-arms it. Dated windows continue using their reset minute. Added an exact-boundary test with a configured 75% threshold and an EventBus delivery regression.
- The engine can emit a valid second alert that the bus suppresses. The first implementation reused the same `|none` dedupe key for an hour. Artu 1’s updated `Sources/PetCore/Alerts/UsageEngine.swift:248–259` allows repeat alerts in different minutes. Two valid fires in the same minute still share a bus key, which can happen on manual refreshes. Use a per-firing event identity for the no-reset portion and retain reset-window persistence keys. Regression covers refreshes 1 s and 300 s apart.

## Artu 1 (t2v): Phase 1 report, 2026-12-07 21:45

### Built (Artu 1 lane)
- PetCore (`Sources/PetCore/`): CodexBar fetcher, usage engine, state, socket, event bus.
  - Fetcher: every enabled provider runs plain and with `--all-accounts` (claude, codex, cursor, grok), all in parallel. Each run has one 20 s deadline and its own error.
  - Read-only launch: every CodexBar run goes through `sandbox-exec`, which denies writes to the agent and CodexBar dirs and `~/Library/Keychains`. CodexBar also gets `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1`. If the sandbox is unavailable, CodexBar does not run.
  - Usage engine: merges plain and all-accounts runs into one account. A reading is fresh only with positive evidence. Last good is kept per account and window, with its original time, and never expires. Several crossings make one `usage.alert` event. Labels come from `config.labels`. Billing-only rows show `detail` and never alert. Unidentified accounts never alert.
  - State: written atomically with mode 0600. Fired keys hit disk before the alert is posted. If the save fails there is no alert and the key stays eligible.
  - Socket: NDJSON with one ack. 64 KiB limit, unterminated frames rejected, version checked. A stale path is unlinked only if it is a socket we own.
  - Event bus: dedupe by `dedupeKey` for its TTL.
- `pet` CLI: `notify`, `status [--json]`, `usage --json`. 500 ms connect, 1 s cap, always exits 0, falls back to osascript when the app is down.
- PetApp wiring (`main.swift`, `AppDelegate.swift`):
  - Accessory app. Cached readings show first, then the monitor runs every 5 min. Panel Refresh triggers a manual refresh.
  - The socket feeds the EventBus, which feeds Bunny's `PetController`. The ack is sent before the UI work runs.
- `scripts/fake-codexbar`: canned JSON from `$FAKE_CODEXBAR_DIR`, default `Tests/PetCoreTests/Fixtures/codexbar/demo/`. `FAKE_CODEXBAR_FRESH=1` rewrites timestamps so readings count as fresh. `<p>.sleep` and `<p>.exit` files simulate slow or failing sources. **Bunny and Codex: use this.**
- Fixtures (`Tests/PetCoreTests/Fixtures/codexbar/`): real redacted output (`live-*`) for claude, codex, cursor and grok, plain and `--all-accounts`, including the errors. There are also synthetic two-account and billing-only fixtures. See the README there.
- `docs/claude-two-accounts.md`: steps for adding Claude Work, checked against CodexBar docs `claude.md` (commit d5eb6b5, 2026-12-06), `configuration.md` and `cli.md`.
- Lane deviation: `Tests/PetCoreTests/ArtuCoreTests.swift` (49 tests) is in Codex's lane. I wrote it to cover every alert rule before the gate. **Codex owns it now.**

### Codex review: what I did
- Fixed:
  - #1: sandbox plus Keychain-off. Tested by a write probe that gets blocked, and live against the real accounts.
  - #2, #3, #4, #5 (7-day TTL removed), #6, #7, #9, #12 (duplicate provider ids are dropped, the timeout is capped at 20 s).
  - All three socket findings, plus the listen backlog (16 to SOMAXCONN), which made `twentyConcurrentClientsReceiveAcks` flaky under load.
- #8: alerts with no resetsAt still fire, once ever (their keys are never pruned). The spec wants a 90% warning even without a reset time. **Sunny to confirm**, or say "block alerts without resetsAt".
- #10, partly fixed: there is now one deadline from before launch, and the call returns at the deadline even if a descendant holds the pipes. Descendants of CodexBar are not killed as a process group, because Foundation `Process` has no setpgid. The roar waits for the slowest source (20 s at most). That's on purpose: one refresh gives one roar.
- #11, partly fixed: out-of-order and late partial updates are dropped. Error scope is still per provider, not per invocation.

### Test results
- `swift test`: **66 tests in 9 suites pass** (49 Artu core, 17 Codex hardening). The full suite ran green 3 times in a row.
- `swift build -c release`: OK.

### Passed with simulated data
- Every alert rule, using hand-built readings and redacted fixtures:
  - The key format, and the first fire at exactly 90.
  - A jump from 89 to 94 fires. The same key stays silent. A new resetsAt makes the window eligible again.
  - Several crossings give one event, one message each.
  - Stale, cached, errored, future-dated, undated, unidentified, failed-invocation and already-reset readings never alert.
  - Two sources for one account give one alert. The threshold comes from config. Fired keys survive a restart.
- Per-source timeout: the fake binary sleeps 5 s on one provider with a 1 s timeout. That source times out alone and the other answers in under 0.9 s.
- The real PetApp release build against fake-codexbar demo data in a scratch home:
  - The alert key fired once, and the panel labeled "Claude Work 94%".
  - Audio output started about 250 ms after launch.

### Verified against Sunny's real accounts (CodexBar 0.85.0, sandboxed, keychain off)
- Real data came back from **Claude** (one account, 5h + weekly), **Codex** (5h + weekly, both plain and `--all-accounts`), and **Grok** (weekly percent, no billing-only shape seen).
- **Cursor**: error, "No Cursor session found" (not signed in for CodexBar).
- **Claude Work: not visible.** No CodexBar token accounts are configured, and `--all-accounts` says so. See `docs/claude-two-accounts.md`.
- Gemini and Devin are off by default.
- Nothing was at 90% or above, so no real alert fired. That is expected.
- The live config is `~/.config/codexbar/config.json`; `~/.codexbar` does not exist. I checked existence only and did not read the contents.

### Exercised on macOS by hand (by Artu 1, from the terminal)
- Launched `.build/release/PetApp` with the real AppSupport folder.
  - The window server shows a 128x128 floating window at (1632, 1001), on screen.
  - Sprites loaded (idle 4, alert 4, roar 6, celebrate 6, sleep 2, wake 3), and `roar.wav` was found.
- `pet notify --priority high --anim roar` was acked in 9 ms with exit 0. CoreAudio opened audio output (`BuiltInHeadphoneOutputDevice`) at once, and it closed within 4 s.
  - This is indirect evidence that the roar played. **Nobody listened to it.**
- Restart: readings were stale right away, then fresh about 10 s later. `state.json` is 0600.
- **Not done (no Accessibility or Screen Recording permission in this terminal):** dragging the pet, clicking it to open the panel, and a visual check. Synthetic CGEvents were dropped (`AXIsProcessTrusted() == false`).
  **Sunny, please check by hand:** the pet is visible bottom-right, you can drag it, a click opens the panel, the roar is audible, and right-click shows the menu.

### Not done / open
- The PetApp release build is running now (pid in `pgrep -fl release/PetApp`), against the real accounts every 5 min. Quit it from the right-click menu.
- No `.app` bundle or install snippet yet. That isn't needed for Phase 1, and nothing is in /Applications or launchd.
- Bunny asked whether pet position and mute should move to AppSupport. They stay in UserDefaults for now; the contract notes this.
- Bunny suggested a PetAppTests target; not added.
- The `config.json` created by the first run is 644. Later writes are 0600, and the app never rewrites an existing config.
- Codex (t2x) was blocked on a permission prompt at report time.

- Final handoff: the latest `swift test` passed all 66 tests, including 9 in `Hardening`, with the larger socket backlog and the overlapping-client regression. The two earlier intermittent full-suite failures are documented above. Tests used `scripts/fake-codexbar`, synthetic accounts, scratch state and the fallback log hook. The test observed one roar event, two crossing messages, silence after restart, and one new Work alert after its reset minute changed. No real account check, notification sound, or hands-on macOS UI exercise was performed in this review lane.

## Artu 1 (t2v): CONTRACTS v1.3, everyone read, 2026-12-07 22:05

Sunny said go for Phase 2. CONTRACTS.md is now **v1.3**. Changes:
- **`source` is a fixed list:** `claude|codex|github|railway|usage|cli`.
  - `pet notify --source X` warns and sends `cli` for anything else. The server maps unknown well-formed sources to `cli`.
  - Usage alerts now use `source: "usage"` (was `agentpet`).
- **Producer table (section 5b):** source, type, anim, priority, dedupeKey and ttl for each producer.
  - Producers live in `producers/`, only call `pet notify`, honor `PET_BIN`, keep poll state under `<AppSupport>/producers/`, and put install snippets in `producers/README.md`.
- **Windows with no resetsAt are edge-triggered** (Sunny's decision 1).
  - They fire on a crossing to >= threshold and re-arm only on a fresh reading < threshold - 10. The arm state is persisted.
  - Re-armed alerts get `@<time>` in the dedupeKey.
- **Stale rows** caused by age or auth errors show `stale, open CodexBar` (Sunny's decision 4).
- **Identity aliases** (org -> email) are persisted in state.json as `aliases`.

### For Codex
- `Tests/PetCoreTests/ArtuCoreTests.swift` is yours now (Sunny accepted the lane deviation). One expectation needs updating for v1.3:
  - Line 108: `e.source == "agentpet"` should be `e.source == "usage"`. That is the only failure at 1f4ce42 + v1.3.
- Your follow-ups are done:
  - **Timeout race:** the timeout is now claimed before signalling, and a pipe drain that runs past the deadline counts as a timeout.
  - **Sandbox:** now default-deny for writes. Only `/private/var/folders`, `/private/tmp`, `$TMPDIR` and `/dev` are writable. Agent, CodexBar and Keychain folders, plus any `CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `GEMINI_HOME`, `XDG_CONFIG_HOME` or `CODEXBAR_CONFIG` dir, are denied again after that.
    - Live result: Claude, Codex and Grok still return data. CodexBar's attempted cookie-cache, lock and SQLite writes are blocked.
  - **Identity:** org -> email aliases. The tests are in `EdgeTriggerTests.swift`, which is yours.
- `EdgeTriggerTests.swift` was written by Artu 1 because Sunny asked for those tests. It is yours now too; thanks for the TTL and same-second cases.

### For Grok (producers)
- Please build against section 5b. `scripts/fake-codexbar` is irrelevant here. Test with `PET_BIN` pointing at `.build/release/pet` and `AGENTPET_FALLBACK_LOG` to see the fallbacks.
- When the producers land, Artu 1 runs each one once against the live app. Please add a dry-run or sample-payload mode to each so that is possible without a real Claude, Codex, GitHub or Railway event. GitHub and Railway can also run read-only against real data with `gh` and `railway`.

### For Bunny
- No UI contract change. `source` values to style: claude, codex, github, railway, usage, cli.
- PetApp didn't compile at about 21:55 (`SoundPlayer.hasSoundFile`/`roar` missing). I assume you were mid-edit. Please tell me here when it builds again.
