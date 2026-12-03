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
import Foundation
import TakoCoreUI
import Testing
@testable import Tako

@MainActor
struct VisualReadBackTests {
    private let pngHeader: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    @Test func textStyledIncludesAnsiSgrCodes() {
        let core = TakoCore(cols: 40, rows: 6)
        // Feed colored and styled text
        core.feed(bytes: Data("\u{1b}[31mRedText\u{1b}[0m \u{1b}[1;32mBoldGreen\u{1b}[0m\r\n".utf8))

        // Unstyled read does not contain escape codes
        let plain = ControlInput.read(core, lines: 3, styled: false)
        guard case .string(let plainText)? = plain["text"] else {
            Issue.record("missing plain text")
            return
        }
        #expect(!plainText.contains("\u{1b}["))
        #expect(plainText.contains("RedText BoldGreen"))

        // Styled read contains ANSI SGR escape codes
        let styled = ControlInput.read(core, lines: 3, styled: true)
        guard case .string(let styledText)? = styled["text"] else {
            Issue.record("missing styled text")
            return
        }
        #expect(styledText.contains("\u{1b}["))
        #expect(styledText.contains("38;2;")) // 24-bit RGB foreground
        #expect(styledText.contains("RedText"))
        #expect(styledText.contains("BoldGreen"))
    }

    @Test func screenshotReturnsValidPngImage() throws {
        let oldMode = ControlCommands.mode
        ControlCommands.mode = .on
        defer { ControlCommands.mode = oldMode }

        let oldGlobal = SecureInput.shared.global
        SecureInput.shared.global = false
        defer { SecureInput.shared.global = oldGlobal }

        let app = Tako.App()
        let surface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        surface.currentProcess = nil
        let controller = TerminalController(app)
        let pane = ControlCommands.Pane(surface: surface, windowID: "w1", tabID: "t1", controller: controller)

        surface.core.feed(bytes: Data("\u{1b}[34mBlue terminal text\u{1b}[0m\r\n".utf8))

        // Direct capture
        let (pngData, width, height) = try ControlCommands.captureScreenshot(surface)
        #expect(width > 0)
        #expect(height > 0)
        #expect(pngData.count > pngHeader.count)
        #expect(Array(pngData.prefix(pngHeader.count)) == pngHeader)

        // Control command execution
        let req = ControlRequest(cmd: "screenshot", args: [:], from: nil)
        let res = ControlCommands.handle(req, all: [pane])
        guard case .ok(let dict) = res else {
            Issue.record("screenshot command failed: \(res)")
            return
        }
        #expect(dict["format"]?.string == "png")
        guard let b64 = dict["data"]?.string else {
            Issue.record("missing base64 data")
            return
        }
        guard let data = Data(base64Encoded: b64) else {
            Issue.record("invalid base64 encoding")
            return
        }
        #expect(Array(data.prefix(pngHeader.count)) == pngHeader)
    }

    @Test func aScrolledBackScreenshotShowsHistoryWithoutTheLiveCursor() throws {
        let app = Tako.App()
        let surface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        surface.currentProcess = nil
        surface.core.resize(cols: 20, rows: 5)
        for i in 1...30 { surface.core.feed(bytes: Data("line \(i)\r\n".utf8)) }
        let cursor = surface.core.snapshot()
        let (live, width, height) = try ControlCommands.captureScreenshot(surface)
        let x = Int((Double(cursor.cursorCol) + 0.5) * Double(width) / 20)
        let y = Int((Double(cursor.cursorRow) + 0.5) * Double(height) / 5)
        let liveCell = try #require(NSBitmapImageRep(data: live)?.colorAt(x: x, y: y))

        surface.core.scrollViewportUp(lines: 3)
        let (scrolled, _, _) = try ControlCommands.captureScreenshot(surface)
        let scrolledCell = try #require(NSBitmapImageRep(data: scrolled)?.colorAt(x: x, y: y))
        // The live cursor sits on that cell; scrolled back, the cell shows a
        // history line, and the cursor of a screen not shown is not drawn.
        let distance = abs(liveCell.redComponent - scrolledCell.redComponent)
            + abs(liveCell.greenComponent - scrolledCell.greenComponent)
            + abs(liveCell.blueComponent - scrolledCell.blueComponent)
        #expect(distance > 0.1, "cursor still drawn at \(x),\(y): \(liveCell) vs \(scrolledCell)")
    }

    @Test func screenshotIncludesKittyImages() throws {
        let app = Tako.App()
        let surface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        surface.currentProcess = nil
        surface.core.resize(cols: 20, rows: 5)
        let pixels = Data(Array(repeating: [UInt8](arrayLiteral: 255, 0, 255, 255), count: 16 * 16).flatMap { $0 })
        let command = "\u{1b}[H\u{1b}_Ga=T,q=2,f=32,s=16,v=16,C=1;\(pixels.base64EncodedString())\u{1b}\\"
        surface.core.feed(bytes: Data(command.utf8))
        let placement = try #require(surface.core.snapshot().graphicsPlacements.first)
        let image = try #require(surface.core.graphicsImage(imageId: placement.imageId))
        #expect(image.pixels == pixels)
        let (png, width, height) = try ControlCommands.captureScreenshot(surface)
        let bitmap = try #require(NSBitmapImageRep(data: png))
        var magenta = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                if color.redComponent > 0.9 && color.greenComponent < 0.1 && color.blueComponent > 0.9 { magenta += 1 }
            }
        }
        #expect(magenta >= 200, "the \(width)×\(height) screenshot omitted the 16×16 image (\(magenta) pixels, placement \(placement), top \(String(describing: bitmap.colorAt(x: 4, y: 4))), bottom \(String(describing: bitmap.colorAt(x: 4, y: height - 4))))")
    }

    @Test func secureInputRefusesTextAndScreenshot() async {
        let oldMode = ControlCommands.mode
        ControlCommands.mode = .on
        defer { ControlCommands.mode = oldMode }

        let app = Tako.App()
        let surface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        let controller = TerminalController(app)
        let pane = ControlCommands.Pane(surface: surface, windowID: "w1", tabID: "t1", controller: controller)

        surface.isSecureInputMode = true
        defer { surface.isSecureInputMode = false }
        #expect(surface.isSecureInput)

        // 1. Screenshot refusal
        let reqScreenshot = ControlRequest(cmd: "screenshot", args: [:], from: nil)
        let resScreenshot = ControlCommands.handle(reqScreenshot, all: [pane])
        guard case .failure(let errScreenshot) = resScreenshot else {
            Issue.record("screenshot should be refused for secure-input pane")
            return
        }
        #expect(errScreenshot.code == .disabled)
        #expect(errScreenshot.message.contains("secure-input panes cannot be read"))

        // 2. Text read refusal
        let reqText = ControlRequest(cmd: "text", args: ["styled": .bool(true)], from: nil)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ControlCommands.handle(reqText, all: [pane]) { resText in
                guard case .failure(let errText) = resText else {
                    Issue.record("text read should be refused for secure-input pane")
                    continuation.resume()
                    return
                }
                #expect(errText.code == .disabled)
                #expect(errText.message.contains("secure-input panes cannot be read"))
                continuation.resume()
            }
        }
    }

    @Test func tuiRenderedLookAssertion() throws {
        let app = Tako.App()
        let surface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        // A screenshot of the TUI must not depend on the startup banner's cursor.
        let blankOrigin = "\u{1b}[0m\u{1b}[2J\u{1b}[H\u{1b}[?25l"
        surface.core.feed(bytes: Data(blankOrigin.utf8))

        // Simulated TUI header and status bar
        surface.core.feed(bytes: Data("\u{1b}[7m [TUI Header: Main Menu] \u{1b}[0m\r\n\u{1b}[32mStatus: Running\u{1b}[0m\r\n".utf8))

        // Assert on the rendered look of a TUI through styled text
        let readResult = ControlInput.read(surface.core, lines: 4, styled: true)
        guard case .string(let text)? = readResult["text"] else {
            Issue.record("missing text")
            return
        }
        #expect(text.contains("[TUI Header: Main Menu]"))
        #expect(text.contains("Status: Running"))
        // Reverse attribute in header
        #expect(text.contains(";7;"))
        // Green color in status
        #expect(text.contains("38;2;"))

        // Assert on screenshot output
        let (png, w, h) = try ControlCommands.captureScreenshot(surface)
        #expect(w > 0 && h > 0)
        #expect(Array(png.prefix(pngHeader.count)) == pngHeader)

        // Decode returned PNG and assert non-blank rendered pixels
        guard let rep = NSBitmapImageRep(data: png) else {
            Issue.record("Failed to decode PNG image data")
            return
        }
        #expect(rep.pixelsWide == w)
        #expect(rep.pixelsHigh == h)

        // 1. Positive assertion: verify stable expected pixel regions in the returned capture.
        // Row 0 contains the reverse video TUI header after the explicit home,
        // which renders foreground text color as background across the cell width.
        let rows = max(1, Int(surface.core.rows()))
        let cellHeight = max(1, h / rows)
        let highlightThreshold: CGFloat = 0.35
        let headerRowY = cellHeight / 2

        var headerHighlightCount = 0
        for x in stride(from: 10, to: min(w - 10, 150), by: 5) {
            if let color = rep.colorAt(x: x, y: headerRowY) {
                let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3.0
                if brightness > highlightThreshold {
                    headerHighlightCount += 1
                }
            }
        }
        #expect(headerHighlightCount >= 15, "Expected bright highlighted reverse-video header pixels in row 0 (got \(headerHighlightCount))")

        // Non-header row 15 must remain dark under the same threshold.
        let nonHeaderY = cellHeight * 15 + cellHeight / 2
        var nonHeaderHighlightCount = 0
        for x in stride(from: 10, to: min(w - 10, 150), by: 5) {
            if let color = rep.colorAt(x: x, y: nonHeaderY) {
                let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3.0
                if brightness > highlightThreshold {
                    nonHeaderHighlightCount += 1
                }
            }
        }
        #expect(nonHeaderHighlightCount == 0, "Non-header rows must remain dark background")

        // 2. Negative control: an empty surface without reverse header must NOT contain bright highlight
        // under the exact same coordinate window (row 0) and threshold (0.35).
        let emptySurface = Tako.SurfaceView(app, baseConfig: .init(), uuid: UUID())
        emptySurface.core.feed(bytes: Data(blankOrigin.utf8))
        let (emptyPng, ew, eh) = try ControlCommands.captureScreenshot(emptySurface)
        guard let emptyRep = NSBitmapImageRep(data: emptyPng) else {
            Issue.record("Failed to decode empty PNG image data")
            return
        }
        let emptyRows = max(1, Int(emptySurface.core.rows()))
        let emptyCellHeight = max(1, eh / emptyRows)
        let emptyHeaderRowY = emptyCellHeight / 2
        var emptyHeaderHighlightCount = 0
        for x in stride(from: 10, to: min(ew - 10, 150), by: 5) {
            if let color = emptyRep.colorAt(x: x, y: emptyHeaderRowY) {
                let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3.0
                if brightness > highlightThreshold {
                    emptyHeaderHighlightCount += 1
                }
            }
        }
        #expect(emptyHeaderHighlightCount == 0, "Negative control failed: unstyled surface unexpectedly contained highlight pixels in row 3")
    }
}

