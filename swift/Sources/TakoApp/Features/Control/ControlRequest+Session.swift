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

extension ControlRequest {
    /// The same request from the pane that shows the client's session now. A
    /// session outlives the pane it was made for, and its programs keep the id
    /// of that pane.
    @MainActor func fromShownPane(_ all: [ControlCommands.Pane]) -> ControlRequest {
        guard let from, !all.contains(where: { $0.surface.id == from }) else { return self }
        let sessions = [LocalPaneLaunch.session(of: from), LocalPaneLaunch.task(of: from)]
        guard let pane = all.first(where: { $0.surface.localSessionName.map(sessions.contains) == true })
        else { return self }
        var args = args
        if let target = args["target"]?.string.flatMap(UUID.init), target == from {
            args["target"] = .string(pane.surface.id.uuidString)
        }
        var request = ControlRequest(cmd: cmd, args: args, from: pane.surface.id, client: client)
        request.clientPID = clientPID
        request.clientGone = clientGone
        request.clientFD = clientFD
        request.onStreamClose = onStreamClose
        return request
    }
}
