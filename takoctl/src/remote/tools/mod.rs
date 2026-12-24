/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! `tako` and `tako-session` in `~/.local/bin` of another host: what is there,
//! the first installation, and an update of what an older Tako has installed.

mod package;
mod place;
mod probe;
mod server;
#[cfg(test)]
mod tests;

use package::Package;
use probe::Found;
use serde_json::{Value, json};
use std::io::Write;
use std::process::{Command, Stdio};
use tako_client::wire::{Result, error};

pub(super) fn run(action: &str, host: &str, files: &[&str]) -> Result<Value> {
    let ssh = || tako_client::ssh(host);
    let pin = package::pin()?;
    Host { ssh: &ssh, pin }.run(action, files)
}

struct Host<'a> {
    /// Starts ssh to the host. The command for the shell there comes last.
    ssh: &'a dyn Fn() -> Result<Command>,
    /// The version, and the hashes of its tools for each platform.
    pin: Value,
}

impl Host<'_> {
    fn run(&self, action: &str, files: &[&str]) -> Result<Value> {
        let found = Found::on(self)?;
        let load = || Package::load(found.target, files, &self.pin);
        match (action, &found.sums) {
            ("probe", _) if files.is_empty() => Ok(found.report(&self.pin)),
            ("install", None) => {
                place::install(self, &load()?)?;
                Ok(json!({"target":found.target,"version":self.pin["version"]}))
            }
            ("install", Some(_)) => {
                Err("Tako Server is installed there. Use server update HOST.".into())
            }
            ("update", None) => {
                Err("Tako Server is not installed there. Use server install HOST.".into())
            }
            ("update", Some(sums)) => {
                if let Some(version) = found.newer(&self.pin) {
                    return Err(format!(
                        "This host has Tako Server {version}, which is newer. Update Tako here."
                    ));
                }
                let updated = *sums != package::sums(&self.pin, found.target);
                if updated {
                    place::update(self, &load()?, sums)?;
                }
                let server = server::renew(self, updated)
                    .map_err(|e| format!("The server there did not restart: {e}"))?;
                Ok(json!({
                    "target":found.target, "version":self.pin["version"],
                    "updated":updated, "server":server
                }))
            }
            _ => Err("expected server probe HOST".into()),
        }
    }

    /// Runs `script` in a POSIX shell there and returns what it prints. The last
    /// thing it says is the error if it fails.
    fn sh(&self, script: &str) -> Result<String> {
        self.feed(script, &[])
    }

    /// The same for a script that reads `input`. It gets an end of file as soon
    /// as everything is written.
    fn feed(&self, script: &str, input: &[u8]) -> Result<String> {
        debug_assert!(!script.contains('\''));
        let mut ssh = (self.ssh)()?
            .arg(format!("sh -c '{script}'"))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(error)?;
        // A script that does not read everything tells why.
        let _ = ssh.stdin.take().map(|mut stdin| stdin.write_all(input));
        let output = ssh.wait_with_output().map_err(error)?;
        if output.status.success() {
            return String::from_utf8(output.stdout).map_err(error);
        }
        let said = String::from_utf8_lossy(&output.stderr);
        let last = said.lines().rev().find(|line| !line.trim().is_empty());
        Err(match output.status.code() {
            // That is how ssh itself fails.
            Some(255) => format!("SSH failed. {}", last.unwrap_or("Check host and SSH keys.")),
            _ => last.unwrap_or("The host gave no reason.").to_owned(),
        })
    }
}
