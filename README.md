# AgentPet

A macOS desktop pet: an original dragon that floats on your desktop. It watches AI agent usage through the CodexBar CLI and roars when any account reaches 90% of a limit.

Status: Phase 1 in progress. See `CONTRACTS.md` for the shared contracts and `HANDOFF.md` for lane status.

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
Dev or test runs can point at a scratch directory with `AGENTPET_HOME=/tmp/ap`, and at a fake CodexBar with `CODEXBAR_PATH=...`.

## Rules
- Usage data comes only from the `codexbar` CLI. The app is read-only on every account.
- Nothing is installed to /Applications. No launchd agents are registered, and ~/.claude/settings.json is not edited. Install snippets live in docs and you apply them yourself.
