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
import TakoRemote

/// Finds the shells of panes that show a session of Tako Server on this Mac.
/// Tako itself has only started the client; the server knows the shell.
@MainActor
final class LocalSessionShells {
    private struct Search {
        weak var pane: Tako.SurfaceView?
        let started: Date
    }

    /// Before every look at the sessions. The one of a new pane is there at
    /// once, unless the server has to start first.
    private let pauses: [Duration]
    private let sessions: @MainActor () async throws -> [RemoteSession]
    private var searches: [UUID: Search] = [:]
    private var looking: Task<Void, Never>?

    init(pauses: [Duration] = [.milliseconds(300), .milliseconds(700), .seconds(1), .seconds(2), .seconds(4), .seconds(8)],
         sessions: @escaping @MainActor () async throws -> [RemoteSession]) {
        self.pauses = pauses
        self.sessions = sessions
    }

    /// For a pane whose client starts now. Panes that start together, as after
    /// a restart of Tako, share one look.
    func find(for pane: Tako.SurfaceView) {
        guard pane.sessionOnThisMac != nil else { return }
        searches[pane.id] = Search(pane: pane, started: Date())
        looking?.cancel()
        looking = Task { [weak self, pauses] in
            for pause in pauses {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self, !self.searches.isEmpty else { return }
                let rows = try? await self.sessions()
                guard !Task.isCancelled else { return }
                self.assign(rows ?? [])
            }
            self?.searches = [:]
        }
    }

    private func assign(_ rows: [RemoteSession]) {
        for (id, search) in searches {
            guard let pane = search.pane, let session = pane.sessionOnThisMac, pane.pty?.alive == true else {
                searches[id] = nil
                continue
            }
            guard let row = rows.first(where: { $0.name == session && $0.exit == nil }) else { continue }
            if pane.sessionMark == nil || pane.hasOwnSession { pane.sessionMark = SessionMark(row) }
            // The client of a session that has ended goes soon.
            guard pane.sessionMark == SessionMark(row) else { continue }
            guard let shell = pid_t(exactly: row.pid).flatMap(SessionShell.program(ofSession:)) else { continue }
            searches[id] = nil
            pane.sessionShellPID = shell
            // The times of sessions are whole seconds.
            if let created = row.created, TimeInterval(created) < search.started.timeIntervalSince1970 - 1 {
                adoptCommand(of: shell, in: pane)
            }
        }
    }

    /// The session was there before its client, and so may be a command that
    /// this Tako has not seen start. A status that a program has set says more.
    private func adoptCommand(of shell: pid_t, in pane: Tako.SurfaceView) {
        Task { [weak pane] in
            let line = await Task.detached { SessionShell.runningCommand(ofShell: shell) }.value
            guard let pane, let line, pane.sessionShellPID == shell, pane.crab.explicitStatus == nil else { return }
            pane.adoptRunningCommand(line)
        }
    }
}
