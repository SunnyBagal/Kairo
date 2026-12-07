# Kairo contracts (v1.8)

Owner: **Artu 1 (t2v)**. Only Artu 1 edits this file. Need a change? Ask under "Artu 1" in HANDOFF.md.
Every lane reads this before coding. Code must match these shapes exactly. JSON keys are camelCase.

## 0. Lanes and file ownership

Four agents. No Devin lane. Only edit what your lane owns; requests go in HANDOFF.md under the owner's name.

| Lane | Agent | Owns |
|---|---|---|
| Artu 1 | Claude (t2v) | `Package.swift`, `CONTRACTS.md`, `HANDOFF.md`, `README.md`, `Sources/KairoCore/**`, `Sources/kairo/**`, `Sources/KairoApp/main.swift`, `Sources/KairoApp/AppDelegate.swift`, `Tests/KairoCoreTests/Fixtures/codexbar/**`, `Tests/KairoCoreTests/CostTests.swift`, `scripts/fake-codexbar`, `docs/claude-two-accounts.md`, phase gate |
| Bunny (UI) | claudeb | `Sources/KairoApp/**` except the two Artu 1 files and `Resources/` (pet window, animation player, speech bubble, usage panel) |
| Codex (review + tests) | Codex | `Tests/KairoCoreTests/**` except `Fixtures/codexbar/` and `CostTests.swift` (Artu 1, Codex may extend); review notes under `## Codex review` in HANDOFF.md |
| Grok (art, sound, producers) | Grok | `scripts/gen-*`, `Sources/KairoApp/Resources/sprites/**`, `Sources/KairoApp/Resources/sounds/**`, `producers/**` (Phase 2) |

## 1. Package (Package.swift)

| Target | Kind | Depends on | Notes |
|---|---|---|---|
| `KairoCore` | library | none | contracts, event bus, alert engine, usage parsing, persistence, socket. No AppKit/SwiftUI import. |
| `KairoApp` | executable | KairoCore | AppKit + SwiftUI, accessory app (no Dock icon), resources in `Sources/KairoApp/Resources` |
| `kairo` | executable | KairoCore | CLI |
| `KairoCoreTests` | test | KairoCore | swift-testing. Fixtures in `Tests/KairoCoreTests/Fixtures` |

## 2. PetEvent

Everything the pet reacts to is a PetEvent: producer notifications and internal usage alerts alike.

```json
{
  "id": "6F1C2D0E-1B7A-4C55-9E0B-2C1D7A9F0B11",
  "type": "agent.done",
  "source": "claude-code",
  "title": "Claude Code finished",
  "body": "example: 42 tests green",
  "anim": "celebrate",
  "priority": "normal",
  "dedupeKey": "claude-code:session-abc:done",
  "ttlSeconds": 600
}
```

| Field | Type | Required | Rule |
|---|---|---|---|
| `id` | string | yes | UUID string. `kairo notify` generates one if the caller gives none. |
| `type` | string | yes | Dotted, lowercase. Known: `usage.alert`, `agent.done`, `agent.waiting`, `ci.result`, `review.requested`, `deploy.result`, `calendar.next`, `pomodoro.tick`, `notify` (generic). Unknown types are shown as `notify`. |
| `source` | enum | yes | v1.3: `claude` \| `codex` \| `github` \| `railway` \| `usage` \| `cli`; v1.6 adds `calendar` (reminders). `usage` is reserved for the app's own usage alerts; `cli` is the default for manual `kairo notify`. The server still accepts any `[a-z0-9-]{1,32}` so older clients keep working, and shows unknown sources as `cli`. |
| `title` | string | yes | 1 to 120 chars. Longer is truncated by the server. |
| `body` | string | yes | 0 to 1000 chars (may be `""`). Longer is truncated. |
| `anim` | enum | yes | `idle` \| `alert` \| `roar` \| `celebrate` \| `sleep` \| `wake` |
| `priority` | enum | yes | `low` \| `normal` \| `high`. `high` also plays the roar sound and stays until clicked. |
| `dedupeKey` | string | no | If an event with the same `dedupeKey` was accepted within its TTL, the new one is acked with `"duplicate": true` and not shown. |
| `ttlSeconds` | int | no | Default 300. How long the bubble may be queued/shown and how long `dedupeKey` is remembered. 1 to 86400. |

Usage alerts are PetEvents with `type: "usage.alert"`, `source: "usage"`, `anim: "roar"`, `priority: "high"`,
`title: "Usage limit"`, `body` = the crossing messages joined by `\n`, one per line, and
`dedupeKey` = the alert keys of the batch, sorted and joined by `,` (edge-triggered `|none` keys get `@<fire time, epoch ms>` appended, so a re-armed alert is a new event). One refresh's crossings = ONE event = one roar.

## 3. UsageReading

One reading = one account x one rate window.

```json
{
  "provider": "claude",
  "accountId": "work@example.com",
  "label": "Claude Work",
  "windowKind": "5h",
  "usedPercent": 94,
  "resetsAt": "2026-12-07T17:00:00Z",
  "fetchedAt": "2026-12-07T15:32:20Z",
  "freshness": "fresh",
  "detail": null,
  "errorMessage": null,
  "slot": "primary",
  "slotLabel": "Session",
  "windowGroup": null,
  "windowLabel": "5-hour"
}
```

| Field | Type | Rule |
|---|---|---|
| `provider` | string | CodexBar provider id. Enabled by default (v1.5): `claude`, `codex`, `grok`, `antigravity`. In config but off: `cursor` (one-line re-enable: `"enabled": true`), `gemini`, `devin`. |
| `accountId` | string | Lowercased email if known, else `org:<accountOrganization>`, else `unidentified` (shown, never alerted). v1.5: for a provider with `singleAccount: true` (Antigravity: CodexBar sends no identity), exactly one unidentified account in a run is `default`, which alerts normally. Never a token. `unknown` only on error rows with no account ever seen. |
| `label` | string | Display name: `"<Provider> <local label>"` when `config.labels` maps the email (case-insensitive), else `"<Provider>"`; if two accounts of one provider would share a name, append ` (<email local part>)`. |
| `windowKind` | string | From CodexBar `windowMinutes`: 300 -> `5h`, 10080 -> `weekly`, n*1440 -> `<n>d`, n*60 -> `<n>h`, else `<n>m`. No minutes: the CodexBar slot (`primary`/`secondary`/`tertiary`). Error rows: `none`. |
| `usedPercent` | number or null | 0 to 100+. `null` when no value was ever read, and on billing rows (see below). |
| `resetsAt` | ISO8601 or null | As reported by CodexBar. v1.5: a reset before 2001 (CodexBar sends `1970-01-01` for a window that has not started) is `null`. |
| `fetchedAt` | ISO8601 | When the value was read. For stale rows this is the time of the last good read ("as of HH:mm"). |
| `freshness` | enum | `fresh`: read in this refresh, no error, CodexBar `updatedAt` within 15 min. `stale`: last good value restored or carried over (also after restart). `error`: this refresh failed and there is no usable value. |
| `detail` | string or null | Optional extra text for the panel, e.g. billing: `"USD 42.50 of 50.00 used"`. |
| `errorMessage` | string or null | Redacted (no emails, no tokens), max 240 chars. Set on `error` rows and on `stale` rows when the latest fetch failed. |
| `slot` | string or null | v1.4. CodexBar slot the window came from: `primary` (Claude/Codex: 5-hour session), `secondary` (weekly), `tertiary` (e.g. a model-specific weekly), v1.5 `extra` (an `extraRateWindows` entry). `null` on billing, error and not-set-up rows, and on rows restored from pre-v1.4 state until the next fresh read. |
| `slotLabel` | string or null | v1.4. CodexBar's own name for the slot (`rateWindowLabels`, e.g. `"Session"`, `"Weekly"`). Validated: 1 to 40 chars, letters, digits, spaces and `()+.,:&'-` only. |
| `windowGroup` | string or null | v1.5. Model group of an `extraRateWindows` entry: its CodexBar title minus the duration words (`"Gemini 5-hour"` -> `"Gemini"`, `"Claude/GPT weekly"` -> `"Claude/GPT"`). |
| `windowLabel` | string | v1.5 row title, derived, always present, ignored on decode. **By duration first:** 300 min -> `"5-hour"`, 10080 min -> `"Weekly"` (CodexBar's `"Session"` becomes `"5-hour"`), prefixed with `windowGroup` when set (`"Gemini 5-hour"`); two quotas of one duration without a group: `"<CodexBar label minus duration words> 5-hour"` (`"Opus Weekly"`). **Any other duration:** CodexBar's `slotLabel`, else derived (`"2-day"`, `"Primary"`). `billing` -> `"Billing"`, `none` -> `"No data"`. |

**extraRateWindows (v1.5).** Some providers (Antigravity) list their quotas in `usage.extraRateWindows[]` (`{id, title, window:{windowMinutes, resetsAt, usedPercent}}`). Each becomes a reading with `slot "extra"`, `windowGroup` from the title and `windowKind "<duration>-<group slug>"` (`5h-gemini`, `weekly-claude-gpt`; the slug is part of the alert key, so it is stable). A primary/secondary/tertiary window with the same minutes, reset and percent as an extra entry is the same quota and is dropped. The CodexBar `id` is never stored. Antigravity today: Gemini 5-hour, Gemini Weekly, Claude/GPT 5-hour, Claude/GPT Weekly.

**Every window reaches the UI (v1.4).** `op usage` returns one reading per account x window: primary, secondary and tertiary when CodexBar reports them. The panel must group by `accountId` and draw every window; the Phase 1 panel showed only the highest-percent window per account, which hid the 5-hour bar whenever weekly was higher. That was the UI side; the data side always sent both.

**Not-set-up accounts (v1.4).** Every account logged in to a local Claude Code config dir (see 3b) is expected. If CodexBar does not report it (e.g. Claude Work before its token account is added), the readings contain one row for it: `windowKind "none"`, `usedPercent null`, `freshness "error"`, `detail "notSetUp"`, `errorMessage "not set up, see docs/claude-two-accounts.md"`, `label` from `config.labels` (e.g. `"Claude Work"`). It never alerts and is never saved as last good. It disappears as soon as CodexBar reports the account.

### Alert rules (bound to UsageReading)
- Alert key = `provider|accountId|windowKind|resetsAt` with resetsAt floored to the minute as `yyyy-MM-ddTHH:mmZ` (UTC), or `none`.
- Billing rows: a provider that returns `providerCost` but no percent windows (Grok can do this) yields one reading with `windowKind: "billing"`, `usedPercent: null`, and `detail`. It is shown in the panel and NEVER alerts.
- A reading alerts iff `freshness == fresh` AND `usedPercent >= threshold` AND `resetsAt` is null or in the future AND its key has never fired.
- Fires on the first such reading, including jumps (89 -> 94). Same key again: silent. New resetsAt: new key, eligible again.
- Windows with NO resetsAt are edge-triggered (v1.3): key `...|none` fires when a fresh reading is >= threshold and the key is armed, then disarms (key stored in `firedAlerts`). It re-arms only on a fresh reading < threshold - 10 (key removed). Stale readings never change the arm state. Persisted, so a restart never repeats. Example: 89 -> 94 alerts, 94 -> 96 silent, 96 -> 70 -> 91 alerts again.
- Stale rows whose cause is age or an auth-looking error show `errorMessage` starting with `stale, open CodexBar` (inside the read-only sandbox, CodexBar cannot refresh an expired token; the CodexBar app can).
- Identity aliases: an entry carrying both email and org id teaches `provider|org:<id>` -> email (persisted as `aliases` in state.json); later org-only entries use the email identity.
- Same account from several CodexBar invocations (e.g. plain + `--all-accounts`) is merged first: one account, one alert.
- Message per crossing: `"<label> has used <floor(usedPercent)>% of its <window> limit"`, window = `5-hour`, `weekly`, `<n>-day`, `<n>-hour`, `<n>-minute`.
  Example: `Claude Work has used 94% of its 5-hour limit`.
- Fired keys are persisted before the event is shown, and pruned 8 days after their resetsAt.

### Usage source
CodexBar CLI only: `codexbar --format json --provider <id>`, plus a second separate invocation with `--all-accounts` for providers with `allAccounts: true`.
Binary: env `CODEXBAR_PATH`, else `/opt/homebrew/bin/codexbar`, `/usr/local/bin/codexbar`, PATH.
**Read-only launch (mandatory):** every CodexBar invocation runs as `/usr/bin/sandbox-exec -p <profile> codexbar ...` with `file-write*` denied under `~/.config/codexbar`, `~/.codexbar`, `~/.claude`, `~/.codex`, `~/.gemini`, `~/.cursor`, `~/.grok` and `~/Library/Keychains` (real paths), and with env `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1`. No sandbox, no run (fail-closed).
A reading is `fresh` only with positive evidence: the invocation exited 0 (or only benign all-accounts errors), the entry is not marked cached/stale (`stale`, `cached`, `isStale`, source containing `cache` or `codexbar-app`), `updatedAt` is present, not more than 5 min in the future and at most 15 min old, and any `ageSeconds` is at most 15 min.
Accounts with no valid email and no valid org id get `accountId: "unidentified"`: shown, never alerted. Keys with resetsAt `none` are never pruned (such a window alerts once).
Only providers with `enabled` (default true) are fetched. Each invocation runs in parallel with its own 20 s timeout and its own error. An `--all-accounts` error containing "does not support token accounts" or "No token accounts configured" is benign and ignored.
Real output shapes (redacted) are in `Tests/KairoCoreTests/Fixtures/codexbar/` (see its README).
Fake binary for tests and UI work: `scripts/fake-codexbar` (set `CODEXBAR_PATH` to it and `FAKE_CODEXBAR_DIR` to a folder of `<provider>.json` / `<provider>-all.json`, optional `<provider>[-all].sleep` seconds and `.exit` code). v1.4: `fake-codexbar cost --provider <p>` serves `cost-<p>.json`, or `cost-<p>-<basename of CLAUDE_CONFIG_DIR>.json` when that exists (e.g. `cost-claude-.claude-b.json`); a missing file gives CodexBar's "cost is only supported for ..." error, exit 1.

## 3b. Cost history (v1.4)

`CostMonitor` runs `codexbar cost --provider <p> --format json --days <costDays>` for `claude`, `codex`, `cursor` and (v1.5) `antigravity`, every `costRefreshSeconds` (v1.8: from `history.refreshMinutes`, default 60 min; it scans logs), with its own timeout per invocation (`costTimeoutSeconds`, default 120). It never runs inside the usage refresh, so a slow scan cannot delay an alert. Other enabled providers (Grok) get a `noHistory` series and codexbar is not run for them.

Same read-only sandbox as section 3 (Antigravity reads its login under `~/.gemini`, which stays write-denied), with one addition for cost runs only: writes are allowed under `~/Library/Caches/CodexBar/cost-usage` and `~/Library/Caches/CodexBar/model-pricing`, CodexBar's own scan and price caches (without them `codexbar cost` fails with "The file couldn't be saved"). Every `~/.claude*` directory is write-denied (usage and cost runs).

**Claude attribution.** Config dirs: `config.claudeConfigDirs`, else `~/.claude` plus every `~/.claude-*` dir with a `projects/` folder. Each dir's account is read from one field, `oauthAccount.emailAddress`, of `~/.claude.json` (for `~/.claude`) or `<dir>/.claude.json`. Then:
- one dir: ONE combined series (`attribution "combined"`, `accountId null`). No splitting, no estimates.
- several dirs: one codexbar run per dir with `CLAUDE_CONFIG_DIR=<dir>`, summed per account (`attribution "account"`). A dir whose account cannot be read is its own series (`attribution "unattributed"`), never merged into an account.
- any failed run fails that account's whole series (no partial sums).
Codex and Cursor are one combined series each (their logs are not split by account).

DailyUsage:
```json
{"provider":"claude","accountId":"work@example.com","date":"2026-12-06","totalTokens":128700974,"inputTokens":120,
 "outputTokens":402211,"cacheReadTokens":126900000,"cacheCreationTokens":1398643,"costUSD":49.17}
```
v1.5 adds `"pricing"`: `priced` (every model priced, or a zero-filled day without usage), `partial` (some models unpriced, e.g. a model `models.dev` does not know: `costUSD` is a lower bound), `unpriced` (tokens but no price: `costUSD` is `null`; a `totalCost` of 0 with only unpriced models is also `null`). **Unpriced days are tokens-only, never $0.** CostSeries adds `costIsPartial` (any day with usage not fully priced; `totalCostUSD` is then a lower bound or null). Prices are CodexBar's list-price estimates from `models.dev`, cached in `~/Library/Caches/CodexBar/model-pricing`; cost runs work offline from that cache (checked 2026-12-07 with network denied), and CodexBar may refresh it over the network.
A run with no history at all (`historyCoverageIsEstablished: false` and no `daily` rows, e.g. Antigravity never used) gives `state "noHistory"`, not a week of zeros.
`date` is CodexBar's local day `YYYY-MM-DD`. Token fields are integers >= 0 (missing -> 0; Codex has no `cacheCreationTokens`). `costUSD` is CodexBar's list-price estimate, `null` when unpriced. Only JSON numbers are accepted. Days without usage inside the range are present with zeros.

CostSeries (one chart):
```json
{"provider":"claude","accountId":"work@example.com","label":"Claude Work","state":"ok","attribution":"account",
 "days":[ DailyUsage, ... ],"fetchedAt":"2026-12-07T17:19:35Z","errorMessage":null,"sources":[".claude-b",".claude-sinistter"],
 "totalCostUSD":318.68,"totalTokens":920956219}
```
| `state` | meaning | UI |
|---|---|---|
| `ok` | `days` holds the last `costDays` days, zero-filled | chart |
| `noHistory` | provider has no local cost history (Grok). Not an error. `days` empty | explicit "no history" state, never an empty chart |
| `error` | this run failed; `days` = last good days if any (with their old `fetchedAt`), `errorMessage` redacted | last chart dimmed + error, or error alone |

Saved in `<AppSupport>/cost.json` (0600, atomic): `{"version":1,"series":[CostSeries],"lastRefresh":ISO8601}`. Labels: `config.labels` by email (`"Claude Work"`), else `"Claude (<local part>)"` when there are several accounts.

## 4. Socket protocol

- Path: `<AppSupport>/kairo.sock`, Unix domain stream socket, mode 0600, created by KairoApp.
- Framing: one UTF-8 JSON object per line, LF-terminated, max 64 KiB per request line; ack lines may be up to 1 MiB (v1.4, cost history). Unterminated frames get no reply. `v` other than 1: `ok:false`.
- The app only ever unlinks a stale path that is a socket owned by the user; a regular file at the path makes startup fail.
- Per connection: the client sends one request line, the server writes one ack line, then closes.
- The server must ack within 200 ms of receiving a line. Work happens after the ack.

Requests:
```json
{"v":1,"op":"event","event":{ PetEvent }}
{"v":1,"op":"status"}
{"v":1,"op":"usage"}
{"v":1,"op":"cost"}
{"v":1,"op":"pomodoro","pomodoro":{"action":"start|stop|status","workMinutes":25,"breakMinutes":5}}
{"v":1,"op":"calendar"}
{"v":1,"op":"ping"}
{"v":1,"op":"show"}                    (v1.7: show the pet and open the panel; ack {"ok":true,"op":"show"})
```

Ack (always a single line):
```json
{"v":1,"ok":true,"op":"event","id":"<event id>","duplicate":false}
{"v":1,"ok":true,"op":"status","status":{"version":"0.1.0","pid":123,"uptimeSeconds":42,"lastRefresh":"2026-12-07T15:32:20Z","accounts":4,"threshold":90,"sprites":{"skin":"atlas","state":"loaded","name":"Ember","reason":null}}}
{"v":1,"ok":true,"op":"usage","readings":[ UsageReading, ... ]}
{"v":1,"ok":true,"op":"cost","cost":[ CostSeries, ... ],"costRefreshedAt":"2026-12-07T17:19:35Z"}
{"v":1,"ok":true,"op":"pomodoro","pomodoro":{"running":true,"phase":"work","endsAt":"...","remainingSeconds":1499,"workMinutes":25,"breakMinutes":5,"completedWork":0}}
{"v":1,"ok":true,"op":"calendar","calendar":{"enabled":true,"authorization":"fullAccess","reminderMinutes":[15,5],"upcoming":[ CalendarEvent ],"lastCheck":"..."}}
{"v":1,"ok":true,"op":"ping"}
{"v":1,"ok":false,"error":"bad request: missing title"}
```
`status.sprites` (v1.6, optional): `skin` `builtin|atlas`, `state` `builtin|loading|loaded|failed|timedOut`, `name`, `reason` (no file contents, basenames only). The atlas loads off the main thread with a 3 s limit; on failure the built-in dragon stays. `kairo status` prints it as one line.
Unknown `op` or invalid event: `ok:false` with a short error. The server never closes without a line unless the client sent nothing within 2 s.

## 5. `kairo` CLI

```
kairo notify --title TEXT [--body TEXT] [--source NAME] [--type TYPE] [--anim ANIM]
           [--priority low|normal|high] [--dedupe-key KEY] [--ttl SECONDS] [--id UUID]
kairo status [--json]
kairo usage --json
kairo cost [--json]
kairo pomodoro start [WORK] [BREAK]     (v1.6; minutes, also work=50 break=10; defaults from config)
kairo pomodoro stop
kairo pomodoro status [--json]
kairo calendar [--json]
kairo panel [--json]                  (v1.8) the tabbed panel's model; needs the app
kairo stats [--json]                  (v1.8) memory, CPU, codexbar runs, scan times, live child groups
kairo --help
```
Defaults: `--source cli`, `--type notify`, `--anim alert`, `--priority normal`, `--body ""`.
`--source` must be one of `claude|codex|github|railway|usage|cli` (v1.3); anything else prints a warning on stderr and is sent as `cli`. `--dedupe-key KEY` and `--ttl SECONDS` set `dedupeKey` / `ttlSeconds`.
- Connect timeout 500 ms; the whole exchange is capped at 1 s. **Exit code is always 0**, for bad flags too (message on stderr).
- App not running (no socket, refused, timeout): `notify` spawns `/usr/bin/osascript -e 'display notification "<body>" with title "Kairo: <title>"'` detached and exits without waiting. Strings escaped for AppleScript.
- `status`: prints `Kairo: running ...` or `Kairo: not running`. `--json` prints the status object or `{"running":false}`.
- `usage --json`: prints `{"running":true,"readings":[...]}`; if the app is down, reads `state.json` and prints `{"running":false,"readings":[...]}` with every reading's freshness set to `stale`. Never runs codexbar itself.
- Test hook: if env `KAIRO_FALLBACK_LOG` is set, the osascript fallback appends the script line to that file instead of running it.

## 5b. Producers (Phase 2, v1.3)

Every producer is a small script in `producers/` that calls `kairo notify` and nothing else that writes. It must
exit 0 fast, never block its caller (Claude Code hooks, Codex notify, cron/launchd you install), and never print
secrets. Tokens come from existing CLIs (`gh`, `railway`) at run time, never from files in this repo.

| Producer | Trigger | source | type | anim | priority | dedupeKey | ttl |
|---|---|---|---|---|---|---|---|
| `producers/claude-code-hooks/on-event.py` | Claude Code `Stop` hook | `claude` | `agent.done` | `celebrate` | `normal` | `claude:<session_id>:stop` | 600 |
| same script | Claude Code `Notification` hook (needs input / permission) | `claude` | `agent.waiting` | `alert` | `high` | `claude:<session_id>:waiting:<minute>` | 900 |
| `producers/codex-done/on-done.py` | Codex `notify` program, event `agent-turn-complete` | `codex` | `agent.done` | `celebrate` | `normal` | `codex:<turn-id>` | 600 |
| `producers/gh-watch/gh-watch.py` | polled with `gh` (you schedule it) | `github` | `ci.result` | `celebrate` on success, `alert` on failure | `normal`, `high` on failure | `github:<owner/repo>#<pr>:<head sha>:checks` | 86400 |
| same script | review requested from you | `github` | `review.requested` | `alert` | `normal` | `github:<owner/repo>#<pr>:review` | 86400 |
| `producers/railway-watch` (not built: needs Sunny's Railway login decision) | polled with `railway` CLI (you schedule it) | `railway` | `deploy.result` | `celebrate` on success, `alert` on failure | `normal`, `high` on failure | `railway:<service>:<deployment id>` | 86400 |
| (inside KairoApp) | usage refresh | `usage` | `usage.alert` | `roar` | `high` | see section 2 | 3600 |

- Titles name the project, bodies say what happened in one line: `example: PR #12 checks passed`.
- Pollers keep their own "already seen" state only under `<AppSupport>/producers/` (JSON, atomic, 0600). The
  `dedupeKey` is the second line of defense.
- Install snippets (Claude Code hooks JSON, Codex `notify` line, a launchd plist or cron line) go in
  `producers/README.md`. Sunny applies them; no agent edits `~/.claude/settings.json`, `~/.codex/config.toml`, or launchd.
- Test hook: `KAIRO_BIN` (old name `PET_BIN`) env overrides the `kairo` path producers call (default: `kairo` on PATH, else the repo's `.build/release/pet`).

## 6. Files in Application Support

`AppSupport` = `~/Library/Application Support/Kairo/`, or env `KAIRO_HOME` (tests, dev). Directory mode 0700, files written by the app 0600.
Dev-only env: `KAIRO_CLAUDE_HOME` (v1.4: home to discover Claude config dirs in; when `KAIRO_HOME` is set without it, discovery is off so dev and test runs never read the real logins), `KAIRO_RESOURCES_DIR` (folder with `sprites/` and `sounds/`, UI lane), `CODEXBAR_PATH`, `FAKE_CODEXBAR_DIR`, `FAKE_CODEXBAR_FRESH`, `KAIRO_FALLBACK_LOG`.
UI-only preferences (pet position, mute) live in UserDefaults, not AppSupport.

```
AppSupport/
  kairo.sock        socket (KairoApp)
  config.json     user config; KairoApp writes a default only if missing, never overwrites
  state.json      KairoApp state, atomic write (temp file in same dir + rename)
  cost.json       v1.4 cost history (section 3b), atomic, 0600
  pomodoro.json   v1.6 running timer (section 10); absent = stopped. 0600, atomic
  calendar.json   v1.6 reminder ledger (section 11): occurrence keys + minutes -> fired time. No titles. 0600, atomic
  logs/kairo.log   one line per accepted socket event: time, id, source, type, anim, priority, duplicate.
                      No title or body. 0600, rotated at 1 MB to kairo.log.1
```

config.json (every key optional):
```json
{
  "threshold": 90,
  "refreshSeconds": 300,
  "fetchTimeoutSeconds": 20,
  "alertSound": "Glass",
  "costRefreshSeconds": 900,
  "costDays": 30,
  "history": {"refreshMinutes": 60},
  "costTimeoutSeconds": 120,
  "claudeConfigDirs": ["~/.claude", "~/.claude-b"],
  "pomodoro": {"work": 25, "break": 5},
  "calendar": {"enabled": true, "reminderMinutes": [15, 5]},
  "idle": {"minutes": 10},
  "labels": { "personal@example.com": "Personal", "work@example.com": "Work" },
  "providers": [
    {"id": "claude", "allAccounts": true},
    {"id": "codex",  "allAccounts": true},
    {"id": "grok",   "allAccounts": true},
    {"id": "antigravity", "singleAccount": true},
    {"id": "cursor", "allAccounts": true, "enabled": false},
    {"id": "gemini", "enabled": false},
    {"id": "devin",  "enabled": false}
  ]
}
```

state.json:
```json
{
  "version": 1,
  "firedAlerts": { "claude|work@example.com|5h|2026-12-07T17:00Z": "2026-12-07T15:32:20Z" },
  "lastGood": [ UsageReading, ... ],
  "lastRefresh": "2026-12-07T15:32:20Z"
}
```
`costRefreshSeconds` (min 300; overrides `history.refreshMinutes` when set), `costDays` (1 to 31, v1.8 default 30), v1.8 `history.refreshMinutes` (5 to 1440, default 60), `costTimeoutSeconds` (10 to 300), `claudeConfigDirs` (v1.4, optional; omit for auto-discovery): see section 3b.
v1.6: `pomodoro.work` 1 to 180 and `pomodoro.break` 1 to 60 (minutes, clamped); `calendar.enabled` (default true); `calendar.reminderMinutes` 1 to 240, unique, at most 5, sorted descending (default [15, 5]); `idle.minutes` 1 to 240 (default 10; passed to the UI, which detects idle itself).
`alertSound` (v1.3, optional): macOS system sound name played for `priority: high` events, or `"none"`. Read at app start.
A corrupt state.json is renamed to `state.json.corrupt` and the app starts empty. Nothing is ever written to `~/.claude`, `~/.codex`, `~/.gemini`, `~/.codexbar` or the Keychain.

## 7. Sprites and sound

```
Sources/KairoApp/Resources/
  sprites/<state>/NN.png     state = idle|alert|roar|celebrate|sleep|wake (same names as PetEvent.anim)
  sounds/roar.wav
```
- `NN` = two-digit frame number from `00`, contiguous. At least 1 frame per state; idle needs at least 4.
- PNG, 256x256, RGBA, transparent background, the dragon centered with its feet on y = 232.
- Playback 8 fps. `idle` and `sleep` loop; `alert`, `roar`, `celebrate`, `wake` play once, then go back to `idle`.
- `roar.wav`: 16-bit PCM mono 44.1 kHz, at most 2 s, peak at or below -1 dBFS.
- The bundled fallback uses artwork generated by the project. A personal skin can be selected by `<AppSupport>/sprite-atlas.json`, which describes a local image grid and maps each state to its original frames. The app reads and slices the image in memory. Personal skin images stay outside the app bundle.

## 8. In-app event flow (KairoApp)

`PetServer (socket) -> EventBus -> PetController -> pet window (anim + bubble) / panel`
`UsageMonitor (timer) -> readings -> panel; alert batch -> one PetEvent usage.alert -> EventBus`
The app is the only writer of `state.json` and the only listener on `kairo.sock`.

## 10. Pomodoro (v1.6)

`PomodoroMonitor` in KairoCore owns the timer; the app runs it, `kairo pomodoro` drives it over the socket (op `pomodoro`). Start: work phase of `work` minutes (CLI value, else `config.pomodoro.work`), then a `break`, alternating until `stop`. State is saved in `pomodoro.json` on every change, so a restart resumes it. With the app down, `kairo pomodoro status` reads the file; `start`/`stop` print "not running" and change nothing.
Events, one per phase end: `{"type":"pomodoro.tick","source":"cli","title":"Pomodoro: break time" | "Pomodoro: back to work","anim":"alert","priority":"high","dedupeKey":"pomodoro:<session start ms>:<completed work>:work-end|break-end","ttlSeconds":3600}`. Priority high = the UI's alert sound (Glass), anim alert = never roar. A phase that ended more than 120 s ago (app was down) is rolled forward silently. The UI gets `{running, phase, endsAt, ...}` on start, each phase change, stop, and once at launch.

## 11. Calendar: next event and reminders (v1.6)

`NextEventMonitor` in KairoCore, EventKit, **read-only** (authorization, `predicateForEvents`, `events(matching:)`; never saves or removes). Every 30 s, if `calendar.enabled`: non-all-day events starting in the next 12 h, all calendars. Reminders at each `calendar.reminderMinutes` before start, **once per occurrence** (dedupe key = event id + start time): `{"type":"calendar.next","source":"calendar","title":"In 15 min: <event title>","body":"HH:mm to HH:mm","anim":"alert","priority":"normal" (15) | "high" (<= 5 min),"dedupeKey":"calendar:<event id>:<start epoch s>:<minutes>","ttlSeconds":3600}`. Only the closest due reminder fires; a reminder whose time passed while the app was down is not sent late. The ledger (`calendar.json`) holds ids, start times and minutes only, pruned 2 days after start. Event titles never go to logs or files; they are shown by the pet and returned on the local socket (op `calendar`). The UI gets the next event `{title, startsAt, endsAt}` or null.
**Permission.** EventKit needs `NSCalendarsFullAccessUsageDescription` in the app's Info.plist; the bare `.build/release/KairoApp` has none, so it reports `authorization "noUsageString"` and never asks (asking without it would crash). `scripts/make-app` builds `dist/Kairo.app` (bundle id `local.agentpet.app`, ad-hoc signed, LSUIElement, usage string) for that. `authorization`: `notDetermined | denied | restricted | writeOnly | fullAccess | noUsageString`; only `fullAccess` reads events. The app asks once per launch when not determined.

## 12. App bundle and install (v1.7, v0.1.1; names updated by section 13)

- **`scripts/make-app`** builds `dist/Kairo.app`:
  - bundle id `com.sunnybagal.kairo`, LSUIElement, LSMultipleInstancesProhibited, calendar usage strings;
  - `CFBundleShortVersionString` from the git tag (`v0.1.1` -> `0.1.1`), `CFBundleVersion` = commit count;
  - `Contents/MacOS/{KairoApp,kairo}` plus a relative `pet` symlink to `kairo` (one release), `Contents/Resources/Kairo_KairoApp.bundle` (sprites, sounds), `Contents/Resources/producers`;
  - ad-hoc signed, inner `kairo` first.
  Nothing at runtime refers to the repo or `.build`.
- **`scripts/install-app`**:
  - quits the installed app (by bundle id), replaces `~/Applications/Kairo.app` and removes the `dist` copy;
  - links `~/.local/bin/kairo` and `~/.local/bin/pet` to `Contents/MacOS/kairo` (an existing non-symlink file is left alone), then relaunches.
  No sudo, never `/Applications`, never another app.
- **Version:** `kairoVersion` is the bundle's short version, else the source default.
- **codexbar lookup:** `CODEXBAR_PATH` (dev and tests), then `codexbarPath` in config.json, then PATH, then `/opt/homebrew/bin/codexbar`, `/usr/local/bin/codexbar`. Resolved on every run.
- **Single instance:**
  - Launching again while it runs gives a LaunchServices reopen, so the app shows the pet and opens the panel.
  - A second process (for example a dev binary) sends op `show` to the running pet and quits before creating any UI.
- **Launch at Login:** `SMAppService.mainApp`, toggled from the menu bar item only. Off by default. Unavailable (greyed out) outside Kairo.app.
- **Producers:** `PET_BIN`, then `~/.local/bin/kairo`, then `kairo` on PATH. Never a `.build` path. The snippets run the bundled copies with `python3 -B`, so no `__pycache__` is written into the signed app.

## 13. Rename to Kairo (v0.1.2)

AgentPet is now **Kairo**. Contract shapes (PetEvent, UsageReading, CostSeries, socket ops, flags) are unchanged; this section only renames. Swift type names (`PetPaths`, `PetEvent`, `PetController`, ...) stay as they are.

| What | AgentPet (up to v0.1.1) | Kairo (v0.1.2) |
|---|---|---|
| App | `~/Applications/AgentPet.app`, bundle id `com.sunnybagal.agentpet` | `~/Applications/Kairo.app`, bundle id `com.sunnybagal.kairo`, display name Kairo |
| Swift products / targets | `PetCore`, `PetApp`, `pet`, `PetCoreTests`, `PetAppTests` | `KairoCore`, `KairoApp`, `kairo`, `KairoCoreTests`, `KairoAppTests` |
| Resource bundle | `AgentPet_PetApp.bundle` | `Kairo_KairoApp.bundle` |
| CLI | `pet`, `~/.local/bin/pet` | `kairo`, `~/.local/bin/kairo`. `pet` stays as an alias for one release: `Contents/MacOS/pet` is a relative symlink to `kairo`, and install-app links `~/.local/bin/pet` too |
| Data folder | `~/Library/Application Support/AgentPet` | `~/Library/Application Support/Kairo` |
| Socket | `<data>/pet.sock` | `<data>/kairo.sock` |
| Event log | `logs/agentpet.log` | `logs/kairo.log` |
| Env vars | `AGENTPET_HOME`, `_CLAUDE_HOME`, `_FALLBACK_LOG`, `_TIMING_FILE`, `_RESOURCES_DIR`, `_VERSION` | `KAIRO_*` with the same suffixes, read first; the `AGENTPET_*` names still work for one release (`KairoEnv.value`) |
| Producers binary | `PET_BIN` | `KAIRO_BIN`, then `PET_BIN`; then `~/.local/bin/kairo`, `~/.local/bin/pet`, `kairo` / `pet` on PATH |
| gh-watch launchd label | `com.agentpet.gh-watch` | `com.kairo.gh-watch` (unload the old one by hand if it was installed) |
| UserDefaults keys | `AgentPet.*` in the old app's domain | `Kairo.*` in the new domain: pet position, mute, chart metric, hidden and paused start fresh |

**Migration** (`LegacyMigration`, KairoCore). At the top of app launch, before the single-instance check and before anything reads the paths, and only without a `KAIRO_HOME` / `AGENTPET_HOME` override:
- runs only if the Kairo folder has no `config.json` and no `.migrated-from-agentpet` marker, and the AgentPet folder exists;
- copies every regular file and subfolder (config, state, cost, pomodoro, calendar, `sprite-atlas.json`, `logs/`, `producers/`), never sockets or symlinks, never over an existing Kairo file; files keep their owner mode bits, folders are 0700;
- byte-compares each copy; on any failure it removes only what it created and the app starts on defaults (logged);
- writes `.migrated-from-agentpet` (ISO timestamp only);
- **never writes to, moves or deletes anything in the AgentPet folder.**

**Upgrade window.** `kairo` uses `<Kairo>/kairo.sock`. Only if that file does not exist (an instant failure, so the 1 s budget holds) and no home override is set, it sends to `<AgentPet>/pet.sock` instead, so an AgentPet still running gets events while you upgrade.

**install-app** quits both apps (bundle ids `com.sunnybagal.kairo` and `com.sunnybagal.agentpet`), installs `~/Applications/Kairo.app`, removes exactly `~/Applications/AgentPet.app` (exact-path guard; the AgentPet data folder is kept), and links `~/.local/bin/kairo` and `~/.local/bin/pet`.

**Re-grant after the rename** (new bundle id): Calendar access, Launch at Login (an AgentPet login item belongs to the old app; remove it in System Settings > General > Login Items), and any Downloads access the personal sprite skin needed.

## 14. v0.2 data layer: tabbed panel, pace, stats, process hygiene (v1.8)

Everything is additive; v1.7 clients keep working.

**14.1 New fields.**
- `UsageReading.plan` (string or null): CodexBar's `loginMethod`, else `planObservation.rawPlan` ("Pro", "plus", "SuperGrok"); validated like titles.
- `UsageReading.windowMinutes` (int or null, derived, always encoded, ignored on decode): from `windowKind` ("5h" 300, "weekly" 10080, "<n>d", "<n>h", "<n>m", any "-group" suffix ignored); null for slots, billing and error rows.
- `DailyUsage.models`: `[{name, totalTokens, costUSD|null}]` from CodexBar's `modelBreakdowns` (merged by name when days are summed). Empty when absent; a pre-v1.8 cost.json decodes with `[]`.

**14.2 Pace** (`PaceMath`). L = windowMinutes, start = resetsAt - L, elapsed = clamp((now - start) / L, 0, 1), used = usedPercent / 100.
- used > elapsed: deficit, N = round((used - elapsed) * 100); rate = used / max(elapsed seconds, 60 s); runs out at now + (1 - used) / rate. Text `"N% in deficit · Runs out in <d h | h m | m>"` if that is before resetsAt, `"... · Runs out now"` at 100 %, else `"N% in deficit · Lasts until reset"`.
- otherwise reserve, N = round((elapsed - used) * 100), `"N% in reserve · Lasts until reset"`.
- No pace (null) without usedPercent, windowMinutes or resetsAt, or when now >= resetsAt.
- Reset text: `"Resets in 4h 50m"`, `"Resets in 12m"`, `"Resets in 2d 3h"` (floored), `"Resets now"` under a minute. Updated text: `"Updated just now"` (< 1 min), `"Updated N min ago"`, `"Updated N h ago"`, `"Updated N d ago"`.

**14.3 Panel model** (`PanelBuilder`, pure; op `panel`, `kairo panel [--json]`). `PanelModel {generatedAt, tabs, overview, providers, calendar}`.
- Tabs: Overview, one per enabled provider (config order), Calendar. Each tab has a letter `badge` or an SF Symbol and an `accent` colour (#RRGGBB, our own palette, not brand logos).
- `ProviderPage {provider, name, accent, accounts, sharedHistory, errorMessage}`. Claude: Personal then Work (switch), then other accounts; grouping, "not set up" and history placement exactly as in v1.4/v1.5 (a combined Claude series is one shared block "Claude (both accounts combined)" and per-account series are not shown again; unattributed logs and per-account series without a card get their own labelled block).
- `AccountPage {label, displayName, accountId, plan, updated, fetchedAt, freshness, problem, notSetUp, noData, labelAssumed, windows, history, historyIsShared}`.
- `WindowLine {kind, title, windowMinutes, usedPercent, leftPercent, resetsAt, resetText, pace, freshness, errorMessage, detail, isBilling}`; order: slot primary, secondary, tertiary, then 5-hour kinds, weekly kinds, others, billing; data order within a group.
- `HistoryBlock {title, state, attribution, errorMessage, fetchedAt, days, stats, recentWindows, topModel}`:
  - `days`: the 30 local days ending today; days before the series' first day are `missing` (unknown, not zero).
  - `stats` (`StatsGrid`): `todayCostUSD`, `todayTokens`, `cost30dUSD` (+ `cost30dPartial`), `tokens30d`, `requests30d`. A field is null when the data does not have it, **never a fake 0**: costs sum only priced days that had usage; usage with no priced day gives null; `requests30d` is always null (CodexBar's cost JSON has no request count).
  - `recentWindows`: four 7-day windows ending today ("This week", "Last week", "2 weeks ago", "3 weeks ago") with cost (same rule), tokens and `partial` (a day missing, unpriced or partly priced).
  - `topModel`: over the same 30 days (never future days): the model with the most priced cost, else the most tokens (footnote says which); null without breakdowns.
- `OverviewRow {tab, accountKey, label, fiveHourPercent, weeklyPercent, worstPace, freshness, notSetUp}`: 5-hour / weekly by windowMinutes 300 / 10080 (highest), worst pace = largest deficit, else smallest reserve.
- `calendar`: see 14.5.

**14.4 History cadence.** `costDays` default 30 (was 7). New `history.refreshMinutes` (default **60**, 5...1440); the v1.4 key `costRefreshSeconds` still wins when present. Measured on Sunny's Mac 2026-12-08: one 30-day `codexbar cost --provider claude` run (two Claude config dirs, read-only sandbox) took 4.7 s and 4.8 s, over the 2 s budget, hence 60. Scans never overlap: `CostMonitor.refresh()` is actor-isolated and returns at once while one runs (timer and manual refresh share it).

**14.5 Calendar tab** (`CalendarTabBuilder`; `NextEventMonitor` reads the current month through the next 7 days on each 30 s check, read-only). `CalendarTab {state: ok|off|noPermission|noUsageString, help, month, today, nextDays}`. `month`: title, weekday initials from the locale's first weekday, weeks of 7 cells (null padding), each day with `isToday` and its events (timed and all-day; all-day ends are exclusive). `today`: that day's events; `nextDays`: the following 7 days that have events. Due reminders are sent before the panel's next-event update (a slow UI callback never delays a reminder). Titles stay in memory and on the local socket, never in files or logs.

**14.6 Stats** (op `stats`, `kairo stats [--json]`). `AppStats {memoryBytes, memoryMeasure: "phys_footprint", cpuSeconds (getrusage user + sys), uptimeSeconds, codexbarRuns, lastUsageScanSeconds, lastCostScanSeconds, liveChildGroups}`.

**14.7 Process hygiene** (`ProcessRunner`). Every child is spawned with `posix_spawn` as the leader of its own process group (`POSIX_SPAWN_SETPGROUP`), with only stdin (/dev/null), stdout and stderr inherited (`POSIX_SPAWN_CLOEXEC_DEFAULT`) and a clean signal state (`SETSIGMASK` empty, `SETSIGDEF`; GCD threads block signals and the mask would otherwise be inherited). On timeout, and after a normal exit that leaves helpers behind, the whole group gets SIGTERM, then SIGKILL after 1 s. Checked live: a logged-out Antigravity run (empty HOME) hung, timed out after 4 s, and left 0 codexbar processes.

**14.8 Single instance.** The app holds an exclusive `flock` on `<data>/kairo.lock` for its lifetime, taken after the migration and before anything else. A second launch that cannot get it asks the running one to `show` and quits. (Probing the socket alone let two near-simultaneous launches both stay up.)

## 9. Secrets
No tokens, cookies, or real emails in logs, fixtures, tests, or commits. Fixtures use `personal@example.com` and `work@example.com`.
