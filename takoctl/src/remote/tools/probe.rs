/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! What a host has.

use super::Host;
use super::package::{self, SUM};
use serde_json::{Value, json};
use tako_client::wire::Result;

const LOOK: &str = r#"
set -eu
uname -sm
cd "$HOME"
a=.local/bin/tako-session
b=.local/bin/tako
if test -f "$a" && test -x "$a" && test -f "$b" && test -x "$b"; then
  echo ready
  sum "$a"
  sum "$b"
  "$b" --version || :
elif test -e "$a" || test -L "$a" || test -e "$b" || test -L "$b"; then
  echo conflict
else
  echo missing
fi"#;

pub(super) struct Found {
    pub target: &'static str,
    /// The hashes of both tools, if they are there.
    pub sums: Option<[String; 2]>,
    /// Tools before 0.4 do not tell it.
    pub version: Option<String>,
}

impl Found {
    pub fn on(host: &Host) -> Result<Self> {
        Self::parse(&host.sh(&format!("{SUM}{LOOK}"))?)
    }

    pub fn parse(text: &str) -> Result<Self> {
        let unexpected = "Unexpected SSH response. Check remote shell startup output.";
        let mut lines = text.lines();
        let mut found = Self {
            target: package::platform(lines.next().unwrap_or(""))?,
            sums: None,
            version: None,
        };
        let sum = |line: Option<&str>| {
            let sum = line.filter(|line| line.len() == 64);
            sum.map(str::to_owned).ok_or(unexpected)
        };
        match lines.next() {
            Some("ready") => {
                found.sums = Some([sum(lines.next())?, sum(lines.next())?]);
                let version = lines.next().and_then(|line| line.strip_prefix("tako "));
                found.version = version.map(str::to_owned);
            }
            Some("missing") => {}
            Some("conflict") => {
                return Err(
                    "Incomplete installation in ~/.local/bin. Existing files were left untouched."
                        .into(),
                );
            }
            _ => return Err(unexpected.into()),
        }
        match lines.next() {
            None => Ok(found),
            Some(_) => Err(unexpected.into()),
        }
    }

    /// The version there if it is newer than the one of `pin`.
    pub fn newer(&self, pin: &Value) -> Option<&str> {
        let ours = number(pin["version"].as_str()?);
        let version = self.version.as_deref()?;
        (number(version) > ours).then_some(version)
    }

    /// Whether an update brings something newer.
    fn outdated(&self, pin: &Value) -> bool {
        let Some(sums) = &self.sums else { return false };
        let ours = number(pin["version"].as_str().unwrap_or(""));
        let older = self.version.as_deref().is_none_or(|v| number(v) < ours);
        older && *sums != package::sums(pin, self.target)
    }

    /// The version of tools that do not tell it stays unknown, unless they are
    /// the pinned ones.
    pub fn report(&self, pin: &Value) -> Value {
        let ours = &pin["version"];
        let pinned = self.sums == Some(package::sums(pin, self.target));
        let version = match &self.version {
            Some(version) => json!(version),
            None if pinned => ours.clone(),
            None => Value::Null,
        };
        json!({
            "target":self.target, "installed":self.sums.is_some(), "version":version,
            "availableVersion":ours, "outdated":self.outdated(pin)
        })
    }
}

/// The parts of a version, to compare it with another one.
fn number(version: &str) -> [u32; 3] {
    let mut parts = version.split('.').map(|part| {
        let digits = part.find(|c: char| !c.is_ascii_digit());
        part[..digits.unwrap_or(part.len())].parse().unwrap_or(0)
    });
    [(); 3].map(|_| parts.next().unwrap_or(0))
}
