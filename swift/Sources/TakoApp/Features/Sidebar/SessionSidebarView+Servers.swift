// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import SwiftUI
import TakoRemote

extension SessionSidebarView {
    struct SidebarList {
        var tree: RemoteSidebarTree?
        var groups: [SessionSidebarWorkspaceGroup] = []
        var servers: [RemoteSidebarTree.Section] = []
        var buckets: [SidebarStatusBucket]?
        var keys: [String] = []
        var items: [SessionSidebarItem] = []
    }

    func sidebarList() -> SidebarList {
        guard windowIsPresented else { return SidebarList() }
        let tree = RemoteSidebarTree(remote, query: filterText, attention: filterNeedsAttention)
        let groups = store.workspaceGroups(for: targetWindow, workspaceStore: workspaceStore,
            ignoringWorkspaceCollapse: sidebarPreferences.sidebarGrouping == .status, remoteTree: tree)
        let servers = tree.sections()
        let buckets = groupedRows(groups)
        let keys = remote.ordered((buckets == nil ? groups.map { $0.id.uuidString } : []) + servers.map(\.id))
        var items = buckets?.flatMap { $0.rows.map(\.item) } ?? []
        for key in keys {
            if let group = groups.first(where: { $0.id.uuidString == key }) {
                items += group.items
            } else if let host = servers.first(where: { $0.id == key }) {
                items += host.items
            }
        }
        return SidebarList(tree: tree, groups: groups, servers: servers, buckets: buckets, keys: keys, items: items)
    }

    func selectSidebarItem(_ item: SessionSidebarItem, list: SidebarList) {
        if let row = list.tree?.detached[item.id],
           let section = list.servers.first(where: { $0.items.contains(item) }) {
            remote.open(section.group.host, row: row, in: targetWindow)
        } else {
            store.selectTab(item: item, in: targetWindow, workspaceStore: workspaceStore)
        }
    }

    func hostRow(_ item: SessionSidebarItem, section: RemoteSidebarTree.Section, list: SidebarList) -> some View {
        let host = section.group.host
        let row = list.tree?.row(for: item)
        let index = list.items.firstIndex(where: { $0.id == item.id }) ?? 0
        let prefs = sidebarPreferences
        let close: (() -> Void)? = item.surfaceId == nil ? nil : {
            store.closeTab(item: item, in: targetWindow)
        }
        let id = (item.isChild ? "session-pane-" : "session-tab-") + (item.surfaceId?.uuidString.lowercased() ?? item.tabId)
        return SidebarRowAXContainer(identifier: id, label: item.title,
            value: item.isSelected ? "selected" : "unselected", help: helpText(host, item, row),
            closeActionName: close == nil ? nil : "Close", onClose: close) {
            SessionSidebarRowView(
                item: item, index: index, selectedIndex: showsArrowCursor ? selectedIndex : -1,
                targetWindow: targetWindow, editingItemId: $editingItemId, editingDescriptionText: $editingDescriptionText,
                isPresented: $isPresented, reduceMotion: animState.reduceMotion, motionPaused: motionPaused,
                onSelect: {
                    selectedIndex = index
                    showsArrowCursor = false
                    selectSidebarItem(item, list: list)
                }, onClose: close, style: prefs.sidebarStyle, textSize: prefs.sidebarTextSize,
                secondaryText: prefs.sidebarSecondaryText, pluginLayout: layout, store: store
            )
            .contextMenu {
                if item.hasChildren {
                    Button(item.isCollapsed ? "Expand" : "Collapse") { store.toggleRowCollapsed(item) }
                    Button("Rename Group…") { SidebarRenameEditor.shared.begin(item, in: targetWindow, store: store) }
                } else if let row {
                    ForEach(remote.joins(section.group, row), id: \.self) { join in
                        Button(join.title) { remote.open(host, row: row, as: join, in: targetWindow) }
                    }
                    Button("Rename…") { remote.edit(host, row, in: targetWindow) }
                }
                if store.rowCanReconnect(item, around: targetWindow, workspaceStore: workspaceStore) {
                    Button("Reconnect") { store.reconnectRow(item, around: targetWindow, workspaceStore: workspaceStore) }
                }
                if let close { Button("Close", action: close) }
            }
            .help(helpText(host, item, row))
            .ignoresSafeArea()
        }
    }

    private func helpText(_ host: RemoteSessions.Host, _ item: SessionSidebarItem, _ row: RemoteSession?) -> String {
        guard !item.hasChildren, let row else { return item.title }
        let opened = remote.connection(host, row)?.opened
        let date = opened ?? row.created.map { Date(timeIntervalSince1970: Double($0)) }
        var parts = [remote.label(host, row), row.cwd.flatMap { URL(string: $0)?.path } ?? ""]
        if let date { parts.append((opened == nil ? "Created " : "Connected ") + date.formatted()) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
