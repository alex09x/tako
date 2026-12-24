/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! Which server is restarted after an update, and how.

use super::*;

#[test]
fn a_login_service_is_restarted_by_its_manager() {
    for (manager, asks, restarts, says) in [
        (
            "systemctl",
            "--user show -p MainPID --value tako-remote.service",
            "--user restart tako-remote.service",
            "NUMBER",
        ),
        (
            "launchctl",
            "print JOB",
            "kickstart -k JOB",
            "\tpid = NUMBER",
        ),
    ] {
        let mut host = Stand::older(manager);
        host.runs(".local/bin/tako", &OLDER);
        // The new server needs a while.
        let script = format!(
            r#"#!/bin/sh
cd "$HOME"
job="gui/$(id -u)/com.tako-core.remote"
case "$*" in
"{asks}") echo "{says}" ;;
"{restarts}")
  echo restart >> log; kill "$(cat pid)"; tells '{{}}'
  (sleep 0.3; begins .local/bin/tako) >/dev/null 2>&1 & ;;
esac
"#
        );
        let pid = fs::read_to_string(host.home.join("pid")).unwrap();
        let script = script.replace("JOB", "$job").replace("NUMBER", &pid);
        host.write(&format!("programs/{manager}"), &script);
        assert_eq!(host.act("update").unwrap()["server"], "restarted");
        assert!(!host.still_runs());
        let log = host.log();
        assert_eq!(log[3], "restart");
        assert!(log.len() > 5, "{log:?}");
        assert!(log[4..].iter().all(|call| call == "--json server status"));
    }
}

#[test]
fn a_login_service_that_is_another_process_is_left_alone() {
    let mut host = Stand::older("other");
    host.runs(".local/bin/tako", &OLDER);
    let pid = fs::read_to_string(host.home.join("pid")).unwrap();
    for (manager, says) in [
        ("systemctl", format!("{pid}1")),
        ("launchctl", format!("\tpid = {pid}1")),
    ] {
        let script = format!("#!/bin/sh\necho {manager} >> \"$HOME/asked\"\necho \"{says}\"\n");
        host.write(&format!("programs/{manager}"), &script);
    }
    assert_eq!(host.act("update").unwrap()["server"], "restarted");
    assert_eq!(host.log()[3], format!("server stop --pid {pid}"));
    let asked = fs::read_to_string(host.home.join("asked")).unwrap();
    assert_eq!(asked, "systemctl\nlaunchctl\n");
}

#[test]
fn what_is_current_is_left_alone() {
    let path = r#"cd "$HOME/.local/bin"; echo "$(pwd -P)/tako""#;
    let number = r#"printf "p1\nftxt\ni1\nftxt\ni%s\n" "$(stat -f %i "$HOME/.local/bin/tako")""#;
    let mut ways = vec![(path, "exit 1")];
    if cfg!(target_os = "macos") {
        ways.push(("exit 1", number));
    }
    for (file, inode) in ways {
        let mut host = Stand::new("current");
        let [runtime, server] = host.new.clone();
        host.has(&runtime, &server);
        host.runs(".local/bin/tako", &FEATURES);
        host.tells(file, inode);
        let tool = || {
            fs::metadata(host.home.join(".local/bin/tako"))
                .unwrap()
                .ino()
        };
        let before = tool();
        let done = host.act("update").unwrap();
        assert_eq!(done["updated"], false);
        assert_eq!(done["server"], "current");
        assert_eq!(tool(), before);
        assert!(host.still_runs());
        assert_eq!(host.log().join("|"), "--version|--json server status");
    }
}

/// The connection of an update can break right after the tools are in place.
#[test]
fn a_server_from_before_the_tools_is_restarted() {
    let mut host = Stand::new("server");
    let [runtime, server] = host.new.clone();
    host.has(&runtime, &server);
    host.runs(".local/bin/tako", &FEATURES);
    let done = host.act("update").unwrap();
    assert_eq!(done["updated"], false);
    assert_eq!(done["server"], "restarted");
    assert!(!host.still_runs());
}

#[test]
fn a_server_whose_file_is_unknown_is_known_by_what_it_can_do() {
    // One feature less is enough.
    for (features, says) in [(&FEATURES[..], "current"), (&FEATURES[1..], "restarted")] {
        let mut host = Stand::new("unknown");
        let [runtime, server] = host.new.clone();
        host.has(&runtime, &server);
        host.runs(".local/bin/tako", features);
        host.tells("exit 1", "exit 1");
        assert_eq!(host.act("update").unwrap()["server"], says);
        assert_eq!(host.still_runs(), says == "current");
    }
    let mut host = Stand::older("replaced");
    host.runs(".local/bin/tako", &FEATURES);
    host.tells("exit 1", "exit 1");
    assert_eq!(host.act("update").unwrap()["server"], "restarted");

    // Somebody has started the old one again.
    let mut host = Stand::older("back");
    host.runs(".local/bin/tako", &OLDER);
    host.write("able", "\"session.run\"");
    host.tells("exit 1", "exit 1");
    let error = host.act("update").unwrap_err();
    assert!(error.ends_with("the old one comes back"), "{error}");
}

#[test]
fn a_server_that_cannot_be_asked_is_told() {
    let host = Stand::older("broken");
    let refuses = json!({"ok":false,"error":{"message":"the server does not answer"}});
    host.write("status", &format!("{refuses}\n"));
    assert_eq!(
        host.act("update").unwrap_err(),
        "The server there did not restart: the server does not answer"
    );
    assert_eq!(host.tools(), host.new);
}

#[test]
fn a_server_is_known_by_both_names_of_its_directory() {
    for program in [".local/bin/tako", "elsewhere/bin/tako"] {
        let mut host = Stand::older("names");
        fs::rename(host.home.join(".local"), host.home.join("elsewhere")).unwrap();
        symlink("elsewhere", host.home.join(".local")).unwrap();
        // Linux tells the real path of a program.
        host.home = host.home.canonicalize().unwrap();
        host.runs(program, &OLDER);
        assert_eq!(host.act("update").unwrap()["server"], "restarted");
        assert!(!host.still_runs());
    }
}

#[test]
fn updated_tools_replace_a_server_that_can_do_the_same() {
    let mut host = Stand::older("same");
    host.runs(".local/bin/tako", &FEATURES);
    assert_eq!(host.act("update").unwrap()["server"], "restarted");
    assert!(!host.still_runs());
}

#[test]
fn the_server_of_an_app_is_left_alone() {
    for (features, says) in [(&OLDER[..], "other"), (&FEATURES[..], "current")] {
        let mut host = Stand::older("app");
        let program = "Tako.app/Contents/Helpers/tako-server";
        fs::create_dir_all(host.home.join(program).parent().unwrap()).unwrap();
        host.write(program, &tool("", ":"));
        host.runs(program, features);
        let done = host.act("update").unwrap();
        assert_eq!(done["updated"], true);
        assert_eq!(done["server"], says);
        assert!(host.still_runs());
        let calls = "--version|server --help|--json server status";
        assert_eq!(host.log().join("|"), calls);
    }
}

/// Tako.app starts its server while the old one is looked at, right before it is
/// stopped, or while the script waits for its end.
#[test]
fn a_server_that_starts_meanwhile_is_left_alone() {
    let program = "Tako.app/Contents/Helpers/tako-server";
    let list = FEATURES
        .map(|feature| format!("\\\"{feature}\\\""))
        .join(",");
    for (features, says) in [("", "other"), (list.as_str(), "current")] {
        let starts = format!(
            r#"cd "$HOME"
if mkdir taken 2>/dev/null; then begins {program} "{features}"; kill "$(cat pid)"; fi"#
        );
        for moment in ["readlink", "systemctl", "sleep"] {
            let mut host = Stand::older("comes");
            fs::create_dir_all(host.home.join(program).parent().unwrap()).unwrap();
            host.write(program, &tool("", ":"));
            host.runs(".local/bin/tako", &OLDER);
            let then = match moment {
                "readlink" => "echo /bin/sh",
                "systemctl" => "exit 1",
                _ => "exec /bin/sleep \"$@\"",
            };
            let script = format!("#!/bin/sh\n({starts})\n{then}\n");
            host.write(&format!("programs/{moment}"), &script);
            assert_eq!(host.act("update").unwrap()["server"], says, "{moment}");
            assert!(!host.still_runs());
            let pid = fs::read_to_string(host.home.join("last tako-server")).unwrap();
            let pid: i32 = pid.trim().parse().unwrap();
            // SAFETY: only asks whether the process is there.
            assert_eq!(unsafe { libc::kill(pid, 0) }, 0, "{says} {moment}");
            assert!(!host.home.join("last tako").exists());
        }
    }
}

/// Each time the server starts, the tools have changed once more.
#[test]
fn the_new_server_is_looked_at_too() {
    for (changes, stops, says) in [
        (1, 2, Ok("restarted")),
        (2, 3, Ok("restarted")),
        (3, 3, Err("the old one comes back")),
    ] {
        let mut host = Stand::older("again");
        host.runs(".local/bin/tako", &OLDER);
        let file = format!(
            r#"case "$1" in
"/proc/$(cat "$HOME/last tako" 2>/dev/null)/exe")
  for n in $(seq {changes}); do
    if mkdir "$HOME/change $n" 2>/dev/null; then echo /bin/sh; exit; fi
  done
  cd "$HOME/.local/bin"; echo "$(pwd -P)/tako" ;;
*) echo /bin/sh ;;
esac"#
        );
        host.tells(&file, "exit 1");
        let done = host.act("update");
        let done = done.as_ref().map(|done| done["server"].as_str().unwrap());
        match says {
            Ok(says) => assert_eq!(done, Ok(says)),
            Err(why) => assert!(done.unwrap_err().ends_with(why), "{done:?}"),
        }
        let log = host.log();
        let calls = log.iter().filter(|call| call.starts_with("server stop"));
        assert_eq!(calls.count(), stops, "{log:?}");
    }
}

#[test]
fn an_update_starts_no_server_where_none_runs() {
    let host = Stand::older("none");
    assert_eq!(host.act("update").unwrap()["server"], "none");
    let calls = "--version|server --help|--json server status";
    assert_eq!(host.log().join("|"), calls);
}

#[test]
fn an_old_server_that_stays_is_told() {
    let mut host = Stand::older("stays");
    host.runs(".local/bin/tako", &OLDER);
    host.new[1] = host.new[1].replace(r#"kill "$4""#, ":");
    let status = fs::read_to_string(host.home.join("status")).unwrap();
    host.write("started", &status);
    // Not the whole time that it would have.
    host.write("programs/sleep", "#!/bin/sh\nexec /bin/sleep 0.01\n");
    let error = host.act("update").unwrap_err();
    assert_eq!(
        error,
        "The server there did not restart: the old one does not end"
    );
    assert_eq!(host.tools(), host.new);
}

#[test]
fn a_server_that_does_not_come_back_is_told() {
    let mut host = Stand::older("silent");
    host.runs(".local/bin/tako", &OLDER);
    host.write("started", "{}\n");
    // Not the whole time that it would have.
    host.write("programs/sleep", "#!/bin/sh\nexec /bin/sleep 0.01\n");
    let error = host.act("update").unwrap_err();
    assert_eq!(
        error,
        "The server there did not restart: the new one does not answer"
    );
}
