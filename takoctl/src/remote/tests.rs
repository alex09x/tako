// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

#[test]
fn legacy_actions_stay_on_app_socket() {
    for cmd in ["export", "import", "info", "note-agent"] {
        assert!(super::dispatch(&["session".into(), cmd.into()]).is_none());
    }
    assert!(super::dispatch(&["tree".into()]).is_none());
}

#[test]
fn plugin_target_is_preserved() {
    let argv = ["plugin", "open", "git-review", "--target", "pane"].map(str::to_string);
    let opts = crate::parse(&argv).unwrap();
    assert_eq!(opts.args["target"], "pane");
    assert_eq!(opts.args["id"], "git-review");
    assert_eq!(opts.args["action"], "open");
}
