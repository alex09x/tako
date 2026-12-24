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

    var mark: SessionMark? { .init(pid: pid, created: created) }

    @MainActor var key: String {
        "\(host?.id ?? "")/\(created ?? 0)/\(pid)/\(name)"
    }
}

/// A pane without a client: how it waits for the server, and what it does with
/// the answer.
extension RemoteSessions {
    func park(_ pane: Tako.SurfaceView) {
        pane.onExit = nil
        pane.crab.clearStatus()
        pane.sessionClientLost(retry: nil)
        pane.sessionNotice("Disconnected. Choose Connect in the sidebar to resume.")
    }

    /// `asked` means that the user wants the session this moment, `failed` that
    /// the last client has ended at once.
    func restore(_ savedPane: RemotePaneIdentity, in pane: Tako.SurfaceView, asked: Bool = false, failed: Bool = false) {
        pane.remoteSession = savedPane
        if savedPane.valid, let host = savedPane.host, paused.contains(host) {
            bindings[savedPane.key] = Connection(pane)
            if pane.title.isEmpty { pane.title = SessionDisplay.nickname(savedPane.name) }
            park(pane)
            return
        }
        guard savedPane.valid, let host = savedPane.host, saved.contains(host) else {
            offline(savedPane, pane: pane, "Offline · Reconnect the saved server first, then press Return.")
            return
        }
        if let other = bindings[savedPane.key]?.pane, other !== pane, other.openWindow != nil {
            offline(savedPane, pane: pane, "This session is open in another pane.")
            return
        }
        let link = Connection(pane)
        link.wait(asked: asked, failed: failed)
        bindings[savedPane.key] = link
        pane.sessionRetry = nil
        pane.crab.reconnecting()
        if pane.title.isEmpty { pane.title = SessionDisplay.nickname(savedPane.name) }
        if groups.contains(where: { $0.host == host }) {
            refresh(host, automatic: !asked)
        } else {
            ensureObserved(host)
        }
    }

    func resumePending(_ group: Group) {
        guard !paused.contains(group.host) else { return }
        for link in Array(bindings.values) where link.pendingRestore && !link.asking {
            guard let pane = link.pane, pane.openWindow != nil, let savedPane = pane.remoteSession,
                  savedPane.host == group.host, bindings[savedPane.key] === link else { continue }
            guard group.failure == nil else {
                // The pane keeps its place, and the next answer brings it back.
                // Whoever pressed Return may have left by then.
                link.asked = false
                say("Offline · Server unavailable. Tako keeps trying. Press Return to try now.", link, in: pane)
                continue
            }
            resume(link, in: pane, row: group.rows.first(where: savedPane.matches), on: group.host)
        }
    }

    private func resume(_ link: Connection, in pane: Tako.SurfaceView, row: Row?, on host: Host) {
        guard let row else {
            // Tako Server leaves out a session that it cannot reach just now.
            say(SessionJoin.gone, link, in: pane)
            return
        }
        let identity = RemotePaneIdentity(host: host, row: row)
        switch SessionJoin.step(for: row, watching: pane.watching, asked: link.asked, trusted: !link.failed) {
        case .join(let join):
            start(join, in: pane, to: identity, on: host)
        case .ask:
            link.asking = true
            Task {
                let answer = await SessionJoin.ask(about: row, for: pane)
                link.asking = false
                link.asked = false
                guard pane.openWindow != nil, bindings[identity.key] === link, link.pendingRestore,
                      !paused.contains(host) else { return }
                // It may have ended since.
                let row = current(identity)
                if let answer, row != nil {
                    start(answer, in: pane, to: identity, on: host)
                } else {
                    resume(link, in: pane, row: row, on: host)
                }
            }
        case .wait(let text):
            // The server may still count the client that has just gone. Only
            // what it says twice is final.
            link.pendingRestore = row.clients > 0 && link.said != text
            say(text, link, in: pane)
        }
    }

    /// The session as its server has listed it last. Nil if it has ended, also
    /// if another one has its name by now.
    func current(_ identity: RemotePaneIdentity) -> Row? {
        groups.first { $0.host == identity.host }?.rows.first(where: identity.matches)
    }

    /// The pane that watches a session, or waits for it, gets it. Not from a
    /// server that the user has disconnected.
    @discardableResult
    func takeOver(_ pane: Tako.SurfaceView) -> Bool {
        guard let identity = pane.remoteSession, let host = identity.host, !paused.contains(host),
              pane.watching || current(identity) != nil else { return false }
        start(.takeOver, in: pane, to: identity, on: host)
        return true
    }

    func start(_ join: SessionJoin, in pane: Tako.SurfaceView, to identity: RemotePaneIdentity, on host: Host) {
        guard let cli = tool(), let mark = identity.mark else {
            offline(identity, pane: pane, "Offline · Missing bundled takoctl.")
            return
        }
        bind(pane, to: identity, on: host)
        pane.runSessionClient(join.remote(identity.name, on: host, cli: cli, only: mark), as: join,
                              environment: ["TAKO_REMOTE_BATCH": "1"])
    }

    /// Once, however often the server gives the same answer.
    private func say(_ text: String, _ link: Connection, in pane: Tako.SurfaceView) {
        guard link.said != text, let identity = pane.remoteSession else { return }
        link.said = text
        offline(identity, pane: pane, text)
    }

    private func offline(_ identity: RemotePaneIdentity, pane: Tako.SurfaceView, _ text: String) {
        pane.sessionClientLost { [weak self, weak pane] in
            guard let self, let pane else { return }
            restore(identity, in: pane, asked: true)
        }
        pane.sessionNotice(text)
    }
}
