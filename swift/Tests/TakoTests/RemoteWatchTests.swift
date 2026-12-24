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
import Testing
@testable import Tako

/// Watching a session of another server, taking it over, and losing it.
@MainActor @Suite(.serialized)
struct RemoteWatchTests {
    /// Stands in for takoctl. `rows` has the sessions of the server. A client
    /// runs until the file `end` has its exit code.
    @MainActor private final class Fixture {
        let directory: URL
        let host = RemoteSessions.Host("build", "")!
        let store: RemoteSessions
        let pane: Tako.SurfaceView
        let window: NSWindow

        /// `interval` is the time between two lists.
        init(interval: Duration = .milliseconds(100)) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let tool = directory.appendingPathComponent("takoctl")
            try #"""
                #!/bin/sh
                cd "$(dirname "$0")" || exit 9
                case "$*" in
                "--share-ssh --json remote list build") echo list >> lists; cat rows; exit;;
                "--share-ssh remote attach build "*|"--share-ssh remote view build "*) echo "$*" >> log;;
                "--share-ssh --json remote create build shell-"*) echo "width=$TAKO_GRAPHEME_WIDTH" >> created; exit 1;;
                *) exit 8;;
                esac
                printf 'screen of the session'
                while [ ! -f end ]; do sleep 0.02; done
                code=$(cat end); rm end; exit "$code"
                """#.write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            store = RemoteSessions(tool: { tool.path }, interval: { _ in interval })
            var configuration = Tako.SurfaceConfiguration()
            configuration.allowsSessionPersistence = false
            configuration.program = ["/bin/sleep", "60"]
            pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(pane)
            store.remember(host)
        }

        func close() {
            store.hide(host)
            pane.close()
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }

        func answers(_ row: RemoteSession?) throws {
            var rows = [[String: Any]]()
            if let row {
                rows = [["name": row.name, "pid": row.pid, "created": row.created ?? 0, "clients": row.clients]]
                if let id = row.sessionId { rows[0]["sessionId"] = id }
                if row.exit != nil { rows[0]["exit"] = ["code": 0] }
            }
            try JSONSerialization.data(withJSONObject: ["result": rows])
                .write(to: directory.appendingPathComponent("rows"), options: .atomic)
        }

        /// The pane joins the session as a click on it does.
        func open(_ row: RemoteSession, as join: SessionJoin = .attach) throws {
            store.start(join, in: pane, to: RemotePaneIdentity(host: host, row: row), on: host)
        }

        /// The client that runs now ends, after it had the session for a while.
        func end(_ code: Int, ran seconds: TimeInterval = 60) async throws {
            await waitAsync { self.pane.core.bufferText().contains("screen of the session") }
            let client = try #require(pane.pty)
            client.startedAt -= seconds
            try "\(code)".write(to: directory.appendingPathComponent("end"), atomically: true, encoding: .utf8)
            await waitAsync { self.pane.pty !== client }
        }

        func lines(_ name: String) -> [String] {
            ((try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }

        var clients: [String] {
            lines("log").map { $0.replacingOccurrences(of: "--share-ssh remote ", with: "") }
        }

        /// Until the server was asked so many times more.
        func lists(_ count: Int) async {
            let seen = lines("lists").count
            await waitAsync { self.lines("lists").count >= seen + count }
        }

        func waits(for text: String) async -> Bool {
            await waitAsync { self.pane.sessionRetry != nil && self.pane.core.bufferText().contains(text) }
            return pane.pty == nil && pane.sessionRetry != nil && pane.core.bufferText().contains(text)
        }

        func question() async throws -> TerminalDialogView {
            await waitAsync { TerminalDialogView.pending(in: self.window) != nil }
            return try #require(TerminalDialogView.pending(in: window))
        }

        func label(_ row: RemoteSession) -> String {
            store.connectionLabel(.init(host: host, rows: [row]), row)
        }
    }

    // Always the one session that the user has seen.
    private let attach = "attach build work --only 42@100 --reconnect --no-detach-key"
    private let takeOver = "attach build work --only 42@100 --takeover --reconnect --no-detach-key"
    private let view = "view build work --only 42@100 --no-detach-key"
    private let inUse = "Another client has this session. Press Return to watch it or to take it over."

    @Test func theMenuOffersWhatTheSessionAllows() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        func joins(_ row: RemoteSession, failure: String? = nil) -> [SessionJoin] {
            fixture.store.joins(.init(host: fixture.host, rows: [row], failure: failure), row)
        }
        let (free, busy) = (try sessionRow(), try sessionRow(clients: 1))
        #expect(joins(free) == [.watch] && fixture.label(free) == "Available")
        #expect(joins(busy) == [.watch, .takeOver] && fixture.label(busy) == "In use")
        #expect(joins(busy, failure: "timeout").isEmpty)
        #expect(joins(try sessionRow(clients: 1, old: true)).isEmpty)
        let ended = try sessionRow(ended: true)
        #expect(joins(ended).isEmpty && fixture.label(ended) == "Ended")

        try fixture.open(busy, as: .watch)
        #expect(fixture.pane.watching && fixture.label(busy) == "Watching")
        #expect(joins(busy) == [.takeOver])
        fixture.store.takeOver(fixture.pane)
        #expect(!fixture.pane.watching && fixture.label(busy) == "Connected")
        #expect(joins(busy).isEmpty)
    }

    @Test func aSessionWithoutATitleHasItsName() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.pane.applyTerminalTitle("")
        #expect(fixture.pane.title.isEmpty)
        try fixture.open(try sessionRow())
        for (title, shown) in [("vim", "vim"), ("", SessionDisplay.nickname("work"))] {
            fixture.pane.applyTerminalTitle(title)
            #expect(fixture.pane.title == shown)
        }
    }

    @Test func aPaneOnTheShelfHasItsSession() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (owner, window) = TerminalTestSupport.loaded(surfaceTree: .init(view: fixture.pane))
        defer { TerminalTestSupport.tearDown(owner, window) }
        let busy = try sessionRow(clients: 1)
        try fixture.open(busy)
        fixture.pane.removeFromSuperview()
        #expect(fixture.pane.window == nil && fixture.pane.openWindow === window)
        #expect(fixture.label(busy) == "Connected")
        #expect(fixture.store.connection(fixture.host, busy)?.pane === fixture.pane)
    }

    @Test func aSessionThatAnotherClientHasTakenIsWatchedOrTakenBack() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow())
        #expect(fixture.pane.runProgram == nil, "the commands of the pane are those of the session")
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        #expect(fixture.clients == [attach], "nothing is taken back unasked")
        #expect(fixture.store.remoteTabIDs == [fixture.window.stableTabIdentifier])

        fixture.pane.writeToShell([0x0d])
        #expect(try await fixture.question().press("Cancel"))
        await waitAsync { fixture.pane.sessionRetry != nil }
        #expect(fixture.clients == [attach])
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)

        fixture.pane.writeToShell([0x0d])
        #expect(try await fixture.question().press("Watch"))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, view] && fixture.pane.watching)

        fixture.store.takeOver(fixture.pane)
        await waitAsync { fixture.clients.count == 3 }
        #expect(fixture.clients.last == takeOver && !fixture.pane.watching)
        // The end of the client that only watched is not the end of this one.
        await fixture.lists(3)
        #expect(fixture.pane.pty?.alive == true && fixture.clients.count == 3)
    }

    @Test func nothingStartsInAPaneThatWasClosedDuringTheQuestion() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow())
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        fixture.pane.writeToShell([0x0d])
        let question = try await fixture.question()
        fixture.pane.removeFromSuperview()
        #expect(question.press("Take Over"))
        await fixture.lists(2)
        #expect(fixture.pane.pty == nil && fixture.clients == [attach])
    }

    @Test func anotherSessionOfTheSameNameIsNotTaken() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow())
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        fixture.pane.writeToShell([0x0d])
        let question = try await fixture.question()
        try fixture.answers(try sessionRow(pid: 43, clients: 1, created: 200))
        await fixture.lists(2)
        #expect(question.press("Take Over"))
        #expect(await fixture.waits(for: "The original session is no longer available."))
        #expect(!fixture.store.takeOver(fixture.pane) && fixture.clients == [attach])
    }

    /// The list here is from before. Only the client hears of the later one.
    @Test func anOldListTakesNothingFromALaterSession() async throws {
        let fixture = try Fixture(interval: .seconds(60))
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow())
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        fixture.pane.writeToShell([0x0d])
        let question = try await fixture.question()
        try fixture.answers(try sessionRow(pid: 43, clients: 1, created: 200))
        #expect(question.press("Take Over"))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, takeOver])
        // It refuses, and the next list tells why.
        try await fixture.end(1, ran: 0)
        #expect(await fixture.waits(for: SessionJoin.gone))
        #expect(fixture.clients.count == 2)
    }

    @Test func aNewTabHasTheSessionThatWasChosen() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (owner, window) = TerminalTestSupport.loaded(surfaceTree: .init(view: fixture.pane))
        defer { TerminalTestSupport.tearDown(owner, window) }
        let (application, before) = (AppDelegate(), NSApplication.shared.delegate)
        NSApplication.shared.delegate = application
        defer { NSApplication.shared.delegate = before }
        let free = try sessionRow()
        withInjectedWindowSystem {
            fixture.store.attach(fixture.host, free, beside: fixture.pane, in: window)
        }
        let pane = try #require(fixture.store.connection(fixture.host, free)?.pane)
        let controller = try #require(BaseTerminalController.owningController(for: pane) as? TerminalController)
        let tab = try #require(controller.window)
        defer { TerminalTestSupport.tearDown(controller, tab) }
        controller.cancelPendingInitialPresentation()
        #expect(pane !== fixture.pane)
        await waitAsync { fixture.clients.count == 1 }
        #expect(fixture.clients == [attach])
    }

    /// The same for a session that has no pane here yet.
    @Test func aSessionThatHasEndedDuringTheQuestionIsNotOpened() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let busy = try sessionRow(clients: 1)
        try fixture.answers(busy)
        fixture.store.observe(fixture.host)
        await fixture.lists(2)
        fixture.store.attach(fixture.host, busy, beside: fixture.pane, in: fixture.window)
        let question = try await fixture.question()
        try fixture.answers(try sessionRow(pid: 43, clients: 1, created: 200))
        await fixture.lists(2)
        #expect(question.press("Watch"))
        await waitAsync { TerminalDialogView.pending(in: fixture.window).map { $0 !== question } == true }
        let alert = try #require(TerminalDialogView.pending(in: fixture.window))
        #expect(alert.summary["text"]?.string?.contains("has ended.") == true)
        alert.withdraw()

        // A server that the user has disconnected meanwhile says nothing.
        try fixture.answers(busy)
        await fixture.lists(2)
        fixture.store.attach(fixture.host, busy, beside: fixture.pane, in: fixture.window)
        await waitAsync { TerminalDialogView.pending(in: fixture.window).map { $0 !== alert } == true }
        let next = try #require(TerminalDialogView.pending(in: fixture.window))
        fixture.store.hide(fixture.host)
        #expect(next.press("Watch"))
        await waitAsync(timeout: 0.3) { TerminalDialogView.pending(in: fixture.window) != nil }
        #expect(TerminalDialogView.pending(in: fixture.window) == nil && fixture.clients.isEmpty)
    }

    @Test func nothingIsTakenOnADisconnectedServer() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow(clients: 1), as: .watch)
        await waitAsync { fixture.clients.count == 1 }
        fixture.store.hide(fixture.host)
        #expect(!fixture.store.takeOver(fixture.pane) && fixture.pane.watching)
        fixture.store.pause(fixture.host, false)
        #expect(fixture.store.takeOver(fixture.pane) && !fixture.pane.watching)
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [view, takeOver])
    }

    /// Without the next list of the server, which may take a while.
    @Test func aPaneWaitsAgainAsSoonAsTheUserHasSaidNo() async throws {
        let fixture = try Fixture(interval: .seconds(60))
        defer { fixture.close() }
        try fixture.answers(try sessionRow(clients: 1))
        try fixture.open(try sessionRow())
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        for _ in 0..<2 {
            fixture.pane.writeToShell([0x0d])
            #expect(try await fixture.question().press("Cancel"))
            await waitAsync { fixture.pane.sessionRetry != nil }
            #expect(fixture.pane.sessionRetry != nil, "Return does something again")
        }
        #expect(fixture.clients == [attach])
        #expect(fixture.store.takeOver(fixture.pane) && !fixture.pane.watching)
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients.last == takeOver)
    }

    @Test func theServerMayStillCountTheClientThatHasGone() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (free, busy) = (try sessionRow(), try sessionRow(clients: 1))
        try fixture.answers(busy)
        fixture.store.observe(fixture.host)
        try fixture.open(free)
        await waitAsync { fixture.clients.count == 1 }
        let link = try #require(fixture.store.bindings.values.first)
        // Lists that say the same only once do not stop the pane.
        fixture.store.hide(fixture.host)
        fixture.store.pause(fixture.host, false)
        fixture.store.restore(RemotePaneIdentity(host: fixture.host, row: free), in: fixture.pane)
        let next = try #require(fixture.store.bindings.values.first)
        #expect(next !== link)
        fixture.store.receive(.init(host: fixture.host, rows: [busy]))
        #expect(next.pendingRestore && fixture.pane.sessionRetry != nil)
        fixture.store.receive(.init(host: fixture.host, rows: [free]))
        #expect(!fixture.store.bindings.values.contains { $0.pendingRestore })
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, attach])
    }

    @Test func aPaneComesBackWhenItsServerDoes() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        // No list: the server cannot be reached.
        try fixture.open(try sessionRow(clients: 1), as: .watch)
        try await fixture.end(1)
        #expect(await fixture.waits(for: "Offline · Server unavailable. Tako keeps trying."))
        await fixture.lists(3)
        #expect(fixture.pane.core.bufferText().components(separatedBy: "Server unavailable").count == 2,
                "it is said once")
        try fixture.answers(try sessionRow(clients: 1))
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [view, view] && fixture.pane.watching)
        #expect(fixture.pane.sessionRetry == nil)
    }

    /// Whoever has pressed Return may do something else by the time the server
    /// answers.
    @Test func anOldReturnAsksNothing() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.open(try sessionRow())
        try await fixture.end(1)
        #expect(await fixture.waits(for: "Server unavailable"))
        fixture.pane.writeToShell([0x0d])
        await fixture.lists(3)
        try fixture.answers(try sessionRow(clients: 1))
        #expect(await fixture.waits(for: inUse))
        await fixture.lists(3)
        #expect(TerminalDialogView.pending(in: fixture.window) == nil && fixture.clients == [attach])
    }

    @Test func aClientThatFailsAtOnceIsNotTriedAgainAndAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.answers(try sessionRow())
        try fixture.open(try sessionRow())
        try await fixture.end(1, ran: 0)
        #expect(await fixture.waits(for: "Connection interrupted. Press Return to reconnect."))
        await fixture.lists(3)
        #expect(fixture.clients == [attach])
        fixture.pane.writeToShell([0x0d])
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients == [attach, attach])
    }

    @Test func aMissingOrEndedSessionStaysOnTheScreen() async throws {
        for (row, text) in [(nil, "The original session is no longer available."),
                            (try sessionRow(ended: true), "The session has ended.")] as [(RemoteSession?, String)] {
            let fixture = try Fixture()
            defer { fixture.close() }
            try fixture.answers(row)
            try fixture.open(try sessionRow())
            try await fixture.end(1)
            #expect(await fixture.waits(for: text))
            #expect(fixture.pane.core.bufferText().contains("screen of the session"))
            await fixture.lists(2)
            #expect(fixture.clients == [attach])
            guard row == nil else { continue }
            // The server could not reach it, and now it does.
            try fixture.answers(try sessionRow())
            await waitAsync { fixture.clients.count == 2 }
            #expect(fixture.clients == [attach, attach] && fixture.pane.sessionRetry == nil)
        }
    }

    @Test func aNewSessionPlacesCharactersAsThePanesDo() async throws {
        // As if Tako had been started from a terminal with the other setting.
        setenv("TAKO_GRAPHEME_WIDTH", "legacy", 1)
        defer { unsetenv("TAKO_GRAPHEME_WIDTH") }
        let fixture = try Fixture()
        defer { fixture.close() }
        let (owner, window) = TerminalTestSupport.loaded(surfaceTree: .init(view: fixture.pane))
        defer { TerminalTestSupport.tearDown(owner, window) }
        for (method, count) in [(FfiGraphemeWidthMethod.unicode, 1), (.legacy, 2)] {
            fixture.pane.theme.graphemeWidthMethod = method
            fixture.store.open(fixture.host, row: nil, in: window)
            await waitAsync { TerminalDialogView.pending(in: window) != nil }
            #expect(fixture.lines("created").count == count)
            #expect(try #require(TerminalDialogView.pending(in: window)).press("OK"), "the server refused it")
            await waitAsync { !fixture.store.creating.contains(fixture.host) }
        }
        #expect(fixture.lines("created") == ["width=", "width=legacy"])
    }

    /// A click on a session in the sidebar uses the pane that waits for it.
    @Test func aWaitingPaneGetsTheSessionThatIsChosen() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let busy = try sessionRow(clients: 1)
        try fixture.answers(busy)
        try fixture.open(busy)
        try await fixture.end(1)
        #expect(await fixture.waits(for: inUse))
        func choose(_ join: SessionJoin) {
            fixture.store.attach(fixture.host, busy, as: join, beside: fixture.pane, in: fixture.window)
        }
        choose(.attach)
        let dialog = try await fixture.question()
        choose(.attach)
        try await Task.sleep(for: .milliseconds(300))
        #expect(TerminalDialogView.pending(in: fixture.window) === dialog)
        #expect(dialog.press("Cancel"))
        #expect(await fixture.waits(for: inUse))
        await fixture.lists(2)
        #expect(TerminalDialogView.pending(in: fixture.window) == nil, "the question is there once")
        choose(.watch)
        await waitAsync { fixture.clients.count == 2 }
        #expect(fixture.clients.last == view && fixture.pane.watching)
        choose(.attach)
        #expect(fixture.pane.watching, "a click only shows the pane")
        choose(.takeOver)
        await waitAsync { fixture.clients.count == 3 }
        #expect(fixture.clients.last == takeOver && !fixture.pane.watching)
    }
}
