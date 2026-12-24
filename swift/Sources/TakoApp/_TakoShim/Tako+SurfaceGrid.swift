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

/// The process that a pane keeps a grid for, and its end.
final class PaneGridKeeper {
    let process: pid_t
    private let end: DispatchSourceProcess

    /// `onEnd` is called on the main queue, also when the process is gone
    /// already.
    init(process: pid_t, onEnd: @escaping () -> Void) {
        self.process = process
        end = DispatchSource.makeProcessSource(identifier: process, eventMask: .exit, queue: .main)
        end.setEventHandler(handler: onEnd)
        end.resume()
    }

    deinit { end.cancel() }
}

/// A client that only watches a session has no say in its size. Output wraps
/// and scrolls where the session's screen ends, so the pane has to have the
/// same grid. The text gets as small as it has to be for that.
extension Tako.SurfaceView {
    /// The last process that asks decides.
    func keepGrid(_ grid: TerminalGridSize, for process: pid_t) {
        if gridKeeper?.process != process {
            gridKeeper = PaneGridKeeper(process: process) { [weak self] in self?.releaseGrid(from: process) }
        }
        fixedGrid = grid
    }

    /// Only the process that the pane keeps its grid for gives it back.
    func releaseGrid(from process: pid_t) {
        if gridKeeper?.process == process { releaseGrid() }
    }

    func releaseGrid() {
        guard gridKeeper != nil || fixedGrid != nil else { return }
        gridKeeper = nil
        fixedGrid = nil
        // The size in pixels was not told in the meantime.
        updatePtyPixelSize(cols: cols, rows: rows)
    }
}
