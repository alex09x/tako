/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! What an update and an installation do to the files.

use super::*;

#[test]
fn an_update_replaces_the_tools_and_the_server_of_an_older_tako() {
    let mut host = Stand::older("update");
    host.runs(".local/bin/tako", &OLDER);
    let done = host.act("update").unwrap();
    assert_eq!(done["version"], "0.4.0");
    assert_eq!(done["updated"], true);
    assert_eq!(done["server"], "restarted");
    assert_eq!(host.tools(), host.new);
    assert_eq!(host.leftovers(), [""; 0]);
    for name in package::NAMES {
        let tool = fs::metadata(host.home.join(".local/bin").join(name)).unwrap();
        assert_eq!(tool.mode() & 0o777, 0o700);
    }
    assert!(!host.still_runs());
    let log = host.log().join("|");
    let calls = "--version|server --help|--json server status\
        |server stop --pid PID|server start|--json server status";
    let pid = fs::read_to_string(host.home.join("pid")).unwrap();
    assert_eq!(log, calls.replace("PID", &pid));
}

#[test]
fn a_runtime_alone_is_replaced_too() {
    let host = Stand::new("runtime");
    host.has(&runtime("old", ":"), &host.new[1]);
    assert_eq!(host.act("update").unwrap()["updated"], true);
    assert_eq!(host.tools(), host.new);
}

#[test]
fn newer_tools_are_never_replaced() {
    let mut host = Stand::new("newer");
    for version in ["0.4.1", "0.10.0", "1.0"] {
        host.has(&runtime("newer", ":"), &tool(version, ":"));
        host.runs(".local/bin/tako", &OLDER);
        let reason =
            format!("This host has Tako Server {version}, which is newer. Update Tako here.");
        host.refuses("update", &reason);
        assert!(host.still_runs());
    }
}

#[test]
fn nothing_changes_if_the_new_tools_do_not_run_there() {
    let fails = "echo; echo tako: GLIBC_2.39 not found >&2; echo >&2; exit 1";
    for (at, tool) in [(0, runtime("new", fails)), (1, tool("", fails))] {
        let mut host = Stand::older("glibc");
        host.runs(".local/bin/tako", &OLDER);
        host.new[at] = tool;
        host.refuses("update", "tako: GLIBC_2.39 not found");
        assert!(host.still_runs());
        let new = host.new.clone();
        fs::remove_dir_all(host.home.join(".local")).unwrap();
        host.new = new;
        host.refuses("install", "tako: GLIBC_2.39 not found");
    }
}

#[test]
fn a_failure_on_the_host_leaves_the_old_tools() {
    for (program, script, reason) in [
        ("cat", "exec head -c 5", "The upload is incomplete."),
        ("cp", "echo cp: no room >&2; exit 1", "cp: no room"),
        (
            "mktemp",
            "echo hello",
            "Unexpected SSH response. Check remote shell startup output.",
        ),
        // The session runtime is new by then and has to go back.
        (
            "mv",
            r#"case "$*" in *" tako ../tako") echo mv: no room >&2; exit 1 ;; esac
exec /bin/mv "$@""#,
            "mv: no room",
        ),
    ] {
        let mut host = Stand::older(program);
        host.runs(".local/bin/tako", &OLDER);
        host.write(
            &format!("programs/{program}"),
            &format!("#!/bin/sh\n{script}\n"),
        );
        host.refuses("update", reason);
        assert!(host.still_runs());
    }
}

#[test]
fn the_old_runtime_is_kept_if_it_cannot_go_back() {
    let host = Stand::older("stuck");
    let mv = r#"case "$*" in *" tako ../tako" | *" old "*) echo mv: no room >&2; exit 1 ;; esac
exec /bin/mv "$@""#;
    host.write("programs/mv", &format!("#!/bin/sh\n{mv}\n"));
    let error = host.act("update").unwrap_err();
    let left = host.leftovers();
    assert_eq!(left.len(), 1, "{left:?}");
    let place = format!(".local/bin/{}/old", left[0]);
    let says = "Only a part is updated. The old tako-session is in ";
    assert!(
        error.starts_with(says) && error.ends_with(&format!("/{place}.")),
        "{error}"
    );
    let old = fs::read_to_string(host.home.join(place)).unwrap();
    assert_eq!(old, runtime("old", ":"));
    assert_eq!(host.tools(), [host.new[0].clone(), tool("", ":")]);
}

/// Two computers update a host at the same time, each with its own version.
#[test]
fn two_updates_leave_the_pair_of_one() {
    // The first one of the second round has to go back.
    for fails in [false, true] {
        let host = Stand::older("two");
        let later = [runtime("later", ":"), tool("0.4.1", ":")];
        if fails {
            let mv = r##"#!/bin/sh
case "$*" in *" tako ../tako") if mkdir "$HOME/once" 2>/dev/null; then
  echo mv: no room >&2; exit 1; fi ;;
esac
exec /bin/mv "$@"
"##;
            host.write("programs/mv", mv);
        }
        // Both have looked at the old tools and wait for the same moment.
        let lock = host.home.join(".local/bin/.tako.lock");
        fs::create_dir(&lock).unwrap();
        host.write(
            "programs/sleep",
            "#!/bin/sh\necho >> \"$HOME/waits.$PPID\"\nexec /bin/sleep 0.01\n",
        );
        let waiting = || {
            let files = fs::read_dir(&host.home).unwrap();
            let names = files.map(|file| file.unwrap().file_name().into_string().unwrap());
            names.filter(|name| name.starts_with("waits.")).count()
        };
        let results = std::thread::scope(|scope| {
            let one = scope.spawn(|| host.with(&host.new, "0.4.0", "update", true));
            let two = scope.spawn(|| host.with(&later, "0.4.1", "update", true));
            while waiting() < 2 {
                assert!(!one.is_finished() && !two.is_finished());
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            fs::remove_dir(&lock).unwrap();
            [one.join().unwrap(), two.join().unwrap()]
        });
        let done = results.iter().position(Result::is_ok).unwrap();
        assert_eq!(host.tools(), [&host.new, &later][done].clone());
        let error = results[1 - done].clone().unwrap_err();
        let says = match fails {
            true => "mv: no room",
            false => "Somebody else has changed the tools there. Try again.",
        };
        assert_eq!(error, says);
        assert_eq!(host.leftovers(), [""; 0]);
    }
}

/// The connection breaks while one of the two is there. The shell hears of it
/// when the program it waits for has ended.
#[test]
fn both_tools_are_replaced_or_none() {
    for (action, program) in [("update", "mv"), ("install", "ln"), ("update", "cp")] {
        let host = match action {
            "update" => Stand::older("signal"),
            _ => Stand::new("signal"),
        };
        let before = host.tools();
        let script = format!("#!/bin/sh\n/bin/{program} \"$@\" || exit\nkill -HUP $PPID\n");
        host.write(&format!("programs/{program}"), &script);
        let done = host.act(action);
        // `cp` runs in the last moment to stop, and the shell may miss it.
        if program == "cp" && done.is_err() {
            assert_eq!(host.tools(), before);
        } else {
            assert_eq!(done.unwrap()["version"], "0.4.0", "{action}");
            assert_eq!(host.tools(), host.new);
        }
        assert_eq!(host.leftovers(), [""; 0]);
    }
}

/// The computer went down in the middle of an update.
#[test]
fn a_lock_that_nobody_has_is_told() {
    let mut host = Stand::older("lock");
    host.runs(".local/bin/tako", &OLDER);
    fs::create_dir(host.home.join(".local/bin/.tako.lock")).unwrap();
    host.write("programs/sleep", "#!/bin/sh\nexit\n");
    let before = host.tools();
    assert_eq!(
        host.act("update").unwrap_err(),
        "Another update is at work there. If none is, remove ~/.local/bin/.tako.lock."
    );
    assert_eq!(host.tools(), before);
    assert_eq!(host.leftovers(), [".tako.lock"]);
    assert!(host.still_runs());
}

/// Somebody updates the host from another computer at the same time.
#[test]
fn tools_that_have_changed_meanwhile_stay() {
    for name in package::NAMES {
        let mut host = Stand::older("meanwhile");
        host.runs(".local/bin/tako", &OLDER);
        let mut tools = host.tools();
        let at = package::NAMES.iter().position(|n| *n == name).unwrap();
        tools[at] = "newer\n".into();
        let chmod = format!("#!/bin/sh\necho newer > ../{name}\nexec /bin/chmod \"$@\"\n");
        host.write("programs/chmod", &chmod);
        let error = host.act("update").unwrap_err();
        assert_eq!(
            error,
            "Somebody else has changed the tools there. Try again."
        );
        assert_eq!(host.tools(), tools);
        assert_eq!(host.leftovers(), [""; 0]);
        assert!(host.still_runs());
    }
}

#[test]
fn a_link_is_left_alone() {
    for name in package::NAMES {
        let host = Stand::older("link");
        let tool = host.home.join(".local/bin").join(name);
        fs::rename(&tool, host.home.join("elsewhere")).unwrap();
        symlink("../../elsewhere", &tool).unwrap();
        let reason = format!("~/.local/bin/{name} is a link. Update what it points to.");
        host.refuses("update", &reason);
        assert!(tool.is_symlink());
    }
}

#[test]
fn an_installation_replaces_nothing() {
    let host = Stand::new("install");
    let missing = "Tako Server is not installed there. Use server install HOST.";
    assert_eq!(host.act("update").unwrap_err(), missing);
    assert!(!host.home.join(".local").exists());
    assert_eq!(host.act("install").unwrap()["version"], "0.4.0");
    assert_eq!(host.tools(), host.new);
    assert_eq!(host.leftovers(), [""; 0]);
    assert_eq!(host.log(), ["server --help"]);
    let bin = fs::metadata(host.home.join(".local/bin")).unwrap();
    assert_eq!(bin.mode() & 0o777, 0o700);
    host.refuses(
        "install",
        "Tako Server is installed there. Use server update HOST.",
    );
}

#[test]
fn an_installation_that_somebody_disturbs_leaves_nothing() {
    let host = Stand::new("race");
    host.write(
        "programs/chmod",
        "#!/bin/sh\necho mine > ../tako\nexec /bin/chmod \"$@\"\n",
    );
    let error = host.act("install").unwrap_err();
    assert_eq!(
        error,
        "There is a ~/.local/bin/tako already. It was left untouched."
    );
    assert_eq!(host.tools(), ["", "mine\n"]);
    assert_eq!(host.leftovers(), [""; 0]);
    for action in ["probe", "install", "update"] {
        let error = host.act(action).unwrap_err();
        assert!(error.starts_with("Incomplete installation"), "{error}");
    }

    let host = Stand::new("half");
    let ln =
        "case \"$*\" in \"tako ../tako\") echo ln: no >&2; exit 1 ;; esac\nexec /bin/ln \"$@\"";
    host.write("programs/ln", &format!("#!/bin/sh\n{ln}\n"));
    assert_eq!(host.act("install").unwrap_err(), "ln: no");
    assert_eq!(host.tools(), [""; 2]);
    assert_eq!(host.leftovers(), [""; 0]);
}
