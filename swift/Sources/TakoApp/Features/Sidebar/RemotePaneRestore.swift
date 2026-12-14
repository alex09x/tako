// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoRemote

/// Part of the same Codable pane as the split, canvas and focus metadata.
/// No launch command, shell input or credentials travel with a layout.
struct RemotePaneIdentity: Codable, Equatable {
    let address: String
    let port: String
    let name: String
    let pid: Int
    let created: UInt64?

    @MainActor init(host: RemoteSessions.Host, row: RemoteSession) {
        address = host.address
        port = host.port
        name = row.name
        pid = row.pid
        created = row.created
    }

    @MainActor var host: RemoteSessions.Host? { .init(address, port) }

    func matches(_ row: RemoteSession) -> Bool {
        created != nil && pid > 0 && name == row.name && pid == row.pid && created == row.created
    }

    var valid: Bool {
        name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,47}\z"#, options: .regularExpression) != nil
            && name != "logs" && pid > 0 && created != nil
    }

    @MainActor var key: String {
        "\(host?.id ?? "")/\(created ?? 0)/\(pid)/\(name)"
    }
}

extension RemoteSessions {
    func park(_ pane: Tako.SurfaceView) {
        let client = pane.pty
        pane.onExit = nil
        pane.sessionRetry = nil
        pane.currentProcess = nil
        pane.pty = nil
        client?.terminate()
        pane.crab.clearStatus()
        pane.crab.connectionLost()
        pane.sessionNotice("Disconnected. Choose Connect in the sidebar to resume.")
    }

    func restore(_ savedPane: RemotePaneIdentity, in pane: Tako.SurfaceView) {
        pane.remoteSession = savedPane
        if savedPane.valid, let host = savedPane.host, paused.contains(host) {
            bindings[savedPane.key] = Connection(pane)
            if pane.title.isEmpty { pane.title = SessionDisplay.nickname(savedPane.name) }
            park(pane)
            return
        }
        guard savedPane.valid, let host = savedPane.host, saved.contains(host) else {
            offline(savedPane, pane: pane, message: "Reconnect the saved server first")
            return
        }
        if let other = bindings[savedPane.key]?.pane, other !== pane, other.window != nil {
            offline(savedPane, pane: pane, message: "Session already open")
            return
        }
        let link = Connection(pane)
        link.pendingRestore = true
        bindings[savedPane.key] = link
        pane.sessionRetry = nil
        pane.crab.reconnecting()
        if pane.title.isEmpty { pane.title = SessionDisplay.nickname(savedPane.name) }
        if groups.contains(where: { $0.host == host }) {
            if !groups.contains(where: { $0.host == host && $0.loading }) { refresh(host) }
        } else {
            ensureObserved(host)
        }
    }

    func resumePending(_ group: Group) {
        guard !paused.contains(group.host) else { return }
        for link in Array(bindings.values) where link.pendingRestore {
            guard let pane = link.pane, let savedPane = pane.remoteSession,
                  savedPane.host == group.host, bindings[savedPane.key] === link else { continue }
            guard group.failure == nil else {
                if pane.sessionRetry == nil { offline(savedPane, pane: pane, message: "Server unavailable") }
                continue
            }
            link.pendingRestore = false
            guard let row = group.rows.first(where: savedPane.matches) else {
                offline(savedPane, pane: pane, message: "The original session is no longer available")
                continue
            }
            guard row.clients == 0, let cli = tool() else {
                offline(savedPane, pane: pane, message: "Session in use or client unavailable")
                continue
            }
            let host = group.host
            let argv = [cli, "--share-ssh"] + host.prefix + ["remote", "attach", host.address, row.name, "--reconnect"]
            bind(pane, to: row, on: host)
            // The server replays the primary history and alternate screen
            // from the origin. Never append them to the previous client's grid.
            pane.resetTerminal()
            pane.sessionRetry = nil
            pane.runProgram = argv
            pane.crab.unread = false
            pane.crab.promptMark()
            pane.crab.setStatus(.idle, text: nil)
            pane.crab.clearStatus()
            pane.startProcess(workingDir: NSHomeDirectory(), program: argv, environment: ["TAKO_REMOTE_BATCH": "1"])
            pane.reflowToCurrentBounds(forcePtyResize: true)
        }
    }

    func offline(_ identity: RemotePaneIdentity, pane: Tako.SurfaceView, message: String) {
        pane.currentProcess = nil
        pane.pty = nil
        pane.crab.connectionLost()
        pane.sessionNotice("Offline · \(message). Press Return to reconnect.")
        pane.sessionRetry = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.restore(identity, in: pane)
        }
    }
}
