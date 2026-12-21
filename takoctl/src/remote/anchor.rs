// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

//! Keeps macOS file permissions with the sessions.
//!
//! macOS asks for Documents, Downloads or Full Disk Access on behalf of the
//! "responsible" process: the app that started a program. The broker and its
//! sessions outlive the app's window process, and once that is gone every
//! program in them answers for itself, without the access Tako was given. A
//! broker started from a shell inside another app belongs to that app instead.
//! So the broker runs under a windowless Tako process that is responsible for
//! itself, stays while sessions do, and has the app's own identity.

use std::ffi::{CStr, CString};
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use tako_client::{Client, local, wire};

/// First argument of the windowless process; the app's `ServerHost` reads it.
const HOST_ARGUMENT: &CStr = c"__server-host";

/// `<sys/spawn.h>`; the libc crate does not have it.
const POSIX_SPAWN_SETSID: libc::c_int = 0x0400;

unsafe extern "C" {
    fn responsibility_get_pid_responsible_for_pid(pid: libc::pid_t) -> libc::pid_t;
    fn responsibility_spawnattrs_setdisclaim(
        attr: *mut libc::posix_spawnattr_t,
        disclaim: libc::c_int,
    ) -> libc::c_int;
}

/// Some for a command that starts the local broker when none runs. True for
/// the ones the app runs at launch, when an older broker may be replaced.
pub(super) fn role(args: &[String]) -> Option<bool> {
    let words: Vec<_> = args
        .iter()
        .map(String::as_str)
        .skip_while(|a| *a == "--json")
        .collect();
    match words.as_slice() {
        ["__local-pane", ..] | ["server", "start"] => Some(true),
        ["server", "connect" | "list" | "layout" | "bench", ..] => Some(false),
        [
            "session",
            "list" | "create" | "run" | "attach" | "close" | "close-all" | "snapshot" | "info-live",
            ..,
        ] => Some(false),
        _ => None,
    }
}

/// Starts the broker under its own Tako process if none runs. Any failure
/// leaves the ordinary start to the client, so a pane always opens.
pub(super) fn ensure(may_replace: bool) {
    let Some(app) = app_executable() else { return };
    let Ok(dir) = wire::local::directory() else {
        return;
    };
    // Panes restored together must not start or replace brokers side by side.
    let Ok(lock) = std::fs::File::create(dir.join("host.lock")) else {
        return;
    };
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) } != 0 {
        return;
    }
    if local::connect(false).is_ok() && !(may_replace && stop_unanchored()) {
        return;
    }
    if let Some(host) = spawn(&app) {
        // The first launch of a new copy can be slow. A host that gave up is
        // not waited for.
        let ended = || unsafe { libc::waitpid(host, std::ptr::null_mut(), libc::WNOHANG) } != 0;
        wait(10, || local::connect(false).is_ok() || ended());
    }
}

/// The app this takoctl is bundled with.
fn app_executable() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?.canonicalize().ok()?;
    let dir = exe.parent()?;
    let app = dir.join("Tako");
    (dir.ends_with("Contents/MacOS")
        && app.is_file()
        && dir.join("../Helpers/tako-server").is_file())
    .then_some(app)
}

/// Stops a bundled broker that has no process of its own to answer for it.
/// Sessions keep running. One that anybody is attached to is left alone:
/// a command run through it would lose its exit status. The broker has no
/// single request to count and stop, so one that attaches in between is cut
/// off; that can happen once, at the first launch after an update.
fn stop_unanchored() -> bool {
    let Ok(mut client) = Client::open(None, false) else {
        return false;
    };
    let Some(pid) = client.hello["pid"].as_i64().map(|p| p as libc::pid_t) else {
        return false;
    };
    if anchored(pid) || !bundled(&path(pid)) {
        return false;
    }
    let idle = client.list().is_ok_and(|rows| {
        rows.as_array()
            .is_some_and(|rows| rows.iter().all(|row| row["clients"] == 0))
    });
    if !idle || client.call("server.stop", serde_json::json!({})).is_err() {
        return false;
    }
    // Unlike a signal, this does not find one that ended and was not reaped.
    wait(2, || parent(pid).is_none())
}

/// The host is both the broker's parent and responsible for it. A broker
/// started any other way was left to launchd.
fn anchored(pid: libc::pid_t) -> bool {
    let host = unsafe { responsibility_get_pid_responsible_for_pid(pid) };
    host > 1 && host != pid && parent(pid) == Some(host)
}

/// An app that was updated in place leaves its broker without a path.
fn bundled(path: &Path) -> bool {
    path.as_os_str().is_empty() || path.ends_with("Contents/Helpers/tako-server")
}

fn parent(pid: libc::pid_t) -> Option<libc::pid_t> {
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as libc::c_int;
    let info_ptr = (&raw mut info).cast();
    let read = unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, info_ptr, size) };
    (read == size).then_some(info.pbi_ppid as libc::pid_t)
}

fn path(pid: libc::pid_t) -> PathBuf {
    use std::os::unix::ffi::OsStringExt;
    let mut buffer = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    let size = unsafe { libc::proc_pidpath(pid, buffer.as_mut_ptr().cast(), buffer.len() as u32) };
    buffer.truncate(size.max(0) as usize);
    std::ffi::OsString::from_vec(buffer).into()
}

fn wait(seconds: u64, done: impl Fn() -> bool) -> bool {
    let until = Instant::now() + Duration::from_secs(seconds);
    while !done() {
        if Instant::now() > until {
            return false;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    true
}

/// `Command` cannot make a child responsible for itself, posix_spawn can.
fn spawn(app: &Path) -> Option<libc::pid_t> {
    use std::os::unix::ffi::OsStrExt;
    let app = CString::new(app.as_os_str().as_bytes()).ok()?;
    let env: Vec<CString> = std::env::vars_os()
        .filter(|(key, _)| {
            let key = key.to_string_lossy();
            (!key.starts_with("TAKO_") || key == "TAKO_SERVER_DIR") && !key.starts_with("ZMX_")
        })
        .filter_map(|(key, value)| {
            CString::new([key.as_bytes(), b"=", value.as_bytes()].concat()).ok()
        })
        .collect();
    let mut envp: Vec<_> = env.iter().map(|v| v.as_ptr().cast_mut()).collect();
    envp.push(std::ptr::null_mut());
    // Shown by ps. The app's own path would look like a second open Tako.
    let argv = [
        c"Tako Server".as_ptr().cast_mut(),
        HOST_ARGUMENT.as_ptr().cast_mut(),
        std::ptr::null_mut(),
    ];
    let flags = (POSIX_SPAWN_SETSID | libc::POSIX_SPAWN_CLOEXEC_DEFAULT) as libc::c_short;
    let null = c"/dev/null".as_ptr();
    unsafe {
        let mut attr = std::mem::zeroed();
        let mut files = std::mem::zeroed();
        if libc::posix_spawnattr_init(&mut attr) != 0 {
            return None;
        }
        if libc::posix_spawn_file_actions_init(&mut files) != 0 {
            libc::posix_spawnattr_destroy(&mut attr);
            return None;
        }
        let mut pid = 0;
        let started = libc::posix_spawnattr_setflags(&mut attr, flags) == 0
            && responsibility_spawnattrs_setdisclaim(&mut attr, 1) == 0
            && (0..3).all(|fd| {
                libc::posix_spawn_file_actions_addopen(&mut files, fd, null, libc::O_RDWR, 0) == 0
            })
            && libc::posix_spawn(
                &mut pid,
                app.as_ptr(),
                &files,
                &attr,
                argv.as_ptr(),
                envp.as_ptr(),
            ) == 0;
        libc::posix_spawn_file_actions_destroy(&mut files);
        libc::posix_spawnattr_destroy(&mut attr);
        started.then_some(pid)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn role_of(line: &str) -> Option<bool> {
        role(&line.split(' ').map(str::to_string).collect::<Vec<_>>())
    }

    #[test]
    fn only_launch_commands_may_replace_a_broker() {
        assert_eq!(role_of("__local-pane pane-1 /bin/sh"), Some(true));
        assert_eq!(role_of("--json server start"), Some(true));
        assert_eq!(role_of("session run build -- make"), Some(false));
        assert_eq!(role_of("server connect"), Some(false));
    }

    #[test]
    fn commands_that_never_start_a_broker_stay_out() {
        for line in [
            "server status",
            "server stop",
            "server serve",
            "server install host",
            "remote list host",
            "session remote list host",
            "session export",
            "connect host",
            "tree",
        ] {
            assert_eq!(role_of(line), None, "{line}");
        }
    }

    #[test]
    fn a_program_that_ended_but_was_not_reaped_counts_as_gone() {
        let mut child = std::process::Command::new("/usr/bin/true").spawn().unwrap();
        let pid = child.id() as libc::pid_t;
        assert!(wait(5, || parent(pid).is_none()));
        assert_eq!(unsafe { libc::kill(pid, 0) }, 0, "still a zombie");
        child.wait().unwrap();
    }

    #[test]
    fn only_a_bundled_broker_is_recognized() {
        let own = std::process::id() as libc::pid_t;
        assert_eq!(parent(own), Some(unsafe { libc::getppid() }));
        assert!(!anchored(1));
        assert!(bundled(Path::new(
            "/Applications/Tako.app/Contents/Helpers/tako-server"
        )));
        assert!(bundled(Path::new("")));
        assert!(!bundled(Path::new("/opt/tako/tako")));
        assert!(!bundled(&path(own)));
    }
}
