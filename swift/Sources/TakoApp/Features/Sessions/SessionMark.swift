/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import TakoRemote

/// What tells a session from a later one that has got its name.
struct SessionMark: Equatable {
    let pid: Int
    let created: UInt64

    init?(pid: Int, created: UInt64?) {
        guard let created, pid > 0 else { return nil }
        self.pid = pid
        self.created = created
    }

    init?(_ row: RemoteSession) { self.init(pid: row.pid, created: row.created) }

    /// Lets a client join this session and refuse any other.
    var flags: [String] { ["--only", "\(pid)@\(created)"] }
}
