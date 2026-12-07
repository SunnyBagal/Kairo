# Producers

These scripts call `pet notify` and nothing else that writes, except `gh-watch`, which stores poll state under Application Support. They exit 0. They do not print payloads or tokens.

`PET_BIN` overrides the `pet` binary. Otherwise the scripts use `~/.local/bin/pet` (linked by `scripts/install-app`), then `pet` on `PATH`. They never use a `.build` path.

The snippets run the copies bundled in `~/Applications/AgentPet.app/Contents/Resources/producers` (via `python3 -B`, so no `__pycache__` lands inside the signed app). Install the app first with `scripts/install-app`.

Paths match CONTRACTS.md v1.3 section 5b: `producers/claude-code-hooks`, `producers/codex-done`, `producers/gh-watch`, `producers/railway-watch`.

Wire flags match section 5b. Sunny installs the snippets. No agent edits `~/.claude/settings.json`, `~/.codex/config.toml`, or launchd.

## Claude Code hooks

Script: `claude-code-hooks/on-event.py`
Snippet: `claude-code-hooks/settings.snippet.json`

The script ignores which Claude account is logged in. Paste the same snippet for Personal and for Work.

- Stop → source `claude`, type `agent.done`, anim `celebrate`, priority `normal`, dedupe `claude:<session_id>:stop`, ttl 600. Body: `Claude finished in <dir>`.
- Notification, and only the needs-you types in the snippet matcher → source `claude`, type `agent.waiting`, anim `alert`, priority `high`, dedupe `claude:<session_id>:waiting:<UTC minute YYYYMMDDHHMM>`, ttl 900. Body: `Claude needs you in <dir>`.
- `stop_hook_active: true` exits without a notify, so a Stop hook cannot loop.
- Other notification types (`auth_success`, and the rest) are ignored.

A second Stop in the same session inside 10 minutes is swallowed by that dedupe key. Two needs-you events in the same UTC minute share one key. That is the contract.

Install, by hand:

1. Merge `settings.snippet.json` into `~/.claude/settings.json`. Merge the `hooks` object. Do not replace the rest of the file.
2. If Work uses `CLAUDE_CONFIG_DIR`, merge the same snippet into that directory's `settings.json` too.
3. The command is already absolute (`/usr/bin/python3` and this repo). `async` is true and the timeout is 10 seconds, so Claude does not wait on the pet. `pet notify` itself gives up after about a second.

This is not a launchd job.

## Codex notify

Script: `codex-done/on-done.py`
Snippet: `codex-done/notify.snippet.toml`

Codex passes one JSON argument. The script also accepts the same JSON on stdin. It forwards only `type == agent-turn-complete` with a `turn-id`. The body is `Codex finished in <dir>`. The assistant message is not copied.

source `codex`, type `agent.done`, anim `celebrate`, priority `normal`, dedupe `codex:<turn-id>`, ttl 600. A missing turn id does not notify.

`~/.codex/config.toml` already has a top-level `notify` key. Its value was not read. Pasting the snippet replaces that value. Merge it yourself if the current command should stay. Do not let an agent edit `~/.codex`.

The line has to sit before any `[section]` table. v1.3 specifies this `notify` program, not a Codex Stop hook. This is not a launchd job.

## GitHub poller

Script: `gh-watch/gh-watch.py`
Plist template: `gh-watch/com.agentpet.gh-watch.plist`

Uses the `gh` already on this Mac. No token is written. State is `<AppSupport>/producers/gh-watch.json` (or `$AGENTPET_HOME/producers/gh-watch.json`), atomic replace, mode 0600. The directory is mode 0700.

- Open PRs authored by `@me`, up to 100, most recently updated: check rollup on `gh pr view`.
- Open PRs with review requested from `@me`, up to 100, most recently updated.
- The first successful poll records what is already true and does not notify (`seeded`).
- A later checks change notifies once per head sha. Success is celebrate/normal. Failure is alert/high. A failure is reported even if another check is still running. Pending or unknown waits.
- Dedupe `github:<owner/repo>#<pr>:<head sha>:checks`, ttl 86400. A later flip on that same sha is swallowed for a day, including by the poller.
- Review requested: alert/normal, dedupe `github:<owner/repo>#<pr>:review`, ttl 86400. While the request stays in the open set, later polls stay quiet. If it leaves and comes back, the poller sends again; the pet still collapses that inside the ttl.
- A failed `gh` call leaves the state file alone.
- A PR that already shows a finished rollup the first time it is seen is recorded and not announced.

Install, by hand. The template is not loaded.

1. Copy `com.agentpet.gh-watch.plist` to `~/Library/LaunchAgents/com.agentpet.gh-watch.plist`.
2. It already points at the copy inside `~/Applications/AgentPet.app`; nothing to replace.
3. Load it yourself (`launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.agentpet.gh-watch.plist`). Agents do not.

`StartInterval` is 120 seconds. `RunAtLoad` is false. `PATH` includes `/opt/homebrew/bin` so `gh` resolves under launchd.

Cron, if you prefer that to launchd:

```cron
*/2 * * * * PATH=/opt/homebrew/bin:/usr/bin:/bin /usr/bin/python3 -B /Users/sunny/Applications/AgentPet.app/Contents/Resources/producers/gh-watch/gh-watch.py
```

## Railway

No script and no plist. `railway` is not installed here. `railway status` and `railway deployment list` need a stored login or `RAILWAY_TOKEN` / `RAILWAY_API_TOKEN`. Both set at once is an error. I did not install the CLI, run `railway login`, or write a token.

Sunny: may I use a token you export yourself in the environment, and which Railway project and service names are Linea and Recall? Recall's README names the host `recall-production.up.railway.app`. I found no `railway.toml` for Linea or Recall, so I will not guess ids.

When that exists, the watcher would use source `railway`, type `deploy.result`, dedupe `railway:<service>:<deployment id>`, ttl 86400, celebrate/normal on success, alert/high on failure.

## Sample payloads

Artu 1 can fire one canned event through the real `pet` without a Claude, Codex, or GitHub event. These call `pet notify` for real. The ids are the literal `sample`, so repeats inside the ttl come back as duplicates.

```sh
producers/claude-code-hooks/on-event.py --sample
producers/claude-code-hooks/on-event.py --sample waiting
producers/codex-done/on-done.py --sample
producers/gh-watch/gh-watch.py --sample
producers/gh-watch/gh-watch.py --sample failure
producers/gh-watch/gh-watch.py --sample review
```

`gh-watch.py --self-test` checks the rollup diff with fake data. It does not call `gh` or `pet`.

There is no Railway sample script. A hand check of the wire shape is:

```sh
pet notify --title agent-pet --body "agent-pet: sample deploy failed" \
  --source railway --type deploy.result --anim alert --priority high \
  --dedupe-key "railway:sample:sample" --ttl 86400
```
