#!/usr/bin/env python3
# tako — Which CI stages a change needs
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT

"""Decide what .github/workflows/ci.yml runs for one event.

A push to main runs nothing when a pull request run of that commit already
passed every Mac stage with the very same files. A pull request run tests its
merge with the base branch, so the files are compared. The iOS stages run when a pull
request touches what they build or run, and in a pull request from a
`release/` branch. Everything else (a manual run, a release, a push nobody
tested, an answer that cannot be read) runs in full.

    ci_plan.py [--output "$GITHUB_OUTPUT"]     # reads the GITHUB_* variables
"""
import argparse
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request

# Longest first, by the job times of run 49515711138: at most five macOS jobs
# run at once, so a long stage started last sets the wall time. The order is
# a hint to the scheduler. Shards are dealt by measured time
# (scripts/e2e_shards.py) and check that they ran exactly what they got.
IOS = ["ios-simtest", "ios-unit-tests"]
MAC = [("swift-tests", 1), ("macapp-e2e-shard", 4), ("persist-e2e-tests", 2),
       ("macapp-tests", 1), ("cli-tests", 1), ("python-tests", 1)]
# Jobs of ci.yml outside the matrix that a passed run must also have.
OTHER_JOBS = ["Shared native test build", "UI test build"] + [f"macos-ui-tests {i}/3" for i in (1, 2, 3)]

# What the iOS stages build, run or are run by. The iOS app has its own
# sources; the terminal views come from the tako-core release in the lockfile.
IOS_PATHS = ("ios/", "swift/Sources/iOSApp/", "swift/Package.swift", "swift/Package.resolved", "brand/", "LICENSE",
             "scripts/simtest", "scripts/ios-", "scripts/build-iosapp.py", "scripts/tcp_fault_proxy.py",
             "scripts/tako_core.py", "scripts/app_locations.py", "scripts/ci.sh", "scripts/ci_log.py",
             "scripts/ci_plan.py", ".github/")


def matrix(ios: bool) -> list[dict]:
    rows = [{"stage": IOS[0]}] if ios else []
    for stage, shards in MAC:
        rows += [{"stage": stage}] if shards == 1 else [
            {"stage": stage, "shard": i, "shards": shards} for i in range(1, shards + 1)]
    return rows + ([{"stage": IOS[1]}] if ios else [])


def job_names() -> set[str]:
    rows = [f"{r['stage']} {r['shard']}/{r['shards']}" if "shard" in r else r["stage"] for r in matrix(ios=False)]
    return {f"{name} (macOS arm64)" for name in rows + OTHER_JOBS}


def passed_everything(jobs: list[dict]) -> bool:
    """A run is also green when its jobs were skipped; that tested nothing."""
    ok = {" ".join(j["name"].split()) for j in jobs if j.get("conclusion") == "success"}
    return job_names() <= ok


def tested_these_files(repo: str, run: int, tree: str, get) -> bool:
    """Every build of the run names the commit it checked out (ci.yml, `identity`)."""
    names = [a["name"] for a in get(f"repos/{repo}/actions/runs/{run}/artifacts?per_page=100")["artifacts"]]
    built = {m[1] for m in (re.fullmatch(r"native-test-build-([0-9a-f]{40})-\d+", n) for n in names) if m}
    return bool(built) and all(tree_of(repo, sha, get) == tree for sha in built)


def tree_of(repo: str, sha: str, get) -> str:
    return get(f"repos/{repo}/git/commits/{sha}")["tree"]["sha"]


def tested_in_pull_request(repo: str, sha: str, get) -> str | None:
    """The address of the pull request run that passed this commit."""
    query = urllib.parse.urlencode({"head_sha": sha, "event": "pull_request", "status": "success"})
    for run in get(f"repos/{repo}/actions/workflows/ci.yml/runs?{query}")["workflow_runs"]:
        if run["head_sha"] == sha and passed_everything(
                get(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]) and tested_these_files(
                repo, run["id"], tree_of(repo, sha, get), get):
            return run["html_url"]
    return None


def needs_ios(paths: list[str]) -> bool:
    return any(p.startswith(IOS_PATHS) for p in paths)


def plan(env, get, changed) -> tuple[bool, bool, str]:
    """(run anything, run iOS, why)"""
    event = env.get("GITHUB_EVENT_NAME", "")
    if env.get("SOURCE_REF"):
        return True, True, "a named source runs in full"
    if event == "push" and env.get("GITHUB_REF") == "refs/heads/main":
        try:
            run = tested_in_pull_request(env["GITHUB_REPOSITORY"], env["GITHUB_SHA"], get)
        except (OSError, ValueError, KeyError) as error:
            return True, True, f"earlier runs could not be read ({type(error).__name__}), so this one is full"
        if run:
            return False, False, f"this commit already passed in {run}"
        return True, True, "no pull request run passed this commit"
    if event == "pull_request" and not env.get("GITHUB_HEAD_REF", "").startswith("release/"):
        try:
            paths = changed()
        except subprocess.CalledProcessError:
            return True, True, "the changed files could not be read, so this run is full"
        if paths and not needs_ios(paths):
            return True, False, f"none of the {len(paths)} changed files is part of the iOS app or its tests"
        return True, True, "the change touches the iOS app or its tests"
    return True, True, "a full run"


def api(path: str) -> dict:
    request = urllib.request.Request(f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/{path}", headers={
        "Accept": "application/vnd.github+json", "Authorization": f"Bearer {os.environ['GITHUB_TOKEN']}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def changed_files() -> list[str]:
    # The checkout is GitHub's merge of the pull request; its first parent is the base.
    out = subprocess.run(["git", "diff", "--name-only", "--no-renames", "-z", "HEAD^1", "HEAD"],
                         check=True, capture_output=True, text=True).stdout
    return [p for p in out.split("\0") if p]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", help="file to append run=, ios= and tests= to")
    args = parser.parse_args()
    run, ios, why = plan(os.environ, api, changed_files)
    print(f"plan: run={run} ios={ios}: {why}")
    if args.output:
        with open(args.output, "a") as f:
            f.write(f"run={str(run).lower()}\nios={str(ios).lower()}\ntests={json.dumps(matrix(ios))}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
