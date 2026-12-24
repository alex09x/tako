// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit

/// A host receives only its own branches. Never export the raw journal,
/// program arguments, plugin configuration, SSH addresses or terminal output.
enum SharedLayout {
    typealias Object = [String: Any]

    static func project(_ journal: LayoutJournal.Journal, host: String,
                        titles: [String: String] = [:], collapsed: Set<String> = [],
                        look: (AppearanceScope) -> Object = { _ in [:] }) -> [Object] {
        var windows: [Object] = []
        for window in journal.windows {
            var tabs: [Object] = []
            var selected = 0
            for (index, raw) in window.tabs.enumerated() {
                guard let tab = raw as? Object, let id = tab["tabIdentifier"] as? String,
                      let tree = tab["surfaceTree"] as? Object, let node = tree["root"] as? Object else { continue }
                var ids = Set<String>()
                let way = (tree["zoomed"] as? Object)?["path"] as? [Object]
                guard let (root, zoomed) = projectNode(node, zoomed: way?.compactMap { $0.keys.first }, host: host,
                                                       ids: &ids, titles: titles, look: look) else { continue }
                let canvas = tab["floatingCanvas"] as? Object
                let tiled = (canvas?["tiled"] as? [String] ?? []).filter { ids.contains($0) }
                var panes: [Object] = []
                for pane in canvas?["panes"] as? [Object] ?? [] {
                    guard let key = pane["surfaceId"] as? String, ids.contains(key),
                          let rect = pane["rect"] as? [[NSNumber]], rect.count == 2,
                          rect.allSatisfy({ $0.count == 2 }) else { continue }
                    panes.append(["id": key, "mode": pane["mode"] ?? "normal",
                                  "restoreMode": pane["restoreMode"] ?? "normal",
                                  "zOrder": pane["zOrder"] ?? 0, "rect": rect.flatMap { $0 }])
                }
                let found = Set(panes.compactMap { $0["id"] as? String })
                for key in ids.subtracting(found).sorted() {
                    panes.append(["id": key, "mode": "normal", "restoreMode": "normal",
                                  "zOrder": 0, "rect": [0, 0, window.frame.width, window.frame.height]])
                }
                var result: Object = ["id": id, "root": root, "panes": panes, "tiled": tiled,
                                      "collapsed": collapsed.contains(id)]
                if let focus = tab["focusedSurface"] as? String, ids.contains(focus) { result["focus"] = focus }
                if let title = tab["titleOverride"] as? String { result["title"] = title }
                result["color"] = tab["tabColor"]
                result["fullscreen"] = tab["effectiveFullscreenMode"]
                // Nothing is hidden behind the only pane of a tab.
                if let zoomed, !zoomed.isEmpty { result["zoomed"] = ["path": zoomed.map { [$0: Object()] }] }
                result["appearance"] = look(.session(id))
                if index == window.selectedTab { selected = tabs.count }
                tabs.append(result)
            }
            guard !tabs.isEmpty else { continue }
            let f = window.frame
            windows.append(["frame": [f.origin.x, f.origin.y, f.width, f.height],
                            "key": window.isKey, "selectedTab": selected, "tabs": tabs])
        }
        return windows
    }

    /// The part of a tree that belongs to the host. `zoomed` is the way from
    /// here to what fills the tab, and comes back as the way through the new
    /// tree. It is nil if nothing of that is left.
    private static func projectNode(_ node: Object, zoomed: [String]?, host: String, ids: inout Set<String>,
                                    titles: [String: String], look: (AppearanceScope) -> Object)
        -> (node: Object, zoomed: [String]?)? {
        let whole: [String]? = zoomed?.isEmpty == true ? [] : nil
        if let view = node["view"] as? Object, let id = view["id"] as? String {
            // The session belongs to another client, and so does its place.
            if view["watching"] as? Bool == true { return nil }
            var leaf: Object = ["id": id]
            if let remote = view["remoteSession"] as? Object {
                guard let address = remote["address"] as? String, let port = remote["port"] as? String,
                      host == address + "/" + port, let session = remote["name"] as? String else { return nil }
                leaf["session"] = session
                leaf["pid"] = remote["pid"]
                leaf["created"] = remote["created"]
            } else {
                guard host.isEmpty, let name = view["localSessionName"] as? String else { return nil }
                leaf["session"] = name
            }
            leaf["title"] = titles[id]
            leaf["appearance"] = UUID(uuidString: id).map { look(.pane($0)) }
            ids.insert(id)
            return (["view": leaf], whole)
        }
        guard let split = node["split"] as? Object, let direction = split["direction"] as? Object,
              let left = split["left"] as? Object, let right = split["right"] as? Object else { return nil }
        func way(_ side: String) -> [String]? { zoomed?.first == side ? zoomed.map { Array($0.dropFirst()) } : nil }
        let a = projectNode(left, zoomed: way("left"), host: host, ids: &ids, titles: titles, look: look)
        let b = projectNode(right, zoomed: way("right"), host: host, ids: &ids, titles: titles, look: look)
        guard let a, let b else { return (a ?? b).map { ($0.node, whole ?? $0.zoomed) } }
        return (["split": ["direction": direction.keys.first ?? "horizontal", "ratio": split["ratio"] ?? 0.5,
                           "left": a.node, "right": b.node] as Object],
                whole ?? a.zoomed.map { ["left"] + $0 } ?? b.zoomed.map { ["right"] + $0 })
    }

    @MainActor static func document(_ journal: LayoutJournal.Journal, host: RemoteSessions.Host?,
                                    titles: [String: String], styles: SharedAppearance? = nil,
                                    workspaces: WorkspaceStore = .shared) throws -> Data? {
        let sidebar = SessionSidebarStore.shared, styles = styles ?? SharedAppearance()
        // An empty style also says something: there is none any more.
        let windows = project(journal, host: host.map { $0.address + "/" + $0.port } ?? "",
                              titles: titles, collapsed: sidebar.collapsedTabSplits) { scope in
            guard host != nil, case .session(let tab) = scope else { return styles.look(of: scope) }
            return styles.look(of: scope, in: workspaces.workspace(forTab: tab)?.id)
        }
        guard !windows.isEmpty else { return nil }
        let tabs = windows.flatMap { $0["tabs"] as? [Object] ?? [] }.compactMap { $0["id"] as? String }
        let prefs = DesktopPresentation.shared.preferences
        var data: Object = ["version": 1, "windows": windows,
                            "sidebar": ["width": SessionSidebarWidth.current(), "style": prefs.sidebarStyle.rawValue,
                                        "grouping": prefs.sidebarGrouping.rawValue,
                                        "icon": prefs.serverIcon.rawValue] as Object]
        if let host {
            data["collapsed"] = RemoteSessions.shared.collapsed.contains(host)
        } else {
            data["activeWorkspace"] = workspaces.activeWorkspaceId.uuidString
            data["workspaces"] = workspaces.workspaces.compactMap { w -> Object? in
                let members = w.tabIdentifiers.filter { tabs.contains($0) }
                guard !members.isEmpty else { return nil }
                var group: Object = ["id": w.id.uuidString, "name": w.name, "tabs": members,
                                     "collapsed": sidebar.collapsedWorkspaces.contains(w.id)]
                if let active = w.activeTabIdentifier, members.contains(active) { group["selected"] = active }
                group["color"] = w.color
                group["icon"] = w.icon
                group["appearance"] = styles.look(of: .workspace(w.id))
                return group
            }
        }
        return try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
    }
}
