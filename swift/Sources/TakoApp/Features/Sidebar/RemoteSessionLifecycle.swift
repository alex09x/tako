// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoRemote

extension RemoteSessions {
    func connectionLabel(_ group: Group, _ row: Row) -> String {
        if group.failure != nil { return "Offline" }
        if let pane = connection(group.host, row)?.pane { return pane.watching ? "Watching" : "Connected" }
        if row.exit != nil { return "Ended" }
        return row.clients > 0 ? "In use" : "Available"
    }

    func statusLabel(_ group: Group, _ row: Row) -> String {
        guard group.failure == nil, let state = row.signal?.status, !state.isEmpty, state != "idle" else {
            return connectionLabel(group, row)
        }
        switch state {
        case "needs_approval": return "Needs approval"
        case "waiting_for_input": return "Waiting for input"
        default: return state.capitalized
        }
    }

    /// What the menu of a session offers besides a click on it.
    func joins(_ group: Group, _ row: Row) -> [SessionJoin] {
        if let pane = connection(group.host, row)?.pane { return pane.watching ? [.takeOver] : [] }
        guard group.failure == nil, row.sessionId != nil, row.exit == nil else { return [] }
        return row.clients > 0 ? [.watch, .takeOver] : [.watch]
    }

    func bind(_ pane: Tako.SurfaceView, to row: Row, on host: Host) {
        bind(pane, to: RemotePaneIdentity(host: host, row: row), on: host)
    }

    /// Only an interactive remote attachment owns its tab. Ordinary run
    /// commands keep the existing exit transcript behaviour.
    func bind(_ pane: Tako.SurfaceView, to identity: RemotePaneIdentity, on host: Host) {
        bindings = bindings.filter { $0.value.pane != nil }
        pane.remoteSession = identity
        // It shows the commands of the session, not a program of its own.
        pane.runProgram = nil
        let link = Connection(pane)
        bindings[identity.key] = link
        pane.whenSessionClientEnds { [weak self] ended, end in
            guard let self, link.pane === ended else { return }
            if end == .finished {
                finished(ended, identity: identity.key, link: link, host: host)
            } else if !paused.contains(host) {
                ended.sessionClientLost(retry: nil)
                restore(identity, in: ended, failed: end == .failed)
            }
        }
    }

    private func finished(_ ended: Tako.SurfaceView, identity: String, link: Connection, host: Host) {
            // Close while the exclusion is still in place. A late callback
            // from an old tab must never disconnect its replacement.
            Self.closeClient(ended)
            if self.bindings[identity] === link {
                self.bindings.removeValue(forKey: identity)
                self.refresh(host, automatic: true)
            }
    }

    private static func closeClient(_ pane: Tako.SurfaceView) {
        guard let controller = BaseTerminalController.owningController(for: pane),
              controller.surfaceTree.contains(pane) else { return }
        if controller.surfaceTree.dropFirst().first == nil, let window = controller.window {
            // Closing only the root surface leaves an empty "New Terminal"
            // placeholder. A dedicated remote tab must leave the group.
            window.close()
        } else {
            controller.closeSurface(pane, withConfirmation: false)
        }
    }
}
