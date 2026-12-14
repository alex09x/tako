// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import Foundation
import Testing
@testable import Tako

struct SessionDisplayTests {
    @Test func generatedAndExplicitNames() {
        let key = "pane-14aa838cc9cd43de9c6c26d15b5a437f"
        let alias = SessionDisplay.nickname(key)
        #expect(alias == "Lander")
        #expect(SessionDisplay.nickname("my-build") == "my-build")
        #expect(SessionDisplay.nickname("pane-production") == "pane-production")
        #expect(SessionDisplay.labels([key, "work"])[key] == alias)
        #expect(SessionDisplay.labels([key, alias])[key] == alias + " 2")
        let keys = (0..<300).map { String(format: "pane-%032x", $0) }
        let names = SessionDisplay.labels(keys)
        #expect(Set(names.values).count == keys.count)
        #expect(SessionDisplay.labels(keys.reversed()) == names)
    }

    @Test func programAndFolder() {
        #expect(SessionDisplay.folder("file://host/tmp/My%20Repo") == "My Repo")
        #expect(SessionDisplay.folder("/") == "/")
        #expect(SessionDisplay.folder(NSHomeDirectory()) == "~")
        #expect(SessionDisplay.program("/home/me/.local/share/claude/versions/2.1.346") == "Claude Code")
        #expect(SessionDisplay.program("/bin/claude") == "Claude Code")
        #expect(SessionDisplay.program("/usr/bin/node", script: "/tmp/codex.js") == "Codex")
        #expect(SessionDisplay.program("/bin/fish") == "fish")
        #expect(SessionDisplay.context(pid: -1, cwd: "/var/build") == "build")
    }
}
