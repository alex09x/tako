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
        if connection(group.host, row) != nil { return "Connected" }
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

    /// Only an interactive remote attachment owns its tab. Ordinary run
    /// commands keep the existing exit transcript behaviour.
    func bind(_ pane: Tako.SurfaceView, to row: Row, on host: Host) {
        bindings = bindings.filter { $0.value.pane != nil }
        let identity = key(host, row)
        pane.remoteSession = RemotePaneIdentity(host: host, row: row)
        let link = Connection(pane)
        bindings[identity] = link
        pane.onExit = { [weak self] ended in
            guard let self, link.pane === ended else { return }
            ended.onExit = nil
            if let process = ended.pty, !process.alive, let saved = ended.remoteSession {
                Task { @MainActor [weak self, weak ended] in
                    for _ in 0..<30 where process.exitStatus == nil {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    guard let self, let ended, ended.pty === process, !self.paused.contains(host) else { return }
                    if process.exitStatus != 0 {
                        self.offline(saved, pane: ended, message: "Connection interrupted")
                    } else {
                        self.finished(ended, identity: identity, link: link, host: host)
                    }
                }
                return
            }
            self.finished(ended, identity: identity, link: link, host: host)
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
