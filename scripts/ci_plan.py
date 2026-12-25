#!/usr/bin/env python3
# tako — Which CI stages a change needs
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT

"""Decide what .github/workflows/ci.yml runs for one event.

A push to main runs nothing when a pull request run of that commit already
passed every stage with the very same files. A pull request run tests its
merge with the base branch, so the files are compared. Everything else (a pull
request, a manual run, a release, a push nobody tested, an answer that cannot be
read) runs in full.

    ci_plan.py [--output "$GITHUB_OUTPUT"]     # reads the GITHUB_* variables
"""
import argparse
import json
import os
import re
import sys
import urllib.parse
import urllib.request

# Longest first, by the job times of run 49515711138: at most five macOS jobs
# run at once, so a long stage started last sets the wall time. The order is
# a hint to the scheduler. Shards are dealt by measured time
# (scripts/e2e_shards.py) and check that they ran exactly what they got.
MAC = [("swift-tests", 1), ("macapp-e2e-shard", 4), ("persist-e2e-tests", 2),
       ("macapp-tests", 1), ("cli-tests", 1), ("python-tests", 1)]
# Jobs of ci.yml outside the matrix that a passed run must also have.
OTHER_JOBS = ["Shared native test build", "UI test build"] + [f"macos-ui-tests {i}/3" for i in (1, 2, 3)]


def matrix() -> list[dict]:
    rows = []
    for stage, shards in MAC:
        rows += [{"stage": stage}] if shards == 1 else [
            {"stage": stage, "shard": i, "shards": shards} for i in range(1, shards + 1)]
    return rows


def job_names() -> set[str]:
    rows = [f"{r['stage']} {r['shard']}/{r['shards']}" if "shard" in r else r["stage"] for r in matrix()]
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


def plan(env, get) -> tuple[bool, str]:
    """(run anything, why)"""
    if env.get("SOURCE_REF"):
        return True, "a named source runs in full"
    if env.get("GITHUB_EVENT_NAME") == "push" and env.get("GITHUB_REF") == "refs/heads/main":
        try:
            run = tested_in_pull_request(env["GITHUB_REPOSITORY"], env["GITHUB_SHA"], get)
        except (OSError, ValueError, KeyError) as error:
            return True, f"earlier runs could not be read ({type(error).__name__}), so this one is full"
        if run:
            return False, f"this commit already passed in {run}"
        return True, "no pull request run passed this commit"
    return True, "a full run"


def api(path: str) -> dict:
    request = urllib.request.Request(f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/{path}", headers={
        "Accept": "application/vnd.github+json", "Authorization": f"Bearer {os.environ['GITHUB_TOKEN']}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", help="file to append run= and tests= to")
    args = parser.parse_args()
    run, why = plan(os.environ, api)
    print(f"plan: run={run}: {why}")
    if args.output:
        with open(args.output, "a") as f:
            f.write(f"run={str(run).lower()}\ntests={json.dumps(matrix())}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
