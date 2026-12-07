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

This also applies to Antigravity. Its login lives under `~/.gemini`, which the sandbox keeps read-only. When that token expires, the CodexBar CLI cannot save a refreshed one, so Antigravity rows go stale until the Antigravity or CodexBar app refreshes the login. With no login at all, the CLI hangs instead of printing an error, so the row shows "timed out after 20s".

## Providers

Enabled by default: Claude, Codex, Grok and Antigravity. Cursor is still supported but off. To turn it back on, set `"enabled": true` on its entry in `config.json`.

Antigravity has one local login, and CodexBar sends no identity for it, so it appears as one account and alerts normally. It reports four windows:
- Gemini 5-hour and Gemini Weekly
- Claude/GPT 5-hour and Claude/GPT Weekly

A window that hasn't started has no reset time. Rows are titled by length: "5-hour", "Weekly".

## Claude accounts and cost history

The panel shows every quota window per account: the 5-hour session, weekly, and a third window when CodexBar reports one.

**Accounts.** AgentPet expects one Claude account per local Claude Code config dir. That is `~/.claude` for `claude`, and `~/.claude-b` for the `claudeb` alias, which sets `CLAUDE_CONFIG_DIR`. Name them in `config.json` labels by email (`"Personal"`, `"Work"`). An account CodexBar does not report yet shows a card that says "not set up, see docs/claude-two-accounts.md".

**Per-day history.** Every 15 minutes the app runs `codexbar cost --provider <p> --format json --days 7`, once per Claude config dir, and adds the results up per account.
- Logs are split by config dir, not by login. If both accounts write to one dir, you get ONE combined Claude series.
- Grok has no local history and shows "no history".
- `pet cost` prints the current series.
- **Cost cache (kept on purpose):** `codexbar cost` must write its scan and price caches. Cost runs, and only cost runs, may write under `~/Library/Caches/CodexBar/`, limited to `cost-usage/` and `model-pricing/`. Usage runs get no write access there. Every agent login dir (`~/.claude*`, `~/.codex`, `~/.gemini`, ...), CodexBar's config and the Keychain stay write-denied.
- Prices are CodexBar's list-price estimates from models.dev. They are cached, so cost history works offline; CodexBar may refresh them over the network. A day using a model with no known price shows tokens only, never $0.
- Antigravity has cost history. Grok has none ("no history").

## Pomodoro

```
pet pomodoro start            # 25 min work, 5 min break (config.json "pomodoro": {"work": 25, "break": 5})
pet pomodoro start 50 10      # or work=50 break=10
pet pomodoro status
pet pomodoro stop
```
At the end of each phase the pet shows a bubble and plays the alert sound (Glass); it never roars for a pomodoro. The timer survives a restart of the app.

## Calendar reminders

The pet reminds you 15 and 5 minutes before each event that isn't all-day, in the next 12 hours (`"calendar": {"enabled": true, "reminderMinutes": [15, 5]}`). Access is read-only.

macOS only lets an app with an Info.plist ask for calendar access. `.build/release/PetApp` has no Info.plist, so it reports `noUsageString` (`pet calendar`) and never asks. To use the calendar:

1. Quit the running pet: `pkill -f .build/release/PetApp`.
2. Build the app bundle: `scripts/make-app`. It creates `dist/AgentPet.app`, ad-hoc signed, with nothing installed elsewhere.
3. `open dist/AgentPet.app`. Click **Allow** on the calendar prompt, plus any other prompt AgentPet shows (see the note below).
4. `pet calendar` should say `access fullAccess` and list your next events.

Notes:
- **Ad-hoc signing:** an ad-hoc signed bundle gets a new identity every time it is rebuilt. macOS may ask again (or show AgentPet twice in System Settings > Privacy & Security > Calendars) after each `scripts/make-app`.
- **Sprite sheet:** if `sprite-atlas.json` in Application Support points at an image in `~/Downloads` (or Desktop or Documents), the bundled app also needs Files and Folders access to that folder. Until you allow it, the app waits on that prompt at launch, before anything else runs.

## Install and run

You do every step below yourself. No script here installs, registers or edits anything outside this repo and `~/Library/Application Support/AgentPet`.

### 1. Build and start the app

```sh
cd ~/Projects/agent-pet
scripts/make-app                 # release build + dist/AgentPet.app (ad-hoc signed)
pkill -f .build/release/PetApp   # stop a dev instance if one runs (only one pet can run)
open dist/AgentPet.app
pet status                       # or .build/release/pet status
```

- On the first launch, allow Calendar when macOS asks (for the reminders). See "Calendar reminders" below.
- `pet status` also shows which art is in use (`sprites: ...`). If the atlas can't be read within 3 s, the built-in dragon stays and the reason is shown.
- To get `pet` on your PATH: `ln -s ~/Projects/agent-pet/.build/release/pet /opt/homebrew/bin/pet`.

### 2. Launch at login

1. Open System Settings > General > Login Items & Extensions.
2. Under "Open at Login", click **+** and pick `~/Projects/agent-pet/dist/AgentPet.app`.
3. After each `scripts/make-app` the bundle is re-signed. If the pet stops starting at login, or Calendar asks again, remove and re-add it.

There is no launchd agent for the app.

### 3. Producers (agent events)

Back up first. Every command below only copies a file:

```sh
ts=$(date +%Y%m%d-%H%M%S)
cp ~/.claude/settings.json ~/.claude/settings.json.bak-$ts
[ -f ~/.claude-b/settings.json ] && cp ~/.claude-b/settings.json ~/.claude-b/settings.json.bak-$ts
cp ~/.codex/config.toml ~/.codex/config.toml.bak-$ts
[ -f ~/Library/LaunchAgents/com.agentpet.gh-watch.plist ] && cp ~/Library/LaunchAgents/com.agentpet.gh-watch.plist ~/Desktop/gh-watch.plist.bak-$ts
```

1. **Claude Code hooks:**
   - Merge the `hooks` object from `producers/claude-code-hooks/settings.snippet.json` into `~/.claude/settings.json`. Keep the rest of the file.
   - Do the same for Work in `~/.claude-b/settings.json`.
   - Test: `producers/claude-code-hooks/on-event.py --sample`.
2. **Codex notify:**
   - Put the `notify = [...]` line from `producers/codex-done/notify.snippet.toml` at the top level of `~/.codex/config.toml`, before any `[section]`.
   - This replaces an existing `notify` value, so merge it by hand if you want to keep that one.
   - Test: `producers/codex-done/on-done.py --sample`.
3. **GitHub poller:**
   ```sh
   cp producers/gh-watch/com.agentpet.gh-watch.plist ~/Library/LaunchAgents/
   sed -i '' "s#REPO#$HOME/Projects/agent-pet#g" ~/Library/LaunchAgents/com.agentpet.gh-watch.plist
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.agentpet.gh-watch.plist
   ```
   - Test: `producers/gh-watch/gh-watch.py --sample`.
   - Undo: `launchctl bootout gui/$(id -u)/com.agentpet.gh-watch`.

More detail on each producer is in `producers/README.md`. To undo the Claude Code or Codex setup, copy the matching `.bak-<ts>` file back.

### 4. Claude Work account

The second Claude account needs its own config dir and alias. Follow `docs/claude-two-accounts.md`. Until then the Work card says "not set up".

### 5. Turn providers on or off

Edit `~/Library/Application Support/AgentPet/config.json`. Each provider has an entry in `providers`:

```json
{"id": "cursor", "enabled": true, "allAccounts": true}
```

- Set `"enabled": false` to hide a provider, or `true` to show it.
- Known ids: `claude`, `codex`, `grok`, `antigravity` (on by default), `cursor`, `gemini`, `devin` (off by default).
- The app re-reads the file on each usage refresh (every 5 minutes by default, `refreshSeconds`). The panel follows with no restart. Quit and reopen the app to apply it at once.
- `pet usage --json` shows what is being read.

## Rules
- Usage data comes only from the `codexbar` CLI. CodexBar runs inside a sandbox that denies writes to agent and CodexBar config directories, with Keychain access off. The app is read-only on every account.
- Nothing is installed to /Applications. No launchd agents are registered, and ~/.claude/settings.json is not edited. Install snippets live in docs and you apply them yourself.
