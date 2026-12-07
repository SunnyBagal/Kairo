"""Run an isolated copy of a built AgentPet.app or Kairo.app on macOS."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def check_bundle(source):
    legacy = source.name == "AgentPet.app"
    binary, commands, home_variable = (
        ("PetApp", ("pet",), "AGENTPET_HOME") if legacy else ("KairoApp", ("kairo", "pet"), "KAIRO_HOME")
    )
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="kairo-bundle-test-") as temp:
        root = Path(temp)
        bundle = root / source.name
        subprocess.run(["/usr/bin/ditto", source, bundle], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", bundle], check=True)
        macos = bundle / "Contents/MacOS"
        data = root / "data"
        data.mkdir()
        (data / "config.json").write_text('{"providers":[],"alertSound":"none","calendar":{"enabled":false}}')
        fake = root / "codexbar"
        fake.write_text("#!/bin/sh\nprintf '[]\\n'\n")
        fake.chmod(0o700)
        env = {**os.environ, home_variable: str(data), "HOME": str(root),
               "CFFIXED_USER_HOME": str(root), "CODEXBAR_PATH": str(fake)}

        def status(command):
            return json.loads(subprocess.check_output([macos / command, "status", "--json"],
                                                      cwd=root, env=env, timeout=2))

        def start():
            return subprocess.Popen([macos / binary], cwd=root, env=env, stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=log, start_new_session=True)

        def stop(process):
            if process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)

        def wait_for_status(process):
            deadline = time.monotonic() + 8
            while process.poll() is None and time.monotonic() < deadline:
                if status(commands[0]).get("pid") == process.pid:
                    return
                time.sleep(0.1)
            raise AssertionError("The packaged app did not answer its bundled command.")

        with (root / "runtime.log").open("w+") as log:
            first = start()
            try:
                wait_for_status(first)
                for command in commands:
                    reply = status(command)
                    assert reply.get("pid") == first.pid and "sprites" in reply, reply
                second = start()
                try:
                    assert second.wait(timeout=4) == 0
                    assert status(commands[0]).get("pid") == first.pid
                finally:
                    stop(second)
            finally:
                stop(first)

            double_starts = 0
            for _ in range(12):
                (data / ("pet.sock" if legacy else "kairo.sock")).unlink(missing_ok=True)
                pair = [start(), start()]
                try:
                    deadline = time.monotonic() + 1.5
                    while all(p.poll() is None for p in pair) and time.monotonic() < deadline:
                        time.sleep(0.025)
                    survivors = [p for p in pair if p.poll() is None]
                    if len(survivors) != 1 or status(commands[0]).get("pid") != survivors[0].pid:
                        double_starts += 1
                finally:
                    for process in pair:
                        stop(process)
            assert double_starts == 0, f"Single-instance startup failed in {double_starts} of 12 concurrent launches."


if __name__ == "__main__":
    if len(sys.argv) != 2 or Path(sys.argv[1]).name not in {"AgentPet.app", "Kairo.app"}:
        sys.exit(f"Usage: {sys.argv[0]} /path/to/AgentPet.app-or-Kairo.app")
    check_bundle(Path(sys.argv[1]).resolve())
