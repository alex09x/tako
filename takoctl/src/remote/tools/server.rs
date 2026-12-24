/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! The server that runs on a host whose tools were updated.

use super::Host;
use serde_json::Value;
use tako_client::wire::{Result, error};

/// Lets the server there be the one of the `updated` tools and says what it
/// found. Sessions keep running, and clients come back by themselves. A server
/// that was started from somewhere else, as Tako does it on a Mac, belongs to
/// that program and is left alone. It can also start in the moment in which the
/// old one is stopped, so the one that runs in the end is looked at again.
pub(super) fn renew(host: &Host, updated: bool) -> Result<&'static str> {
    let look = || answer(&host.sh(r#""$HOME/.local/bin/tako" --json server status || :"#)?);
    let mut status = look()?;
    let mut stopped = None;
    for left in (0..4).rev() {
        let Some(pid) = status["pid"].as_u64() else {
            return match stopped {
                None => Ok("none"),
                Some(_) => Err("the new one does not answer".into()),
            };
        };
        let restarted = stopped.is_some_and(|old| old != pid);
        let older = super::super::lacks_features(&status["features"]);
        let told = host.sh(&format!("pid={pid}\n{ASK}"))?;
        let (file, place) = told.split_once('\n').unwrap_or_default();
        let Some(own) = is_own(place) else {
            // It has ended since.
            status = look()?;
            continue;
        };
        if !own {
            return Ok(if older { "other" } else { "current" });
        }
        let current = match file {
            "installed" => true,
            "replaced" => false,
            _ => (restarted || !updated) && !older,
        };
        if current {
            return Ok(if restarted { "restarted" } else { "current" });
        }
        if stopped == Some(pid) {
            return Err("the old one does not end".into());
        }
        if left == 0 {
            break;
        }
        status = answer(&host.sh(&format!("pid={pid}\n{RESTART}"))?)?;
        stopped = Some(pid);
    }
    Err("the old one comes back".into())
}

/// Tells whether the server `$pid` runs the file that is installed now. An update
/// whose connection broke may have left the old one running. Then come the
/// directory of the tools under both its names and the server's command line.
const ASK: &str = r#"cd "$HOME/.local/bin"
if file=$(readlink /proc/$pid/exe 2>/dev/null); then
  test "$file" = "$(pwd -P)/tako" && echo installed || echo replaced
elif test "$(uname)" = Darwin && file=$(lsof -a -p $pid -d txt -Fi 2>/dev/null); then
  echo "$file" | grep -qx "i$(stat -f %i tako)" && echo installed || echo replaced
else
  echo unknown
fi
pwd
pwd -P
cat /proc/$pid/cmdline 2>/dev/null || ps -ww -o args= -p $pid || :"#;

/// Stops the server `$pid`, and no other that may have its place by now, and
/// starts the one that is installed if none runs. One that runs as a login
/// service stays one. The next connection would also start a server, but clients
/// on the host itself may still have the old file, which cannot start any.
const RESTART: &str = r#"set -eu
tako="$HOME/.local/bin/tako"
unit=tako-remote.service
job="gui/$(id -u)/com.tako-core.remote"
service=yes
if test "$(systemctl --user show -p MainPID --value $unit 2>/dev/null)" = $pid; then
  systemctl --user restart $unit
elif launchctl print "$job" 2>/dev/null | grep -q "pid = $pid\$"; then
  launchctl kickstart -k "$job"
else
  service=no
  "$tako" server stop --pid $pid >/dev/null || :
fi
n=0
while test $n -lt 50 && kill -0 $pid 2>/dev/null; do
  sleep 0.1
  n=$((n + 1))
done
test $service = yes || "$tako" server start >/dev/null
n=0
until "$tako" --json server status || test $n -ge 100; do
  sleep 0.1
  n=$((n + 1))
done"#;

/// The last answer in `text`. It is null if no server runs.
fn answer(text: &str) -> Result<Value> {
    let last = text.lines().last().unwrap_or("");
    let mut answer: Value = serde_json::from_str(last).map_err(error)?;
    match answer["error"]["message"].as_str() {
        None | Some("broker not running") => Ok(answer["result"].take()),
        Some(message) => Err(message.to_owned()),
    }
}

/// Whether `text`, the directory of the tools under both its names and the
/// command line of the server, tells that the server is one of these tools.
/// Without a command line there is no such process.
fn is_own(text: &str) -> Option<bool> {
    let mut lines = text.splitn(3, '\n');
    let dirs = [lines.next(), lines.next()];
    let command = lines.next().unwrap_or("").replace('\0', " ");
    let command = command.trim_end();
    let of = |dir: &&str| command.ends_with(&format!("{dir}/tako server serve"));
    (!command.is_empty()).then(|| dirs.iter().flatten().any(of))
}
