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
import Testing
@testable import Tako

/// A session as Tako Server lists it. `old` is one of a runtime that can
/// neither be watched nor taken over.
func sessionRow(_ name: String = "work", pid: Int = 42, clients: Int = 0, old: Bool = false,
                ended: Bool = false, created: Int = 100) throws -> RemoteSession {
    var fields: [String: Any] = ["name": name, "pid": pid, "created": created, "clients": clients]
    if !old { fields["sessionId"] = "0123456789abcdef" }
    if ended { fields["exit"] = ["code": 0] }
    return try JSONDecoder().decode(RemoteSession.self, from: JSONSerialization.data(withJSONObject: fields))
}

/// How a pane joins a session, and what it does when it cannot.
@MainActor @Suite(.serialized)
struct SessionJoinTests {
    private let ways = [SessionJoin.attach, .takeOver, .watch]

    @Test func everyWayHasItsCommand() throws {
        #expect(ways.map { $0.local("work", cli: "/cli") } == [
            ["/cli", "session", "attach", "work", "--reconnect", "--no-detach-key"],
            ["/cli", "session", "attach", "work", "--takeover", "--reconnect", "--no-detach-key"],
            ["/cli", "session", "view", "work", "--no-detach-key"],
        ])
        let host = try #require(RemoteSessions.Host("dev@build", "2222"))
        #expect(ways.map { $0.remote("work", on: host, cli: "/cli") } == [
            ["/cli", "--share-ssh", "--ssh-port", "2222", "remote", "attach", "dev@build", "work",
             "--reconnect", "--no-detach-key"],
            ["/cli", "--share-ssh", "--ssh-port", "2222", "remote", "attach", "dev@build", "work",
             "--takeover", "--reconnect", "--no-detach-key"],
            ["/cli", "--share-ssh", "--ssh-port", "2222", "remote", "view", "dev@build", "work", "--no-detach-key"],
        ])
        let plain = try #require(RemoteSessions.Host("build", ""))
        #expect(SessionJoin.watch.remote("work", on: plain, cli: "/cli")
            == ["/cli", "--share-ssh", "remote", "view", "build", "work", "--no-detach-key"])

        // The one session that the user has seen, and none that is later.
        let mark = try #require(SessionMark(sessionRow()))
        #expect(SessionJoin.takeOver.local("work", cli: "/cli", only: mark)
            == ["/cli", "session", "attach", "work", "--only", "42@100", "--takeover", "--reconnect", "--no-detach-key"])
        #expect(SessionJoin.watch.remote("work", on: plain, cli: "/cli", only: mark)
            == ["/cli", "--share-ssh", "remote", "view", "build", "work", "--only", "42@100", "--no-detach-key"])
        #expect(SessionMark(pid: 0, created: 100) == nil && SessionMark(pid: 42, created: nil) == nil)
        #expect(try mark != SessionMark(sessionRow(pid: 43)) && mark != SessionMark(sessionRow(created: 101)))
    }

    @Test func aPaneWithoutAClientJoinsAsksOrWaits() throws {
        func step(_ row: RemoteSession, watching: Bool = false, asked: Bool = false,
                  trusted: Bool = true) -> SessionJoin.Step {
            SessionJoin.step(for: row, watching: watching, asked: asked, trusted: trusted)
        }
        let interrupted = SessionJoin.Step.wait("Connection interrupted. Press Return to reconnect.")
        let (free, busy) = (try sessionRow(), try sessionRow(clients: 1))
        #expect(step(free) == .join(.attach))
        #expect(step(free, trusted: false) == interrupted)
        #expect(step(free, asked: true, trusted: false) == .join(.attach))

        // Nothing is taken from another client that nobody has asked for.
        #expect(step(busy) == .wait("Another client has this session. Press Return to watch it or to take it over."))
        #expect(step(busy, asked: true) == .ask)
        #expect(step(busy, asked: true, trusted: false) == .ask)

        // A pane that watches is in nobody's way.
        #expect(step(busy, watching: true) == .join(.watch))
        #expect(step(free, watching: true) == .join(.watch))
        #expect(step(busy, watching: true, trusted: false) == interrupted)

        let old = try sessionRow(clients: 1, old: true)
        #expect(step(old) == .wait("Another client has this session. Detach it there and press Return."))
        #expect(step(old, asked: true) == step(old))

        let ended = try sessionRow(clients: 1, ended: true)
        for watching in [true, false] {
            #expect(step(ended, watching: watching, asked: true) == .wait("The session has ended."))
        }
    }

    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test(arguments: [("Watch", SessionJoin.watch), ("Take Over", .takeOver), ("Cancel", nil)])
    func theUserDecidesAboutASessionInUse(button: String, expected: SessionJoin?) async throws {
        let window = window()
        defer { window.close() }
        let row = try sessionRow(clients: 1)
        let answer = Task { await SessionJoin.ask(about: row, named: "Build", in: window) }
        await waitAsync { TerminalDialogView.pending(in: window) != nil }
        let dialog = try #require(TerminalDialogView.pending(in: window))
        #expect(dialog.summary["text"]?.string?.contains("Another client has Build.") == true)
        #expect(dialog.summary["selected"] == .string("Watch"), "Return never disconnects anybody")
        #expect(dialog.press(button))
        #expect(await answer.value == expected)
    }

    @Test func anOlderRuntimeIsOnlyExplained() async throws {
        let window = window()
        defer { window.close() }
        let row = try sessionRow(clients: 1, old: true)
        let answer = Task { await SessionJoin.ask(about: row, named: "Build", in: window) }
        await waitAsync { TerminalDialogView.pending(in: window) != nil }
        let dialog = try #require(TerminalDialogView.pending(in: window))
        #expect(dialog.buttons.count == 1)
        #expect(dialog.summary["text"]?.string?.contains("Detach Build in the other client first") == true)
        dialog.withdraw()
        #expect(await answer.value == nil)
    }
}
