// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

use super::*;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};

/// Everything that `tell` sends to the app for the pane "A".
fn told(name: &str, tell: impl FnOnce(&Pane)) -> Vec<Value> {
    let dir = std::env::temp_dir().join(format!("takoctl-{name}-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("s.sock");
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path).unwrap();
    let app = std::thread::spawn(move || {
        let mut requests = Vec::new();
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut line = String::new();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            if reader.read_line(&mut line).unwrap() == 0 {
                break;
            }
            requests.push(serde_json::from_str(&line).unwrap());
            writeln!(stream, "{}", json!({"ok":true,"result":{}})).unwrap();
        }
        requests
    });
    tell(&Pane {
        socket: path.to_str().unwrap().to_owned(),
        id: "A".to_owned(),
    });
    // Nothing on a connection ends the list.
    drop(UnixStream::connect(&path).unwrap());
    let requests = app.join().unwrap();
    let _ = std::fs::remove_dir_all(dir);
    requests
}

#[test]
fn a_view_asks_its_own_pane_for_the_grid() {
    let told = told("grid", |pane| {
        pane.grid(Some((24, 80)));
        pane.grid(None);
    });
    let request = |args| json!({"cmd":"pane","from":"A","args":args});
    assert_eq!(
        told,
        [
            request(json!({"target":"A","action":"grid","rows":24,"cols":80})),
            request(json!({"target":"A","action":"grid"})),
        ]
    );
}

#[test]
fn a_message_from_the_session_does_not_choose_where_it_goes() {
    let mut event = json!({"status":"working","progress":"40","notify":true,"text":"Build"});
    for (key, value) in [("target", "B"), ("action", "close"), ("cmd", "pane")] {
        event[key] = json!(value);
    }
    let told = told("signal", |pane| {
        pane.signal(&event);
        pane.signal(&json!({"progress":"clear"}));
        pane.signal(&json!({"status":"working","text":"\u{1b}[2J"}));
        pane.signal(&json!({"status":"anything else"}));
    });
    let request = |cmd, args| json!({"cmd":cmd,"from":"A","args":args});
    assert_eq!(
        told,
        [
            request(
                "status",
                json!({"target":"A","action":"set","status":"working","text":"Build"})
            ),
            request("progress", json!({"target":"A","action":"set","value":40})),
            request(
                "notify",
                json!({"target":"A","title":"Tako Remote","text":"Build"})
            ),
            request("progress", json!({"target":"A","action":"clear"})),
        ]
    );
}

#[test]
fn a_pane_without_a_socket_is_asked_in_the_output() {
    let looks = std::cell::Cell::new(0);
    // The app is busy, and gets to it at the third look.
    let late = || {
        looks.set(looks.get() + 1);
        looks.get() == 3
    };
    let request = b"\x1b[8;24;80t";
    let mut out = Vec::new();
    ask_in_output(&mut out, (24, 80), late, LONG);
    assert_eq!((out.as_slice(), looks.get()), (&request[..], 3));

    // It may have the size by accident, and has to keep it.
    out.clear();
    let asked = Instant::now();
    ask_in_output(&mut out, (24, 80), || true, LONG);
    assert!(out == request && asked.elapsed() < SHORT);

    let asked = Instant::now();
    ask_in_output(&mut out, (24, 80), || false, Duration::from_millis(60));
    let waited = asked.elapsed();
    assert!(waited >= Duration::from_millis(60) && waited < LONG);
}

#[test]
fn only_a_tako_without_a_socket_is_asked_in_the_output() {
    let hears = |socket: Option<&str>, pane: Option<&str>, leads| {
        let var = |name: &str| match name {
            "TAKO_SOCKET" => socket.map(Into::into),
            "TAKO_SURFACE_ID" => pane.map(Into::into),
            other => panic!("{other}"),
        };
        only_hears_output(var, leads)
    };
    assert!(hears(Some(""), Some("A"), true));
    assert!(!hears(Some(""), Some("A"), false), "typed in a shell");
    for (socket, pane) in [
        (Some("/s.sock"), Some("A")),
        (None, Some("A")),
        (Some(""), None),
        (Some(""), Some("")),
    ] {
        assert!(!hears(socket, pane, true), "{socket:?} {pane:?}");
    }
}
