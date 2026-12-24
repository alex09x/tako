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
import TakoCoreUI
import TakoRemote

/// How a pane joins a session of Tako Server.
enum SessionJoin: Hashable {
    case attach
    /// Whoever has the session now is disconnected.
    case takeOver
    /// Nothing typed in the pane reaches the session, and it keeps its size.
    case watch

    var title: String {
        switch self {
        case .attach: "Attach"
        case .takeOver: "Take Over"
        case .watch: "Watch"
        }
    }

    // MARK: Command line

    private var verb: String { self == .watch ? "view" : "attach" }

    /// A pane is left by closing it, so the session gets every key.
    static let everyKey = "--no-detach-key"

    private var flags: [String] {
        switch self {
        case .attach: ["--reconnect", Self.everyKey]
        case .takeOver: ["--takeover", "--reconnect", Self.everyKey]
        case .watch: [Self.everyKey]
        }
    }

    func local(_ name: String, cli: String, only mark: SessionMark? = nil) -> [String] {
        [cli, "session", verb, name] + (mark?.flags ?? []) + flags
    }

    @MainActor func remote(_ name: String, on host: RemoteSessions.Host, cli: String,
                           only mark: SessionMark? = nil) -> [String] {
        [cli, "--share-ssh"] + host.prefix + ["remote", verb, host.address, name] + (mark?.flags ?? []) + flags
    }

    // MARK: A pane without a client

    /// What a pane does whose client has gone.
    enum Step: Equatable {
        case join(SessionJoin)
        case ask
        /// The pane says this. Return looks again.
        case wait(String)
    }

    /// `row` is the session as the server has it now. `asked` means that the
    /// user wants the session back this moment. `trusted` is false after a
    /// client that has failed at once, as the next one would.
    static func step(for row: RemoteSession, watching: Bool, asked: Bool, trusted: Bool) -> Step {
        guard row.exit == nil else { return .wait("The session has ended.") }
        if row.clients > 0 && !watching {
            return asked && row.sessionId != nil ? .ask : .wait(inUse(row))
        }
        guard asked || trusted else { return .wait("Connection interrupted. Press Return to reconnect.") }
        return .join(watching ? .watch : .attach)
    }

    /// What a pane says about a session that another client has.
    static func inUse(_ row: RemoteSession) -> String {
        "Another client has this session. " + (row.sessionId == nil
            ? "Detach it there and press Return."
            : "Press Return to watch it or to take it over.")
    }

    /// What a pane says whose session has ended while it had no client.
    static let gone = "The original session is no longer available. Press Return to look again."

    // MARK: The question

    /// What to do with a session that another client has. Nil leaves it alone.
    @MainActor static func ask(about row: RemoteSession, named name: String, in window: NSWindow) async -> Self? {
        // The runtime of an older Tako can neither show a session to a second
        // client nor hand it over.
        guard row.sessionId != nil else {
            await TerminalDialogView.alert(in: window, title: "Session in use",
                message: "Detach \(name) in the other client first, then try again.", theme: nil)
            return nil
        }
        let text = """
            Another client has \(name).
            Watch shows the session here. What you type here does not reach it.
            Take Over disconnects the other client.
            """
        let answer = await TerminalDialogView.choose(
            in: window, title: "Session in use", lines: TUIText.plain(text, width: 52),
            choices: [.init(title: "Cancel", kind: .normal), .init(title: Self.takeOver.title, kind: .normal),
                      .init(title: Self.watch.title, kind: .primary)],
            selected: 2, cancelIndex: 0, theme: nil)
        return answer == 1 ? .takeOver : answer == 2 ? .watch : nil
    }

    /// The same for a pane that had the session. Its tab may be hidden.
    @MainActor static func ask(about row: RemoteSession, for pane: Tako.SurfaceView) async -> Self? {
        guard let window = pane.openWindow else { return nil }
        if pane.window?.isVisible != true { ControlLayout.focus(pane) }
        return await ask(about: row, named: "this session", in: window)
    }

    /// Makes a pane that watches its session, or waits for it, the one that
    /// types into it. False if there is nothing to take over.
    @discardableResult
    @MainActor static func takeOver(_ pane: Tako.SurfaceView, from server: LocalSessionServer? = nil) -> Bool {
        guard pane.watching || pane.sessionRetry != nil else { return false }
        if pane.remoteSession != nil { return RemoteSessions.shared.takeOver(pane) }
        guard pane.localSessionName != nil else { return false }
        (server ?? .shared).takeOver(pane)
        return true
    }
}
