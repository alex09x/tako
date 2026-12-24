/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import AppKit

/// How the client of a session has ended.
enum SessionClientEnd {
    /// The program in the session has ended.
    case finished
    /// It had the session and could not stay.
    case interrupted
    /// It never got that far.
    case failed
}

/// The client of a Tako Server session that runs in a pane.
extension Tako.SurfaceView {
    /// The window of a pane that the user has not closed. A minimized pane has
    /// it from its controller.
    var openWindow: NSWindow? {
        let window = window ?? BaseTerminalController.owningController(for: self)?.window
        return window.flatMap { Tako.CustomTabGroup.isClosed($0) ? nil : $0 }
    }

    /// The pane shows the session that was made for it. Another one under this
    /// name can only be the next one for the same pane.
    var hasOwnSession: Bool { localSessionName == LocalPaneLaunch.session(of: id) }

    /// The command that shows the pane's session again, for a saved layout. The
    /// session of a pane that was opened without a name goes with its pane.
    func sessionCommand(cli: String? = CommandLineTool.bundled) -> [String]? {
        guard let cli else { return nil }
        let join: SessionJoin = watching ? .watch : .attach
        if let remote = remoteSession {
            return remote.host.map { join.remote(remote.name, on: $0, cli: cli) }
        }
        return localSessionName.flatMap { LocalPaneLaunch.isPaneSession($0) ? nil : join.local($0, cli: cli) }
    }

    /// Starts a client in the place of the last one. The server sends the
    /// screen with its history, so the pane begins with an empty one.
    func runSessionClient(_ argv: [String], as join: SessionJoin, workingDir: String? = nil,
                          environment: [String: String] = [:]) {
        dropClient()
        watching = join == .watch
        sessionRetry = nil
        resetTerminal()
        crab.unread = false
        crab.promptMark()
        crab.setStatus(.idle, text: nil)
        crab.clearStatus()
        startProcess(workingDir: workingDir, program: argv, environment: environment)
        reflowToCurrentBounds(forcePtyResize: true)
    }

    /// The client is gone and its session may not be. What it has shown stays.
    /// Return calls `retry`.
    func sessionClientLost(retry: (() -> Void)?) {
        dropClient()
        releaseGrid()
        // The modes were those of the program in the session. Without them the
        // keys, the mouse and the cursor work here again, and its colors and
        // margins are not for what Tako has to say.
        core.feed(bytes: Data("\u{1b}[!p\u{1b}[=0;1u\u{1b}[>4m\u{1b}[?1000;1002;1003;1004;1006;2004;2026l".utf8))
        crab.connectionLost()
        sessionRetry = retry
    }

    private func dropClient() {
        let client = pty
        currentProcess = nil
        pty = nil
        sessionShellPID = nil
        client?.terminate()
    }

    /// Calls `ended` once for the client that runs now, and not at all if Tako
    /// itself ends it.
    func whenSessionClientEnds(_ ended: @escaping @MainActor (Tako.SurfaceView, SessionClientEnd) -> Void) {
        onExit = { pane in
            pane.onExit = nil
            guard let client = pane.pty, !client.alive else { return ended(pane, .finished) }
            Task { @MainActor [weak pane] in
                // The status follows the end of the terminal a moment later.
                for _ in 0..<120 where client.exitStatus == nil {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                guard let pane, !client.endedByTako else { return }
                ended(pane, client.exitStatus == 0 ? .finished : client.settled ? .interrupted : .failed)
            }
        }
    }
}
