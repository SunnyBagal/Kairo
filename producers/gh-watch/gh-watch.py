#!/usr/bin/python3
"""Poll `gh` for check changes on PRs you opened, and for review requests of you.

State (no tokens) is <AppSupport>/producers/gh-watch.json, atomic, mode 0600.
The first run records what is already true and does not notify.
Later runs call `kairo notify` only when something new happens.

CONTRACTS.md v1.3:
  source github
  checks:  type ci.result, dedupe github:<owner/repo>#<pr>:<head sha>:checks, ttl 86400
           celebrate/normal on success, alert/high on failure
  reviews: type review.requested, dedupe github:<owner/repo>#<pr>:review, ttl 86400
           alert/normal
One checks event per commit. A later flip on that same sha is swallowed by the
dedupe key for a day. That is the contract.

`python3 gh-watch.py --self-test` checks the diff with fake rollups. No gh, no kairo.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from _pet import notify  # noqa: E402

FAIL = {
    "FAILURE",
    "CANCELLED",
    "TIMED_OUT",
    "STARTUP_FAILURE",
    "ACTION_REQUIRED",
    "ERROR",
    "STALE",
}
OK = {"SUCCESS", "SKIPPED", "NEUTRAL", "PASSED"}


def app_support() -> Path:
    for var in ("KAIRO_HOME", "AGENTPET_HOME"):  # AGENTPET_HOME: old name, one release
        override = os.environ.get(var, "").strip()
        if override:
            return Path(override)
    return Path.home() / "Library" / "Application Support" / "Kairo"


def state_path() -> Path:
    return app_support() / "producers" / "gh-watch.json"


def load_state() -> dict:
    path = state_path()
    try:
        data = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return {"version": 1, "checks": {}, "reviews": []}
    if not isinstance(data, dict):
        return {"version": 1, "checks": {}, "reviews": []}
    data.setdefault("checks", {})
    data.setdefault("reviews", [])
    return data


def save_state(state: dict) -> None:
    path = state_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    blob = json.dumps(state, indent=2, sort_keys=True).encode()
    tmp = path.with_suffix(".json.tmp")
    tmp.write_bytes(blob)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    os.chmod(path, 0o600)


def repo_of(item: dict) -> str:
    repo = item.get("repository")
    if isinstance(repo, str):
        return repo
    if isinstance(repo, dict):
        return str(repo.get("nameWithOwner") or "")
    return ""


def pr_key(repo: str, number: int) -> str:
    return f"{repo}#{number}"


def _success(status: str, conclusion: str) -> bool:
    """A finished green check. A still-running status never counts, even if a stale conclusion is OK.

    An empty status is not 'running'. Status contexts often omit status and put SUCCESS in state.
    """
    if status in {"QUEUED", "IN_PROGRESS", "PENDING", "REQUESTED", "WAITING"}:
        return False
    if conclusion in OK:
        return True
    return conclusion in {"", "NONE", "NULL"} and status in OK


def outcome(rollup) -> str | None:
    """'success', 'failure', or None while checks are still running or absent.

    A failure wins even if another check is still running. Unknown states wait.
    """
    if not isinstance(rollup, list) or not rollup:
        return None
    saw_ok = False
    saw_other = False
    for check in rollup:
        if not isinstance(check, dict):
            return None
        status = str(check.get("status") or "").upper()
        conclusion = str(check.get("conclusion") or check.get("state") or "").upper()
        if conclusion in FAIL or status in FAIL:
            return "failure"
        if _success(status, conclusion):
            saw_ok = True
        else:
            saw_other = True
    if saw_other or not saw_ok:
        return None
    return "success"


def check_decision(prev: dict, repo: str, number: int, sha: str, rollup) -> dict | None:
    """Return a notify spec, or None. Updates nothing; the caller stores `sent`."""
    result = outcome(rollup)
    key = pr_key(repo, number)
    prior = prev.get(key) if isinstance(prev.get(key), dict) else None
    if result is None:
        return None
    if prior and prior.get("sha") == sha and prior.get("sent") == result:
        return None
    if prior is None:
        # First time we see this PR: remember it, do not announce history.
        return None
    if prior.get("sha") == sha and prior.get("sent"):
        # Same commit already announced. The pet key would drop a flip anyway.
        return None
    project = repo.split("/")[-1] or repo
    word = "passed" if result == "success" else "failed"
    return {
        "title": project,
        "body": f"{project}: PR #{number} checks {word}",
        "anim": "celebrate" if result == "success" else "alert",
        "priority": "normal" if result == "success" else "high",
        "dedupe_key": f"github:{repo}#{number}:{sha}:checks",
        "result": result,
        "sha": sha,
        "pr": key,
    }


def gh_json(args: list[str]) -> object | None:
    try:
        proc = subprocess.run(
            ["gh", *args],
            capture_output=True,
            text=True,
            timeout=25,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None


def authored_prs() -> list | None:
    data = gh_json(
        [
            "search",
            "prs",
            "--author=@me",
            "--state=open",
            "--sort",
            "updated",
            "--limit",
            "100",
            "--json",
            "number,repository",
        ]
    )
    return data if isinstance(data, list) else None


def review_prs() -> list | None:
    data = gh_json(
        [
            "search",
            "prs",
            "--review-requested=@me",
            "--state=open",
            "--sort",
            "updated",
            "--limit",
            "100",
            "--json",
            "number,repository",
        ]
    )
    return data if isinstance(data, list) else None


def pull_checks(repo: str, number: int) -> tuple[str, object]:
    data = gh_json(
        [
            "pr",
            "view",
            str(number),
            "--repo",
            repo,
            "--json",
            "headRefOid,statusCheckRollup",
        ]
    )
    if not isinstance(data, dict):
        return "", None
    return str(data.get("headRefOid") or ""), data.get("statusCheckRollup")


def remember_check(state: dict, repo: str, number: int, sha: str, rollup, sent: str | None) -> None:
    state["checks"][pr_key(repo, number)] = {"sha": sha, "sent": sent}


def review_plan(seen: list, current: list, baseline: bool) -> list:
    """Review keys to announce. A request that leaves and comes back is new again."""
    if baseline:
        return []
    known = {str(key) for key in seen}
    return [key for key in current if key not in known]


def send_sample(kind: str) -> None:
    """One canned pet notify. Does not call gh and does not write state."""
    if kind == "review":
        notify(
            title="example",
            body="example: PR #0 review requested",
            source="github",
            type="review.requested",
            anim="alert",
            priority="normal",
            dedupe_key="github:sample/example#0:review",
            ttl=86400,
        )
        return
    failed = kind == "failure"
    notify(
        title="example",
        body="example: PR #0 checks failed" if failed else "example: PR #0 checks passed",
        source="github",
        type="ci.result",
        anim="alert" if failed else "celebrate",
        priority="high" if failed else "normal",
        dedupe_key="github:sample/example#0:sample:checks",
        ttl=86400,
    )


def run_poll() -> None:
    authored = authored_prs()
    reviews = review_prs()
    # A failed gh call must not baseline an empty world or drop keys we already stored.
    if authored is None or reviews is None:
        return
    state = load_state()
    baseline = not state.get("seeded")
    for item in authored:
        if not isinstance(item, dict):
            continue
        repo = repo_of(item)
        number = item.get("number")
        if not repo or not isinstance(number, int):
            continue
        sha, rollup = pull_checks(repo, number)
        if not sha:
            continue
        result = outcome(rollup)
        if baseline:
            remember_check(state, repo, number, sha, rollup, result)
            continue
        decision = check_decision(state["checks"], repo, number, sha, rollup)
        if decision:
            notify(
                title=decision["title"],
                body=decision["body"],
                source="github",
                type="ci.result",
                anim=decision["anim"],
                priority=decision["priority"],
                dedupe_key=decision["dedupe_key"],
                ttl=86400,
            )
            remember_check(state, repo, number, sha, rollup, decision["result"])
            continue
        prior = state["checks"].get(pr_key(repo, number))
        if isinstance(prior, dict) and prior.get("sha") == sha and prior.get("sent"):
            remember_check(state, repo, number, sha, rollup, prior["sent"])
        elif prior is None and result:
            # Opened already finished. Remember it, do not announce history.
            remember_check(state, repo, number, sha, rollup, result)
        else:
            remember_check(state, repo, number, sha, rollup, None)

    seen = list(state.get("reviews") or [])
    current: list[str] = []
    for item in reviews:
        if not isinstance(item, dict):
            continue
        repo = repo_of(item)
        number = item.get("number")
        if not repo or not isinstance(number, int):
            continue
        current.append(pr_key(repo, number))
    for key in review_plan(seen, current, baseline):
        repo, _, num = key.rpartition("#")
        project = repo.split("/")[-1] or repo
        notify(
            title=project,
            body=f"{project}: PR #{num} review requested",
            source="github",
            type="review.requested",
            anim="alert",
            priority="normal",
            dedupe_key=f"github:{key}:review",
            ttl=86400,
        )
    state["reviews"] = current
    state["seeded"] = True
    save_state(state)


def self_test() -> None:
    success = [{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]
    pending = [{"name": "test", "status": "IN_PROGRESS", "conclusion": ""}]
    failure = [{"name": "test", "status": "COMPLETED", "conclusion": "FAILURE"}]
    assert outcome(success) == "success"
    assert outcome(pending) is None
    assert outcome(failure) == "failure"
    assert outcome([]) is None
    assert outcome([{"context": "ci", "state": "SUCCESS"}]) == "success"
    assert outcome([{"context": "ci", "state": "PENDING"}]) is None
    assert outcome([{"context": "ci", "state": "EXPECTED"}]) is None
    mixed_fail = success + pending + failure
    assert outcome(mixed_fail) == "failure"
    assert outcome(success + pending) is None
    assert outcome([{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]) == "success"

    prev: dict = {}
    assert check_decision(prev, "octo/example", 12, "abc", success) is None
    prev["octo/example#12"] = {"sha": "aaa", "sent": "success"}
    decision = check_decision(prev, "octo/example", 12, "abc", success)
    assert decision is not None
    assert decision["anim"] == "celebrate"
    assert decision["priority"] == "normal"
    assert decision["dedupe_key"] == "github:octo/example#12:abc:checks"
    assert decision["body"] == "example: PR #12 checks passed"
    bad = check_decision(prev, "octo/example", 12, "abc", failure)
    assert bad is not None and bad["priority"] == "high" and bad["anim"] == "alert"
    prev["octo/example#12"] = {"sha": "abc", "sent": "success"}
    assert check_decision(prev, "octo/example", 12, "abc", success) is None
    assert check_decision(prev, "octo/example", 12, "abc", pending) is None
    # Same commit, result flipped. Contract keeps one checks event per sha.
    assert check_decision(prev, "octo/example", 12, "abc", failure) is None
    assert review_plan(["octo/example#1"], ["octo/example#1", "octo/example#2"], False) == [
        "octo/example#2"
    ]
    assert review_plan(["octo/example#1"], ["octo/example#2"], True) == []
    assert review_plan(["octo/example#1"], ["octo/example#1"], False) == []
    print("gh-watch self-test ok")


def main() -> None:
    if "--self-test" in sys.argv:
        self_test()
        return
    if "--sample" in sys.argv:
        if "review" in sys.argv:
            send_sample("review")
        elif "failure" in sys.argv:
            send_sample("failure")
        else:
            send_sample("success")
        return
    run_poll()


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        main()
        raise SystemExit(0)
    try:
        main()
    except Exception as exc:
        print(f"gh-watch: {exc.__class__.__name__}", file=sys.stderr)
    raise SystemExit(0)
