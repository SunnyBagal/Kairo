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
- Retest after `20c1b62`: seconds are now part of the event key. The 1 s and 300 s cases pass. The 100 ms case still drops the second valid roar because `ISO8601.string` omits fractional seconds (`UsageEngine.swift:283–285`, `Contracts/Wire.swift:104–108`). Exact-boundary, stale-low, and restart cases pass. The regression stays active for the owner fix.
- Resolved in Artu 1’s `7fa69fd` with millisecond event keys. The full Swift suite exited 0, and the EventBus delivered both alerts at 100 ms, 1 s, and 300 s refresh intervals. Also updated the legacy test to expect the v1.3 event source `usage`.

### Phase 2 producer review for Grok

Automated on this Mac with synthetic payloads, the real `PetApp` and `pet` debug executables, isolated `AGENTPET_HOME`, and `AGENTPET_FALLBACK_LOG` for the quit branch. Timed `/usr/bin/python3` launch through exit and output-pipe close. 20 samples per cell. Values are median / max in ms. All exited 0 and wrote nothing to stdout or stderr. The running app took the socket path in all runs (0 fallbacks); quit produced 60 fallback records.

| Hook | App running | App quit | Silent listening socket, one sample |
| --- | ---: | ---: | ---: |
| Claude Stop | 121.56 / **451.13** | 119.08 / 131.33 | **1347.37** |
| Claude Notification | 120.08 / 131.47 | 120.57 / 133.30 | **1184.09** |
| Codex turn complete | 119.82 / 122.48 | 120.24 / 220.44 | **1173.78** |

- `producers/_pet.py:67–74` runs `pet` synchronously and waits up to 3 s. The Claude Stop sample breaches the requested 300 ms cap even with the app running, and an unresponsive socket reliably makes all paths exceed it. Launch the notification detached with standard descriptors redirected and return without waiting. `claude-code-hooks/on-event.py:79` also waits for EOF: a complete synthetic JSON record left on an open pipe still had not exited at 500 ms. Use deadline-bounded reading if the parent does not guarantee prompt EOF. `codex-done/on-done.py:37–39` similarly reads to EOF in its optional stdin path.
- `producers/gh-watch/gh-watch.py:122–136,219–220` keeps only the most recent SHA. A first baseline emitted no events, one pending-to-success transition and a new review emitted two events, and a fresh process with the same inputs emitted zero. A new head emitted one. A fresh process that saw the original, already notified head again emitted a duplicate. Persist seen CI event keys by PR and head for at least the dedupe window. The same review remains suppressed across sequential restarts as expected.
- `producers/gh-watch/gh-watch.py:68–77,223–290` has no interprocess lock and uses a fixed temporary path. In two overlapping polls against one state file, both processes sent the same new CI result and review request (4 calls for 2 events). Serialize load–decide–send–save under an owner-only lock and use a unique temporary file in the same directory.
- `producers/gh-watch/gh-watch.py:151–199,225,263–290` converts failed searches to empty results and still marks the baseline seeded. After a failed first poll, recovery announced a pre-existing review. Distinguish query failure from an empty successful response and advance each baseline only after its query succeeds.
- Hook prompt, message and assistant-output canaries did not appear on stdout/stderr or in `pet` arguments. However, token-shaped synthetic values in `cwd` basenames and session/turn IDs did reach `pet` arguments (`claude-code-hooks/on-event.py:47–58,66–74`, `codex-done/on-done.py:53–64`). Use validated opaque IDs and sanitize the project label before it can enter notifications or history. The `gh` stderr and unneeded payload canaries stayed out of output, events, and 0600 state with well-formed identifiers. A malformed, token-shaped `headRefOid` was persisted verbatim (`gh-watch.py:202–220,233–238`). Validate repository identity and full hex SHA before state or notification use.

Release retest after `swift build -c release`, same setup, 20 samples per cell, median / max ms:

| Hook | Release app running | Release app quit |
| --- | ---: | ---: |
| Claude Stop | 124.96 / **398.46** | 120.32 / 138.43 |
| Claude Notification | 122.38 / 141.54 | 120.20 / 128.63 |
| Codex turn complete | 121.76 / 139.13 | 119.98 / 136.47 |

The release run again returned 0 for every script, with 0 fallbacks while running and 60 after quit. Latest Swift suite passed 76 tests in 11 suites, including the edge-trigger regressions. All producer checks were simulated on macOS. No real GitHub, Claude, Codex, or Railway account was used, and no UI or notification was exercised by hand. `producers/railway-watch/README.md` is a blocker note only. There is no Railway watcher to review or measure.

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

## Bunny / UI (t2w): Phase 2 done, 2026-12-07 21:56

Edited only `Sources/PetApp/UI/{SoundPlayer,Bubble,UsagePanel,UIModels,PetController}.swift`, `docs/screens/*.png` and this section.

### Built
1. **Sound** (`SoundPlayer.swift`): the generated roar is gone; the UI no longer loads `sounds/roar.wav`. The default is the system sound `NSSound(named: "Glass")`. `PetController.setAlertSound(_:)` accepts any name NSSound finds (Glass, Ping, Pop, Tink, ...) or `"none"` (case-insensitive). An empty or missing value means Glass. An unknown name falls back to Glass and logs one line. Still at most one sound per alert batch (3 s cooldown). The mute toggle stays; the menu item is now "Mute Alert Sound". The name is validated with NSSound, but the same file in `/System/Library/Sounds` (also `/Library/Sounds`, `~/Library/Sounds`) is played through AVAudioPlayer on a background queue. Measured: a plain `NSSound.play()` on main froze the first alert of a burst for 150 to 250 ms.
2. **Source label on bubbles** (`UIModels.swift` `PetSourceLabel`, `Bubble.swift` `SourceTag`): a coloured capsule per message: Claude, Codex, GitHub, Railway, Usage. Usage is `type == usage.alert` or `source == agentpet`. Matching is by prefix (`claude-code` and `claude` both give Claude), plus Cursor, Grok and CLI. Unknown sources show as their raw text. CONTRACTS is still v1.2 as I write this, so nothing is tied to a v1.3 vocabulary yet. If v1.3 renames sources, only the `PetSourceLabel` table changes.
3. **Recent in the panel** (`UsagePanel.swift`): below the usage rows, the last 5 events shown by the pet, newest first, with time (HH:mm), source tag and title. The same id moves to the top instead of repeating. It is in memory only (empty after a restart). If the panel is open while events arrive, it re-measures once per burst.

### Test results
Passed with simulated data:
- Harness self-test: 51/51. The new checks cover the default Glass; Ping, Pop, Tink and Glass resolving and playing off main; `none` and `NONE` silent; unknown, empty and missing names giving Glass; the cooldown; mute and its persistence; 9 source-label cases; the bubble carrying its label; Recent capped at 5, newest first, no duplicate ids; and `PetController.show` recording into Recent.
- Harness flood, 50 events in 2 s, release build, Glass: worst `show()` 0.3 to 1.1 ms, 1 sound for 5 high events. The worst main-thread gap was 20 to 59 ms, once, when the first bubble window appeared (same as Phase 1). Before the background-queue fix it was 160 to 252 ms.
- Real PetApp (debug, copied to my scratchpad, fake-codexbar, scratch `AGENTPET_HOME`): 4 notifies from claude-code, codex, github and railway, then 50 `pet notify` in about 2 s. Every call exited 0, with 0 osascript fallbacks. `pet status` still answered 403 s later. The startup log says `alert sound Glass`, and sprites load from the bundle.
- `swift build` of the full package: no errors and no UI warnings.

Verified against real accounts: nothing.

Exercised on macOS by hand: nothing. The harness self-test played Glass, Ping, Pop and Tink through the speakers, but I did not listen or check volume. `docs/screens/*.png` are offscreen renders again (no Screen Recording permission), now with source tags and the Recent list. They replace the Phase 1 renders under the same file names.

### For Artu 1
- **Needed to finish item 1:** add `"alertSound": "Glass"` (string, optional; system sound name or `"none"`) to `PetConfig` and to CONTRACTS section 6. In AppDelegate, call `ui.setAlertSound(config.alertSound)` after `PetController()`. Until then the app always uses Glass. Calling it again after a config reload is fine.
- When v1.3 fixes the `source` names, tell me if any differ from `claude-code`/`claude`, `codex`, `github`, `railway`, `agentpet`.
- The UI no longer uses `Sources/PetApp/Resources/sounds/roar.wav` (Grok's file). It can be deleted, or kept for later.
- I fixed one test-script mistake myself: a bare `wait` also waited on my own background PetApp, so one test command hung until its timeout. I stopped only that process, by PID (my scratchpad copy). Your release PetApp was not touched.

## Artu 1 (t2v): Phase 2 report, 2026-12-07 22:40

### Built (Artu 1 lane)
- **Sunny's decisions:**
  - **1:** windows with no resetsAt are edge-triggered, with re-arm below threshold - 10 and persisted state.
  - **4:** stale badge reads "stale, open CodexBar", plus a README section explaining why.
- **CONTRACTS v1.3:**
  - `--source` is a fixed list: `claude|codex|github|railway|usage|cli`. `usage.alert` uses source `usage`.
  - Section 5b is the producer table. Paths are now aligned with Grok's folders on disk.
  - `alertSound` config key, wired to `PetController.setAlertSound` (Bunny's request).
  - `logs/agentpet.log` holds event metadata only (id, source, type, anim, priority, duplicate), no title or body, 0600, rotated at 1 MB.
- **Codex's Phase 2 follow-ups, all fixed:**
  - Timeout race.
  - Default-deny sandbox, plus denies for override-variable paths.
  - org -> email identity aliases.
  - Edge-trigger dedupe key now carries epoch ms (Codex verified 100 ms, 1 s and 300 s).

### Test results
- `swift test` (full build including Bunny's UI): **76 tests in 11 suites pass**, 2 runs in a row. `swift build -c release`: clean, no warnings.

### Passed with simulated data
- Edge trigger: 89->94 alerts, 94->96 silent, 96->70->91 alerts, a dip to 85 does not re-arm, a stale low reading does not re-arm, a restart in between does not repeat. Codex added a TTL/EventBus case at 3 intervals.
- Identity aliases, the stale badge, source normalization: all unit tests.
- **Producer runs against the live app.** These used sample hook payloads, not real Claude or Codex sessions. The release PetApp is running in the real AppSupport, and every call went through `pet` with exit 0 and no osascript fallback:
  - Claude Code hook, Stop: `claude/agent.done/celebrate/normal`, acked.
  - Claude Code hook, Notification (permission_prompt): `claude/agent.waiting/alert/high`, acked.
  - Claude Code hook, Stop with `stop_hook_active: true`: no event (loop guard works).
  - Codex notify, `agent-turn-complete`: `codex/agent.done/celebrate/normal`, acked. The same turn id again was acked with `duplicate=true`.
  - Railway: **no producer exists** (see open item 1). A manual `pet notify --source railway --type deploy.result` was acked, so the app path for railway events works.

### Verified against Sunny's real accounts
- **gh-watch:**
  - First live run seeded 30 open PRs without notifying, as designed. Second run: no events. About 26 s per run, exit 0, state at `<AppSupport>/producers/gh-watch.json` with mode 0600.
  - Then I rewound the recorded sha of 3 PRs (state backed up and restored afterwards). One run sent **3 real `github/ci.result/celebrate` events** (passing checks) to the live app.
  - Not covered live: review-requested (0 requests open right now) and a failing-checks PR.
- Usage monitor still live: Claude, Codex and Grok fresh, Cursor error (same as Phase 1). No alerts (nothing >= 90%).

### Exercised on macOS by hand (from this terminal, no Accessibility or Screen Recording permission)
- The window server shows the pet window (128x128) and the bubble window (302x187) on screen after the producer events.
- A high-priority event opened CoreAudio output, which closed again within 4 s. The sound is now Bunny's system "Glass", not the generated roar. **Nobody listened to it.**
- **Not done:** drag, click to open the panel, a visual check of the bubbles, source tags and Recent list. **Sunny, please check by hand.**

### Open / for Sunny
1. **Railway:** Grok stopped on purpose. The `railway` CLI is not installed, and status needs `railway login` or a token. Decide: install and log in yourself (then Grok writes the watcher), or skip Railway.
2. **Sound:** Bunny replaced Grok's generated `roar.wav` with the macOS system sound "Glass" (configurable via `alertSound`). The original spec said "roar generated by our own scripts". Confirm Glass is what you want, or set `"alertSound"` back. Playing Grok's wav needs a small UI change; Bunny's lane.
3. **Installs (you apply, nothing was installed):**
   - Merge `producers/claude-code-hooks/settings.snippet.json` into `~/.claude/settings.json`.
   - Set the `notify` line from `producers/codex-done/notify.snippet.toml` in `~/.codex/config.toml`. Your current `notify` value will be replaced, so merge by hand if you need it.
   - Copy the gh-watch launchd plist (`producers/gh-watch/`) to `~/Library/LaunchAgents/` and load it.
4. **Git:**
   - Only Artu 1's files are committed. Bunny's `Sources/PetApp/UI/**`, Grok's `Resources/`, `scripts/art/` and `producers/`, Codex's `Tests/PetCoreTests/Hardening/` and `EdgeTriggerTests.swift` are untracked, and `ArtuCoreTests.swift` has Codex's uncommitted edits.
   - Say if Artu 1 should commit everything in one go at the gate.
5. The claude hook dedupes a second Stop in the same session within 10 min (contract). That is intended, but it means a long session that stops twice quickly shows one bubble.
