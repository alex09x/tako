// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

#[cfg(target_os = "macos")]
mod anchor;
mod install;
mod pane;
mod signals;
#[cfg(test)]
mod tests;
use std::process::ExitCode;
use tako_client::FEATURES;
use tako_client::commands::{self, HELP};

/// Whether a server with these `features` can do less than this client.
fn lacks_features(features: &serde_json::Value) -> bool {
    let known = features.as_array().map_or(&[][..], Vec::as_slice);
    !FEATURES.iter().all(|f| known.iter().any(|k| k == f))
}

fn dispatch(argv: &[String]) -> Option<ExitCode> {
    let raw: Vec<_> = argv.iter().map(String::as_str).collect();
    let (json, args) = match raw.as_slice() {
        ["--json", rest @ ..] => (true, rest),
        other => (false, other),
    };
    if let ["server", action @ ("install" | "probe"), host, files @ ..] = args {
        let result = match *action {
            "probe" if files.is_empty() => install::probe(host),
            "probe" => Err("expected server probe HOST".into()),
            _ => install::install(host, files),
        };
        return Some(match result {
            Ok(result) => {
                if json {
                    println!("{}", serde_json::json!({"ok":true,"result":result}));
                } else {
                    println!("{result}");
                }
                ExitCode::SUCCESS
            }
            Err(e) => {
                if json {
                    println!("{}", serde_json::json!({"ok":false,"error":{"message":e}}));
                } else {
                    eprintln!("tako: {e}");
                }
                ExitCode::FAILURE
            }
        });
    }
    if matches!(args, ["server", "serve" | "connect"]) {
        use std::os::unix::process::CommandExt;
        let result = tako_client::local::executable().map(|path| {
            std::process::Command::new(path)
                .args(args)
                .exec()
                .to_string()
        });
        eprintln!("tako: {}", result.unwrap_or_else(|e| e));
        return Some(ExitCode::FAILURE);
    }
    commands::dispatch(argv, signals::CALLBACKS)
}

pub fn entry(args: Vec<String>) -> ExitCode {
    let mut argv = &args[1..];
    #[cfg(target_os = "macos")]
    if let Some(may_replace) = anchor::role(argv) {
        anchor::ensure(may_replace);
    }
    if let [cmd, name, shell @ ..] = argv
        && cmd == "__local-pane"
    {
        let args: Vec<_> = shell.iter().map(String::as_str).collect();
        return match pane::connect(name, &args) {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("Tako Server: {e}");
                ExitCode::FAILURE
            }
        };
    }
    if let [flag, rest @ ..] = argv
        && flag == "--share-ssh"
    {
        // No other threads have started at CLI entry.
        unsafe {
            std::env::set_var("TAKO_REMOTE_SHARE", "1");
        }
        argv = rest;
    }
    if let [flag, port, cmd, ..] = argv
        && flag == "--ssh-port"
        && (cmd == "remote" || cmd == "connect" || cmd == "server")
    {
        // Entry runs before starting any threads.
        unsafe {
            std::env::set_var("TAKO_REMOTE_PORT", port);
        }
        return dispatch(&argv[2..]).unwrap_or(ExitCode::FAILURE);
    }
    let unified = std::path::Path::new(&args[0])
        .file_name()
        .is_some_and(|v| v == "tako");
    if unified && (argv.is_empty() || matches!(argv[0].as_str(), "help" | "--help" | "-h")) {
        println!(
            "tako · terminal and remote sessions\n{HELP}\n  tako server probe HOST\n  tako server install HOST [CLI_PATH SESSION_PATH]\n{}",
            crate::USAGE
        );
        return ExitCode::SUCCESS;
    }
    let words: Vec<_> = argv.iter().map(String::as_str).collect();
    if let Some(result) = commands::from_session(&words) {
        return match result {
            Ok(_) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("tako: {e}");
                ExitCode::FAILURE
            }
        };
    }
    dispatch(argv).unwrap_or_else(|| crate::run_cli(argv))
}
