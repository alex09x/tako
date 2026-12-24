/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! What is found on a host, and which files are sent there.

use super::*;

#[test]
fn a_probe_tells_whether_an_update_brings_something() {
    let host = Stand::new("probe");
    let tells = || {
        let found = host.act("probe").unwrap();
        assert_eq!(found["availableVersion"], "0.4.0");
        ["installed", "version", "outdated"].map(|key| found[key].clone())
    };
    assert_eq!(tells(), [json!(false), Value::Null, json!(false)]);
    let [runtime, server] = host.new.clone();
    host.has("the old runtime", &tool("", ":"));
    assert_eq!(tells(), [json!(true), Value::Null, json!(true)]);
    host.has(&runtime, &tool("0.3.9", ":"));
    assert_eq!(tells(), [json!(true), json!("0.3.9"), json!(true)]);
    host.has(&runtime, &server);
    assert_eq!(tells(), [json!(true), json!("0.4.0"), json!(false)]);
    // Somebody's own build of the same version, and a newer one.
    host.has("own", &server);
    assert_eq!(tells(), [json!(true), json!("0.4.0"), json!(false)]);
    host.has("newer", &tool("0.5.0-dev", ":"));
    assert_eq!(tells(), [json!(true), json!("0.5.0-dev"), json!(false)]);
    assert_eq!(host.leftovers(), [""; 0]);
    let error = host.ask("probe", true).unwrap_err();
    assert_eq!(error, "expected server probe HOST");
}

#[test]
fn pinned_tools_that_do_not_tell_their_version_are_known() {
    let mut host = Stand::new("mute");
    host.new[1] = tool("", ":");
    host.has(&host.new[0], &host.new[1]);
    let found = host.act("probe").unwrap();
    assert_eq!(found["version"], "0.4.0");
    assert_eq!(found["outdated"], false);
    assert_eq!(host.act("update").unwrap()["updated"], false);
}

#[test]
fn a_probe_distinguishes_missing_tools_from_bad_connections() {
    for (system, target) in [
        ("Linux x86_64", "linux-x86_64"),
        ("Linux aarch64", "linux-arm64"),
        ("Linux arm64", "linux-arm64"),
        ("Darwin arm64", "macos-arm64"),
    ] {
        let found = Found::parse(&format!("{system}\nmissing\n")).unwrap();
        assert_eq!(found.target, target);
        assert!(found.sums.is_none());
        let pin = package::pin().unwrap();
        assert!(
            package::sums(&pin, target)
                .iter()
                .all(|sum| sum.len() == 64)
        );
    }
    let sum = "0".repeat(64);
    for invalid in [
        "",
        "Linux x86_64\nconflict",
        "Linux x86_64\nmissing\nbanner",
        "Darwin x86_64\nmissing",
        "Linux x86_64\nready",
        &format!("Linux x86_64\nready\n{sum}\nbanner"),
        &format!("Linux x86_64\nready\n{sum}\n{sum}\ntako 0.4.0\nbanner"),
    ] {
        assert!(Found::parse(invalid).is_err(), "{invalid}");
    }
}

#[test]
fn a_failed_connection_is_told_as_one() {
    for (script, reason) in [
        ("echo denied >&2; exit 255", "SSH failed. denied"),
        ("exit 255", "SSH failed. Check host and SSH keys."),
        ("echo not here; exit 127", "The host gave no reason."),
    ] {
        let ssh = || {
            let mut shell = Command::new("/bin/sh");
            shell.args(["-c", script]);
            Ok(shell)
        };
        let host = Host {
            ssh: &ssh,
            pin: Value::Null,
        };
        assert_eq!(host.run("probe", &[]).unwrap_err(), reason);
    }
}

#[test]
fn only_pinned_tools_are_sent() {
    let host = Stand::new("pin");
    host.write("tako", "server");
    host.write("tako-session", "runtime");
    let files = ["tako", "tako-session"].map(|name| host.home.join(name));
    let files = files.each_ref().map(|path| path.to_str().unwrap());
    let load = |pins: [&str; 2], files: &[&str]| {
        let pin = json!({"platforms":{"linux-arm64":{"tako-session":pins[0],"tako":pins[1]}}});
        Package::load("linux-arm64", files, &pin).map(|package| package.tools)
    };
    let runtime = "d92c6a81b2ff50096bcda80885427d1f59a25b5f483f7055523504925d16ab23";
    let server = "b3eacd33433b31b5252351032c9b3e7a2e7aa7738d5decdf0dd6c62680853c06";
    let both = load([runtime, server], &files).unwrap();
    assert_eq!(both[0], (b"runtime".to_vec(), runtime.to_owned()));
    assert_eq!(both[1], (b"server".to_vec(), server.to_owned()));
    for (pins, files, reason) in [
        ([server, server], &files[..], "runtime hash does not match"),
        ([runtime, runtime], &files[..], "server hash does not match"),
        (["", ""], &files[..], "runtime hash does not match"),
        ([runtime, server], &files[..1], "supply both"),
    ] {
        let error = load(pins, files).err().unwrap();
        assert!(error.starts_with(reason), "{error}");
    }
    let error = load([runtime, server], &["/nowhere", files[1]])
        .err()
        .unwrap();
    assert!(
        error.ends_with("supply a linux-arm64 CLI and runtime"),
        "{error}"
    );
}
