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
use std::os::unix::{fs::FileTypeExt, net::UnixStream};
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
        [
            "server",
            "connect" | "list" | "layout" | "metadata" | "bench",
            ..,
        ] => Some(false),
        [
            "session",
            "list" | "create" | "run" | "attach" | "view" | "close" | "close-all" | "snapshot"
            | "info-live",
            ..,
        ] => Some(false),
        _ => None,
    }
}

/// What a command finds that needs the broker.
enum Broker {
    /// None runs, or none any more.
    Gone,
    /// It should be replaced, but somebody has one of its sessions.
    InUse,
    Stays,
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
    let lock = |mode| unsafe { libc::flock(lock.as_raw_fd(), mode) == 0 };
    let look = || match local::connect(false) {
        Err(_) => Broker::Gone,
        Ok(_) if may_replace => stop_outdated(&dir),
        Ok(_) => Broker::Stays,
    };
    if !missing(look, lock) {
        return;
    }
    if let Some(host) = spawn(&app) {
        // The first launch of a new copy can be slow. A host that gave up is
        // not waited for.
        let ended = || unsafe { libc::waitpid(host, std::ptr::null_mut(), libc::WNOHANG) } != 0;
        wait(10, || local::connect(false).is_ok() || ended());
    }
}

/// Whether a broker has to be started. The `lock` is held then, so that nobody
/// else starts one. The sessions of Tako 0.3 also count programs that only ask
/// them something at that moment, so one look can be wrong.
fn missing(mut look: impl FnMut() -> Broker, lock: impl Fn(libc::c_int) -> bool) -> bool {
    for _ in 0..3 {
        if !lock(libc::LOCK_EX) {
            break;
        }
        match look() {
            Broker::Gone => return true,
            Broker::InUse => {}
            Broker::Stays => break,
        }
        lock(libc::LOCK_UN);
        std::thread::sleep(Duration::from_millis(10));
    }
    false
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

/// Stops a bundled broker that has no process of its own to answer for it, or
/// that is from before an update of Tako. Sessions keep running, and the
/// process that answers for them stays. A broker that anybody is attached to is
/// left alone: a command run through it would lose its exit status. Viewers do
/// not count, they come back by themselves. The broker has no single request to
/// count and stop, so one that attaches in between is cut off; that can happen
/// once, at the first launch after an update.
fn stop_outdated(dir: &Path) -> Broker {
    let Ok(mut client) = Client::open(None, false) else {
        return Broker::Stays;
    };
    let Some(pid) = client.hello["pid"].as_i64().map(|p| p as libc::pid_t) else {
        return Broker::Stays;
    };
    let program = path(pid);
    if !bundled(&program) || anchored(pid) && !outdated(&program, &client.hello["features"]) {
        return Broker::Stays;
    }
    let Ok(rows) = client.list() else {
        return Broker::Stays;
    };
    if !all_told(&rows, dir) {
        return Broker::Stays;
    }
    if rows
        .as_array()
        .iter()
        .any(|rows| rows.iter().any(|row| row["clients"] != 0))
    {
        return Broker::InUse;
    }
    let stops = client.call("server.stop", serde_json::json!({})).is_ok();
    // Unlike a signal, this does not find one that ended and was not reaped.
    if stops && wait(2, || parent(pid).is_none()) {
        Broker::Gone
    } else {
        Broker::Stays
    }
}

/// Whether the broker's list has every session that runs. It leaves out one that
/// does not answer it in time, and that one can have a client all the same. The
/// shells in Tako find their sessions in this directory, too: a `zmx` that the
/// user starts there leaves one that the broker has not made and never lists.
fn all_told(rows: &serde_json::Value, dir: &Path) -> bool {
    let (Some(rows), Ok(files)) = (rows.as_array(), std::fs::read_dir(dir.join("s"))) else {
        return false;
    };
    let told = |name: &std::ffi::OsStr| {
        rows.iter()
            .any(|row| row["name"].as_str().is_some_and(|n| name == n))
    };
    // The socket of a session that was killed stays there, and refuses.
    let ended = |path: &Path| {
        UnixStream::connect(path).is_err_and(|e| {
            matches!(
                e.kind(),
                std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotFound
            )
        })
    };
    // The broker locks a file of this name before it makes a session.
    let made = |name: &std::ffi::OsStr| {
        let mut lock = std::ffi::OsString::from("create-");
        lock.push(name);
        dir.join(lock).exists()
    };
    files.into_iter().all(|file| {
        file.is_ok_and(|file| {
            let name = file.file_name();
            let other = file.file_type().is_ok_and(|kind| !kind.is_socket());
            other || told(&name) || !made(&name) || ended(&file.path())
        })
    })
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

/// Two copies of Tako can share a broker. One that can do all this client can,
/// or more, is never replaced as long as its program exists.
fn outdated(program: &Path, features: &serde_json::Value) -> bool {
    program.as_os_str().is_empty() || super::lacks_features(features)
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
    use tako_client::FEATURES;

    fn role_of(line: &str) -> Option<bool> {
        role(&line.split(' ').map(str::to_string).collect::<Vec<_>>())
    }

    #[test]
    fn only_launch_commands_may_replace_a_broker() {
        assert_eq!(role_of("__local-pane pane-1 /bin/sh"), Some(true));
        assert_eq!(role_of("--json server start"), Some(true));
        for line in [
            "session run build -- make",
            "session attach work --takeover",
            "session view work",
            "server connect",
            "server metadata get",
        ] {
            assert_eq!(role_of(line), Some(false), "{line}");
        }
    }

    #[test]
    fn commands_that_never_start_a_broker_stay_out() {
        for line in [
            "server status",
            "server stop",
            "server serve",
            "server install host",
            "server update host",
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
    fn a_broker_in_use_gets_two_more_looks() {
        use Broker::{Gone, InUse, Stays};
        for (found, starts, looks) in [
            (vec![Gone], true, 1),
            (vec![Stays, Gone], false, 1),
            (vec![InUse, Stays, Gone], false, 2),
            (vec![InUse, InUse, Gone], true, 3),
            (vec![InUse, InUse, InUse, Gone], false, 3),
        ] {
            let held = std::cell::Cell::new(false);
            let lock = |mode| {
                held.set(mode == libc::LOCK_EX);
                true
            };
            let (mut found, mut count) = (found.into_iter(), 0);
            let look = || {
                assert!(held.get());
                count += 1;
                found.next().unwrap()
            };
            assert_eq!(missing(look, lock), starts);
            assert_eq!(count, looks);
            assert!(held.get() || !starts);
        }
        assert!(!missing(|| panic!("without the lock"), |_| false));
    }

    /// A program that hangs keeps its session from answering, and its client
    /// would go with the broker.
    #[test]
    fn a_session_that_is_not_listed_can_be_in_use() {
        use std::os::unix::net::UnixListener;
        let dir = std::path::PathBuf::from(format!("/tmp/tako-told-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("s/logs")).unwrap();
        for file in ["create-note", "s/note"] {
            std::fs::write(dir.join(file), "").unwrap();
        }
        let session = |name: &str| {
            std::fs::write(dir.join(format!("create-{name}")), "").unwrap();
            UnixListener::bind(dir.join("s").join(name)).unwrap()
        };
        let rows = |names: &[&str]| {
            names
                .iter()
                .map(|name| serde_json::json!({"name":name,"clients":0}))
                .collect()
        };
        assert!(all_told(&rows(&[]), &dir));
        drop(session("killed"));
        assert!(all_told(&rows(&[]), &dir));
        let _one = session("one");
        assert!(!all_told(&rows(&[]), &dir));
        assert!(all_told(&rows(&["one"]), &dir));
        // Somebody else's.
        let _foreign = UnixListener::bind(dir.join("s/foreign")).unwrap();
        assert!(all_told(&rows(&["one"]), &dir));
        let _hangs = session("hangs");
        assert!(!all_told(&rows(&["one"]), &dir));
        assert!(all_told(&rows(&["hangs", "one"]), &dir));
        assert!(!all_told(&serde_json::Value::Null, &dir));
        assert!(!all_told(&rows(&["hangs", "one"]), &dir.join("none")));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_broker_from_before_an_update_is_outdated() {
        let program = Path::new("/Applications/Tako.app/Contents/Helpers/tako-server");
        let current = serde_json::json!(FEATURES);
        assert!(!outdated(program, &current));
        // Its file is gone, whatever it can do.
        assert!(outdated(Path::new(""), &current));
        // Tako 0.3.x lists what every client may use, and nothing else.
        let older = serde_json::json!(["session.run", "layout.v1", "session.closeAll"]);
        assert!(outdated(program, &older));
        assert!(outdated(program, &serde_json::Value::Null));
        let mut newer = older.as_array().unwrap().clone();
        newer.push("something.new".into());
        assert!(outdated(program, &newer.clone().into()));
        newer.extend(FEATURES.map(Into::into));
        assert!(!outdated(program, &newer.clone().into()));
        // One single feature less counts as well.
        newer.pop();
        assert!(outdated(program, &newer.into()));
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
