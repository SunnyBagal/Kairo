"""Call `pet notify` and return. Never raises. Never prints the payload.

PET_BIN overrides the binary. Otherwise ~/.local/bin/pet (linked by
scripts/install-app to the CLI inside AgentPet.app), otherwise `pet` on PATH
(CONTRACTS.md v1.7). Never a .build path: producers work without the repo.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

LOCAL_PET = Path.home() / ".local" / "bin" / "pet"


def pet_bin() -> str | None:
    override = os.environ.get("PET_BIN", "").strip()
    if override:
        return override
    if os.access(LOCAL_PET, os.X_OK):
        return str(LOCAL_PET)
    return shutil.which("pet")


def notify(
    *,
    title: str,
    body: str,
    source: str,
    type: str,
    anim: str,
    priority: str,
    dedupe_key: str,
    ttl: int,
) -> None:
    """One pet notify. Times out so a stuck binary cannot hold a hook."""
    binary = pet_bin()
    if not binary:
        print("agentpet: pet not found (set PET_BIN)", file=sys.stderr)
        return
    cmd = [
        binary,
        "notify",
        "--title",
        title[:120],
        "--body",
        body[:1000],
        "--source",
        source,
        "--type",
        type,
        "--anim",
        anim,
        "--priority",
        priority,
        "--dedupe-key",
        dedupe_key,
        "--ttl",
        str(ttl),
    ]
    try:
        subprocess.run(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return
