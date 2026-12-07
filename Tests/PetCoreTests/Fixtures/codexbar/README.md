CodexBar 0.85.0 output fixtures. All emails and ids are redacted.
- live-*.json: real output captured on Sunny's Mac on 2026-12-07 and redacted by script. Emails map to
  personal@example.com and work@example.com in order of first appearance, so the labels do not reflect real
  account roles. UUIDs map to 00000000-0000-4000-8000-00000000000N.
  `<provider>-all.json` = run with --all-accounts.
- claude.json, codex.json, grok.json, gemini.json, devin.json, unsupported-all.json, no-token-accounts.json: an earlier capture from the same Mac, redacted.
- claude-all.json: SYNTHETIC. Two Claude accounts (personal 73%, work 94%) as --all-accounts would return them.
- grok-billing-only.json: SYNTHETIC. Grok with providerCost but no percent windows.
- demo/: what scripts/fake-codexbar serves by default. Two Claude accounts (Work at 94% on the 5-hour window), Codex, Cursor not logged in (real error), and Grok.
