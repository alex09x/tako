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
struct RemotePaneRestoreTests {
    @Test func addingForgottenHostLoadsLayoutOnceAndRefreshDoesNotReopenTabs() async throws {
        let host = try #require(RemoteSessions.Host.parse("fixture"))
        let store = RemoteSessions(tool: { nil })
        store.remember(host)
        store.hide(host)
        store.forget(host)
        var loads = [RemoteSessions.Host]()
        let origin = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        store.loadServerLayout = { [weak store] requested, target in
            #expect(target === origin)
            #expect(store?.saved.contains(requested) == true)
            #expect(store?.paused.contains(requested) == false)
            #expect(store?.groups.first?.host == requested)
            loads.append(requested)
        }
        await store.beginConnection(host, in: origin)
        #expect(loads == [host])
        store.receive(.init(host: host))
        store.receive(.init(host: host))
        #expect(loads == [host])
    }

    @Test func reconnectStartsReplayOnEmptyGridAndKeepsMinimizedPane() async throws {
        let host = try #require(RemoteSessions.Host.parse("fixture"))
        let row = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"name":"shell-7","pid":42,"clients":0,"created":100}"#.utf8))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("replay")
        try "#!/bin/sh\nprintf 'remote-prompt'\nexec /bin/cat\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        var executable: String?
        let store = RemoteSessions(tool: { executable })
        let pane = Tako.SurfaceView(frame: NSMakeRect(0, 0, 640, 300))
        let sibling = Tako.SurfaceView(frame: NSMakeRect(0, 0, 640, 300))
        let tree = try SplitTree<Tako.SurfaceView>(view: pane).inserting(view: sibling, at: pane, direction: .right)
        let owner = BaseTerminalController(Tako.App(), surfaceTree: tree)
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        owner.window = window
        window.windowController = owner
        window.contentView?.addSubview(pane)
        window.contentView?.addSubview(sibling)
        defer { pane.close(); sibling.close(); window.close(); owner.window = nil }
        owner.floatingCanvas.sync(with: tree, fallbackSize: window.frame.size)
        owner.focusedSurface = sibling
        owner.floatingCanvas.minimize(pane.id)
        owner.focusedSurface = nil
        #expect(Tako.CustomTabGroup.visibleFocus(in: owner) === sibling)
        owner.focusedSurface = pane
        #expect(Tako.CustomTabGroup.visibleFocus(in: owner) === sibling)
        owner.focusedSurface = sibling
        store.remember(host)
        store.observe(host)
        store.bind(pane, to: row, on: host)
        store.loadServerLayout = { _, _ in Issue.record("parked panes should not be duplicated") }
        for _ in 0..<2 {
            executable = nil
            store.hide(host)
            #expect(pane.core.bufferText().contains("Disconnected"))
            await store.beginConnection(host, in: window)
            executable = cli.path
            store.receive(.init(host: host, failure: "temporary failure"))
            #expect(pane.pty == nil)
            store.receive(.init(host: host, rows: [row]))
            for _ in 0..<100 {
                if pane.core.bufferText().contains("remote-prompt") { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let text = pane.core.bufferText()
            #expect(!text.contains("Disconnected"))
            #expect(text.components(separatedBy: "remote-prompt").count == 2)
            #expect(owner.floatingCanvas.isMinimized(pane.id))
            #expect(owner.focusedSurface === sibling)
        }
        owner.floatingCanvas.minimize(sibling.id)
        #expect(Tako.CustomTabGroup.visibleFocus(in: owner) == nil)
    }

    @Test func serverIconChoices() throws {
        #expect(DesktopPreferences { _ in nil }.serverIcon == .rack)
        #expect(DesktopPreferences { _ in "bogus" }.serverIcon == .rack)
        let copy = try #require(DesktopSettingCopy.of("sidebar-server-icon"))
        #expect(copy.options.map(\.value) == SidebarServerIcon.allCases.map(\.rawValue))
        for icon in SidebarServerIcon.allCases {
            let prefs = DesktopPreferences { $0 == "sidebar-server-icon" ? icon.rawValue : nil }
            #expect(prefs.serverIcon == icon)
            #expect(NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil)
        }
    }

    @Test func restoredRemoteStaysRemoteWhenMissingBusyOrOffline() throws {
        let host = try #require(RemoteSessions.Host.parse("dev@build:2222"))
        let row = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"name":"shell-abc","pid":42,"clients":1,"created":100}"#.utf8))
        let replaced = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"name":"shell-abc","pid":42,"clients":0,"created":101}"#.utf8))
        let original = RemotePaneIdentity(host: host, row: row)
        let pane = Tako.SurfaceView(frame: .zero)
        let store = RemoteSessions(tool: { nil })
        store.remember(host)
        store.bind(pane, to: row, on: host)
        let encoded = try JSONEncoder().encode(pane)
        struct Saved: Decodable { let remoteSession: RemotePaneIdentity; let localSessionName: String? }
        let record = try JSONDecoder().decode(Saved.self, from: encoded)
        #expect(record.remoteSession == original)
        #expect(record.localSessionName == nil)
        #expect(!original.matches(replaced))
        #expect(original.host == host)
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 320, 180), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = pane
        defer { win.close() }
        for result in [RemoteSessions.Group(host: host, failure: "unreachable"),
                       .init(host: host), .init(host: host, rows: [replaced]), .init(host: host, rows: [row])] {
            store.restore(record.remoteSession, in: pane)
            store.receive(result)
            #expect(pane.pty == nil)
            #expect(pane.sessionRetry != nil)
            #expect(pane.crab.paneStatus == .disconnected)
            #expect(store.remoteTabIDs.contains(win.stableTabIdentifier))
        }
    }
}
