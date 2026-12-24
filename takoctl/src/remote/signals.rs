// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

//! What the client of a session tells the pane that it runs in.

use serde_json::{Value, json};
use std::ffi::OsString;
use std::io::Write;
use std::time::{Duration, Instant};
use tako_client::{
    Callbacks,
    wire::{progress, state},
};

pub const CALLBACKS: Callbacks = Callbacks {
    signal: mirror,
    grid,
};

/// A sign that the app misses is missed. The output does not wait for it.
const SHORT: Duration = Duration::from_millis(400);
/// A view cannot start before its pane has the right size. The app does what
/// it is asked for while the client waits, and may be busy.
const LONG: Duration = Duration::from_secs(5);

/// The pane as its environment names it.
struct Pane {
    socket: String,
    id: String,
}

impl Pane {
    fn own() -> Option<Self> {
        let value = |name| std::env::var(name).ok().filter(|v| !v.is_empty());
        Some(Self {
            socket: value("TAKO_SOCKET")?,
            id: value("TAKO_SURFACE_ID")?,
        })
    }

    /// Remote messages carry values only. The local process alone chooses the
    /// destination and operation. Never pass through arbitrary remote requests.
    fn send(&self, cmd: &str, mut args: Value, limit: Duration) {
        args["target"] = json!(self.id);
        let req = json!({"cmd":cmd,"from":self.id,"args":args});
        let _ = crate::socket::exchange_within(&self.socket, &req, limit, 65536);
    }

    fn signal(&self, event: &Value) {
        let text = event["text"].as_str().unwrap_or("");
        if text.len() > 512 || text.chars().any(char::is_control) {
            return;
        }
        if let Some(v) = event["status"].as_str().filter(|v| state(v)) {
            let args = json!({"action":"set","status":v,"text":text});
            self.send("status", args, SHORT);
        }
        if let Some(v) = event["progress"].as_str().filter(|v| progress(v)) {
            let args = if let Ok(n) = v.parse::<u8>() {
                json!({"action":"set","value":n})
            } else {
                json!({"action":v})
            };
            self.send("progress", args, SHORT);
        }
        if event["notify"] == true && !text.is_empty() {
            self.send("notify", json!({"title":"Tako Remote","text":text}), SHORT);
        }
    }

    /// The pane keeps the grid until it hears that the view is over, or until
    /// the process that has asked for it is gone.
    fn grid(&self, grid: Option<(u16, u16)>) {
        match grid {
            Some((rows, cols)) => {
                let args = json!({"action":"grid","rows":rows,"cols":cols});
                self.send("pane", args, LONG);
            }
            None => self.send("pane", json!({"action":"grid"}), SHORT),
        }
    }
}

fn mirror(event: &Value) {
    if let Some(pane) = Pane::own() {
        pane.signal(event);
    }
}

fn grid(grid: Option<(u16, u16)>) {
    // Here a part of the pane shows the view, and has a size of its own.
    let within = ["TMUX", "STY", "ZELLIJ"];
    if within.iter().any(|name| std::env::var_os(name).is_some()) {
        return;
    }
    let leads = unsafe { libc::getsid(0) == libc::getpid() };
    match (Pane::own(), grid) {
        (Some(pane), grid) => pane.grid(grid),
        (None, Some(grid)) if only_hears_output(|name| std::env::var_os(name), leads) => {
            let has = || terminal_grid() == Some(grid);
            ask_in_output(&mut std::io::stdout(), grid, has, LONG);
        }
        _ => {}
    }
}

/// With `remote-control = off` the app has no socket. It takes the size from
/// the output then, in a pane whose own program is the view: that one `leads`
/// the session of its terminal.
fn only_hears_output(var: impl Fn(&str) -> Option<OsString>, leads: bool) -> bool {
    leads
        && var("TAKO_SOCKET").is_some_and(|v| v.is_empty())
        && var("TAKO_SURFACE_ID").is_some_and(|v| !v.is_empty())
}

/// The client asks its terminal in the same way, but gives up after a second.
/// An app that brings all its windows back can take longer. It is also asked
/// when it `has` the size, and keeps it then while its window changes.
fn ask_in_output(
    out: &mut impl Write,
    (rows, cols): (u16, u16),
    has: impl Fn() -> bool,
    limit: Duration,
) {
    let sent = write!(out, "\x1b[8;{rows};{cols}t").and_then(|()| out.flush());
    if sent.is_err() {
        return;
    }
    let asked = Instant::now();
    while !has() && asked.elapsed() < limit {
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn terminal_grid() -> Option<(u16, u16)> {
    let mut size: libc::winsize = unsafe { std::mem::zeroed() };
    let read = unsafe { libc::ioctl(libc::STDOUT_FILENO, libc::TIOCGWINSZ, &mut size) };
    (read == 0).then_some((size.ws_row, size.ws_col))
}

#[cfg(test)]
mod tests;
