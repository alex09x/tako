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
import Testing
@testable import Tako

/// The client of a session in a pane: how it ends, and what the pane is left with.
@MainActor @Suite(.serialized)
struct SessionClientTests {
    private func pane() -> Tako.SurfaceView {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/sleep", "60"]
        let pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        pane.reflow(to: NSSize(width: 640, height: 320), forcePtyResize: true)
        return pane
    }

    /// How the pane says that a client with this script has ended.
    private func end(_ script: String, ran seconds: TimeInterval = 0) async throws -> SessionClientEnd? {
        let pane = pane()
        defer { pane.close() }
        var ends = [SessionClientEnd]()
        pane.whenSessionClientEnds { _, end in ends.append(end) }
        pane.runSessionClient(["/bin/sh", "-c", script], as: .attach)
        let client = try #require(pane.pty)
        client.startedAt -= seconds
        await waitAsync { !ends.isEmpty }
        #expect(ends.count == 1)
        #expect(pane.onExit == nil)
        return ends.first
    }

    @Test func anEndIsWhatTheClientSays() async throws {
        #expect(try await end("exit 0") == .finished)
        #expect(try await end("exit 0", ran: 60) == .finished)
        #expect(try await end("exit 3") == .failed)
        #expect(try await end("exit 3", ran: 60) == .interrupted)
        #expect(try await end("kill -9 $$", ran: 60) == .interrupted)
    }

    @Test func theEndOfATerminalIsNotYetTheEndOfTheClient() async throws {
        // The status comes a moment after the terminal has closed. That happens
        // at the exit of the client, so here something else closes it: revoke(2).
        let close = "/usr/bin/perl -e 'syscall(56, $ARGV[0])' \"$(tty)\""
        #expect(try await end("\(close); sleep 0.2; exit 0") == .finished)
        #expect(try await end("\(close); sleep 0.2; exit 3") == .failed)
    }

    @Test func aClientThatTakoEndsIsNotAnswered() async throws {
        let pane = pane()
        defer { pane.close() }
        var ends = 0
        pane.whenSessionClientEnds { _, _ in ends += 1 }
        pane.runSessionClient(["/bin/cat"], as: .attach)
        let first = try #require(pane.pty)
        pane.runSessionClient(["/bin/cat"], as: .watch)
        #expect(!first.alive && pane.pty?.alive == true && pane.watching)
        await waitAsync(timeout: 1) { ends > 0 }
        #expect(ends == 0, "the pane has the next client already")

        pane.sessionClientLost(retry: nil)
        await waitAsync(timeout: 1) { ends > 0 }
        #expect(ends == 0)

        pane.runSessionClient(["/bin/cat"], as: .attach)
        pane.close()
        await waitAsync { pane.onExit == nil }
        #expect(pane.onExit == nil, "the client has ended")
        await waitAsync(timeout: 1) { ends > 0 }
        #expect(ends == 0, "its pane was closed")
    }

    @Test func theNextClientStartsOnAnEmptyScreen() async throws {
        let pane = pane()
        defer { pane.close() }
        pane.runSessionClient(["/bin/sh", "-c", "printf first; exec cat"], as: .attach)
        await waitAsync { pane.core.bufferText().contains("first") }
        #expect(pane.core.bufferText().contains("first"))
        pane.sessionClientLost {}
        pane.sessionNotice("Interrupted")
        #expect(pane.core.bufferText().contains("first"), "what it has shown stays")
        #expect(pane.crab.paneStatus == .disconnected)
        pane.runSessionClient(["/bin/sh", "-c", "printf second; exec cat"], as: .attach)
        #expect(pane.sessionRetry == nil)
        await waitAsync { pane.core.bufferText().contains("second") }
        let text = pane.core.bufferText()
        #expect(text.contains("second") && !text.contains("first") && !text.contains("Interrupted"))
        #expect(pane.crab.paneStatus != .disconnected)
        #expect(!pane.crab.unread)
    }

    /// Without its program nothing can turn these modes off, and Return would
    /// not arrive as Return.
    @Test func aLostClientLeavesPlainInput() throws {
        let pane = pane()
        defer { pane.close() }
        pane.runSessionClient(["/bin/cat"], as: .attach)
        pane.core.feed(bytes: Data("prompt\u{1b}[>1u\u{1b}[=15;1u\u{1b}[>4;2m\u{1b}[?1003;1006;1004;2004;2026h\u{1b}[?25l".utf8))
        #expect(pane.core.kittyKeyboardFlags() != 0 && pane.core.modes().mouseTracking != .off)
        #expect(pane.core.modes().bracketedPaste && !pane.core.cursorVisible())
        #expect(pane.core.isSynchronizedOutputActive())

        var retries = 0
        pane.sessionClientLost { retries += 1 }
        #expect(pane.pty == nil && pane.currentProcess == nil)
        #expect(pane.core.kittyKeyboardFlags() == 0 && pane.core.modes().mouseTracking == .off)
        #expect(!pane.core.modes().bracketedPaste && pane.core.cursorVisible())
        #expect(!pane.core.isSynchronizedOutputActive())
        #expect(pane.core.bufferText().contains("prompt"))

        pane.writeToShell(Array("q".utf8))
        #expect(retries == 0)
        pane.writeToShell([0x0d])
        #expect(retries == 1)
    }

    private func lines(of pane: Tako.SurfaceView) -> [String] {
        (0..<UInt32(pane.rows)).map { row in
            pane.core.getLine(row: row).filter { $0 != "\0" }.trimmingCharacters(in: .whitespaces)
        }
    }

    @Test func aNoticeHasItsRowForItself() throws {
        let pane = pane()
        defer { pane.close() }
        pane.runSessionClient(["/bin/cat"], as: .attach)
        pane.core.feed(bytes: Data("input\r\nwhat the program says below its input\u{1b}[A".utf8))
        pane.sessionClientLost {}
        pane.sessionNotice("Interrupted")
        #expect(lines(of: pane).prefix(3) == ["input", "[Tako] Interrupted", ""])
    }

    @Test func aNoticeStandsBelowAFullScreen() throws {
        let pane = pane()
        defer { pane.close() }
        pane.runSessionClient(["/bin/cat"], as: .attach)
        let picture = (1...pane.rows).map { "row \($0)" }
        pane.core.feed(bytes: Data("""
            \u{1b}[?1049h\u{1b}[44m\(picture.joined(separator: "\r\n"))\u{1b}[2;4r\u{1b}[3;3H
            """.utf8))
        pane.sessionClientLost {}
        pane.sessionNotice("Interrupted")
        #expect(lines(of: pane) == Array(picture.dropFirst(2)) + ["[Tako] Interrupted", ""])
        let notice = try #require(pane.core.getCell(row: UInt32(pane.rows - 2), col: 0))
        let own = try #require(pane.core.defaultBackground())
        #expect([notice.bgR, notice.bgG, notice.bgB] == [own.r, own.g, own.b])
    }

    @Test func aLostClientLeavesThePaneItsOwnGrid() throws {
        let pane = pane()
        defer { pane.close() }
        let size = [pane.cols, pane.rows]
        pane.runSessionClient(["/bin/cat"], as: .watch)
        pane.keepGrid(try #require(TerminalGridSize(cols: 200, rows: 24)), for: getpid())
        #expect(pane.cols == 200 && pane.rows == 24)
        pane.sessionClientLost(retry: nil)
        #expect([pane.cols, pane.rows] == size)
        #expect(pane.fixedGrid == nil && pane.gridKeeper == nil)
    }

    // MARK: What a saved window has

    @Test func aPaneThatWatchesIsSavedAsOne() throws {
        let pane = pane()
        defer { pane.close() }
        func fields() throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pane)) as? [String: Any])
        }
        #expect(try fields()["watching"] == nil)
        pane.watching = true
        #expect(try fields()["watching"] as? Bool == true)
        let restored = try JSONDecoder().decode(Tako.SurfaceView.self, from: JSONEncoder().encode(pane))
        defer { restored.close() }
        #expect(restored.watching)
        pane.watching = false
        let other = try JSONDecoder().decode(Tako.SurfaceView.self, from: JSONEncoder().encode(pane))
        defer { other.close() }
        #expect(!other.watching)
    }

    @Test func aLayoutHasTheCommandThatShowsTheSessionAgain() throws {
        let pane = pane()
        defer { pane.close() }
        #expect(pane.sessionCommand(cli: "/cli") == nil)
        pane.localSessionName = LocalPaneLaunch.session(of: pane.id)
        #expect(pane.sessionCommand(cli: "/cli") == nil, "it belongs to this pane")
        pane.localSessionName = "work"
        #expect(pane.sessionCommand(cli: "/cli") == SessionJoin.attach.local("work", cli: "/cli"))
        pane.watching = true
        #expect(pane.sessionCommand(cli: "/cli") == ["/cli", "session", "view", "work", "--no-detach-key"])
        pane.localSessionName = nil
        let host = try #require(RemoteSessions.Host("build", "22"))
        pane.remoteSession = RemotePaneIdentity(host: host, row: try sessionRow())
        #expect(pane.sessionCommand(cli: "/cli")
            == ["/cli", "--share-ssh", "--ssh-port", "22", "remote", "view", "build", "work", "--no-detach-key"])
        #expect(pane.sessionCommand(cli: nil) == nil)
    }
}
