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
import TakoCoreUI

extension ControlCommands {
    /// `pane grid`: what the client of a session asks of the pane it runs in,
    /// while it only watches. Nobody types it. With `rows` and `cols` the pane
    /// keeps that grid. Without them, or once the client is gone, it has the
    /// grid that fits it again.
    static func paneGrid(_ surface: Tako.SurfaceView, _ request: ControlRequest) throws -> [String: JSON] {
        guard let process = request.clientPID else {
            throw ControlError(.invalid, "pane grid is for a process that runs in the pane")
        }
        switch (request.args["rows"], request.args["cols"]) {
        case (nil, nil):
            surface.releaseGrid(from: process)
        case let (rows?, cols?):
            guard let rows = rows.number.flatMap(Int.init(exactly:)), let cols = cols.number.flatMap(Int.init(exactly:)),
                  let grid = TerminalGridSize(cols: cols, rows: rows) else {
                throw ControlError(.invalid, "pane grid needs rows and cols that a terminal can have")
            }
            surface.keepGrid(grid, for: process)
        default:
            throw ControlError(.invalid, "pane grid needs both rows and cols, or neither")
        }
        return [
            "id": .string(surface.id.uuidString.lowercased()),
            "rows": .number(Double(surface.rows)),
            "cols": .number(Double(surface.cols)),
        ]
    }
}
