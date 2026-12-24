/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Foundation

/// What Tako cannot write itself into a server's layout: the members that this
/// version does not know, and the workspaces of another computer. Tako writes
/// the whole document, and another client may need them.
struct SharedLayoutMembers {
    typealias Object = SharedLayout.Object

    /// What Tako writes itself. If one of these is missing in its document, it
    /// is gone on purpose.
    private static let known: [String: Set<String>] = [
        "layout": ["version", "windows", "sidebar", "collapsed", "activeWorkspace", "workspaces"],
        "sidebar": ["width", "style", "grouping", "icon"],
        "window": ["frame", "key", "selectedTab", "tabs"],
        "tab": ["id", "root", "panes", "tiled", "collapsed", "focus", "title", "color", "fullscreen",
                "zoomed", "appearance"],
        "node": ["view", "split"],
        "split": ["direction", "ratio", "left", "right"],
        "view": ["id", "session", "pid", "created", "title", "appearance"],
        "pane": ["id", "mode", "restoreMode", "zOrder", "rect"],
        "workspace": ["id", "name", "tabs", "collapsed", "selected", "color", "icon", "appearance"],
        "appearance": ["theme", "foreground", "background", "cursor", "selection", "palette",
                       "fontFamily", "fontSize"],
    ]

    /// Members of one object, and the names it is found by.
    struct Rest {
        let names: [String]
        let members: Object
    }

    private(set) var unknown: [Rest] = []
    /// Tako has workspaces of its own and puts the tabs of a server into them.
    /// Those of the server stay as they are.
    private var workspaces: [Object] = []
    private var activeWorkspace: String?

    /// `remote` tells that the layout is not that of the server on this Mac.
    init(of layout: Object, remote: Bool) {
        if remote {
            workspaces = layout["workspaces"] as? [Object] ?? []
            activeWorkspace = layout["activeWorkspace"] as? String
        }
        var found: [Rest] = []
        _ = Self.visit(layout) { kind, names, object in
            let members = object.filter { Self.known[kind]?.contains($0.key) != true }
            if !members.isEmpty { found.append(Rest(names: names, members: members)) }
            return object
        }
        unknown = found
    }

    /// `answer` is that of the server to `layout.get`.
    init(answer: Data, remote: Bool) {
        let reply = try? JSONSerialization.jsonObject(with: answer) as? Object
        self.init(of: (reply?["result"] as? Object)?["layout"] as? Object ?? [:], remote: remote)
    }

    /// Puts them back into a new document, as far as their objects are still
    /// there. Of several objects it is the one that has most of the names. The
    /// rest waits: a tab that comes back by undo gets its members again.
    func added(to document: Data) throws -> Data {
        guard !unknown.isEmpty || !workspaces.isEmpty,
              var layout = try JSONSerialization.jsonObject(with: document) as? Object else { return document }
        addWorkspaces(to: &layout)
        var places: [String: Int] = [:], count = 0
        _ = Self.visit(layout) { _, names, object in
            for name in names { places[name] = count }
            count += 1
            return object
        }
        var gains: [Int: Object] = [:]
        for rest in unknown {
            let shares = Dictionary(grouping: rest.names.compactMap { places[$0] }) { $0 }
            guard let place = shares.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.key else { continue }
            gains[place, default: [:]].merge(rest.members) { first, _ in first }
        }
        count = 0
        let all = Self.visit(layout) { _, _, object in
            defer { count += 1 }
            return object.merging(gains[count] ?? [:]) { own, _ in own }
        }
        return try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])
    }

    /// Tabs that are not there any more leave their workspace.
    private func addWorkspaces(to layout: inout Object) {
        let windows = layout["windows"] as? [Object] ?? []
        let tabs = Set(windows.flatMap { $0["tabs"] as? [Object] ?? [] }.compactMap { $0["id"] as? String })
        let left = workspaces.compactMap { group -> Object? in
            var group = group
            let members = (group["tabs"] as? [String] ?? []).filter(tabs.contains)
            guard !members.isEmpty else { return nil }
            group["tabs"] = members
            if let selected = group["selected"] as? String, !members.contains(selected) { group["selected"] = nil }
            return group
        }
        guard !left.isEmpty else { return }
        layout["workspaces"] = left
        if let activeWorkspace, left.contains(where: { $0["id"] as? String == activeWorkspace }) {
            layout["activeWorkspace"] = activeWorkspace
        }
    }

    /// Every object that can be found again in another document, with its kind
    /// and its names. A window has those of its tabs. A split has the pairs of
    /// panes that it separates, because panes can come and go on both sides.
    private static func visit(_ layout: Object,
                              _ change: (_ kind: String, _ names: [String], Object) -> Object) -> Object {
        func id(_ object: Object) -> [String] { (object["id"] as? String).map { [$0] } ?? [] }
        func at(_ kind: String, _ names: [String], _ object: Object) -> Object {
            guard !names.isEmpty else { return object }
            let names = names.map { kind + "/" + $0 }
            var object = object
            if let look = object["appearance"] as? Object {
                object["appearance"] = change("appearance", names.map { "appearance/" + $0 }, look)
            }
            return change(kind, names, object)
        }
        func each(_ member: String, of object: inout Object, _ step: (Object) -> Object) {
            if let list = object[member] as? [Object] { object[member] = list.map(step) }
        }
        func node(_ value: Object) -> (Object, panes: [String]) {
            var value = value
            if let view = value["view"] as? Object {
                value["view"] = at("view", id(view), view)
                return (at("node", id(view), value), id(view))
            }
            guard var split = value["split"] as? Object else { return (value, []) }
            let sides = ["left", "right"].map { side -> [String] in
                guard let child = split[side] as? Object else { return [] }
                let (new, panes) = node(child)
                split[side] = new
                return panes
            }
            let pairs = sides[0].flatMap { one in sides[1].map { [one, $0].sorted().joined(separator: " ") } }
            value["split"] = at("split", pairs, split)
            return (at("node", pairs, value), sides[0] + sides[1])
        }
        var layout = layout
        each("windows", of: &layout) { window in
            var window = window
            each("tabs", of: &window) { tab in
                var tab = tab
                if let root = tab["root"] as? Object { tab["root"] = node(root).0 }
                each("panes", of: &tab) { at("pane", id($0), $0) }
                return at("tab", id(tab), tab)
            }
            return at("window", (window["tabs"] as? [Object] ?? []).flatMap(id), window)
        }
        each("workspaces", of: &layout) { at("workspace", id($0), $0) }
        if let sidebar = layout["sidebar"] as? Object { layout["sidebar"] = at("sidebar", [""], sidebar) }
        return at("layout", [""], layout)
    }
}
