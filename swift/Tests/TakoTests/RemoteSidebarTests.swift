// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import Tako

@MainActor
struct RemoteSidebarTests {
    @Test func refreshTracksChangesAndHideStopsRequests() async throws {
        let host = try #require(RemoteSessions.Host("fixture", "2222"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cli = folder.appendingPathComponent("fixture")
        let log = folder.appendingPathComponent("calls")
        let program = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        test "$*" = "--share-ssh --json remote list fixture"
        test "$TAKO_REMOTE_PORT" = 2222
        test "$TAKO_REMOTE_BATCH" = 1
        echo call >> calls
        if [ "$(wc -l < calls)" -eq 1 ]; then
            echo '{"result":[]}'
        else
            echo '{"result":[{"name":"test","pid":123,"clients":0,"signal":{"status":"needs_approval"}}]}'
        fi
        """#
        try program.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let store = RemoteSessions(tool: { cli.path }, interval: { _ in .milliseconds(100) })
        store.observe(host)
        defer { store.hide(host) }
        for _ in 0..<100 {
            if store.groups.first?.rows.first != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(store.groups.first?.rows.first?.signal?.status == "needs_approval")
        let row = try #require(store.groups.first?.rows.first)
        store.collapsed.insert(host)
        let section = try #require(RemoteSidebarTree(store).sections().first)
        #expect(section.count == 1 && section.attentionCount == 1)
        #expect(section.items.isEmpty)
        store.collapsed.remove(host)
        let pane = Tako.SurfaceView(frame: .zero)
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 400, 250), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        win.contentView = pane
        store.bindings[store.key(host, row)] = RemoteSessions.Connection(pane)
        #expect(store.remoteTabIDs == [win.stableTabIdentifier])
        #expect(store.sections(matching: "TEST", attention: true).first?.rows == [row])
        #expect(store.sections(matching: "absent", attention: false).isEmpty)
        store.hide(host)
        #expect(store.remoteTabIDs == [win.stableTabIdentifier])
        #expect(store.connection(host, row) == nil)
        let calls = try Data(contentsOf: log)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.groups.isEmpty)
        #expect(try Data(contentsOf: log) == calls)
    }
}
