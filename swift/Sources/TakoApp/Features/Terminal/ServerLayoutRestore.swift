// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoCoreUI

extension SharedLayout {
    /// A remote source can describe only its own sessions. Rebuild the
    /// desktop envelope locally and never decode a remote command or plugin.
    struct Import {
        let journal: LayoutJournal.Journal
        let titles: [UUID: String]
        /// Of the tabs and panes whose style the document mentions.
        let styles: [AppearanceScope: SharedAppearance.Style]

        /// The panes get their look and their names here, or nothing at all.
        @MainActor func apply(to names: PaneTitleStore, _ appearance: SharedAppearance) throws {
            let before = try appearance.adopt(styles)
            if let failure = names.setTitles(titles) {
                if let before { try? appearance.goBack(to: before) }
                throw failure
            }
        }

        func containsAllPanes(_ restored: Set<UUID>) -> Bool {
            !titles.isEmpty && Set(titles.keys) == restored
        }
    }

    @MainActor static func journal(from document: Object, host: RemoteSessions.Host) throws -> Import {
        var titles = [UUID: String]()
        var styles = [AppearanceScope: SharedAppearance.Style]()
        // The workspaces stay with the server, and their style comes with the
        // tabs.
        var parents = [String: Object]()
        for group in document["workspaces"] as? [Object] ?? [] {
            guard let look = group["appearance"] as? Object else { continue }
            for tab in group["tabs"] as? [String] ?? [] { parents[tab] = look }
        }
        let invalid = SharedLayoutSync.Failure.invalid
        guard document["version"] as? Int == 1, let windows = document["windows"] as? [Object],
              !windows.isEmpty else { throw invalid }
        func translate(_ node: Object) throws -> Object {
            if let leaf = node["view"] as? Object {
                guard let id = leaf["id"] as? String, let uuid = UUID(uuidString: id),
                      let name = leaf["session"] as? String, let pid = leaf["pid"] as? NSNumber,
                      let created = leaf["created"] as? NSNumber else { throw invalid }
                let identity: Object = ["address": host.address, "port": host.port, "name": name,
                                        "pid": pid, "created": created]
                let bytes = try JSONSerialization.data(withJSONObject: identity)
                guard let remote = try? JSONDecoder().decode(RemotePaneIdentity.self, from: bytes),
                      remote.valid, titles[uuid] == nil else { throw invalid }
                titles[uuid] = leaf["title"] as? String ?? ""
                if let look = leaf["appearance"] as? Object { styles[.pane(uuid)] = .init(own: look) }
                return ["view": ["id": id, "remoteSession": identity] as Object]
            }
            guard let split = node["split"] as? Object, let axis = split["direction"] as? String,
                  ["vertical","horizontal"].contains(axis), let ratio = split["ratio"] as? Double,
                  ratio > 0 && ratio < 1, let l = split["left"] as? Object,
                  let r = split["right"] as? Object else { throw invalid }
            return ["split": ["direction": [axis: Object()], "ratio": ratio, "left": try translate(l),
                               "right": try translate(r)] as Object]
        }
        let converted: [Object] = try windows.map { win in
            guard let tabs = win["tabs"] as? [Object], let frame = win["frame"] as? [Double],
                  let selected = win["selectedTab"] as? Int else { throw invalid }
            let items: [Object] = try tabs.map { tab in
                guard let root = tab["root"] as? Object, let id = tab["id"] as? String,
                      let panes = tab["panes"] as? [Object] else { throw invalid }
                let geometry: [Object] = try panes.map { pane in
                    guard let key = pane["id"] as? String, let rect = pane["rect"] as? [Double],
                          rect.count == 4 else { throw invalid }
                    return ["surfaceId": key, "rect": [[rect[0],rect[1]],[rect[2],rect[3]]],
                            "zOrder": pane["zOrder"] ?? 0, "mode": pane["mode"] ?? "normal",
                            "restoreMode": pane["restoreMode"] ?? "normal"]
                }
                var tree: Object = ["version": 1, "root": try translate(root)]
                tree["zoomed"] = tab["zoomed"]
                var item: Object = ["surfaceTree": tree, "tabIdentifier": id,
                                    "floatingCanvas": ["version": 1, "panes": geometry,
                                                       "tiled": tab["tiled"] ?? []] as Object]
                item["titleOverride"] = tab["title"] as? String
                item["focusedSurface"] = tab["focus"] as? String
                item["tabColor"] = tab["color"]
                item["effectiveFullscreenMode"] = tab["fullscreen"]
                let look = tab["appearance"] as? Object, parent = parents[id]
                if look != nil || parent != nil { styles[.session(id)] = .init(own: look ?? [:], parent: parent ?? [:]) }
                return item
            }
            return ["tabs": items, "frame": frame, "selectedTab": selected, "key": win["key"] as? Bool ?? false]
        }
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "generation": 0, "windows": converted])
        guard let journal = LayoutJournal.check(data, expected: 0).1 else { throw invalid }
        return Import(journal: journal, titles: titles, styles: styles)
    }
}

extension SharedLayoutSync {
    func restore(_ host: Host, in window: NSWindow?) {
        guard let window else { return }
        Task {
            do {
                try await load(host, in: window)
            } catch {
                let message = (error as? Failure) == .openTabs
                    ? "Close the tabs of this host before restoring its layout."
                    : (error as? AppearanceStoreError)?.description
                        ?? "No compatible saved layout is available on this server."
                await TerminalDialogView.alert(in: window, title: "Server Layout", message: message, theme: nil)
            }
        }
    }

    func load(_ host: Host, in window: NSWindow) async throws {
        let store = RemoteSessions.shared
        let generation = store.epoch(host)
        try await duringImport(host) {
            guard generation == store.epoch(host) else { throw Failure.unavailable }
            try await importLayout(host, generation: generation, in: window)
        }
    }

    private func importLayout(_ host: Host, generation: Int, in window: NSWindow) async throws {
        let store = RemoteSessions.shared
        guard !TerminalController.all.contains(where: { controller in
            controller.surfaceTree.contains { $0.remoteSession?.host == host }
        }) else { throw Failure.openTabs }
        let data = try await request(host, ["get"])
        guard generation == store.epoch(host), !store.paused.contains(host),
              store.groups.contains(where: { $0.host == host }),
              let app = (NSApp.delegate as? AppDelegate)?.tako else { throw Failure.unavailable }
        guard let reply = try JSONSerialization.jsonObject(with: data) as? SharedLayout.Object,
              let record = reply["result"] as? SharedLayout.Object,
              let revision = record["revision"] as? NSNumber,
              let document = record["layout"] as? SharedLayout.Object,
              RemoteSessions.shared.saved.contains(host) else { throw Failure.invalid }
        let layout = try SharedLayout.journal(from: document, host: host)
        let journal = layout.journal
        let open = TerminalController.all.flatMap { Array($0.surfaceTree) }
        let ids = Set(open.map { $0.id.uuidString })
        let tabs = Set(TerminalController.all.compactMap { $0.window?.stableTabIdentifier })
        guard !open.contains(where: { $0.remoteSession?.host == host }) else { throw Failure.openTabs }
        for entry in journal.windows {
            for raw in entry.tabs {
                let encoded = try JSONSerialization.data(withJSONObject: raw)
                let shape = try JSONDecoder().decode(TerminalRestorableState.InternalState<LayoutJournal.PaneShape>.self, from: encoded)
                guard !tabs.contains(shape.tabIdentifier ?? ""),
                      !shape.surfaceTree.contains(where: { ids.contains($0.paneID.uuidString) }) else {
                    throw Failure.openTabs
                }
            }
        }
        // A partial window restore must never replace the complete server document.
        guard window.windowController is TerminalController, !Tako.CustomTabGroup.isClosed(window),
              let target = Tako.CustomTabGroup.group(for: window).selectedWindow,
              !Tako.CustomTabGroup.isClosed(target) else { throw Failure.unavailable }
        LayoutRecorder.restore(journal, app: app, into: target)
        let created = TerminalController.all.filter { controller in
            controller.surfaceTree.contains { $0.remoteSession?.host == host }
        }
        let restored = created.flatMap { Array($0.surfaceTree) }
        do {
            guard layout.containsAllPanes(Set(restored.map(\.id))) else { throw Failure.invalid }
            try layout.apply(to: .shared, SharedAppearance())
        } catch {
            let failed = Set(restored.map(\.id))
            store.bindings = store.bindings.filter { $0.value.pane.map { !failed.contains($0.id) } ?? false }
            for controller in created { controller.window?.close() }
            throw error
        }
        for win in document["windows"] as? [SharedLayout.Object] ?? [] {
            for tab in win["tabs"] as? [SharedLayout.Object] ?? [] {
                if let id = tab["id"] as? String {
                    SessionSidebarStore.shared.setTabSplitsCollapsed(id, collapsed: tab["collapsed"] as? Bool ?? false)
                }
            }
        }
        if document["collapsed"] as? Bool == true { RemoteSessions.shared.collapsed.insert(host) }
        else { RemoteSessions.shared.collapsed.remove(host) }
        accepted(host, revision: revision.uint64Value, layout: document)
    }
}
