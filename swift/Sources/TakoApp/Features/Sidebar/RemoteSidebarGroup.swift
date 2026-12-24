// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import SwiftUI
import TakoRemote

struct RemoteSidebarGroup: View {
    @ObservedObject var store: RemoteSessions
    let group: RemoteSessions.Group
    let window: NSWindow?
    let keys: [String]
    @Environment(\.sidebarStyle) private var style
    @State private var hovering = false
    let count: Int
    var icon: SidebarServerIcon = .rack
    private typealias T = Tako.LivingTokens
    private var chrome: SidebarChromeMetrics { .of(style) }
    private var host: RemoteSessions.Host { group.host }
    private var key: String { "ssh/" + host.id }
    private var collapsed: Bool { store.collapsed.contains(host) }
    private var connected: Bool { store.groups.contains { $0.host == host } }
    private var busy: Bool { store.isBusy(host) }

    var connectionState: SidebarServerMark.State {
        if store.pending.contains(host) || store.updating.contains(host) || group.loading { return .busy }
        if !connected { return .offline }
        return group.failure == nil ? .connected : .failed
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !collapsed {
                if store.updating.contains(host) {
                    Text("Updating Tako Server…")
                } else if store.pending.contains(host) || store.creating.contains(host) || group.loading {
                    Text(store.creating.contains(host) ? "Starting shell…" : "Connecting…")
                } else if let failure = group.failure {
                    Button("Offline · Retry") { store.start(host, in: window) }.help(failure)
                } else if connected && group.rows.isEmpty && count == 0 {
                    Button("+ New session") { store.open(host, row: nil, in: window) }
                }
            }
        }
        .font(Font(T.monoFont(size: 11)))
        .foregroundColor(Color(nsColor: T.dim))
        .buttonStyle(.plain)
    }

    private var header: some View {
        let grid = SidebarSectionGrid(style)
        return HStack(spacing: grid.gap) {
            Button {
                if !connected { store.start(host, in: window) }
                else if collapsed { store.collapsed.remove(host) }
                else { store.collapsed.insert(host) }
            } label: {
                HStack(spacing: grid.gap) {
                    SidebarSectionChevron(collapsed: collapsed || (!connected && count == 0), grid: grid)
                    SidebarServerMark(state: connectionState, icon: icon)
                        .frame(width: grid.glyph, height: grid.height)
                    Text(host.id).font(Font(chrome.headingFont)).tracking(chrome.headingTracking)
                        .foregroundColor(Color(nsColor: chrome.headingColor)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .accessibilityValue(connectionState.rawValue)
            .help(host.id + " · " + connectionState.rawValue)
            if !connected && !busy {
                Button("Connect") { store.start(host, in: window) }
            } else if hovering {
                Button { store.open(host, row: nil, in: window) } label: { Image(systemName: "plus") }
                    .disabled(busy || !connected || group.failure != nil).help("New remote session")
                Menu { actions } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else {
                SidebarSectionCount(count: count)
            }
        }
        .frame(height: grid.height).padding(.leading, grid.leading).padding(.trailing, grid.trailing)
        .padding(.top, chrome.headingTop).padding(.bottom, 5)
        .contentShape(Rectangle()).onHover { hovering = $0 }.contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Move Up") { store.move(key, by: -1, in: keys) }.disabled(keys.first == key)
        Button("Move Down") { store.move(key, by: 1, in: keys) }.disabled(keys.last == key)
        Divider()
        if connected {
            Button("Restore Server Layout") { SharedLayoutSync.shared.restore(host, in: window) }
            Button("Refresh") { store.refresh(host) }
            Button("Disconnect") { store.hide(host) }.disabled(busy)
        } else {
            Button("Connect") { store.start(host, in: window) }.disabled(busy)
        }
        if store.outdated[host] != nil {
            Button("Update Tako Server…") { store.promptUpdate(host, in: window) }.disabled(busy)
        }
        Button("Forget Server…") { store.promptForget(host, in: window) }.disabled(busy)
    }

}
