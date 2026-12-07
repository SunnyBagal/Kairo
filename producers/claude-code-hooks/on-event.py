#!/usr/bin/python3
"""Claude Code Stop and Notification hook. Reads one JSON object on stdin.

Stop  -> "Claude finished in <dir>"
Notification (permission / needs input) -> "Claude needs you in <dir>"

The script does not look at which Claude account is logged in, so the same
hook works for Personal and Work. It never writes settings or prints the
hook payload. Exit 0 always.

CONTRACTS.md v1.3: source claude, dedupe keys
  claude:<session_id>:stop
  claude:<session_id>:waiting:<minute>
"""

from __future__ import annotations

import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from _pet import notify  # noqa: E402

NEEDS_YOU = {
    "permission_prompt",
    "idle_prompt",
    "agent_needs_input",
    "elicitation_dialog",
    "elicitation_url_dialog",
}


def project_name(cwd: str) -> str:
    name = Path(cwd).name if cwd else ""
    return name or "this folder"


def minute_now() -> str:
    return time.strftime("%Y%m%d%H%M", time.gmtime())


def handle(event: dict) -> None:
    if event.get("stop_hook_active") is True:
        return
    name = event.get("hook_event_name") or ""
    session = str(event.get("session_id") or "unknown")
    folder = project_name(str(event.get("cwd") or ""))
    if name == "Stop":
        notify(
            title=folder,
            body=f"Claude finished in {folder}",
            source="claude",
            type="agent.done",
            anim="celebrate",
            priority="normal",
            dedupe_key=f"claude:{session}:stop",
            ttl=600,
        )
        return
    if name == "Notification":
        kind = str(event.get("notification_type") or "")
        if kind not in NEEDS_YOU:
            return
        notify(
            title=folder,
            body=f"Claude needs you in {folder}",
            source="claude",
            type="agent.waiting",
            anim="alert",
            priority="high",
            dedupe_key=f"claude:{session}:waiting:{minute_now()}",
            ttl=900,
        )


def main() -> None:
    if "--sample" in sys.argv:
        # Canned payload for a live-app check. Same handle() path as a real hook.
        if "waiting" in sys.argv:
            handle(
                {
                    "hook_event_name": "Notification",
                    "notification_type": "permission_prompt",
                    "session_id": "sample",
                    "cwd": "/Users/sunny/Projects/agent-pet",
                }
            )
        else:
            handle(
                {
                    "hook_event_name": "Stop",
                    "session_id": "sample",
                    "cwd": "/Users/sunny/Projects/agent-pet",
                }
            )
        return
    raw = sys.stdin.read()
    if not raw.strip():
        return
    try:
        event = json.loads(raw)
    except json.JSONDecodeError:
        return
    if isinstance(event, dict):
        handle(event)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    raise SystemExit(0)
