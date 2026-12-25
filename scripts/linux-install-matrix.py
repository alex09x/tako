#!/usr/bin/env python3
# Tako — the installation of Tako Server on many Linux systems
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT

"""Installs Tako Server on many Linux systems, each in a container, and uses it.

    python3 scripts/linux-install-matrix.py TAKOCTL TOOLS [--old DIR] [--only WORD]... [--jobs N]

TAKOCTL is a debug build: only that takes another program for ssh, and here
`docker exec` is the connection. TOOLS has a directory for each platform as in
Tako.app/Contents/Resources/Remote, with the tools that TAKOCTL has the hashes of.
DIR has the tools of an earlier release in the same way.

An ordinary user without a password entry logs in. The host is probed, the tools
are installed, and then updated under a running shell: from the earlier release
where that starts, and otherwise from a changed copy. This covers the shell and the
tools of the systems, and no real sshd, SELinux, service manager or kernel.

The images stay for the next time.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import platform
import shlex
import subprocess
import sys
import tempfile
from threading import Lock
import time

# The official images are in several places, and each lets one address fetch only
# so much.
LIBRARIES = ["public.ecr.aws/docker/library/", "mirror.gcr.io/library/", "docker.io/library/"]
LIBRARY = LIBRARIES[0]
SYSTEMS = [
    *(LIBRARY + name for name in (
        "centos:7", "oraclelinux:7-slim", "rockylinux:8", "almalinux:9", "fedora:43", "debian:9-slim", "debian:10-slim",
        "debian:12-slim", "debian:13-slim", "ubuntu:16.04", "ubuntu:18.04", "ubuntu:20.04", "ubuntu:24.04",
        "archlinux:latest", "alpine:3.10", "alpine:3.20", "busybox:musl",
    )),
    "quay.io/centos/centos:stream10", "registry.access.redhat.com/ubi8", "registry.access.redhat.com/ubi9",
    "public.ecr.aws/amazonlinux/amazonlinux:2", "public.ecr.aws/amazonlinux/amazonlinux:2023",
    "registry.opensuse.org/opensuse/leap:15.6", "ghcr.io/nixos/nix:latest",
]
ONLY_X86 = {LIBRARY + "archlinux:latest"}
# Its programs are in a directory that only root can enter.
ROOT = {"ghcr.io/nixos/nix:latest"}
TARGET = {"x86_64": "linux-x86_64", "aarch64": "linux-arm64"}[platform.machine()]
SSH = """#!/bin/sh
while test "$1" != --; do shift; done
host=$2
shift 2
exec docker exec -i "$host" sh -c "$*"
"""
HOME = "/home/tako"
BEFORE = "a release before 0.4"


FETCHING = Lock()


class Wrong(Exception):
    pass


def run(*command, data=None, env=None, limit=60):
    try:
        done = subprocess.run(command, input=data, capture_output=True, text=True, timeout=limit, env=env)
    except subprocess.TimeoutExpired:
        raise Wrong(f"no end after {limit} seconds: {shlex.join(command)[:80]}") from None
    return done.returncode, done.stdout.strip(), done.stderr.strip()


def fetch(image):
    """The name of the image on this machine. One at a time and again after a pause, as the registries want it."""
    with FETCHING:
        # Not earlier: the image before can have found out that a registry hangs.
        names = [image]
        if image.startswith(LIBRARY):
            names = [place + image.removeprefix(LIBRARY) for place in LIBRARIES]
        # An image that is here stays as it is: it can belong to somebody.
        for name in names:
            if run("docker", "image", "inspect", name)[0] == 0:
                return name
        said = ""
        for pause in (0, 3, 6, 12, 24):
            if not names:
                break
            time.sleep(pause)
            for name in list(names):
                try:
                    code, _, said = run("docker", "pull", "--quiet", name, limit=240)
                except Wrong as wrong:
                    # It hangs, and the next image asks there last.
                    code, said = 1, str(wrong)
                    names.remove(name)
                    LIBRARIES.sort(key=name.startswith)
                if code == 0:
                    return name
        raise Wrong(f"no image: {said[-80:]}")


class Host:
    """A container, and what `takoctl` does with it as with any host."""

    def __init__(self, image, takoctl, env):
        self.name, self.takoctl, self.env = f"tako-install-{os.getpid()}-{time.monotonic_ns()}", takoctl, env
        user = [] if image in ROOT else ["--user", "1000:1000", "--tmpfs", f"{HOME}:exec,uid=1000,gid=1000,mode=700",
                                         "--env", f"HOME={HOME}", "--workdir", HOME]
        code, _, said = run("docker", "run", "--detach", "--rm", "--init", "--name", self.name, "--network", "none",
                            "--memory", "512m", "--pids-limit", "300", "--cap-drop", "ALL", "--security-opt",
                            "no-new-privileges", *user, "--entrypoint", "sh", image, "-c", "sleep 600")
        if code:
            raise Wrong(f"no container: {said[-80:]}")

    def sh(self, script):
        code, said, wrong = run("docker", "exec", self.name, "sh", "-c", script)
        if code:
            raise Wrong(f"{script[:50]}: {wrong or said}")
        return said

    def put(self, path, place):
        done = subprocess.run(["docker", "exec", "-i", self.name, "sh", "-c", f'cat > "{place}" && chmod 700 "{place}"'],
                              input=path.read_bytes(), capture_output=True, timeout=60)
        if done.returncode:
            raise Wrong(f"{place}: {done.stderr.decode(errors='replace')[:80]}")

    def tako(self, *args, data=None, fails=None):
        """The result of a command, or its error if it `fails` with this text."""
        code, said, wrong = run(self.takoctl, "--json", *args, data=data, env=self.env)
        try:
            answer = json.loads(said.splitlines()[-1]) if said else {}
        except ValueError:
            answer = {}
        message = (answer.get("error") or {}).get("message") or wrong or said
        if fails is not None:
            if code == 0 or fails not in message:
                raise Wrong(f"{' '.join(args[:2])} did not fail with {fails!r}: {message[:80]}")
            return message
        if code:
            raise Wrong(f"{' '.join(args[:2])}: {message[:120]}")
        return answer.get("result", said)


def expect(what, found, wanted):
    if found != wanted:
        raise Wrong(f"{what}: {found} instead of {wanted}")


def shows(host, text, seconds=12):
    until, screen = time.monotonic() + seconds, ""
    while time.monotonic() < until:
        screen = host.tako("remote", "snapshot", host.name, "one")["text"]
        if text in screen:
            return
        time.sleep(0.2)
    raise Wrong(f"the screen never shows {text!r}, its end is {screen[-90:]!r}")


def types(host, line, text, was):
    """Types a line and waits for its result. A session from before 0.4 does not
    tell what it has taken, and a line can be lost, so it is typed again there."""
    for left in (2, 1, 0) if was.endswith(BEFORE) else (0,):
        host.tako("remote", "attach", host.name, "one", data=line + "\n")
        try:
            return shows(host, text, 8)
        except Wrong:
            if not left:
                raise


def check(host, old):
    name, there = host.name, 'cd "$HOME/.local/bin"'
    found = host.tako("server", "probe", name)
    expect("probe", (found["installed"], found["target"]), (False, TARGET))
    host.tako("server", "update", name, fails="not installed there")
    version = host.tako("server", "install", name)["version"]
    expect("installed files", host.sh(f"{there}; ls -A | sort").split(), ["tako", "tako-session"])
    expect("installed version", host.tako("server", "probe", name)["version"], version)
    host.tako("server", "install", name, fails="is installed there")
    expect("runtime", host.tako("remote", "status", name)["runtime"], True)
    host.sh(f"{there}; ./tako server stop")

    was = earlier(host, old, there)
    # Some shells throw away what is typed before their prompt.
    host.tako("remote", "create", name, "one", "--", "/bin/sh", "-c", 'PS1="ready> " exec /bin/sh')
    shows(host, "ready>")
    types(host, "mark=$((6 * 7)); echo typed-$mark", "typed-42", was)
    updated = host.tako("server", "update", name)
    expect("update", (updated["updated"], updated["server"]), (True, "restarted"))
    expect("files after the update", host.sh(f"{there}; ls -A | sort").split(), ["tako", "tako-session"])
    shows(host, "typed-42")
    # Only the same shell knows its variable.
    types(host, "echo still-$mark", "still-42", was)
    expect("second update", host.tako("server", "update", name)["updated"], False)
    host.tako("remote", "close", name, "one")
    return was


def earlier(host, old, there):
    """Puts older tools there: those of a release if they start, or else changed copies of the new ones."""
    if old:
        for tool in ("tako", "tako-session"):
            host.put(old / TARGET / tool, f"$HOME/.local/bin/{tool}.old")
        try:
            # As the installer tries them. Before 0.4 they did not tell their version.
            host.sh(f"{there}; ./tako.old server --help >/dev/null")
            version = host.sh(f"{there}; ./tako.old --version 2>/dev/null || echo {BEFORE}")
            host.sh(f"{there}; mv -f tako.old tako; mv -f tako-session.old tako-session")
            return f"works, updated from {version}"
        except Wrong:
            host.sh(f"{there}; rm -f tako.old tako-session.old")
    host.sh(f"{there}; for f in tako tako-session; do cp $f new; echo >> new; mv -f new $f; done")
    return "works, updated from a changed copy"


def system(image, takoctl, env, old):
    """The line of one system: its name and what went wrong."""
    host = None
    try:
        host = Host(fetch(image), takoctl, env)
        told = host.sh('test ! -r /etc/os-release || . /etc/os-release; echo "$PRETTY_NAME"') or image
        return told, check(host, old)
    except Wrong as wrong:
        return image, " ".join(str(wrong).split())[:170]
    finally:
        if host:
            run("docker", "rm", "--force", host.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("takoctl", type=Path)
    parser.add_argument("tools", type=Path)
    parser.add_argument("--old", type=Path, help="the tools of an earlier release")
    parser.add_argument("--only", action="append", help="systems with this word in their name")
    parser.add_argument("--jobs", type=int, default=8)
    args = parser.parse_args()
    wanted = [s for s in SYSTEMS if not args.only or any(word in s for word in args.only)]
    chosen = [s for s in wanted if s not in ONLY_X86 or platform.machine() == "x86_64"]
    if not chosen:
        sys.exit("no system has such a name")
    with tempfile.TemporaryDirectory() as place, ThreadPoolExecutor(args.jobs) as pool:
        ssh = Path(place, "ssh")
        ssh.write_text(SSH)
        ssh.chmod(0o755)
        env = dict(os.environ, TAKO_TEST_SSH=str(ssh), TAKO_REMOTE_PACKAGES=str(args.tools.resolve()), TAKO_REMOTE_BATCH="1")
        takoctl = str(args.takoctl.resolve())
        lines = list(pool.map(lambda image: system(image, takoctl, env, args.old), chosen))
    for name, result in lines:
        print(f"| {name} | {result} |")
    good = sum(result.startswith("works") for _, result in lines)
    print(f"{good} of {len(lines)} systems ({platform.machine()})")
    sys.exit(0 if good == len(lines) else 1)


if __name__ == "__main__":
    main()
