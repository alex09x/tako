/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! The tools for a host as this release of Tako pins them.

use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{fs, path::PathBuf};
use tako_client::wire::{Result, error};

/// In the order in which they are put in place. A server can start a runtime
/// that is newer than itself.
pub(super) const NAMES: [&str; 2] = ["tako-session", "tako"];

/// A function for scripts that prints the hash of a file.
pub(super) const SUM: &str = r#"sum() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -c1-64
}"#;

pub(super) fn pin() -> Result<Value> {
    serde_json::from_str(include_str!("../../../../packaging/remote-tools.json")).map_err(error)
}

/// The hashes of both tools, as hex digits.
pub(super) fn sums(pin: &Value, target: &str) -> [String; 2] {
    NAMES.map(|name| pin["platforms"][target][name].as_str().unwrap_or("").into())
}

pub(super) fn platform(system: &str) -> Result<&'static str> {
    match system {
        "Linux x86_64" => Ok("linux-x86_64"),
        "Linux aarch64" | "Linux arm64" => Ok("linux-arm64"),
        "Darwin arm64" => Ok("macos-arm64"),
        _ => Err("Supported servers: Linux x86_64, Linux arm64 and macOS arm64".into()),
    }
}

pub(super) struct Package {
    /// The contents of both tools and their hashes.
    pub tools: [(Vec<u8>, String); 2],
}

impl Package {
    /// The bundled tools, or the `files` that somebody has named: the server and
    /// the session runtime. Both have to be those of the release.
    pub fn load(target: &str, files: &[&str], pin: &Value) -> Result<Self> {
        let [session, server] = match files {
            [] => {
                let exe = std::env::current_exe().map_err(error)?;
                let root = exe.parent().ok_or("no CLI path")?;
                let dir = std::env::var_os("TAKO_REMOTE_PACKAGES")
                    .map(PathBuf::from)
                    .unwrap_or_else(|| root.join("../Resources/Remote"))
                    .join(target);
                NAMES.map(|name| dir.join(name))
            }
            [server, session] => [session, server].map(PathBuf::from),
            _ => return Err("supply both target binaries, or neither".into()),
        };
        let [session_sum, server_sum] = sums(pin, target);
        let read = |path: PathBuf, sum: String, what: &str| {
            let data = fs::read(&path).map_err(|e| {
                format!("{}: {e}; supply a {target} CLI and runtime", path.display())
            })?;
            if format!("{:x}", Sha256::digest(&data)) != sum {
                return Err(format!("{what} hash does not match release pin"));
            }
            Ok((data, sum))
        };
        let session = read(session, session_sum, "runtime")?;
        let server = read(server, server_sum, "server")?;
        Ok(Self {
            tools: [session, server],
        })
    }
}
