#!/usr/bin/env python3
# tako — File access of terminal sessions
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT

"""Do the programs in a session answer to Tako for file access?

macOS decides by the responsible process. This starts the built app's own
server in a private directory and checks that Tako's windowless process is
responsible for the server and for a program in a session: after a start by
hand, after the app on disk was replaced, after the next launch, which replaces
the server as well, and that the process ends with the last session. A server
that does not belong to an app stays as it is, and so does one that somebody
uses. It opens no window and asks for no permission.

    scripts/server-host-check.py target/macapp/Tako.app
"""
import ctypes
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

libc = ctypes.CDLL(None)
responsible = libc.responsibility_get_pid_responsible_for_pid


def wait(what, check, seconds=5):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        value = check()
        if value:
            return value
        time.sleep(0.1)
    sys.exit(f"FAIL: {what} (waited {seconds} s)")


def expect(what, ok):
    if not ok:
        sys.exit(f"FAIL: {what}")
    print(f"ok  {what}", flush=True)


def alive(pid):
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


def parent(pid):
    out = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return int(out) if out else 0


def main(app):
    home = tempfile.mkdtemp(prefix="tkh.", dir="/tmp")
    # Sessions start where they were created. In a protected folder or on an
    # external disk macOS would hold them until someone answers its question.
    os.chdir(home)
    # A copy: the check replaces the app on disk.
    work = tempfile.mkdtemp(prefix="server-host-", dir=os.path.dirname(app))
    copy = os.path.join(work, "Tako.app")
    subprocess.run(["ditto", app, copy], check=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TAKO_", "ZMX_"))}
    env["TAKO_SERVER_DIR"] = os.path.join(home, "broker")
    takoctl = os.path.join(copy, "Contents/MacOS/takoctl")

    def tool(*args):
        done = subprocess.run([takoctl, "--json", *args], env=env, capture_output=True, text=True, timeout=20)
        if done.returncode != 0:
            sys.exit(f"FAIL: takoctl {' '.join(args)}: {done.stdout}{done.stderr}")
        return json.loads(done.stdout)["result"]

    sessions = []

    def session(name):
        # Its program says who it is; a session row names the runtime's own process.
        out = os.path.join(home, name)
        sessions.append(name)
        tool("session", "create", name, "--", "/bin/sh", "-c", f"echo $$ > {out}.new; mv {out}.new {out}; exec sleep 600")
        wait(f"session {name} started its program", lambda: os.path.exists(out))
        with open(out) as f:
            return int(f.read())

    def ask(name):
        """A connection to the session itself, as the server makes one."""
        asking = socket.socket(socket.AF_UNIX)
        asking.connect(os.path.join(home, "broker/s", name))
        return asking

    def serve(program):
        server = subprocess.Popen([program, "server", "serve"], env=env, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, start_new_session=True)
        wait("a server started by hand", lambda: subprocess.run(
            [takoctl, "server", "status"], env=env, capture_output=True).returncode == 0)
        return server

    hosts = set()
    by_hand = stopped = None
    try:
        bundled = os.path.join(copy, "Contents/Helpers/tako-server")
        standalone = os.path.join(home, "tako")
        shutil.copy2(bundled, standalone)
        by_hand = serve(standalone)
        expect("a server outside an app is left alone", tool("server", "start")["pid"] == by_hand.pid)
        tool("server", "stop")
        by_hand.wait(5)

        # A server nobody answers for, as one started from a shell is.
        by_hand = serve(bundled)
        old = session("before")

        server = tool("server", "start")["pid"]
        host = responsible(server)
        hosts.add(host)
        expect("a server started by hand is replaced", server != by_hand.pid)
        by_hand.wait(5)
        expect("a session it had keeps running", alive(old))
        expect("Tako's own process runs the server", host != server and parent(server) == host)
        expect("that process answers for itself", responsible(host) == host)
        expect("it does not look like an open Tako", os.path.join(copy, "Contents/MacOS/Tako") not in subprocess.run(
            ["ps", "-o", "command=", "-p", str(host)], capture_output=True, text=True).stdout)
        expect("a second start changes nothing", tool("server", "start")["pid"] == server)

        program = session("after")
        expect("a program in a session answers to Tako", responsible(program) == host)

        fresh = copy + ".new"
        subprocess.run(["ditto", copy, fresh], check=True)
        os.utime(os.path.join(fresh, "Contents/MacOS/Tako"))
        os.rename(copy, copy + ".old")
        os.rename(fresh, copy)
        shutil.rmtree(copy + ".old")
        buffer = ctypes.create_string_buffer(4096)
        wait("the process runs the updated app", lambda: libc.proc_pidpath(host, buffer, 4096) > 0
             and os.path.realpath(buffer.value.decode()) == os.path.realpath(os.path.join(copy, "Contents/MacOS/Tako")), 25)
        expect("an update keeps the server and its access", alive(server) and parent(server) == host
               and responsible(server) == host and responsible(program) == host)

        gate = os.path.join(home, "gate")
        sessions.append("job")
        job = subprocess.Popen([takoctl, "session", "run", "job", "--", "/bin/sh", "-c",
                                f"while ! test -e {gate}; do sleep 0.1; done; exit 7"],
                               env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait("a command runs in a session", lambda: any(
            row["name"] == "job" and row["clients"] for row in tool("session", "list")))
        expect("a launch leaves a server alone that somebody uses", tool("server", "start")["pid"] == server)
        # The server leaves out a session that does not answer in time.
        with ask("job") as asking:
            stopped = asking.getsockopt(0, 2)  # SOL_LOCAL, LOCAL_PEERPID
        os.kill(stopped, signal.SIGSTOP)
        expect("a session that does not answer counts as used", tool("server", "start")["pid"] == server)
        os.kill(stopped, signal.SIGCONT)
        stopped = None
        open(gate, "w").close()
        expect("the command's exit status arrives", job.wait(10) == 7)
        sessions.remove("job")

        # A program that only asks a session something does not have it.
        with ask("after"):
            latest = tool("server", "start")["pid"]
        expect("the next launch replaces the server of the older app", latest != server and not alive(server))
        second = responsible(latest)
        hosts.add(second)
        expect("the new server has a process of its own", second not in (host, latest) and parent(latest) == second)
        expect("the sessions keep running and keep their access",
               alive(old) and alive(program) and alive(host) and responsible(program) == host)
        expect("a program in a new session answers to the new process", responsible(session("latest")) == second)
        expect("another start changes nothing", tool("server", "start")["pid"] == latest)

        for name in list(sessions):
            tool("session", "close", name)
            sessions.remove(name)
        wait("closed sessions end", lambda: not alive(old) and not alive(program))
        tool("server", "stop")
        wait("the processes end with the last session", lambda: not alive(host) and not alive(second), 15)
        print("server host: ok")
    finally:
        if stopped:
            os.kill(stopped, signal.SIGCONT)
        # Only what this check started: its sessions, its server, its hosts.
        for name in sessions:
            subprocess.run([takoctl, "session", "close", name], env=env, capture_output=True, timeout=20)
        subprocess.run([takoctl, "server", "stop"], env=env, capture_output=True, timeout=20)
        if by_hand and by_hand.poll() is None:
            by_hand.terminate()
        for pid in hosts:
            if pid > 1 and alive(pid) and responsible(pid) == pid:
                os.kill(pid, 15)
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        sys.exit("usage: scripts/server-host-check.py PATH/Tako.app")
    main(os.path.realpath(sys.argv[1]))
