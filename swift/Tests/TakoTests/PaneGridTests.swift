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
import Darwin
import Testing
@testable import Tako

/// `pane grid`: a pane has the grid of the session that a client in it only
/// watches, as long as the client is there.
@MainActor @Suite(.serialized)
struct PaneGridTests {
    private let own = getpid()

    private func pane(_ size: NSSize = NSSize(width: 900, height: 600)) -> Tako.SurfaceView {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/sleep", "60"]
        let surface = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        surface.reflow(to: size, forcePtyResize: true)
        return surface
    }

    /// Stands in for the client of a session.
    private func client() throws -> Process {
        let client = Process()
        client.executableURL = URL(fileURLWithPath: "/bin/sleep")
        client.arguments = ["60"]
        try client.run()
        return client
    }

    @discardableResult
    private func request(_ surface: Tako.SurfaceView, _ grid: [String: JSON],
                         from process: pid_t?) throws -> [String: JSON] {
        let args = ["action": JSON.string("grid"), "target": .string(surface.id.uuidString)]
        var request = ControlRequest(cmd: "pane", args: args.merging(grid) { $1 }, from: surface.id)
        request.clientPID = process
        return try ControlCommands.paneCommand(request, all: [.init(surface: surface, windowID: "w", tabID: "t")])
    }

    private func grid(_ rows: Double, _ cols: Double) -> [String: JSON] {
        ["rows": .number(rows), "cols": .number(cols)]
    }

    /// Columns, rows, and the size in pixels, as the process in the pane has them.
    private func told(_ surface: Tako.SurfaceView) throws -> [Int] {
        var size = winsize()
        #expect(ioctl(try #require(surface.pty).master, TIOCGWINSZ, &size) == 0)
        return [size.ws_col, size.ws_row, size.ws_xpixel, size.ws_ypixel].map(Int.init)
    }

    private func expected(_ surface: Tako.SurfaceView) -> [Int] {
        let pixels = surface.ptyPixelSize(cols: surface.cols, rows: surface.rows)
        return [surface.cols, surface.rows, Int(pixels.width), Int(pixels.height)]
    }

    @Test func aPaneHasTheGridUntilTheClientIsDone() throws {
        let surface = pane()
        defer { surface.close() }
        let before = try told(surface)
        #expect(before == expected(surface))

        // The client looks at its terminal as soon as it has the answer.
        let answer = try request(surface, grid(24, 200), from: own)
        #expect(answer["rows"] == .number(24) && answer["cols"] == .number(200))
        let kept = try told(surface)
        #expect(kept == expected(surface) && kept[0] == 200 && kept[1] == 24)

        // It draws everything anew when its terminal changes. The text gets
        // smaller with the pane, and that is no change of the terminal.
        surface.reflow(to: NSSize(width: 450, height: 300), forcePtyResize: true)
        #expect(expected(surface) != kept, "the text is smaller")
        #expect(try told(surface) == kept)

        try request(surface, [:], from: own)
        #expect(surface.fixedGrid == nil)
        let after = try told(surface)
        #expect(after == expected(surface) && after[0] < before[0] && after[1] < before[1])
    }

    @Test func thePixelsAreRightAgainWhenTheGridStaysTheSame() throws {
        let surface = pane()
        defer { surface.close() }
        let size = try told(surface)
        try request(surface, grid(Double(size[1]), Double(size[0])), from: own)
        #expect(try told(surface) == size)
        // What the process was told is out of date, as after a move to
        // another display.
        surface.pty?.resize(cols: UInt16(size[0]), rows: UInt16(size[1]), pixelWidth: 1, pixelHeight: 1)
        try request(surface, [:], from: own)
        #expect(try told(surface) == size)
    }

    @Test func theLastClientDecides() async throws {
        let surface = pane()
        defer { surface.close() }
        let (first, second) = (try client(), try client())
        defer { second.terminate() }
        try request(surface, grid(24, 80), from: first.processIdentifier)
        try request(surface, grid(30, 100), from: second.processIdentifier)
        try request(surface, [:], from: first.processIdentifier)
        first.terminate()
        first.waitUntilExit()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(surface.cols == 100 && surface.rows == 30)

        try request(surface, grid(25, 90), from: second.processIdentifier)
        #expect(surface.cols == 90 && surface.rows == 25)
        second.terminate()
        await waitAsync { surface.fixedGrid == nil }
        #expect(surface.fixedGrid == nil && surface.gridKeeper == nil)
    }

    @Test func aClientThatIsGoneAlreadyKeepsNothing() async throws {
        let surface = pane()
        defer { surface.close() }
        let gone = try client()
        gone.terminate()
        gone.waitUntilExit()
        try request(surface, grid(24, 80), from: gone.processIdentifier)
        await waitAsync { surface.fixedGrid == nil }
        #expect(surface.fixedGrid == nil && surface.gridKeeper == nil)
    }

    @Test func theNextProcessOfThePaneHasItsOwnGrid() throws {
        let surface = pane()
        defer { surface.close() }
        let before = try told(surface)
        try request(surface, grid(24, 200), from: own)
        surface.pty?.terminate()
        surface.startProcess(workingDir: nil, program: ["/bin/sleep", "60"])
        #expect(surface.fixedGrid == nil && surface.gridKeeper == nil)
        #expect(try told(surface) == before)
    }

    @Test func aRequestThatMakesNoSenseChangesNothing() throws {
        let surface = pane()
        defer { surface.close() }
        let bad: [[String: JSON]] = [
            ["rows": .number(24)], ["cols": .number(80)], grid(0, 80), grid(24, -1), grid(24.5, 80), grid(24, 70_000),
            grid(65_535, 65_535), ["rows": .string("24"), "cols": .string("80")],
        ]
        for grid in bad {
            #expect(throws: ControlError.self, "\(grid)") { try request(surface, grid, from: own) }
        }
        #expect(throws: ControlError.self) { try request(surface, grid(24, 80), from: nil) }
        #expect(surface.fixedGrid == nil && surface.gridKeeper == nil)
    }

    /// Anything that runs in the pane could name another process.
    @Test func theServerKnowsWhoHasConnected() async throws {
        let path = try privateDir() + "/c.sock"
        let server = ControlServer(path: path) { request, reply in
            reply(.ok(["pid": .number(Double(request.clientPID ?? 0))]))
        }
        #expect(try server.start() == .listening)
        defer { server.stop() }
        let answer = try await ask(path, #"{"cmd":"x","args":{"clientPID":1}}"#)
        #expect((answer["result"] as? [String: Any])?["pid"] as? Double == Double(own))
    }
}
