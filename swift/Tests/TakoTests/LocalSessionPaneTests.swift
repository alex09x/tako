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

/// A pane of a local session whose client ends: it closes with the session,
/// and otherwise stays and gets the session back.
@MainActor @Suite(.serialized)
struct LocalSessionPaneTests {
    /// Stands in for takoctl. `info` has the answer about the session, `list`
    /// that about all. A client runs until the file `end` has its exit code.
    @MainActor private final class Fixture {
        let directory: URL
        let server: LocalSessionServer
        let pane: Tako.SurfaceView
        let window: NSWindow

        /// The session with no name is the one that was made for the pane.
        init(session: String? = "work", watching: Bool = false) throws {
            let id = UUID()
            let session = session ?? LocalPaneLaunch.session(of: id)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let tool = directory.appendingPathComponent("takoctl")
            try #"""
                #!/bin/sh
                cd "$(dirname "$0")" || exit 9
                echo "$*" >> log
                case "$*" in
                "--json session info-live "*)
                  [ -f info ] || { echo '{"error":{"message":"No such session"}}'; exit 1; }
                  cat info; exit 0;;
                "--json session list") cat list; exit;;
                "session attach "*|"session view "*|"__local-pane "*) ;;
                *) exit 8;;
                esac
                printf 'screen of the session'
                while [ ! -f end ]; do sleep 0.02; done
                code=$(cat end); rm end; exit "$code"
                """#.write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            server = LocalSessionServer(cli: tool.path)
            var configuration = Tako.SurfaceConfiguration()
            configuration.allowsSessionPersistence = false
            configuration.program = ["/bin/sleep", "60"]
            pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: id)
            pane.localSessionName = session
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(pane)
            server.follow(pane)
            let join: SessionJoin = watching ? .watch : .attach
            pane.runSessionClient(join.local(session, cli: tool.path), as: join)
        }

        func close() {
            pane.close()
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }

        func session(pid: Int = 42, clients: Int = 0, old: Bool = false, ended: Bool = false) throws {
            var row: [String: Any] = ["name": "work", "pid": pid, "created": 100, "clients": clients]
            if !old { row["sessionId"] = "0123456789abcdef" }
            if ended { row["exit"] = ["code": 0] }
            try JSONSerialization.data(withJSONObject: ["result": row])
                .write(to: directory.appendingPathComponent("info"))
        }

        /// All that the server lists.
        func list(pid: Int, created: Int) throws {
            let row: [String: Any] = ["name": pane.localSessionName ?? "", "pid": pid, "clients": 1, "created": created]
            try JSONSerialization.data(withJSONObject: ["result": [row]])
                .write(to: directory.appendingPathComponent("list"), options: .atomic)
        }

        /// The client that runs now ends, after it had the session for a while.
        func end(_ code: Int, ran seconds: TimeInterval = 60) async throws {
            await waitAsync { self.pane.core.bufferText().contains("screen of the session") }
            let client = try #require(pane.pty)
            client.startedAt -= seconds
            try "\(code)".write(to: directory.appendingPathComponent("end"), atomically: true, encoding: .utf8)
            await waitAsync { self.pane.pty !== client }
        }

        var clients: [String] {
            ((try? String(contentsOf: directory.appendingPathComponent("log"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("--json") }
        }

        /// Return in the pane, and the question that follows.
        func question() async throws -> TerminalDialogView {
            pane.writeToShell([0x0d])
            await waitAsync { TerminalDialogView.pending(in: self.window) != nil }
            return try #require(TerminalDialogView.pending(in: window))
        }

        func waits(for text: String) async -> Bool {
            await waitAsync { self.pane.sessionRetry != nil && self.pane.core.bufferText().contains(text) }
            return pane.pty == nil && pane.sessionRetry != nil && pane.core.bufferText().contains(text)
        }
    }

    private let attach = "session attach work --reconnect --no-detach-key"
    private let view = "session view work --no-detach-key"
    private let inUse = "Another client has this session."

    /// The same for the session that the pane has seen.
    private func again(_ command: String) -> String { command.replacingOccurrences(of: "work", with: "work --only 42@100") }

    @Test func thePaneClosesWithItsSession() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        var closed = 0
        let observer = NotificationCenter.default.addObserver(
            forName: Tako.Notification.takoCloseSurface, object: fixture.pane, queue: nil) { note in
                #expect(note.userInfo?["process_alive"] as? Bool == false)
                MainActor.assumeIsolated { closed += 1 }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        await waitAsync { fixture.pane.core.bufferText().contains("screen of the session") }
        try "0".write(to: fixture.directory.appendingPathComponent("end"), atomically: true, encoding: .utf8)
        await waitAsync { closed > 0 }
        #expect(closed == 1 && fixture.clients == [attach])
    }

    @Test func aPaneLearnsTheShellOfItsSession() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let now = Int(Date().timeIntervalSince1970)
        try fixture.list(pid: Int(getpid()), created: now)
        await waitAsync { fixture.pane.sessionShellPID != nil }
        #expect(fixture.pane.sessionShellPID == getpid())
        #expect(fixture.pane.sessionMark == SessionMark(pid: Int(getpid()), created: UInt64(now)))
    }

    /// The session that the user has chosen ends while the pane looks for its
    /// shell, and another one gets its name. Only the session that was made for
    /// the pane is always the one with the name.
    @Test(arguments: ["work", nil])
    func aPaneStaysWithTheSessionThatWasChosen(session: String?) async throws {
        let fixture = try Fixture(session: session)
        defer { fixture.close() }
        let chosen = try #require(SessionMark(pid: 42, created: 100))
        fixture.pane.sessionMark = chosen
        try fixture.list(pid: Int(getpid()), created: 100)
        await waitAsync(timeout: session == nil ? 4 : 1.5) { fixture.pane.sessionShellPID != nil }
        #expect(fixture.pane.sessionShellPID == (session == nil ? getpid() : nil))
        #expect((fixture.pane.sessionMark == chosen) == (session != nil))
    }

    @Test func anInterruptedClientIsReplaced() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session()
        // Every time, and not just the first one.
        for count in 2...3 {
            try await fixture.end(1)
            await waitAsync { fixture.clients.count == count }
        }
        #expect(fixture.clients == [attach, again(attach), again(attach)])
        #expect(fixture.pane.pty?.alive == true && !fixture.pane.watching)
    }

    @Test func aClientThatFailsAtOnceIsNotTriedAgainAndAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session()
        try await fixture.end(1, ran: 0)
        #expect(await fixture.waits(for: "Connection interrupted. Press Return to reconnect."))
        #expect(fixture.clients == [attach])
        fixture.pane.writeToShell([0x0d])
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, again(attach)])
        #expect(fixture.pane.sessionRetry == nil)
    }

    @Test func aSessionThatAnotherClientHasTakenIsWatchedOrTakenBack() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session(clients: 1)
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        #expect(fixture.clients == [attach], "nothing is taken back unasked")

        // No answer, and the pane still waits.
        #expect(try await fixture.question().press("Cancel"))
        #expect(await fixture.waits(for: inUse))
        #expect(fixture.clients == [attach])

        #expect(try await fixture.question().press("Watch"))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients.last == again(view))
        #expect(fixture.pane.watching && fixture.pane.pty?.alive == true)

        // The button above the pane.
        #expect(SessionJoin.takeOver(fixture.pane, from: fixture.server))
        await waitAsync { fixture.clients.count == 3 }
        #expect(fixture.clients.last == again("session attach work --takeover --reconnect --no-detach-key"))
        #expect(!fixture.pane.watching && fixture.pane.pty?.alive == true)
        #expect(fixture.pane.core.bufferText().components(separatedBy: "screen of the session").count == 2)
    }

    @Test func aPaneThatWatchesGoesOnWatching() async throws {
        let fixture = try Fixture(watching: true)
        defer { fixture.close() }
        try fixture.session(clients: 1)
        try await fixture.end(1)
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [view, again(view)])
        #expect(fixture.pane.watching)
    }

    @Test func theServerMayStillCountTheClientThatHasGone() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session(clients: 1)
        try await fixture.end(1)
        try await Task.sleep(for: .milliseconds(150))
        try fixture.session()
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, again(attach)])
        #expect(!fixture.pane.core.bufferText().contains(inUse))
    }

    /// The session ends while the question is open, and another client starts
    /// one with the same name.
    @Test func aLaterSessionWithTheNameIsNotTakenOver() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session(clients: 1)
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        let question = try await fixture.question()
        try fixture.session(pid: 43, clients: 1)
        #expect(question.press("Take Over"))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients.last == again("session attach work --takeover --reconnect --no-detach-key"))

        // The client refuses, and so does the pane from now on.
        try await fixture.end(1, ran: 0)
        #expect(await fixture.waits(for: SessionJoin.gone))
        fixture.pane.writeToShell([0x0d])
        await waitAsync { fixture.pane.sessionRetry != nil }
        #expect(fixture.pane.sessionRetry != nil && fixture.clients.count == 2)
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)
    }

    /// Nobody has looked at the session of a pane that has just started.
    @Test func thePaneLooksAtItsSessionBeforeItTakesItOver() async throws {
        let fixture = try Fixture(watching: true)
        defer { fixture.close() }
        try fixture.session(clients: 1)
        #expect(fixture.pane.sessionMark == nil)
        #expect(SessionJoin.takeOver(fixture.pane, from: fixture.server))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [view, again("session attach work --takeover --reconnect --no-detach-key")])
        #expect(fixture.pane.sessionMark == SessionMark(pid: 42, created: 100))
    }

    /// Nobody can tell whose session it would be.
    @Test func nothingIsTakenOverUnseen() async throws {
        let fixture = try Fixture(watching: true)
        defer { fixture.close() }
        #expect(SessionJoin.takeOver(fixture.pane, from: fixture.server))
        await waitAsync { TerminalDialogView.pending(in: fixture.window) != nil }
        let alert = try #require(TerminalDialogView.pending(in: fixture.window))
        #expect(alert.summary["text"]?.string?.contains("No such session") == true)
        alert.withdraw()
        #expect(fixture.clients == [view] && fixture.pane.watching && fixture.pane.pty?.alive == true)
    }

    /// A pane that was watching could not find its session after a relaunch,
    /// and later there is another one. Take Over only shows it.
    @Test(arguments: [true, false])
    func aSessionIsSeenBeforeItIsTakenOver(watching: Bool) async throws {
        let fixture = try Fixture(watching: watching)
        defer { fixture.close() }
        try await fixture.end(1)
        #expect(await fixture.waits(for: "No such session. Press Return to try again."))
        #expect(fixture.pane.sessionMark == nil)
        try fixture.session(pid: 43, clients: 1)
        #expect(SessionJoin.takeOver(fixture.pane, from: fixture.server))
        if watching {
            await waitAsync { fixture.clients.count == 2 }
            #expect(fixture.clients.last == "session view work --only 43@100 --no-detach-key")
            #expect(fixture.pane.watching && fixture.pane.pty?.alive == true)
            #expect(SessionJoin.takeOver(fixture.pane, from: fixture.server))
        } else {
            await waitAsync { TerminalDialogView.pending(in: fixture.window) != nil }
            #expect(fixture.clients.count == 1)
            #expect(try #require(TerminalDialogView.pending(in: fixture.window)).press("Take Over"))
        }
        await waitAsync { fixture.clients.count == (watching ? 3 : 2) }
        #expect(fixture.clients.last == "session attach work --only 43@100 --takeover --reconnect --no-detach-key")
    }

    /// The session that was made for a pane is known by its name. That of
    /// another pane is not.
    @Test(arguments: [true, false])
    func aPaneFollowsItsOwnSessionToANewOne(own: Bool) async throws {
        let fixture = try Fixture(session: own ? nil : LocalPaneLaunch.session(of: UUID()))
        defer { fixture.close() }
        let name = try #require(fixture.pane.localSessionName)
        try fixture.session(pid: 42)
        try await fixture.end(1)
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients.last?.hasPrefix(own ? "__local-pane " + name : "session attach \(name) --only 42@100 ") == true)
        try fixture.session(pid: 43)
        try await fixture.end(1)
        if own {
            await waitAsync { fixture.clients.count == 3 }
            #expect(fixture.clients.last?.hasPrefix("__local-pane " + name) == true)
            #expect(fixture.pane.sessionMark?.pid == 43)
        } else {
            #expect(await fixture.waits(for: SessionJoin.gone))
            #expect(fixture.clients.count == 2)
        }
    }

    @Test func anEndedSessionStaysOnTheScreen() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.session(ended: true)
        try await fixture.end(1)
        #expect(await fixture.waits(for: "The session has ended."))
        #expect(fixture.pane.core.bufferText().contains("screen of the session"))
    }

    /// After a relaunch a pane can have the session of another one, and has
    /// not seen it yet.
    @Test func aMissingSessionIsMadeAnewOnlyForThePaneItWasMadeFor() async throws {
        let other = LocalPaneLaunch.session(of: UUID())
        for (session, seen, anew) in [("work", false, false), (nil, true, true), (other, true, false), (other, false, true)] as [(String?, Bool, Bool)] {
            let fixture = try Fixture(session: session)
            defer { fixture.close() }
            if seen { fixture.pane.sessionMark = SessionMark(pid: 42, created: 100) }
            try await fixture.end(1)
            #expect(await fixture.waits(for: "No such session. Press Return to try again."))
            #expect(fixture.clients.count == 1)
            fixture.pane.writeToShell([0x0d])
            if anew {
                await waitAsync { fixture.clients.count == 2 }
                let name = try #require(fixture.pane.localSessionName)
                #expect(fixture.clients.last?.hasPrefix("__local-pane " + name) == true)
            } else {
                await waitAsync { fixture.pane.sessionRetry != nil }
                #expect(fixture.pane.sessionRetry != nil && fixture.clients.count == 1)
            }
        }
    }
}
