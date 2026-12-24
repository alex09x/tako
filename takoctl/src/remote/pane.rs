// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

use super::signals;
use tako_client::{Client, FEATURES, Options, wire::Result};

/// One helper per local PTY. Use the surface UUID as the broker session key.
/// Only a successful create or a verified live session can reach attach.
pub(super) fn connect(name: &str, shell: &[&str]) -> Result<()> {
    if !valid_pane(name) || !shell.first().is_some_and(|path| path.starts_with('/')) {
        return Err("invalid local pane or shell".into());
    }
    let cwd = std::env::current_dir().map_err(|e| e.to_string())?;
    let mut client = Client::open_with(None, true, &FEATURES)?.with_callbacks(signals::CALLBACKS);
    if client.info(name).is_err() {
        // Creation is exclusive. An occupied name is never replaced.
        client.create(name, shell, cwd.to_str())?;
    }
    let options = Options {
        reconnect: true,
        // A pane is left by closing it.
        no_detach_key: true,
        ..Options::default()
    };
    client.join(None, name, options)
}

fn valid_pane(name: &str) -> bool {
    name.strip_prefix("pane-")
        .is_some_and(|id| id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit()))
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_pane_names_are_created_automatically() {
        assert!(super::valid_pane("pane-0123456789abcdef0123456789abcdef"));
        assert!(!super::valid_pane("shell-ea78f0bc"));
        assert!(!super::valid_pane("pane-0123456789abcdef0123456789abcde/"));
    }
}
