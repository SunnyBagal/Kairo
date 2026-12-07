# Kairo

A macOS desktop pet: an original dragon that floats on your desktop. It watches AI agent usage through the CodexBar CLI and roars when any account reaches 90% of a limit.

Status: v0.1.2 (renamed from AgentPet). See `CONTRACTS.md` for the shared contracts and `HANDOFF.md` for lane status.

## Build and test
```sh
swift build
swift test
swift build -c release
```

## Run (dev)
```sh
.build/debug/KairoApp &                  # pet window, accessory app (no Dock icon)
.build/debug/kairo status
.build/debug/kairo usage --json
.build/debug/kairo notify --title "Hello" --body "from the CLI"
```
Demo without touching real accounts (Claude Work at 94%, so the pet roars once):
```sh
KAIRO_HOME=/tmp/ap-demo CODEXBAR_PATH=$PWD/scripts/fake-codexbar FAKE_CODEXBAR_FRESH=1 .build/debug/KairoApp
```
- Config: `~/Library/Application Support/Kairo/config.json` (threshold, labels by email, providers).
- Second Claude account: see `docs/claude-two-accounts.md`.
- Quit: right-click the pet and choose Quit.

## Why a reading says "stale, open CodexBar"
Kairo runs CodexBar inside a read-only sandbox. All file writes are denied except temp folders, and CodexBar's Keychain access is off.
If a provider token expires, CodexBar can't save a refreshed one from inside the sandbox. The reading then goes stale, and the panel badge says **stale, open CodexBar**.
Open the CodexBar app (outside the sandbox) so it can refresh its login. The next Kairo refresh (5 min, or Refresh in the panel) is fresh again.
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

**Accounts.** Kairo expects one Claude account per local Claude Code config dir. That is `~/.claude` for `claude`, and `~/.claude-b` for the `claudeb` alias, which sets `CLAUDE_CONFIG_DIR`. Name them in `config.json` labels by email (`"Personal"`, `"Work"`). An account CodexBar does not report yet shows a card that says "not set up, see docs/claude-two-accounts.md".

**Per-day history.** Every 15 minutes the app runs `codexbar cost --provider <p> --format json --days 7`, once per Claude config dir, and adds the results up per account.
- Logs are split by config dir, not by login. If both accounts write to one dir, you get ONE combined Claude series.
- Grok has no local history and shows "no history".
- `kairo cost` prints the current series.
- **Cost cache (kept on purpose):** `codexbar cost` must write its scan and price caches. Cost runs, and only cost runs, may write under `~/Library/Caches/CodexBar/`, limited to `cost-usage/` and `model-pricing/`. Usage runs get no write access there. Every agent login dir (`~/.claude*`, `~/.codex`, `~/.gemini`, ...), CodexBar's config and the Keychain stay write-denied.
- Prices are CodexBar's list-price estimates from models.dev. They are cached, so cost history works offline; CodexBar may refresh them over the network. A day using a model with no known price shows tokens only, never $0.
- Antigravity has cost history. Grok has none ("no history").

## Pomodoro

```
kairo pomodoro start            # 25 min work, 5 min break (config.json "pomodoro": {"work": 25, "break": 5})
kairo pomodoro start 50 10      # or work=50 break=10
kairo pomodoro status
kairo pomodoro stop
```
At the end of each phase the pet shows a bubble and plays the alert sound (Glass); it never roars for a pomodoro. The timer survives a restart of the app.

## Calendar reminders

The pet reminds you 15 and 5 minutes before each event that isn't all-day, in the next 12 hours (`"calendar": {"enabled": true, "reminderMinutes": [15, 5]}`). Access is read-only.

Calendar access works only in the installed app (`Kairo.app`). A dev binary from `.build` has no Info.plist, so it reports `noUsageString` (`kairo calendar`) and never asks.

1. Install the app (see "Install and run" below). On its first launch macOS asks for Calendar access. Click **Allow**.
2. `kairo calendar` should say `access fullAccess` and list your next events.

Notes:
- **Permission and bundle id:** macOS ties the Calendar permission to the bundle id `com.sunnybagal.kairo` and the app's signature. The app is ad-hoc signed, so each rebuild has a new signature. After `scripts/install-app`, macOS may ask again, or list Kairo twice in System Settings > Privacy & Security > Calendars. Allow it again, and remove the stale entry if you like.
- **Sprite sheet:** if `sprite-atlas.json` points at an image in `~/Downloads` (or Desktop or Documents), macOS also asks for access to that folder. The built-in dragon shows until the sheet loads. `kairo status` shows which art is in use.

## The panel (v0.2)

Click the pet (or **Open Panel** in the menu bar item) for a CodexBar-style panel with tabs: **Overview**, one per enabled provider (Claude, Codex, Antigravity, Grok), and **Calendar**. Each provider has its own accent colour and a letter badge (not a company logo).

- **Provider page:** "Updated N min ago" and the account label + plan; a red line if the reading is stale or failed; one bar per quota window ("Gemini 5-hour 100% left", "Resets in 4h 50m") with a pace line ("12% in deficit · Runs out in 1h 20m" or "30% in reserve · Lasts until reset"); Today / 30 days / 30d tokens (only what the data has, never a made-up $0); a 30-day bar chart (hover a bar for its date and value); "Recent windows" (the last four weeks, "partial estimate" when a day is missing or unpriced); the top model; the Tokens | Cost switch. Claude has a Personal | Work switch.
- **Overview:** one row per account with 5-hour and weekly bars; click a row to open its tab.
- **Calendar:** this month (today highlighted, a dot on days with events, click a day to list them), Today and the next 7 days. It needs Calendar access for Kairo.app.
- **Footer:** Refresh (⌘R), Settings (⌘, opens config.json), Copy snapshot (the current page as a PNG on the clipboard), mute, Quit (⌘Q).
- The panel can be captured by screenshot tools and stays open while macOS's screenshot tool is active.
- `kairo panel` / `kairo panel --json` print the same data; `kairo stats` shows memory, CPU, codexbar runs and scan times.
- History refreshes every 60 minutes by default (`"history": {"refreshMinutes": 60}`), because a 30-day Claude scan takes about 5 s.

## Install and run

Kairo installs for your user only: `~/Applications/Kairo.app` and a link at `~/.local/bin/kairo`. Once installed it needs nothing from this repo or from `.build`. Config and state stay in `~/Library/Application Support/Kairo`.

### 1. Install (and upgrade)

```sh
cd path/to/this/repo
pkill -f "/.build/release/KairoApp$"   # stop a dev instance first (only one pet runs)
scripts/install-app
```

`scripts/install-app` does the following and prints each step:
- Builds `dist/Kairo.app`: release build, ad-hoc signed, version from the git tag, bundle id `com.sunnybagal.kairo`.
- Quits a running Kairo, replaces `~/Applications/Kairo.app`, and relaunches it.
- Links `~/.local/bin/kairo` (and `~/.local/bin/pet`, the old name, for one release) to the CLI inside the app. If `~/.local/bin` is not on your PATH, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`.
- Upgrading from AgentPet (v0.1.1): it also quits AgentPet and removes exactly `~/Applications/AgentPet.app`.

It never uses sudo and never touches `/Applications` or other apps. Re-run it to upgrade.

Then open Kairo like any app: Spotlight, Finder, or `open -a Kairo`. Opening it while it runs just shows the pet and opens the panel.

- `kairo status` checks it is running and shows which art is in use (`sprites: ...`). If the atlas can't be read within 3 s, the built-in dragon stays and the reason is shown.
- **codexbar:** the app looks for it via `"codexbarPath"` in `config.json` if set, then PATH, then `/opt/homebrew/bin` and `/usr/local/bin`.
- **Uninstall:** quit Kairo, then `rm -rf ~/Applications/Kairo.app ~/.local/bin/kairo ~/.local/bin/pet`. Your config stays in Application Support.

#### Upgrading from AgentPet (v0.1.2 rename)
AgentPet is now Kairo (CONTRACTS section 13).
- **Data:** on its first launch Kairo copies `~/Library/Application Support/AgentPet` into `.../Kairo` (config, state, cost and pomodoro history, sprite atlas, logs, producer state), verifies every file, and never changes or deletes the AgentPet folder. Delete that folder yourself once you're happy.
- **Re-grant, because the app id changed:** Calendar access (Kairo asks again), Launch at Login (turn it on again from the Kairo menu; remove the old AgentPet entry in System Settings > General > Login Items), and any Downloads access the personal sprite skin needs.
- **Settings stored by the app** (pet position, mute, Tokens/Cost, hidden, paused) start fresh.
- **Producers:** re-copy the snippets below; they now point into `Kairo.app`. If you loaded the old gh-watch agent, unload it: `launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.agentpet.gh-watch.plist`, then load `com.kairo.gh-watch.plist`.
- **CLI and env:** `kairo` replaces `pet` (the alias works for one release); `KAIRO_*` variables replace `AGENTPET_*` (old names work for one release).

### 2. Launch at login

Off by default. Turn it on yourself from the Kairo menu bar item: **Launch at Login**. It uses macOS's own login item for the app (SMAppService), not a launchd agent.

- If macOS asks for approval, it opens System Settings > General > Login Items. Allow Kairo there.
- It shows up there as Kairo. Turn it off from the same menu item.

### 3. Producers (agent events)

The snippets run the producer scripts bundled inside `~/Applications/Kairo.app` (`Contents/Resources/producers`), and those call `~/.local/bin/kairo`. They keep working if the repo moves. Install the app first.

Back up first. Every command below only copies a file:

```sh
ts=$(date +%Y%m%d-%H%M%S)
cp ~/.claude/settings.json ~/.claude/settings.json.bak-$ts
[ -f ~/.claude-b/settings.json ] && cp ~/.claude-b/settings.json ~/.claude-b/settings.json.bak-$ts
cp ~/.codex/config.toml ~/.codex/config.toml.bak-$ts
[ -f ~/Library/LaunchAgents/com.kairo.gh-watch.plist ] && cp ~/Library/LaunchAgents/com.kairo.gh-watch.plist ~/Desktop/gh-watch.plist.bak-$ts
```

1. **Claude Code hooks:**
   - Merge the `hooks` object from `producers/claude-code-hooks/settings.snippet.json` into `~/.claude/settings.json`. Keep the rest of the file.
   - Do the same for Work in `~/.claude-b/settings.json`.
   - Test: `python3 -B ~/Applications/Kairo.app/Contents/Resources/producers/claude-code-hooks/on-event.py --sample`.
2. **Codex notify:**
   - Put the `notify = [...]` line from `producers/codex-done/notify.snippet.toml` at the top level of `~/.codex/config.toml`, before any `[section]`.
   - This replaces an existing `notify` value, so merge it by hand if you want to keep that one.
   - Test: `python3 -B ~/Applications/Kairo.app/Contents/Resources/producers/codex-done/on-done.py --sample`.
3. **GitHub poller:**
   ```sh
   cp producers/gh-watch/com.kairo.gh-watch.plist ~/Library/LaunchAgents/
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.kairo.gh-watch.plist
   ```
   - Test: `python3 -B ~/Applications/Kairo.app/Contents/Resources/producers/gh-watch/gh-watch.py --sample`.
   - Undo: `launchctl bootout gui/$(id -u)/com.kairo.gh-watch`.

More detail on each producer is in `producers/README.md`. To undo the Claude Code or Codex setup, copy the matching `.bak-<ts>` file back.

### 4. Claude Work account

The second Claude account needs its own config dir and alias. Follow `docs/claude-two-accounts.md`. Until then the Work card says "not set up".

### 5. Turn providers on or off

Edit `~/Library/Application Support/Kairo/config.json`. Each provider has an entry in `providers`:

```json
{"id": "cursor", "enabled": true, "allAccounts": true}
```

- Set `"enabled": false` to hide a provider, or `true` to show it.
- Known ids: `claude`, `codex`, `grok`, `antigravity` (on by default), `cursor`, `gemini`, `devin` (off by default).
- The app re-reads the file on each usage refresh (every 5 minutes by default, `refreshSeconds`). The panel follows with no restart. Quit and reopen the app to apply it at once.
- `kairo usage --json` shows what is being read.

## Rules
- Usage data comes only from the `codexbar` CLI. CodexBar runs inside a sandbox that denies writes to agent and CodexBar config directories, with Keychain access off. The app is read-only on every account.
- Nothing is installed to /Applications. `scripts/install-app` writes only `~/Applications/Kairo.app` and `~/.local/bin/kairo`. No launchd agent is registered, Launch at Login is off until you turn it on, and ~/.claude/settings.json is not edited. You apply the producer snippets yourself.
