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

/// What the output of a session's client may do to the pane and to this Mac.
@MainActor @Suite(.serialized)
final class SessionClientEventTests {
    /// A pane does not keep its app.
    private var apps: [Tako.App] = []

    /// A pane whose client runs `script`.
    private func pane(_ join: SessionJoin, config: String = "", _ script: String) throws -> Tako.SurfaceView {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try config.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/sleep", "60"]
        let app = Tako.App(configPath: file.path)
        apps.append(app)
        let pane = Tako.SurfaceView(app, baseConfig: configuration, uuid: UUID())
        pane.reflow(to: NSSize(width: 640, height: 320), forcePtyResize: true)
        pane.runSessionClient(["/bin/sh", "-c", script], as: join)
        return pane
    }

    private func shows(_ text: String, _ pane: Tako.SurfaceView) async -> Bool {
        await waitAsync { pane.core.bufferText().contains(text) }
        return pane.core.bufferText().contains(text)
    }

    @Test func onlyTheUserOfASessionHasItsClipboard() async throws {
        let board = NSPasteboard.general, saved = board.string(forType: .string)
        defer {
            board.clearContents()
            if let saved { board.setString(saved, forType: .string) }
        }
        for join in [SessionJoin.watch, .attach] {
            board.clearContents()
            board.setString("mine", forType: .string)
            // OSC 52 with "theirs".
            let pane = try pane(join, "printf '\\033]52;c;dGhlaXJz\\007done'; exec cat")
            defer { pane.close() }
            #expect(await shows("done", pane))
            // The pane hears of the clipboard a moment after the text is there.
            await waitAsync(timeout: join == .watch ? 0.3 : 4) { board.string(forType: .string) == "theirs" }
            #expect(board.string(forType: .string) == (join == .watch ? "mine" : "theirs"))
        }
    }

    @Test func onlyTheSettingLetsAProgramReadTheClipboard() async throws {
        let board = NSPasteboard.general, saved = board.string(forType: .string)
        board.clearContents()
        board.setString("mine", forType: .string)
        defer {
            board.clearContents()
            if let saved { board.setString(saved, forType: .string) }
        }
        // It prints the text of the answer, "mine" in base64.
        let script = "stty raw -echo; printf '\\033]52;c;?\\007asked '; dd bs=1 count=16 2>/dev/null | tr -d '\\033\\007'; exec cat"
        let allowed = "clipboard-read = true\n"
        for (join, config) in [(SessionJoin.watch, allowed), (.attach, ""), (.attach, allowed)] {
            let pane = try pane(join, config: config, script)
            defer { pane.close() }
            #expect(await shows("asked", pane))
            if join == .attach, config == allowed {
                #expect(await shows("asked ]52;c;bWluZQ==", pane), "the setting allows it")
            } else {
                // Without the setting, or for a program that is only watched.
                try await Task.sleep(for: .milliseconds(300))
                #expect(!pane.core.bufferText().contains("52;c"))
            }
        }
    }

    /// Without the control socket the client can only print the size it needs.
    @Test func aPrintedSizeCountsOnlyForAViewerThatHasNoOtherWay() async throws {
        let previous = ControlCommands.socketPath
        defer { ControlCommands.socketPath = previous }
        for (join, socket, size) in [(SessionJoin.watch, "", [150, 40]), (.watch, "/tmp/tako.sock", nil),
                                     (.attach, "", nil)] as [(SessionJoin, String, [Int]?)] {
            ControlCommands.socketPath = socket
            let pane = try pane(join, "printf '\\033[8;40;150tdone'; exec cat")
            defer { pane.close() }
            let own = [pane.cols, pane.rows]
            #expect(await shows("done", pane))
            #expect([pane.cols, pane.rows] == size ?? own)
            #expect(pane.gridKeeper?.process == (size == nil ? nil : pane.pty?.child))
        }
    }

    // MARK: How characters that are made of several are placed

    @Test func aNewSessionPlacesCharactersAsThePaneDoes() async throws {
        // As if Tako had been started from a terminal with the other setting.
        setenv("TAKO_GRAPHEME_WIDTH", "legacy", 1)
        defer { unsetenv("TAKO_GRAPHEME_WIDTH") }
        let script = "echo \"width=$TAKO_GRAPHEME_WIDTH.\"; exec cat"
        for (config, width) in [("", ""), ("grapheme-width-method = legacy\n", "legacy")] {
            let pane = try pane(.attach, config: config, script)
            defer { pane.close() }
            #expect(await shows("width=\(width).", pane), "\(config)")
        }
        let pane = try pane(.attach, config: "grapheme-width-method = legacy\n", "exec cat")
        defer { pane.close() }
        pane.runSessionClient(["/bin/sh", "-c", script], as: .attach, environment: ["TAKO_GRAPHEME_WIDTH": "unicode"])
        #expect(await shows("width=unicode.", pane), "a given value stays")
    }
}
