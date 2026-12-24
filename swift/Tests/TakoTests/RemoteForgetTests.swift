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
@Suite(.serialized)
struct RemoteForgetTests {
    @Test func forgetDropsOnlyItsOwnParkedPaneAndDoesNotDial() throws {
        let suite = TestSettings.name("RemoteForgetTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RemoteSessions(defaults: defaults, tool: { Issue.record("unexpected SSH"); return nil })
        let host = try #require(RemoteSessions.Host.parse("build"))
        let other = try #require(RemoteSessions.Host.parse("build:2200"))
        let row = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"name":"Mars","pid":12,"created":9,"clients":0}"#.utf8))
        let a = Tako.SurfaceView(frame: .zero), b = Tako.SurfaceView(frame: .zero)
        let tree = try SplitTree<Tako.SurfaceView>(view: a).inserting(view: b, at: a, direction: .right)
        let owner = BaseTerminalController(Tako.App(), surfaceTree: tree)
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 600, 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        owner.window = win
        win.windowController = owner
        win.contentView?.addSubview(a)
        win.contentView?.addSubview(b)
        defer { win.close(); owner.window = nil }
        store.remember(host)
        store.remember(other)
        store.bind(a, to: row, on: host)
        store.bind(b, to: row, on: other)
        store.hide(host)
        store.hide(other)
        store.forget(host)
        #expect(!owner.surfaceTree.contains(a))
        #expect(owner.surfaceTree.contains(b))
        #expect(store.bindings.count == 1)
        #expect(store.sections(matching: "", attention: false).map(\.host) == [other])
        let next = RemoteSessions(defaults: defaults)
        next.finishLegacyForgets()
        #expect(next.paused == [other])
        #expect(next.saved == [other])
        defaults.set([], forKey: RemoteSessions.savedKey)
        let legacy = RemoteSessions(defaults: defaults)
        legacy.finishLegacyForgets()
        #expect(legacy.paused.isEmpty)
    }

    @Test func cancelledAndPartialCloseKeepServerUntilConfirmation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("cli")
        let script = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        test "$TAKO_REMOTE_PORT" = 2200
        test "$5" = build
        case "$4" in
          list) echo '{"result":[{"name":"Mars","pid":12,"created":9,"clients":1}]}' ;;
          close-all)
            test "$6" = --confirmed
            cat > request
            if test -f ready; then echo '{"result":{"closed":1}}'
            else echo '{"result":{"closed":0}}'; fi ;;
          *) exit 1 ;;
        esac
        """#
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let store = RemoteSessions(tool: { tool.path })
        let host = try #require(RemoteSessions.Host.parse("build:2200"))
        store.remember(host)
        try await store.endAndForget(host) { _ in false }
        let request = dir.appendingPathComponent("request")
        #expect(!FileManager.default.fileExists(atPath: request.path))
        #expect(store.saved == [host])
        do {
            try await store.endAndForget(host) { _ in true }
            Issue.record("partial close accepted")
        } catch {}
        #expect(store.saved == [host])
        try Data().write(to: dir.appendingPathComponent("ready"))
        try await store.endAndForget(host) { $0.first?.clients == 1 }
        let data = try Data(contentsOf: request)
        let sent = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(sent.first?["pid"] as? Int == 12)
        #expect(sent.first?["created"] as? Int == 9)
        #expect(sent.first?["name"] as? String == "Mars")
        #expect(store.saved.isEmpty)
        #expect(store.paused.isEmpty)
    }
}
