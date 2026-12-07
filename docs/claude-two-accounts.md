# Add a second Claude account (Claude Work) to CodexBar

AgentPet only reads CodexBar. To see Claude Work, CodexBar itself must know the second account.
You make these edits yourself. AgentPet and its agents never write to the CodexBar config.

## Sources
I checked the steps against these CodexBar docs (steipete/CodexBar, branch `main`), read on 2026-12-07:
- `docs/claude.md` (last commit 2026-12-06, `d5eb6b5`): "Claude token accounts accept either `sessionKey` cookies or OAuth access tokens (`sk-ant-oat...`)"; "Multi-account manual tokens: add entries to `~/.codexbar/config.json` (`tokenAccounts`) and set Claude cookies to Manual"; "Preferences → Providers → Claude → Cookie source (Automatic or Manual)".
- `docs/configuration.md`: config file location and precedence, the `tokenAccounts` shape, `cookieSource`, and "Manual cookies are secrets ... leave its permissions at `0600`".
- `docs/cli.md`: "`--account <label>` / `--account-index <n>` / `--all-accounts` (token accounts from config ...; requires a single provider)".
- `codexbar config --help` from the installed CodexBar 0.85.0.

## Which file
`configuration.md` uses the first of these that applies: `$CODEXBAR_CONFIG`, then `$XDG_CONFIG_HOME/codexbar/config.json`, then **`~/.config/codexbar/config.json`** (default), then `~/.codexbar/config.json` (legacy, only if no XDG config exists).
**On this Mac the live file is `~/.config/codexbar/config.json`** (it exists with mode 600; `~/.codexbar/config.json` does not exist). `claude.md` still names the legacy path, but edit the `~/.config` one.

## Do not use `codexbar config set-cookie --provider claude`
That command writes the provider-level `cookieHeader` and switches Claude to manual for the whole provider. Your current Claude account (Personal) is read automatically today. `set-cookie` with the Work cookie would replace that account, not add a second one.

## Steps

1. **Quit CodexBar** (menu bar → Quit). The app and CLI share the file, and the app may rewrite it while you edit.

2. **Back up the config**:
   ```sh
   cp -p ~/.config/codexbar/config.json ~/.config/codexbar/config.json.bak-$(date +%Y%m%d)
   ```

3. **Get the Work account's claude.ai session cookie.** In a browser profile signed in to the Work account, open claude.ai. Open DevTools → Network, click any request to `claude.ai`, and copy the request header named `Cookie` (or just its `sessionKey=sk-ant-...` part).
   `claude.md`: "Cookie name required: `sessionKey` (value prefix `sk-ant-...`)". Treat the value as a password. Don't paste it into chats, issues, or this repo.
   An OAuth token (`sk-ant-oat...`) also works if it has the `user:profile` scope. `claude setup-token` tokens do not ("not a usage-scope recovery step").

4. **Add a `tokenAccounts` entry to the `claude` provider object** in `~/.config/codexbar/config.json`. The shape comes from `configuration.md` (provider-level `tokenAccounts` with `version`, `activeIndex`, `accounts[]`). The docs give no Claude-specific example, so this applies the generic shape to the Claude entry:
   ```json
   {
     "id": "claude",
     "...": "keep every existing key of the claude entry as it is",
     "tokenAccounts": {
       "version": 1,
       "activeIndex": 0,
       "accounts": [
         {
           "id": "<new UUID: run uuidgen>",
           "label": "work@yourcompany.com",
           "token": "sessionKey=sk-ant-...",
           "addedAt": <unix seconds: run date +%s>,
           "lastUsed": <same number>
         }
       ]
     }
   }
   ```
   Use the Work email as `label`. `--account <label>` matches on it, and AgentPet maps labels by email.
   If `tokenAccounts` already exists, append to `accounts` instead.

5. **Cookie source.** `claude.md` says to "set Claude cookies to Manual" for manual token accounts: CodexBar → Preferences → Providers → Claude → Cookie source → Manual. This step is the one most likely to affect your Personal account, so do it last and check the result (step 6). If Personal stops showing up, set it back to Automatic. The docs don't say whether a sessionKey token account needs this or whether it already stays "in manual cookie mode" by itself.
   If CodexBar's Settings → Providers → Claude screen has an add-account control, you can use it instead of steps 4 and 5. The docs only describe **Edit** for saved accounts, so I can't confirm that an add-account control exists.

6. **Validate and test** (read-only, no secrets printed):
   ```sh
   codexbar config validate
   codexbar --format json --provider claude                  # Personal must still appear
   codexbar --format json --provider claude --all-accounts   # Work should now appear
   codexbar --format json --provider claude --account work@yourcompany.com
   ```
   `codexbar config dump` redacts secrets unless you pass `--show-secrets`. Don't pass it.

7. **Label it in AgentPet** in `~/Library/Application Support/AgentPet/config.json`:
   ```json
   { "labels": { "personal@yourmail.com": "Personal", "work@yourcompany.com": "Work" } }
   ```
   The next refresh (within 5 min, or Refresh in the panel) shows "Claude Personal" and "Claude Work". AgentPet already runs `--all-accounts` for Claude and merges it with the plain run, so an account that appears in both shows up once.

## Undo
Quit CodexBar, `cp -p` the backup back over `~/.config/codexbar/config.json`, and set Cookie source back to Automatic.

## Not documented by CodexBar (checked, unanswered)
- A Claude-specific `tokenAccounts` example, and whether `label` must be unique.
- Whether Manual cookie source is required for token accounts or only recommended.
- Whether `--account-index` is 0- or 1-based. AgentPet doesn't use it.
