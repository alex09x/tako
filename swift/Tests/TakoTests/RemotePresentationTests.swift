// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import Testing
import TakoRemote
@testable import Tako

@MainActor
struct RemotePresentationTests {
    @Test func connectedSessionIsListedOnlyUnderItsServer() throws {
        let suite = TestSettings.name("RemotePresentationTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let remote = RemoteSessions(defaults: defaults, tool: { nil })
        let host = try #require(RemoteSessions.Host.parse("dev@build"))
        let row = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"pid":123,"clients":1,"name":"run-66222-1797228790857","created":1797228790}"#.utf8))
        remote.observe(host)
        #expect(remote.label(host, row) == SessionDisplay.nickname(row.name))
        remote.rename(host, row, to: " Logs ")
        #expect(RemoteSessions(defaults: defaults).label(host, row) == "Logs")
        let keys = ["default", "ssh/dev@build"]
        remote.move(keys[1], by: -1, in: keys)
        #expect(RemoteSessions(defaults: defaults).ordered(keys) == Array(keys.reversed()))
        remote.move("default", by: 1, in: ["default", "ssh/other"])
        #expect(RemoteSessions(defaults: defaults).order == ["ssh/dev@build", "ssh/other", "default"])
        let pane = Tako.SurfaceView(frame: .zero)
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 400, 250), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        win.contentView = pane
        remote.bindings[remote.key(host, row)] = RemoteSessions.Connection(pane)
        #expect(remote.connection(host, row)?.pane === pane)
        // The server dropped the row before AppKit delivered the client's exit.
        #expect(remote.remoteTabIDs.contains(win.stableTabIdentifier))
        remote.hide(host)
        #expect(remote.remoteTabIDs == [win.stableTabIdentifier])
        #expect(remote.connection(host, row) == nil)
    }

    @Test func footerDoesNotPaintThePaddingByDefault() throws {
        let config = try TemporaryConfig("window-padding-y = 14")
        #expect(config.theme.windowPaddingColor == .background)
        try config.reload("window-padding-color = extend")
        #expect(config.theme.windowPaddingColor == .extend)
        try config.reload("window-padding-color = extend-always")
        #expect(config.theme.windowPaddingColor == .extendAlways)
        try config.reload("")
        #expect(config.theme.windowPaddingColor == .background)
    }
}
