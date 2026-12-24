// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import Testing
@testable import Tako

@MainActor
struct RemoteServerSetupTests {
    @Test func hostEntryAndMenu() throws {
        typealias Host = RemoteSessions.Host
        let host = try #require(Host.parse(" dev@build:2222 "))
        #expect(host.address == "dev@build")
        #expect(host.port == "2222")
        #expect(Host.parse("build")?.port == "")
        #expect(Host.parse("user@[::1]:22")?.destination == "user@[::1]:22")
        for bad in ["", "a@", "@b", "-V", "a@-bad", "x:0", "x:65536", "x:", "x:y", "x y", "a@b@c", "a\nb"] {
            #expect(Host.parse(bad) == nil)
        }
        let name = "RemoteServers-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = RemoteSessions(defaults: defaults)
        let emptyMenu = NSMenu()
        store.addMenuItems(to: emptyMenu, in: nil)
        #expect(emptyMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Add Remote Server…"])
        store.remember(host)
        store.remember(host)
        let restored = RemoteSessions(defaults: defaults)
        #expect(restored.groups.isEmpty)
        #expect(restored.disconnected == [host])
        let menu = NSMenu()
        restored.addMenuItems(to: menu, in: nil)
        #expect(menu.item(withTitle: "Add Remote Server…") != nil)
        #expect(!menu.items.contains { $0.title.hasPrefix("New Remote Session") })
        #expect(menu.item(withTitle: "Manage Servers")?.submenu?.items.first?.title == host.id)
        #expect(menu.item(withTitle: "Local") == nil)
        restored.forget(host)
        #expect(RemoteSessions(defaults: defaults).saved.isEmpty)
        #expect(RemoteSessions(defaults: defaults).paused.isEmpty)
    }

    @Test func requiresWorkingServerAndExplicitInstall() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("takoctl")
        let program = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        test "$1 $2" = "--share-ssh --json"
        test "$TAKO_REMOTE_PORT" = 2200
        test "$TAKO_REMOTE_BATCH" = 1
        echo "$4" >> calls
        case "$4" in
          probe)
            if test "$5" = bad; then echo 'SSH unavailable' >&2; exit 1; fi
            present=false; test "$5" = ready && present=true
            echo "{\"result\":{\"target\":\"linux-arm64\",\"availableVersion\":\"0.2.0\",\"installed\":$present,\"outdated\":false}}" ;;
          install) echo '{"result":{"target":"linux-arm64"}}' ;;
          status)
            runtime=true; test "$5" = broken && runtime=false
            echo "{\"result\":{\"version\":1,\"runtime\":$runtime}}" ;;
        esac
        """#
        try program.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath: path.path)
        let store = RemoteSessions(tool: { path.path })
        let host = try #require(RemoteSessions.Host("fixture","2200"))
        let cancel = try await store.prepare(host) { _,_ in false }
        #expect(!cancel)
        let accept = try await store.prepare(host) { target, version in
            target == "linux-arm64" && version == "0.2.0"
        }
        #expect(accept)
        let ready = try #require(RemoteSessions.Host("ready","2200"))
        let ok = try await store.prepare(ready) { _,_ in Issue.record("already installed"); return false }
        #expect(ok)
        for name in ["bad","broken"] {
            let h = try #require(RemoteSessions.Host(name,"2200"))
            do {
                _ = try await store.prepare(h) { _,_ in true }
                Issue.record("unavailable server accepted")
            } catch {}
        }
        let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls.split(separator:"\n") == ["probe","probe","install","status","probe","status","probe","probe","install","status"])
        #expect(store.groups.isEmpty)
    }
}
