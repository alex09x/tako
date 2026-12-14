// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoCoreUI
import TakoRemote

extension RemoteSessions {
    final class Connection {
        weak var pane: Tako.SurfaceView?
        var pendingRestore = false
        let opened = Date()
        init(_ pane: Tako.SurfaceView) { self.pane = pane }
    }

    func key(_ host: Host, _ row: Row) -> String {
        "\(host.id)/\(row.created ?? 0)/\(row.pid)/\(row.name)"
    }

    func connection(_ host: Host, _ row: Row) -> Connection? {
        guard !paused.contains(host), let link = bindings[key(host, row)], let pane = link.pane,
              !link.pendingRestore, pane.sessionRetry == nil, pane.window != nil, !pane.processExited else { return nil }
        return link
    }

    var remoteTabIDs: Set<String> { Set(tabHosts.keys) }

    /// Determine ownership from every pane, including minimized siblings.
    /// Mixed tabs stay in the workspace so their local panes remain reachable.
    var tabHosts: [String: Host] {
        var owners: [UUID: Host] = [:]
        var windows: [ObjectIdentifier: NSWindow] = [:]
        for (identity, link) in bindings {
            guard let host = (groups.map(\.host) + Array(paused)).first(where: { identity.hasPrefix($0.id + "/") }),
                  let pane = link.pane,
                  let win = pane.window ?? BaseTerminalController.owningController(for: pane)?.window,
                  !Tako.CustomTabGroup.isClosed(win) else { continue }
            owners[pane.id] = host
            windows[ObjectIdentifier(win)] = win
        }
        var result: [String: Host] = [:]
        for win in windows.values {
            let panes = Tako.surfaces(in: win)
            guard let first = panes.first, let host = owners[first.id],
                  panes.allSatisfy({ owners[$0.id] == host }) else { continue }
            result[win.stableTabIdentifier] = host
        }
        return result
    }

    func label(_ host: Host, _ row: Row) -> String {
        if let alias = defaults?.string(forKey: "RemoteName/" + key(host, row)) { return alias }
        let keys = groups.first { $0.host == host }?.rows.map(\.name) ?? []
        return SessionDisplay.labels(keys)[row.name] ?? SessionDisplay.nickname(row.name)
    }

    func rename(_ host: Host, _ row: Row, to text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        objectWillChange.send()
        defaults?.set(name.isEmpty ? nil : String(name.prefix(100)), forKey: "RemoteName/" + key(host, row))
        if let pane = connection(host, row)?.pane {
            if let win = pane.window, Tako.surfaces(in: win).count > 1 {
                PaneTitleStore.shared.setTitle(String(name.prefix(100)), for: pane.id)
            } else { try? ControlLayout.title(pane, label(host, row)) }
        }
    }

    func edit(_ host: Host, _ row: Row, in window: NSWindow?) {
        guard let window else { return }
        Task {
            if let value = await TerminalDialogView.askText(
                in: window, title: "Rename Remote Session", label: "Name on this Mac",
                value: label(host, row), hint: "Leave empty to reset", confirm: "Rename", theme: nil) {
                rename(host, row, to: value)
            }
        }
    }

    func attach(_ host: Host, _ row: Row, beside surface: Tako.SurfaceView, in window: NSWindow) {
        guard !paused.contains(host) else { return }
        if let pane = connection(host, row)?.pane, let target = pane.window {
            if let workspace = WorkspaceStore.shared.workspace(forTab: target.stableTabIdentifier) {
                _ = WorkspaceStore.shared.switchWorkspace(to: workspace.id)
            }
            Tako.CustomTabGroup.group(for: target).select(target)
            target.makeKeyAndOrderFront(nil)
            ControlLayout.focus(pane)
            return
        }
        guard row.clients == 0 else {
            Task {
                await TerminalDialogView.alert(in: window, title: "Session in use",
                    message: "Detach \(label(host, row)) in the other client first, then click here to reconnect.",
                    theme: nil)
            }
            return
        }
        guard let cli = tool() else { return }
        let argv = [cli, "--share-ssh"] + host.prefix + ["remote", "attach", host.address, row.name, "--reconnect"]
        do {
            let pane = try ControlLayout.newTab(beside: surface, args: ["argv": .array(argv.map(JSON.string))])
            bind(pane, to: row, on: host)
            try ControlLayout.title(pane, label(host, row))
        } catch {
            Task { await TerminalDialogView.alert(in: window, title: "Remote Session",
                                                   message: error.localizedDescription, theme: nil) }
        }
    }

    func sections(matching query: String, attention: Bool) -> [Group] {
        var result = groups
        for host in paused where !saved.contains(host) && bindings.contains(where: {
            $0.key.hasPrefix(host.id + "/") && $0.value.pane?.remoteSession != nil
        }) {
            result.append(Group(host: host))
        }
        for host in saved + pending.sorted(by: { $0.id < $1.id }) where !result.contains(where: { $0.host == host }) {
            result.append(Group(host: host))
        }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.compactMap { original in
            var section = original
            let host = section.host
            let all = text.isEmpty || host.id.localizedCaseInsensitiveContains(text)
            section.rows = original.rows.filter { row in
                if attention && !["needs_approval", "waiting_for_input", "error"].contains(row.signal?.status ?? "") {
                    return false
                }
                return all || [label(host, row), row.name, row.cwd ?? ""].contains {
                    $0.localizedCaseInsensitiveContains(text)
                }
            }
            return section.rows.isEmpty && (attention || !all) ? nil : section
        }
    }

    func ordered(_ keys: [String]) -> [String] {
        guard !order.isEmpty else { return keys }
        return keys.sorted { (order.firstIndex(of: $0) ?? Int.max) < (order.firstIndex(of: $1) ?? Int.max) }
    }

    func move(_ id: String, by delta: Int, in keys: [String]) {
        guard let i = keys.firstIndex(of: id), keys.indices.contains(i + delta) else { return }
        var next = order + keys.filter { !order.contains($0) }
        guard let from = next.firstIndex(of: id), let to = next.firstIndex(of: keys[i + delta]) else { return }
        next.swapAt(from, to)
        order = next
        defaults?.set(next, forKey: "RemoteSidebarOrder")
    }
}
