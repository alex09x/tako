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

/// "Resume Local Session…": what it lists, and what a choice does.
@MainActor @Suite(.serialized)
struct LocalSessionMenuTests {
    /// Stands in for takoctl. `clients` is how many clients the server counts
    /// when it is asked about a session that has none in the list.
    @MainActor private struct Fixture {
        let directory: URL
        let server: LocalSessionServer

        init(clients: Int = 0) async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let tool = directory.appendingPathComponent("takoctl")
            try #"""
                #!/bin/sh
                case "$*" in
                "--json server start") echo '{"result":{"version":1,"pid":321,"runtime":true}}';;
                "--json session list") cat <<END
                {"result":[
                {"name":"other","pid":1,"created":10,"clients":1,"sessionId":"a"},
                {"name":"mine","pid":2,"created":20,"clients":1,"sessionId":"b"},
                {"name":"ended","pid":3,"created":30,"clients":0,"sessionId":"c","exit":{"code":0}},
                {"name":"old","pid":4,"created":40,"clients":1},
                {"name":"free","pid":5,"created":50,"clients":0,"sessionId":"e"},
                {"name":"gone","pid":6,"created":60,"clients":0,"sessionId":"f"}]}
                END
                ;;
                "--json session info-live other") pid=1; [ -f "$(dirname "$0")/replaced" ] && pid=8
                echo '{"result":{"name":"other","pid":'$pid',"created":10,"clients":1,"sessionId":"a"}}';;
                "--json session info-live free") echo '{"result":{"name":"free","pid":5,"created":50,"clients":CLIENTS,"sessionId":"e"}}';;
                "--json session info-live gone") echo '{"result":{"name":"gone","pid":7,"created":61,"clients":0,"sessionId":"g"}}';;
                *) exit 8;;
                esac
                """#.replacingOccurrences(of: "CLIENTS", with: "\(clients)")
                .write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            server = LocalSessionServer(cli: tool.path)
            await server.refresh(start: true)
            #expect(server.failure == nil && server.sessions.count == 6)
        }

        func close() { try? FileManager.default.removeItem(at: directory) }
    }

    private func choose(_ verb: String, _ name: String, in window: NSWindow, _ server: LocalSessionServer) throws {
        let menu = server.resumeMenu(in: window)
        let item = try #require(menu.items.first { $0.title.hasPrefix(verb + " · ") && $0.title.contains(name) })
        #expect(item.isEnabled)
        _ = item.target?.perform(item.action)
    }

    @Test func freeSessionsComeFirstAndEndedOnesNotAtAll() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { TerminalTestSupport.tearDown(controller, window) }
        let fixture = try await Fixture()
        defer { fixture.close() }
        try #require(controller.focusedSurface).localSessionName = "mine"
        let menu = fixture.server.resumeMenu(in: window)
        let words = menu.items.map { $0.title.components(separatedBy: " · ").prefix(2).joined(separator: " ").lowercased() }
        #expect(words.map { $0.components(separatedBy: " ").last } == ["free", "gone", "other", "old", "mine"])
        #expect(words.map { $0.hasPrefix("resume") } == [true, true, false, false, false])
        #expect(words.map { $0.hasPrefix("in use") } == [false, false, true, true, false])
        #expect(menu.items.map(\.isEnabled) == [true, true, true, false, true])
    }

    @Test func aSessionThatIsOpenHereIsShown() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { TerminalTestSupport.tearDown(controller, window) }
        let fixture = try await Fixture()
        defer { fixture.close() }
        let pane = try #require(controller.focusedSurface)
        pane.localSessionName = "mine"
        var shown = 0
        let observer = NotificationCenter.default.addObserver(
            forName: Tako.Notification.takoPresentTerminal, object: pane, queue: nil) { _ in
                MainActor.assumeIsolated { shown += 1 }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        try choose("Open", "mine", in: window, fixture.server)
        #expect(shown == 1)

        // A pane that has lost its client looks for the session again.
        var retries = 0
        pane.sessionClientLost { retries += 1 }
        try choose("Open", "mine", in: window, fixture.server)
        #expect(shown == 2 && retries == 1)
        // It has no client either while it does so.
        pane.sessionClientLost(retry: nil)
        #expect(LocalSessionServer.pane(showing: "mine") === pane)
        #expect(LocalSessionServer.pane(showing: "other") == nil)
        // With one it shows the session until it is closed.
        pane.runSessionClient(["/bin/cat"], as: .attach)
        #expect(LocalSessionServer.pane(showing: "mine") === pane)
        pane.close()
        #expect(LocalSessionServer.pane(showing: "mine") == nil)
    }

    /// The pane that a choice opens, or nil if none came.
    private func opened(from window: NSWindow, _ choice: () async throws -> Void) async throws -> Tako.SurfaceView? {
        let before = Set(ControlCommands.panes().map(\.surface.id))
        func new() -> Tako.SurfaceView? {
            ControlCommands.panes().map(\.surface).first { !before.contains($0.id) }
        }
        try await withInjectedWindowSystem {
            try await choice()
            await waitAsync(timeout: 2) { new() != nil }
        }
        return new()
    }

    private func close(_ pane: Tako.SurfaceView) {
        guard let controller = BaseTerminalController.owningController(for: pane) as? TerminalController,
              let window = controller.window else { return }
        TerminalTestSupport.tearDown(controller, window)
    }

    @Test func aFreeSessionOpensInATab() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { TerminalTestSupport.tearDown(controller, window) }
        let fixture = try await Fixture()
        defer { fixture.close() }
        let new = try await opened(from: window) { try choose("Resume", "free", in: window, fixture.server) }
        let pane = try #require(new)
        defer { close(pane) }
        #expect(pane.localSessionName == "free" && !pane.watching)
        #expect(TerminalDialogView.pending(in: window) == nil)
    }

    @Test(arguments: [("In use", "other", 1), ("Resume", "free", 2)])
    func aSessionInUseIsWatchedAfterAQuestion(verb: String, name: String, clients: Int) async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { TerminalTestSupport.tearDown(controller, window) }
        // Another client can also have come since the list was made.
        let fixture = try await Fixture(clients: clients)
        defer { fixture.close() }
        let new = try await opened(from: window) {
            try choose(verb, name, in: window, fixture.server)
            await waitAsync { TerminalDialogView.pending(in: window) != nil }
            let question = try #require(TerminalDialogView.pending(in: window))
            #expect(question.press("Watch"))
        }
        let pane = try #require(new)
        defer { close(pane) }
        #expect(pane.localSessionName == name && pane.watching)
    }

    /// Another one has its name, since the list was made or since the question.
    @Test(arguments: [("Resume", "gone"), ("In use", "other")])
    func aReplacedSessionIsNotOpened(verb: String, name: String) async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { TerminalTestSupport.tearDown(controller, window) }
        let fixture = try await Fixture()
        defer { fixture.close() }
        let pane = try await opened(from: window) {
            try choose(verb, name, in: window, fixture.server)
            await waitAsync { TerminalDialogView.pending(in: window) != nil }
            if verb == "In use" {
                try Data().write(to: fixture.directory.appendingPathComponent("replaced"))
                let question = try #require(TerminalDialogView.pending(in: window))
                #expect(question.press("Take Over"))
                await waitAsync { TerminalDialogView.pending(in: window).map { $0 !== question } == true }
            }
            let alert = try #require(TerminalDialogView.pending(in: window))
            #expect(alert.summary["text"]?.string?.contains("This session has ended.") == true)
            alert.withdraw()
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(pane == nil)
    }
}
