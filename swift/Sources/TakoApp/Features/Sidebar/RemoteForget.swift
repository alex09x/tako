// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import TakoCoreUI

extension RemoteSessions {
    // Older builds removed the saved address but retained disconnected panes.
    func finishLegacyForgets() {
        for host in paused.subtracting(saved) { forget(host) }
    }

    func forget(_ host: Host) {
        hide(host)
        let prefix = host.id + "/"
        var panes = bindings.filter { $0.key.hasPrefix(prefix) }.values.compactMap(\.pane)
        if self === Self.shared {
            SharedLayoutSync.shared.forget(host)
            // Offline placeholders and duplicate restores can lack a binding.
            panes += TerminalController.all.flatMap { $0.surfaceTree.filter { $0.remoteSession?.host == host } }
        }
        bindings = bindings.filter { !$0.key.hasPrefix(prefix) }
        var visited = Set<UUID>()
        for pane in panes where pane.remoteSession?.host == host && visited.insert(pane.id).inserted {
            if pane.pty != nil || pane.sessionRetry != nil { park(pane) }
            guard let owner = BaseTerminalController.owningController(for: pane),
                  let node = owner.surfaceTree.root?.node(view: pane) else { continue }
            if owner.surfaceTree.allSatisfy({ $0.remoteSession?.host == host }) {
                visited.formUnion(owner.surfaceTree.map(\.id))
                owner.window?.close()
            } else {
                let target = owner.focusedSurface === pane
                    ? owner.findNextFocusTargetAfterClosing(node: node) : owner.focusedSurface
                PromptManager.shared.paneClosed(surfaceId: pane.id)
                SubagentHierarchyStore.shared.unregister(paneId: pane.id)
                owner.replaceSurfaceTree(owner.surfaceTree.removing(node), moveFocusTo: target)
            }
        }
        saved.removeAll { $0 == host }
        defaults?.set(saved.map(\.destination), forKey: Self.savedKey)
        pause(host, false)
        collapsed.remove(host)
        outdated[host] = nil
        probed.remove(host)
        postponed.remove(host)
        order.removeAll { $0 == "ssh/" + host.id }
        defaults?.set(order, forKey: "RemoteSidebarOrder")
        if let defaults {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("RemoteName/" + prefix) {
                defaults.removeObject(forKey: key)
            }
        }
    }

    func promptForget(_ host: Host, in window: NSWindow?) {
        guard let window, !isBusy(host), forgetting.insert(host).inserted else { return }
        Task { @MainActor in
            defer { forgetting.remove(host) }
            let generation = epoch(host)
            let choice = await TerminalDialogView.choose(in: window, title: "Forget Server?",
                lines: TUIText.plain("""
                \(host.destination)
                Forget Only closes its panes on this Mac. Remote sessions keep running.
                End Sessions also stops this account’s Tako sessions on the server.
                """, width: 52),
                choices: [.init(title: "Cancel", kind: .normal), .init(title: "Forget Only", kind: .normal),
                          .init(title: "End Sessions…", kind: .destructive)],
                selected: 0, cancelIndex: 0, theme: nil)
            guard window.isVisible, generation == epoch(host) else { return }
            if choice == 1 { forget(host); return }
            guard choice == 2 else { return }
            do {
                try await endAndForget(host) { rows in
                    guard window.isVisible else { return false }
                    let text = """
                    \(host.destination)
                    End all \(rows.count) Tako sessions, including detached sessions and those open on other devices?
                    Unsaved work may be lost. This will also forget the server on this Mac.
                    """
                    return await TerminalDialogView.choose(in: window, title: "End All Tako Sessions?",
                        lines: TUIText.plain(text, width: 52),
                        choices: [.init(title: "Cancel", kind: .normal),
                                  .init(title: "End All and Forget", kind: .destructive)],
                        selected: 0, cancelIndex: 0, theme: nil) == 1 && window.isVisible
                }
            } catch {
                refresh(host)
                if window.isVisible {
                    await TerminalDialogView.alert(in: window, title: "Server Kept",
                        message: "\(error.localizedDescription)\nCheck the session list before trying again.", theme: nil)
                }
            }
        }
    }

    private struct Closed: Decodable { let closed: Int }

    func endAndForget(_ host: Host, confirm: ([Row]) async -> Bool) async throws {
        let generation = epoch(host)
        let rows = try await run(host, ["remote", "list"], as: [Row].self)
        guard generation == epoch(host) else { return }
        guard !rows.isEmpty else {
            throw PanelSnapshot.Failure(message: "No running Tako sessions found. Choose Forget Only.")
        }
        let identities = try rows.map { row -> [String: Any] in
            guard let created = row.created, row.pid > 0 else {
                throw PanelSnapshot.Failure(message: "Missing session identity. Update Tako Server.")
            }
            return ["name": row.name, "pid": row.pid, "created": created]
        }
        guard await confirm(rows), generation == epoch(host) else { return }
        let result = try await run(host, ["remote", "close-all"], as: Closed.self,
                                   afterHost: ["--confirmed"], input: JSONSerialization.data(withJSONObject: identities))
        guard result.closed == rows.count else {
            throw PanelSnapshot.Failure(message: "The server did not confirm every session.")
        }
        if generation == epoch(host) { forget(host) }
    }
}
