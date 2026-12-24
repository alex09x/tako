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
struct RemoteSplitTests {
    @Test func mergedTabBelongsToOneHostAndTracksFocusedChild() throws {
        let remote = RemoteSessions(tool: { nil })
        let host = try #require(RemoteSessions.Host.parse("build"))
        let second = try #require(RemoteSessions.Host.parse("other"))
        let rows = try JSONDecoder().decode([RemoteSession].self, from: Data(
            #"[{"pid":10,"clients":1,"name":"Discovery"},{"pid":11,"clients":1,"name":"Andromeda"}]"#.utf8))
        remote.observe(host)
        remote.observe(second)
        remote.receive(.init(host: host, rows: rows))
        let a = Tako.SurfaceView(frame: .zero), b = Tako.SurfaceView(frame: .zero)
        a.title = "htop"
        b.title = "mc"
        let tree = try SplitTree<Tako.SurfaceView>(view: a).inserting(view: b, at: a, direction: .right)
        let owner = BaseTerminalController(Tako.App(), surfaceTree: tree)
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 600, 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        owner.window = win
        win.windowController = owner
        win.contentView?.addSubview(a)
        win.contentView?.addSubview(b)
        defer { Tako.CustomTabGroup.close(win); win.close(); owner.window = nil }
        remote.bind(a, to: rows[0], on: host)
        #expect(remote.remoteTabIDs.isEmpty)
        remote.bind(b, to: rows[1], on: second)
        #expect(remote.remoteTabIDs.isEmpty)
        remote.bindings.removeValue(forKey: remote.key(second, rows[1]))
        remote.bind(b, to: rows[1], on: host)
        #expect(remote.remoteTabIDs == [win.stableTabIdentifier])
        let suite = TestSettings.name("RemoteSplitTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let sidebar = SessionSidebarStore(defaults: defaults)
        let ws = WorkspaceStore(storeURL: root.appendingPathComponent("workspaces.json"), isTesting: true)
        func section(_ query: String = "") throws -> RemoteSidebarTree.Section {
            let projection = RemoteSidebarTree(remote, query: query)
            let local = sidebar.workspaceGroups(for: win, workspaceStore: ws, filterText: query, remoteTree: projection)
            #expect(local.flatMap(\.items).isEmpty)
            return try #require(projection.sections().first { $0.group.host == host })
        }
        owner.focusedSurface = b
        let merged = try section()
        #expect(merged.count == 1)
        #expect(merged.items.map(\.isChild) == [false, true, true])
        #expect(merged.items.dropFirst().map(\.title) == ["htop", "mc"])
        b.title = ""
        let unnamed = try section()
        #expect(unnamed.items.last?.title == "Andromeda")
        #expect(merged.items.filter { $0.isChild && $0.isSelected }.compactMap(\.surfaceId) == [b.id])
        owner.focusedSurface = a
        let changed = try section()
        #expect(changed.items.filter { $0.isChild && $0.isSelected }.compactMap(\.surfaceId) == [a.id])
        sidebar.toggleRowCollapsed(try #require(merged.items.first))
        let folded = try section()
        #expect(folded.items.count == 1)
        #expect(folded.items.first?.isCollapsed == true)
        let filtered = try section("Discovery")
        #expect(filtered.items.count == 3)
        sidebar.setTabSplitsCollapsed(win.stableTabIdentifier, collapsed: false)
        remote.remember(host)
        remote.hide(host)
        #expect(remote.connection(host, rows[0]) == nil)
        #expect(remote.connection(host, rows[1]) == nil)
        #expect(a.pty == nil && b.pty == nil)
        #expect(a.crab.paneStatus == .disconnected)
        #expect(b.crab.paneStatus == .disconnected)
        #expect(remote.remoteTabIDs.contains(win.stableTabIdentifier))
        let parked = try section()
        #expect(parked.count == 1)
        #expect(parked.items.map(\.id) == merged.items.map(\.id))
        remote.observe(host)
        remote.receive(.init(host: host, rows: rows))
        let another = NSWindow(contentRect: win.frame, styleMask: [.titled], backing: .buffered, defer: false)
        another.isReleasedWhenClosed = false
        b.removeFromSuperview()
        owner.surfaceTree = .init(view: a)
        another.contentView = b
        Tako.CustomTabGroup.join(another, to: win, select: false)
        defer { Tako.CustomTabGroup.close(another); another.close() }
        let separated = try section()
        #expect(separated.count == 2)
        #expect(separated.items.map(\.isChild) == [false, false])
    }
}
