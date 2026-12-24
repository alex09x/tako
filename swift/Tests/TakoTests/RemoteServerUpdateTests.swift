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
import Testing
@testable import Tako

/// The tools that an older Tako has installed on a host, and their update.
@MainActor @Suite(.serialized)
struct RemoteServerUpdateTests {
    private final class ShownWindow: NSWindow {
        var isShown = true
        override var isVisible: Bool { isShown }
    }

    /// Stands in for takoctl. The files `probe` and `update` have its answers.
    /// An update waits while there is a file `hold`, and a probe while there is
    /// a file `slow`. The server is of no use before an update of a host with a
    /// file `useless`.
    @MainActor private final class Fixture {
        let directory: URL
        let host = RemoteSessions.Host("build", "")!
        let store: RemoteSessions
        let window = ShownWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                                 backing: .buffered, defer: false)

        /// `interval` is the time between two lists of the sessions.
        init(outdated: Bool = true, version: String = "null", update: String = #"{"result":{"server":"restarted"}}"#,
             interval: Duration = .milliseconds(50)) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let tool = directory.appendingPathComponent("takoctl")
            try #"""
                #!/bin/sh
                cd "$(dirname "$0")" || exit 9
                case "$*" in
                "--share-ssh --json remote list build") test ! -f offline || exit 1
                  echo list >> lists; echo '{"result":[]}'; exit;;
                esac
                echo "$4" >> log
                case "$*" in
                "--share-ssh --json server probe build") cp probe answer
                  while test -f slow; do sleep 0.02; done; cat answer;;
                "--share-ssh --json remote status build") runtime=true; test ! -f useless || runtime=false
                  echo "{\"result\":{\"version\":1,\"runtime\":$runtime}}";;
                "--share-ssh --json server update build") while test -f hold; do sleep 0.02; done
                  rm -f useless; cat update; ! grep -q error update;;
                *) exit 8;;
                esac
                """#.write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            store = RemoteSessions(tool: { tool.path }, interval: { _ in interval })
            window.isReleasedWhenClosed = false
            try write("probe", #"{"result":{"target":"linux-arm64","installed":true,"version":\#(version),"availableVersion":"0.4.0","outdated":\#(outdated)}}"#)
            try write("update", update)
        }

        func close() {
            store.hide(host)
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }

        func write(_ name: String, _ text: String) throws {
            try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        func remove(_ name: String) throws {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }

        func lines(_ name: String) -> [String] {
            ((try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }

        /// The next dialog, which has to have this title.
        func dialog(_ title: String) async throws -> TerminalDialogView {
            await waitAsync { TerminalDialogView.pending(in: self.window)?.summary["title"]?.string == title }
            let dialog = try #require(TerminalDialogView.pending(in: window))
            #expect(dialog.summary["title"]?.string == title)
            return dialog
        }

        func text(_ dialog: TerminalDialogView) -> String {
            (dialog.summary["text"]?.string ?? "").replacingOccurrences(of: "\n", with: " ")
        }

        /// The item that starts the update, in the menu of the servers.
        var item: NSMenuItem? {
            let menu = NSMenu()
            store.addMenuItems(to: menu, in: window)
            let server = menu.item(withTitle: "Manage Servers")?.submenu?.item(withTitle: host.id)
            return server?.isEnabled == true ? server?.submenu?.item(withTitle: "Update Tako Server…") : nil
        }
    }

    @Test func aConnectionOffersTheUpdateOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let connection = Task { await fixture.store.connect(fixture.host, in: fixture.window) }
        let question = try await fixture.dialog("Update Tako Server?")
        #expect(question.summary["selected"]?.string == "Not Now")
        #expect(fixture.text(question).contains("build · linux-arm64"))
        #expect(fixture.text(question).contains("Tako Server 0.4.0 replaces it"))
        #expect(fixture.text(question).hasSuffix("cannot be watched or taken over."))
        #expect(question.press("Not Now"))
        #expect(await connection.value)
        #expect(fixture.store.groups.map(\.host) == [fixture.host])
        #expect(fixture.item != nil)

        fixture.store.hide(fixture.host)
        #expect(await fixture.store.connect(fixture.host, in: fixture.window))
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)
        #expect(fixture.lines("log") == ["probe", "status", "probe", "status"])
    }

    /// Also if the old ones are of no use.
    @Test func theToolsAreUpdatedBeforeTheHostIsConnected() async throws {
        let fixture = try Fixture(version: #""0.3.9""#)
        defer { fixture.close() }
        try fixture.write("hold", "")
        try fixture.write("useless", "")
        let connection = Task { await fixture.store.connect(fixture.host, in: fixture.window) }
        let question = try await fixture.dialog("Update Tako Server?")
        // Its sessions can do all that those of this version can.
        #expect(fixture.text(question).hasSuffix("open terminals reconnect by themselves."))
        #expect(question.press("Update"))
        await waitAsync { fixture.lines("log").count == 2 }
        #expect(fixture.store.updating == [fixture.host])
        #expect(fixture.store.groups.isEmpty)
        try fixture.remove("hold")
        #expect(await connection.value)
        #expect(fixture.lines("log") == ["probe", "update", "status"])
        #expect(fixture.store.updating.isEmpty && fixture.store.outdated.isEmpty)
        #expect(fixture.store.groups.map(\.host) == [fixture.host])
        #expect(fixture.item == nil)
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)
    }

    @Test func aFailedUpdateIsToldAndTheHostConnected() async throws {
        let fixture = try Fixture(update: #"{"error":{"message":"No room there."}}"#)
        defer { fixture.close() }
        let connection = Task { await fixture.store.connect(fixture.host, in: fixture.window) }
        #expect(try await fixture.dialog("Update Tako Server?").press("Update"))
        let alert = try await fixture.dialog("Cannot update build")
        #expect(fixture.text(alert) == "No room there.")
        #expect(alert.press("OK"))
        #expect(await connection.value)
        #expect(fixture.store.groups.map(\.host) == [fixture.host])
        #expect(fixture.store.updating.isEmpty)
        #expect(fixture.item != nil)
    }

    @Test func currentToolsAreNotMentioned() async throws {
        let fixture = try Fixture(outdated: false)
        defer { fixture.close() }
        #expect(await fixture.store.connect(fixture.host, in: fixture.window))
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)
        #expect(fixture.item == nil)
        // The list of sessions does not ask again.
        await waitAsync { fixture.lines("lists").count >= 3 }
        #expect(fixture.lines("log") == ["probe", "status"])
    }

    @Test func theMenuOffersTheUpdateOfAHostThatCameBackByItself() async throws {
        let fixture = try Fixture(update: #"{"result":{"server":"other"}}"#)
        defer { fixture.close() }
        fixture.store.remember(fixture.host)
        try fixture.write("offline", "")
        fixture.store.observe(fixture.host)
        await waitAsync { fixture.store.groups.first?.failure != nil }
        #expect(fixture.store.probed.isEmpty)
        try fixture.remove("offline")
        await waitAsync { fixture.item != nil }
        await waitAsync { fixture.lines("lists").count >= 3 }
        #expect(fixture.lines("log") == ["probe"])
        // Nobody is asked without a wish.
        #expect(TerminalDialogView.pending(in: fixture.window) == nil)

        try fixture.write("hold", "")
        let item = try #require(fixture.item)
        _ = item.target?.perform(item.action)
        #expect(try await fixture.dialog("Update Tako Server?").press("Update"))
        await waitAsync { fixture.store.updating == [fixture.host] }
        #expect(fixture.store.isBusy(fixture.host) && fixture.item == nil)
        await fixture.store.offerUpdate(fixture.host, in: fixture.window)
        let group = try #require(fixture.store.groups.first)
        let row = RemoteSidebarGroup(store: fixture.store, group: group, window: nil, keys: [], count: 0)
        #expect(row.connectionState == .busy)
        try fixture.remove("hold")
        let alert = try await fixture.dialog("Tako Server is updated")
        #expect(fixture.text(alert).contains("belongs to a Tako app. Update that app too."))
        #expect(alert.press("OK"))
        #expect(!fixture.store.isBusy(fixture.host) && fixture.store.outdated.isEmpty)
        #expect(fixture.lines("log") == ["probe", "update"])

        // Somebody may have changed the host while it could not be reached.
        try fixture.write("offline", "")
        await waitAsync { fixture.store.probed.isEmpty }
        try fixture.remove("offline")
        await waitAsync { fixture.item != nil }
        #expect(fixture.lines("log") == ["probe", "update", "probe"])
    }

    @Test func nothingElseHappensToAHostDuringItsUpdate() async throws {
        let fixture = try Fixture(update: #"{"error":{"message":"No room there."}}"#)
        defer { fixture.close() }
        fixture.store.remember(fixture.host)
        try await fixture.store.probe(fixture.host)
        try fixture.write("hold", "")
        let update = Task { try await fixture.store.update(fixture.host) { _ in true } }
        await waitAsync { fixture.lines("log").count == 2 }
        #expect(await !fixture.store.connect(fixture.host, in: fixture.window))
        fixture.store.promptForget(fixture.host, in: fixture.window)
        #expect(fixture.store.forgetting.isEmpty)
        // The new files may be there already when the rest fails.
        try fixture.write("probe", #"{"result":{"target":"linux-arm64","installed":true,"availableVersion":"0.4.0","outdated":false}}"#)
        #expect(try await !fixture.store.probe(fixture.host).outdated)
        try fixture.remove("hold")
        await #expect(throws: PanelSnapshot.Failure.self) { try await update.value }
        #expect(fixture.item != nil, "it can be tried again")
        #expect(fixture.lines("log") == ["probe", "update", "probe"])
    }

    @Test func aLateAnswerDoesNotCount() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try fixture.write("slow", "")
        let forgotten = Task { try await fixture.store.probe(fixture.host) }
        await waitAsync { fixture.lines("log").count == 1 }
        fixture.store.forget(fixture.host)
        try fixture.remove("slow")
        #expect(try await forgotten.value.outdated)
        #expect(fixture.store.outdated.isEmpty)

        // One from before an update that has ended since.
        try await fixture.store.probe(fixture.host)
        try fixture.write("slow", "")
        let updated = Task { try await fixture.store.probe(fixture.host) }
        await waitAsync { fixture.lines("log").count == 3 }
        #expect(try await fixture.store.update(fixture.host) { _ in true } == nil)
        try fixture.remove("slow")
        #expect(try await updated.value.outdated)
        #expect(fixture.store.outdated.isEmpty)
    }

    @Test func aHostIsUpdatedOnlyOnceAndNotAfterItsEnd() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (store, host) = (fixture.store, fixture.host)
        try await store.probe(host)
        #expect(try await store.update(host) { _ in
            // The same question in another window.
            _ = try? await store.update(host) { _ in true }
            return true
        } == nil)
        #expect(fixture.lines("log") == ["probe", "update"])
        for agrees in [true, false] {
            try await store.probe(host)
            #expect(try await store.update(host) { _ in
                store.forget(host)
                return agrees
            } == nil)
            #expect(store.postponed.isEmpty)
        }
        #expect(fixture.lines("log") == ["probe", "update", "probe", "probe"])
    }

    @Test func aHostThatIsGivenUpMeanwhileIsNotConnected() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for closes in [false, true] {
            fixture.store.postponed = []
            let connection = Task { await fixture.store.connect(fixture.host, in: fixture.window) }
            let question = try await fixture.dialog("Update Tako Server?")
            if closes { fixture.window.isShown = false } else { fixture.store.hide(fixture.host) }
            #expect(question.press("Not Now"))
            #expect(await !connection.value)
            #expect(fixture.store.groups.isEmpty)
        }
        #expect(fixture.lines("log") == ["probe", "probe"], "nothing else is asked there")
        // Nobody can answer in a window that is not shown.
        fixture.store.postponed = []
        await fixture.store.offerUpdate(fixture.host, in: fixture.window)
        #expect(fixture.store.postponed.isEmpty)
    }

    @Test func theSessionsAreListedAgainRightAfterAnUpdate() async throws {
        let fixture = try Fixture(interval: .seconds(60))
        defer { fixture.close() }
        fixture.store.observe(fixture.host)
        await waitAsync { !fixture.store.outdated.isEmpty }
        #expect(fixture.lines("lists").count == 1)
        #expect(try await fixture.store.update(fixture.host) { _ in true } == nil)
        await waitAsync { fixture.lines("lists").count == 2 }
        #expect(fixture.lines("lists").count == 2)
    }

    @Test func aForgottenHostIsLookedAtAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.store.observe(fixture.host)
        await waitAsync { !fixture.store.outdated.isEmpty }
        fixture.store.postponed = [fixture.host]
        fixture.store.forget(fixture.host)
        #expect(fixture.store.outdated.isEmpty && fixture.store.postponed.isEmpty)
        fixture.store.observe(fixture.host)
        await waitAsync { !fixture.store.outdated.isEmpty }
        #expect(fixture.lines("log") == ["probe", "probe"])
    }
}
