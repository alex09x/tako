/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import SwiftUI

/// Above a pane that shows a session and does not type into it. It has a line
/// of its own, as the session's first line would be hidden under it.
struct SessionWatchBar: View {
    let surfaceView: Tako.SurfaceView

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text("Watching")
                    .font(.system(size: 11, weight: .medium))
            } icon: {
                Image(systemName: "eye")
                    .font(.system(size: 10))
            }
            .foregroundColor(.secondary)

            Spacer()

            Button(SessionJoin.takeOver.title) {
                SessionJoin.takeOver(surfaceView)
                ControlLayout.focus(surfaceView)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .tint(Color(nsColor: Tako.Brand.ember))
            .help("Type in this session. Another client that has it is disconnected.")
            .accessibilityIdentifier("SessionWatchTakeOver")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}
