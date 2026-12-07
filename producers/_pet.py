"""Call `kairo notify` (old name `pet`) and return. Never raises. Never prints the payload.

KAIRO_BIN (or PET_BIN) overrides the binary. Otherwise ~/.local/bin/kairo, then
~/.local/bin/pet (both linked by
scripts/install-app to the CLI inside Kairo.app), otherwise `kairo` or `pet` on PATH
(CONTRACTS.md v1.7). Never a .build path: producers work without the repo.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

LOCAL_BIN = Path.home() / ".local" / "bin"


def pet_bin() -> str | None:
    """KAIRO_BIN or PET_BIN, then ~/.local/bin/kairo, ~/.local/bin/pet (old name), then kairo or pet on PATH."""
    for var in ("KAIRO_BIN", "PET_BIN"):
        override = os.environ.get(var, "").strip()
        if override:
            return override
    for name in ("kairo", "pet"):
        candidate = LOCAL_BIN / name
        if os.access(candidate, os.X_OK):
            return str(candidate)
    return shutil.which("kairo") or shutil.which("pet")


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
    """One `kairo notify`. Times out so a stuck binary cannot hold a hook."""
    binary = pet_bin()
    if not binary:
        print("kairo: CLI not found (set KAIRO_BIN)", file=sys.stderr)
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
