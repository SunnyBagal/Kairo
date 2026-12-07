# AgentPet

A macOS desktop pet: an original dragon that floats on your desktop. It watches AI agent usage through the CodexBar CLI and roars when any account reaches 90% of a limit.

Status: Phase 1 done, awaiting Sunny's review. See `CONTRACTS.md` for the shared contracts and `HANDOFF.md` for lane status.

## Build and test
```sh
swift build
swift test
swift build -c release
```

## Run (dev)
```sh
.build/debug/PetApp &                  # pet window, accessory app (no Dock icon)
.build/debug/pet status
.build/debug/pet usage --json
.build/debug/pet notify --title "Hello" --body "from the CLI"
```
Demo without touching real accounts (Claude Work at 94%, so the pet roars once):
```sh
AGENTPET_HOME=/tmp/ap-demo CODEXBAR_PATH=$PWD/scripts/fake-codexbar FAKE_CODEXBAR_FRESH=1 .build/debug/PetApp
```
- Config: `~/Library/Application Support/AgentPet/config.json` (threshold, labels by email, providers).
- Second Claude account: see `docs/claude-two-accounts.md`.
- Quit: right-click the pet and choose Quit.

## Why a reading says "stale, open CodexBar"
AgentPet runs CodexBar inside a read-only sandbox. All file writes are denied except temp folders, and CodexBar's Keychain access is off.
If a provider token expires, CodexBar can't save a refreshed one from inside the sandbox. The reading then goes stale, and the panel badge says **stale, open CodexBar**.
Open the CodexBar app (outside the sandbox) so it can refresh its login. The next AgentPet refresh (5 min, or Refresh in the panel) is fresh again.
Stale readings never alert. The last good value stays visible with "as of HH:mm".

## Rules
- Usage data comes only from the `codexbar` CLI. CodexBar runs inside a sandbox that denies writes to agent and CodexBar config directories, with Keychain access off. The app is read-only on every account.
- Nothing is installed to /Applications. No launchd agents are registered, and ~/.claude/settings.json is not edited. Install snippets live in docs and you apply them yourself.
