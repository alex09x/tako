#!/usr/bin/env python3
# tako — Split the macOS UI test classes over several machines, every one accounted for
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
"""Deterministic shards of the XCUI classes in macos_uitests/TakoUITests.

A test class is one whose own file declares `func test...`; the shared base
cases (TakoCustomConfigCase and the like) declare none and are never run on
their own. Classes are dealt longest first onto the least loaded shard
(scripts/e2e_shards.py), by the seconds in macos_uitests/durations.json; a
class without a measurement counts as their median.

    python3 scripts/uitest_shards.py plan   --shards N
    python3 scripts/uitest_shards.py assign --shard I/N     # -only-testing arguments, one per line
    python3 scripts/uitest_shards.py check  --shard I/N --log LOG
        exit 1 unless every assigned class ran at least one case and no
        other class ran
"""

import argparse
import json
import os
import re
import sys

import e2e_shards

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOURCES = os.path.join(ROOT, "macos_uitests", "TakoUITests")
DURATIONS = os.path.join(ROOT, "macos_uitests", "durations.json")
TARGET = "TakoUITests"

# Attributes, with or without arguments (`@MainActor`, `@available(macOS 26, *)`),
# and modifiers may come before the declaration, on its line or the ones above.
ATTRS = r"(?:@\w+(?:\([^()]*\))?\s+)*"
CLASS = re.compile(rf"^\s*{ATTRS}(?:(?:final|open|public|internal)\s+)*class\s+(\w+)\s*:", re.M)
# Anywhere in the file, whatever precedes it on the line: a test is never
# missed this way. A false hit (say, in a comment) is loud, not silent: its
# class is dealt to a shard, runs no case, and the shard check fails it.
TEST = re.compile(r"\bfunc\s+test\w*")
CASE = re.compile(rf"^Test Case '-\[{TARGET}\.(\w+) \w+\]' (passed|failed|skipped)", re.M)
# Classes that may skip every case: the native consent tests run only on a
# runner armed to deny the system prompts, which hosted CI is not. Any other
# class must run at least one case for its shard to count it.
SKIP_ONLY_ALLOWED = {"TakoSetupPermissionRequestUITests"}


def discover(sources: str = SOURCES) -> list[str]:
    """Classes whose file declares tests, in name order."""
    found = set()

    def unreadable(error: OSError):
        raise error  # a directory it cannot list must not shrink the inventory

    for dirpath, _, files in os.walk(sources, onerror=unreadable):
        for name in files:
            if not name.endswith(".swift"):
                continue
            with open(os.path.join(dirpath, name)) as f:
                text = f.read()
            classes = CLASS.findall(text)
            if TEST.search(text):
                if len(classes) != 1:
                    raise e2e_shards.ShardError(f"{name}: tests in a file with {len(classes)} classes")
                found.add(classes[0])
    if not found:
        raise e2e_shards.ShardError(f"no test classes under {sources}")
    return sorted(found)


def load_durations(path: str = DURATIONS) -> dict[str, float]:
    with open(path) as f:
        return {k: float(v) for k, v in json.load(f)["classes"].items()}


def check_log(assigned: list[str], log: str) -> list[str]:
    ran: dict[str, list[str]] = {}
    for m in CASE.finditer(log):
        ran.setdefault(m.group(1), []).append(m.group(2))
    problems = [f"{name}: no case ran" for name in assigned if name not in ran]
    problems += [f"{name}: every case was skipped" for name in assigned
                 if name in ran and name not in SKIP_ONLY_ALLOWED and set(ran[name]) == {"skipped"}]
    problems += [f"{name}: ran but was not assigned to this shard" for name in sorted(set(ran) - set(assigned))]
    return problems


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(prog="uitest_shards.py")
    p.add_argument("cmd", choices=["plan", "assign", "check"])
    p.add_argument("--shards", type=int)
    p.add_argument("--shard")
    p.add_argument("--log")
    p.add_argument("--sources", default=SOURCES)
    p.add_argument("--durations", default=DURATIONS)
    a = p.parse_args(argv)
    try:
        if a.cmd == "plan":
            if a.shards is None or a.shard is not None:
                raise e2e_shards.ShardError("plan takes --shards N and no --shard")
            index, total = 0, a.shards
        else:
            if a.shard is None or a.shards is not None:
                raise e2e_shards.ShardError(f"{a.cmd} takes --shard I/N and no --shards")
            index, total = e2e_shards.shard_arg(a.shard)
        if a.cmd == "check" and not a.log:
            raise e2e_shards.ShardError("check needs --log")
        classes = discover(a.sources)
        durations = load_durations(a.durations)
        shards = e2e_shards.assign(classes, durations, total)
        e2e_shards.account(classes, shards)
        if a.cmd == "plan":
            weight = e2e_shards.weights(classes, durations)
            for i, s in enumerate(shards, 1):
                print(f"shard {i}/{total}: {len(s)} classes, ~{sum(weight[n] for n in s) / 60:.1f} min as dealt "
                      f"({sum(n in durations for n in s)} measured)")
        elif not shards[index - 1]:
            # No arguments would make xcodebuild run every class, and an
            # empty shard would certify an empty log.
            raise e2e_shards.ShardError(f"shard {index}/{total} has no classes")
        elif a.cmd == "assign":
            print("\n".join(f"-only-testing:{TARGET}/{n}" for n in shards[index - 1]))
        else:
            with open(a.log) as f:
                problems = check_log(shards[index - 1], f.read())
            for problem in problems:
                print(f"FAIL: UI shard {index}/{total}: {problem}")
            if problems:
                return 1
            print(f"UI shard {index}/{total}: all {len(shards[index - 1])} assigned classes ran")
    except (e2e_shards.ShardError, OSError, KeyError, ValueError) as e:
        print(f"FAIL: UI shards: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
