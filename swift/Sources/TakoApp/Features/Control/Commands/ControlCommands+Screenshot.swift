/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Foundation
import AppKit
import TakoCoreUI

extension ControlCommands {
    /// `takoctl screenshot`: capture rendered terminal pane screenshot as PNG (D2).
    static func screenshotCommand(_ request: ControlRequest, all: [Pane]) throws -> [String: JSON] {
        let surface = try target(request, all)
        recordActivity(for: request, on: surface.id, action: "screenshot")
        guard !SecureInput.shared.isSecure(for: surface) && !surface.isSecureInput else {
            throw ControlError(.disabled, "secure-input panes cannot be read")
        }
        let (pngData, width, height) = try captureScreenshot(surface)
        let id = surface.id.uuidString.lowercased()
        return [
            "id": .string(id),
            "width": .number(Double(width)),
            "height": .number(Double(height)),
            "format": .string("png"),
            "data": .string(pngData.base64EncodedString()),
        ]
    }

    static func captureScreenshot(_ surface: Tako.SurfaceView) throws -> (data: Data, width: Int, height: Int) {
        // One frame, taken under the engine's lock the way the view draws it.
        // Rows read one call at a time let output that arrives in between
        // shift the history under the reader: a scrolled-back pane came out
        // with lines missing while a program kept printing.
        let frame = surface.core.renderFrame()
        let snapshot = frame.snapshot
        let cols = max(1, Int(snapshot.cols))
        let rows = max(1, Int(snapshot.rows))
        let cells = TerminalFrame(packed: frame.packedCells, cols: cols, rows: rows)
        let renderer = surface.renderer
        let size = renderer.pixelSize(cols: cols, rows: rows)
        let imgWidth = max(1, Int(size.width))
        let imgHeight = max(1, Int(size.height))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: imgWidth,
                  height: imgHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw ControlError(.internalError, "failed to create bitmap context for screenshot")
        }

        // Scrolled into the history, the cursor belongs to a screen that is
        // not shown, as the view itself draws it.
        let cursorVisible = snapshot.cursorVisible && snapshot.viewportOffset == 0

        renderer.draw(
            in: context,
            cols: cols,
            rows: rows,
            rowProvider: { row in
                guard row >= 0 && row < cells.completeRows else { return [] }
                return cells.row(row)
            },
            graphemes: frame.graphemes,
            cursorRow: Int(snapshot.cursorRow),
            cursorCol: Int(snapshot.cursorCol),
            cursorVisible: cursorVisible,
            cursorStyle: snapshot.cursorStyle,
            selection: nil,
            skipBackgrounds: false
        )
        renderer.drawImages(
            snapshot.graphicsPlacements,
            rows: rows,
            imageProvider: { surface.core.graphicsImage(imageId: $0) },
            pixelsPerUnit: surface.window?.backingScaleFactor ?? 1,
            in: context
        )

        guard let cgImage = context.makeImage() else {
            throw ControlError(.internalError, "failed to create cgImage from bitmap context")
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw ControlError(.internalError, "failed to encode screenshot as PNG")
        }
        return (pngData, imgWidth, imgHeight)
    }
}
