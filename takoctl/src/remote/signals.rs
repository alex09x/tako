// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

use serde_json::{Value, json};
use std::time::Duration;
use tako_client::wire::{progress, state};

// Remote messages carry values only. The local process alone chooses the
// destination and operation. Never pass through arbitrary remote requests.
pub fn mirror(event: &Value) {
    let (Ok(path), Ok(id)) = (
        std::env::var("TAKO_SOCKET"),
        std::env::var("TAKO_SURFACE_ID"),
    ) else {
        return;
    };
    if path.is_empty() || id.is_empty() {
        return;
    }
    let send = |cmd: &str, args: Value| {
        let req = json!({"cmd":cmd,"from":id,"args":args});
        let _ = crate::socket::exchange_within(&path, &req, Duration::from_millis(400), 65536);
    };
    let text = event["text"].as_str().unwrap_or("");
    if text.len() > 512 || text.chars().any(char::is_control) {
        return;
    }
    if let Some(v) = event["status"].as_str().filter(|v| state(v)) {
        send(
            "status",
            json!({"target":id,"action":"set","status":v,"text":text}),
        );
    }
    if let Some(v) = event["progress"].as_str().filter(|v| progress(v)) {
        let args = if let Ok(n) = v.parse::<u8>() {
            json!({"target":id,"action":"set","value":n})
        } else {
            json!({"target":id,"action":v})
        };
        send("progress", args);
    }
    if event["notify"] == true && !text.is_empty() {
        send(
            "notify",
            json!({"target":id,"title":"Tako Remote","text":text}),
        );
    }
}
