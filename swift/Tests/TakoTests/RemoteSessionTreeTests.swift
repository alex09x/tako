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
struct RemoteSessionTreeTests {
    typealias Host = RemoteSessions.Host
    private let alpha = Host("alpha", "")!
    private let beta = Host("beta", "2222")!

    private func row(_ name: String = "run-66222-1797228790857", pid: Int = 123,
                     clients: Int = 1, status: String = "idle") throws -> RemoteSession {
        let data = try JSONSerialization.data(withJSONObject: [
            "name": name, "pid": pid, "clients": clients, "created": 100,
            "signal": ["status": status]
        ])
        return try JSONDecoder().decode(RemoteSession.self, from: data)
    }

    private func window(_ pane: Tako.SurfaceView) -> NSWindow {
        let win = NSWindow(contentRect: NSMakeRect(0, 0, 480, 320), styleMask: [.titled],
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = pane
        return win
    }

    @Test(arguments: [true, false])
    func exitNeverAddsTheRemoteTabToDefault(listArrivesFirst: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ws = WorkspaceStore(storeURL: root.appendingPathComponent("workspaces.json"), isTesting: true)
        let suite = TestSettings.name("RemoteSessionTreeTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sidebar = SessionSidebarStore(defaults: defaults)
        let remote = RemoteSessions(defaults: defaults, tool: { nil })
        let local = window(Tako.SurfaceView(frame: .zero))
        let pane = Tako.SurfaceView(frame: .zero)
        let client = window(pane)
        let owner = BaseTerminalController(Tako.App(), surfaceTree: .init(view: pane))
        owner.window = client
        client.windowController = owner
        defer {
            Tako.CustomTabGroup.close(client)
            Tako.CustomTabGroup.close(local)
            local.close()
            owner.window = nil
        }
        Tako.CustomTabGroup.join(client, to: local, select: false)
        let first = try row()
        let other = try row("run-67227-1797228805547", pid: 456, clients: 0)
        remote.observe(alpha)
        remote.observe(beta)
        remote.receive(.init(host: alpha, rows: [first, other]))
        remote.receive(.init(host: beta, rows: [first]))
        remote.bind(pane, to: first, on: alpha)
        let name = remote.label(alpha, other)
        #expect(!name.hasPrefix("Terminal "))
        func checkTree() throws {
            let groups = sidebar.workspaceGroups(for: local, workspaceStore: ws, excludingRemoteTabs: remote.remoteTabIDs)
            let group = try #require(groups.first)
            #expect(group.sessionCount == 1)
            #expect(group.items.map(\.tabId) == [local.stableTabIdentifier])
        }
        try checkTree()
        if listArrivesFirst {
            remote.receive(.init(host: alpha, rows: [other]))
            try checkTree()
        }
        var closed = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
            object: client, queue: .main) { _ in MainActor.assumeIsolated {
                closed = true
                Tako.CustomTabGroup.close(client)
            }}
        defer { NotificationCenter.default.removeObserver(observer) }
        pane.onExit?(pane)
        #expect(closed)
        #expect(remote.connection(alpha, first) == nil)
        if !listArrivesFirst { remote.receive(.init(host: alpha, rows: [other])) }
        try checkTree()
        #expect(remote.groups.map(\.rows) == [[other], [first]])
        #expect(remote.label(alpha, other) == name)
        #expect(remote.connectionLabel(remote.groups[0], other) == "Available")
    }

    @Test func failureRecoveryAndLateRepliesStayOnTheirOwnServer() throws {
        let store = RemoteSessions(tool: { nil })
        let a = try row(status: "needs_approval")
        let b = try row(status: "working")
        store.observe(alpha)
        store.observe(beta)
        store.receive(.init(host: alpha, rows: [a]))
        store.receive(.init(host: beta, rows: [b]))
        #expect(store.sections(matching: "", attention: true).map(\.host) == [alpha])
        #expect(store.sections(matching: "beta", attention: false).map(\.rows) == [[b]])
        #expect(store.statusLabel(store.groups[0], a) == "Needs approval")
        #expect(store.statusLabel(store.groups[1], b) == "Working")
        store.receive(.init(host: alpha, failure: "timeout"))
        #expect(store.groups[0].rows == [a])
        #expect(store.statusLabel(store.groups[0], a) == "Offline")
        #expect(store.groups[1].failure == nil)
        let free = try row(clients: 0)
        store.receive(.init(host: alpha, rows: [free]))
        #expect(store.statusLabel(store.groups[0], free) == "Available")
        store.remember(alpha)
        store.hide(alpha)
        store.receive(.init(host: alpha, rows: [a]))
        #expect(store.disconnected == [alpha])
        #expect(store.groups.map(\.host) == [beta])
        store.observe(alpha)
        store.receive(.init(host: alpha, rows: [free]))
        #expect(store.disconnected.isEmpty)
        #expect(store.groups.map(\.rows) == [[b], [free]])
        store.forget(alpha)
        #expect(store.sections(matching: "", attention: false).map(\.host) == [beta])
    }

    @Test(arguments: ["idle", "working", "needs_approval", "waiting_for_input", "done", "error"])
    func statusAndAttentionFilterStayConsistent(status: String) throws {
        let store = RemoteSessions(tool: { nil })
        let session = try row(clients: 0, status: status)
        store.observe(alpha)
        store.receive(.init(host: alpha, rows: [session]))
        let group = try #require(store.groups.first)
        let expected = ["idle": "Available", "working": "Working", "done": "Done", "error": "Error",
                        "needs_approval": "Needs approval", "waiting_for_input": "Waiting for input"]
        #expect(store.statusLabel(group, session) == expected[status])
        let visible = store.sections(matching: "", attention: true)
        #expect(!visible.isEmpty == ["needs_approval", "waiting_for_input", "error"].contains(status))
    }

    @Test func detachLeavesOneAvailableSessionUnderItsHost() throws {
        let store = RemoteSessions(tool: { nil })
        store.observe(alpha)
        let live = try row()
        let pane = Tako.SurfaceView(frame: .zero)
        let win = window(pane)
        defer { win.close() }
        store.receive(.init(host: alpha, rows: [live]))
        store.bind(pane, to: live, on: alpha)
        let name = store.label(alpha, live)
        pane.onExit?(pane)
        let free = try row(clients: 0)
        store.receive(.init(host: alpha, rows: [free]))
        let result = store.sections(matching: name, attention: false)
        #expect(result.map(\.rows) == [[free]])
        #expect(store.label(alpha, free) == name)
        #expect(store.connectionLabel(store.groups[0], free) == "Available")
    }

    @Test func manualDisconnectSurvivesRelaunchAndDoesNotAffectAnotherServer() throws {
        let suite = TestSettings.name("RemoteSessionTreeTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let remote = RemoteSessions(defaults: defaults, tool: { nil })
        let a = Tako.SurfaceView(frame: .zero), b = Tako.SurfaceView(frame: .zero)
        let first = window(a), second = window(b)
        defer { first.close(); second.close() }
        let session = try row()
        remote.remember(alpha)
        remote.observe(alpha)
        remote.observe(beta)
        remote.bind(a, to: session, on: alpha)
        remote.bind(b, to: session, on: beta)
        let identity = try #require(a.remoteSession)
        let oldClient = try #require(a.pty)
        remote.hide(alpha)
        #expect(!oldClient.alive)
        #expect(a.pty == nil && a.currentProcess == nil && a.sessionRetry == nil)
        #expect(remote.connection(beta, session)?.pane === b)
        #expect(b.pty?.alive == true)
        #expect(remote.remoteTabIDs == [first.stableTabIdentifier, second.stableTabIdentifier])
        let reopened = RemoteSessions(defaults: defaults, tool: { nil })
        reopened.restore(identity, in: a)
        reopened.receive(.init(host: alpha, rows: [session]))
        a.writeToShell([13])
        #expect(reopened.groups.isEmpty)
        #expect(a.pty == nil && a.sessionRetry == nil)
        #expect(reopened.remoteTabIDs == [first.stableTabIdentifier])
        reopened.observe(alpha)
        #expect(reopened.bindings[identity.key]?.pendingRestore == true)
        #expect(!RemoteSessions(defaults: defaults).paused.contains(alpha))
    }

    @Test func staleExitCannotRemoveNewAttachment() throws {
        let store = RemoteSessions(tool: { nil })
        let row = try row()
        store.observe(alpha)
        store.observe(beta)
        let old = Tako.SurfaceView(frame: .zero)
        let fresh = Tako.SurfaceView(frame: .zero)
        let first = window(old), second = window(fresh)
        defer { first.close(); second.close() }
        store.bind(old, to: row, on: alpha)
        store.bind(fresh, to: row, on: alpha)
        old.onExit?(old)
        #expect(store.connection(alpha, row)?.pane === fresh)
        #expect(store.connection(beta, row) == nil)
        #expect(store.connectionLabel(.init(host: alpha), row) == "Connected")
        #expect(store.connectionLabel(.init(host: beta), row) == "In use")
        let reused = try self.row(pid: 222)
        #expect(store.connection(alpha, reused) == nil)
    }
}
