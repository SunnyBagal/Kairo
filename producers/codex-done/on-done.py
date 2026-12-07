#!/usr/bin/python3
"""Codex `notify` program. Official event: agent-turn-complete.

Codex runs this with one JSON argument (docs: developers.openai.com/codex/hooks
and the config reference `notify` key). Stdin JSON is accepted too, for tests.

Only `agent-turn-complete` is forwarded. The assistant text is not copied
into the pet event.

CONTRACTS.md v1.3: source codex, dedupe key codex:<turn-id>, ttl 600.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from _pet import notify  # noqa: E402


def project_name(cwd: str) -> str:
    name = Path(cwd).name if cwd else ""
    return name or "this folder"


def load_event() -> dict | None:
    for arg in sys.argv[1:]:
        text = arg.strip()
        if text.startswith("{"):
            try:
                value = json.loads(text)
            except json.JSONDecodeError:
                return None
            return value if isinstance(value, dict) else None
    if sys.stdin.isatty():
        return None
    raw = sys.stdin.read()
    if not raw.strip():
        return None
    try:
        value = json.loads(raw)
    except json.JSONDecodeError:
        return None
    return value if isinstance(value, dict) else None


def handle(event: dict) -> None:
    kind = str(event.get("type") or "")
    if kind != "agent-turn-complete":
        return
    turn = str(event.get("turn-id") or event.get("turn_id") or "")
    if not turn:
        return
    folder = project_name(str(event.get("cwd") or ""))
    notify(
        title=folder,
        body=f"Codex finished in {folder}",
        source="codex",
        type="agent.done",
        anim="celebrate",
        priority="normal",
        dedupe_key=f"codex:{turn}",
        ttl=600,
    )


def main() -> None:
    if "--sample" in sys.argv:
        # Canned payload. The assistant text is present on purpose and must not be forwarded.
        handle(
            {
                "type": "agent-turn-complete",
                "turn-id": "sample",
                "cwd": "/Users/sunny/Projects/agent-pet",
                "last-assistant-message": "sample text stays out of the pet body",
            }
        )
        return
    event = load_event()
    if event:
        handle(event)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    raise SystemExit(0)
