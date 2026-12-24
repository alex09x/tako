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
import TakoRemote

/// The panes that show a session of the Tako Server on this Mac.
extension LocalSessionServer {
    /// The pane that has this session, watches it, or waits for it. One that
    /// has lost its client has no process at all.
    static func pane(showing session: String) -> Tako.SurfaceView? {
        ControlCommands.panes().map(\.surface).first {
            $0.pty?.alive != false && ($0.localSessionName ?? LocalPaneLaunch.task(of: $0.id)) == session
        }
    }

    /// A pane closes with its session. If only the client has ended, the pane
    /// stays and brings the session back.
    func follow(_ pane: Tako.SurfaceView) {
        shells.find(for: pane)
        pane.whenSessionClientEnds { [weak self] pane, end in
            guard let self, end != .finished else { return pane.closeAfterExit() }
            pane.sessionClientLost(retry: nil)
            resume(pane, failed: end == .failed)
        }
    }

    /// The pane that watches a session, or waits for it, gets it. No other one
    /// that has the name by now.
    func takeOver(_ pane: Tako.SurfaceView) {
        guard pane.sessionMark == nil, let name = pane.localSessionName else { return start(.takeOver, in: pane) }
        // Nobody has looked at the session so far. Without a client the user
        // has to see first what the name stands for now.
        guard let client = pane.pty, client.alive else { return resume(pane, asked: true) }
        Task {
            var mark: SessionMark?, failure: String?
            do { mark = SessionMark(try await info(name)) } catch { failure = error.localizedDescription }
            // As long as its client runs, the name is that of its session.
            guard let window = pane.openWindow, pane.pty === client, client.alive else { return }
            pane.sessionMark = pane.sessionMark ?? mark
            guard pane.sessionMark == nil else { return start(.takeOver, in: pane) }
            await TerminalDialogView.alert(in: window, title: SessionJoin.takeOver.title,
                                           message: failure ?? "Tako Server does not tell which session this is.", theme: nil)
        }
    }

    private func start(_ join: SessionJoin, in pane: Tako.SurfaceView) {
        guard let cli else { return }
        let plan = LocalPaneLaunch(id: pane.id, saved: pane.localSessionName, cli: cli,
                                   config: pane.owningApp?.config, join: join, only: pane.sessionMark)
        follow(pane)
        pane.runSessionClient(plan.argv, as: join, workingDir: pane.pwd)
    }

    /// `asked` means that the user wants the session this moment, `failed` that
    /// the last client has ended at once.
    private func resume(_ pane: Tako.SurfaceView, asked: Bool = false, failed: Bool = false) {
        guard let name = pane.localSessionName else { return }
        pane.sessionRetry = nil
        pane.crab.reconnecting()
        Task {
            do {
                var row = try await info(name)
                if row.clients > 0 && !pane.watching && !asked {
                    // The server may still count the client that has just gone.
                    try await Task.sleep(for: .milliseconds(500))
                    row = try await info(name)
                }
                guard pane.pty == nil, pane.openWindow != nil else { return }
                let mark = SessionMark(row)
                if let known = pane.sessionMark, known != mark, !pane.hasOwnSession {
                    return wait(pane, SessionJoin.gone)
                }
                // What the user hears from here on is about this one.
                pane.sessionMark = mark
                switch SessionJoin.step(for: row, watching: pane.watching, asked: asked, trusted: !failed) {
                case .join(let join):
                    start(join, in: pane)
                case .ask:
                    let answer = await SessionJoin.ask(about: row, for: pane)
                    guard pane.pty == nil, pane.openWindow != nil else { return }
                    if let answer { start(answer, in: pane) } else { wait(pane, SessionJoin.inUse(row)) }
                case .wait(let text):
                    wait(pane, text)
                }
            } catch {
                guard pane.pty == nil, pane.openWindow != nil else { return }
                if asked && LocalPaneLaunch.isPaneSession(name) && (pane.hasOwnSession || pane.sessionMark == nil) {
                    // The client makes the session anew, or says what is wrong.
                    start(.attach, in: pane)
                } else {
                    wait(pane, "\(error.localizedDescription). Press Return to try again.")
                }
            }
        }
    }

    private func wait(_ pane: Tako.SurfaceView, _ text: String) {
        pane.sessionClientLost { [weak self, weak pane] in
            guard let self, let pane else { return }
            resume(pane, asked: true)
        }
        pane.sessionNotice(text)
    }
}
