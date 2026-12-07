# railway-watch is not installed

Sunny asked: if the Railway CLI needs a stored token, stop and ask.

## What the CLI can do

Railway's docs (checked 2026-12-07) say a logged-in CLI can report deploy status:

- `railway status` prints the linked project and each service's deployment status.
- `railway deployment list` prints recent deployment ids and statuses (`SUCCESS`, `FAILED`, `CRASHED`, `BUILDING`, `DEPLOYING`, and others).

Both commands need an authenticated CLI. Docs:

- `railway login` stores a session credential on this Mac.
- Or set `RAILWAY_TOKEN` (one project) or `RAILWAY_API_TOKEN` (the account). The CLI errors if both are set.
- There is no unauthenticated status command.

`railway` is not on PATH on this Mac (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.railway`, `~/.local`). I did not install it, log in, or write a token.

## What I found about the two apps

- Recall's README names the host `recall-production.up.railway.app`. There is no `railway.toml` in the repo.
- Linea (`~/Projects/linea` and `~/Projects/Linea`) has no `railway.toml` or other Railway project file in the top three levels.

I do not know the Railway project or service ids, so I would be guessing.

## Not done, on purpose

No watcher script. No plist. Nothing under Application Support. CONTRACTS.md v1.3 would have the script call `kairo notify` with source `railway`, type `deploy.result`, dedupe key `railway:<service>:<deployment id>`, ttl 86400, celebrate/normal on success and alert/high on failure.

Ask: may I use a Railway token you already have (you export `RAILWAY_TOKEN` or `RAILWAY_API_TOKEN` yourself), and which project and service names are Linea and Recall? I will not run `railway login` and I will not write the token into the repo or into Application Support.
