// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoRemote

/// Project the same tab and pane objects into their host section. No second
/// traversal of the view hierarchy and no workspace membership mutations.
@MainActor
final class RemoteSidebarTree {
    typealias Host = RemoteSessions.Host
    typealias Row = RemoteSessions.Row

    struct Section: Identifiable {
        let group: RemoteSessions.Group
        let items: [SessionSidebarItem]
        let count: Int
        let attentionCount: Int
        var id: String { "ssh/" + group.id }
    }

    let hosts: [String: Host]
    private let store: RemoteSessions
    private var tabs: [Host: [SessionSidebarItem]] = [:]
    private var attached = Set<String>()
    private var rows: [UUID: Row] = [:]
    private var matches: [Host: Set<String>] = [:]
    private let query: String
    private let attention: Bool
    private let groups: [RemoteSessions.Group]
    private(set) var detached: [String: Row] = [:]

    init(_ store: RemoteSessions, query: String = "", attention: Bool = false) {
        self.store = store
        hosts = store.tabHosts
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.attention = attention
        groups = store.sections(matching: "", attention: false)
        for group in store.sections(matching: query, attention: attention) {
            matches[group.host] = Set(group.rows.map(\.name))
        }
        for group in groups {
            for row in group.rows {
                let key = store.key(group.host, row)
                guard let pane = store.bindings[key]?.pane,
                      let win = pane.window ?? BaseTerminalController.owningController(for: pane)?.window,
                      !Tako.CustomTabGroup.isClosed(win) else { continue }
                rows[pane.id] = row
                attached.insert(key)
            }
        }
    }

    func childTitle(_ pane: Tako.SurfaceView, index: Int, host: Host?) -> String {
        let title = pane.sidebarTitle(index: index)
        guard let host, let row = rows[pane.id], pane.paneTitleOverride == nil,
              title == SessionNaming.fallbackTerminalName(index: index) else { return title }
        return store.label(host, row)
    }

    func append(_ host: Host, parent: SessionSidebarItem, children: [SessionSidebarItem]) {
        let relevant = parent.surfaceIds.compactMap { rows[$0] }
        let match = relevant.contains { matches[host]?.contains($0.name) == true }
        let titleMatch = query.isEmpty || ([parent] + children).contains {
            $0.title.localizedCaseInsensitiveContains(query)
        }
        guard match || (titleMatch && (!attention || parent.needsAttention)) else { return }
        tabs[host, default: []].append(parent)
        if !parent.isCollapsed { tabs[host, default: []].append(contentsOf: children) }
    }

    func sections() -> [Section] {
        groups.compactMap { group in
            let host = group.host
            var items = tabs[host] ?? []
            for row in group.rows {
                let key = store.key(host, row)
                guard !attached.contains(key), matches[host]?.contains(row.name) == true else { continue }
                let id = "remote/" + key
                detached[id] = row
                let state: Tako.PaneStatus = group.failure == nil
                    ? (Tako.PaneStatus.parse(row.signal?.status ?? "") ?? .idle) : .disconnected
                let value = row.signal?.progress.flatMap(Double.init).map { min(100, max(0, $0)) / 100 }
                items.append(SessionSidebarItem(
                    id: id, index: items.count, isSelected: false, title: store.label(host, row),
                    status: state, crabState: state.crabState, progress: value,
                    progressState: value == nil ? .none : .normal,
                    latestNotification: store.statusLabel(group, row),
                    needsAttention: [.needsApproval, .waitingForInput, .error].contains(state),
                    indentationLevel: 1))
            }
            if items.isEmpty && matches[host] == nil { return nil }
            let count = items.filter { !$0.isChild }.count
            let waiting = items.filter {
                !$0.isChild && ($0.needsAttention || $0.surfaceState == .waiting || $0.surfaceState == .failed)
            }.count
            return Section(group: group, items: store.collapsed.contains(host) ? [] : items,
                           count: count, attentionCount: waiting)
        }
    }

    func row(for item: SessionSidebarItem) -> Row? {
        detached[item.id] ?? item.surfaceId.flatMap { rows[$0] }
    }
}
