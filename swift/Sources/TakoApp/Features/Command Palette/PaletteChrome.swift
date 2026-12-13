// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

struct PaletteKeycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6).frame(minWidth: 21, minHeight: 20)
            .background(Color(nsColor: Tako.LivingTokens.surfaceActive), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: Tako.LivingTokens.ghostBorder).opacity(0.6)))
    }
}

struct PaletteChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color(nsColor: Tako.LivingTokens.text))
            .background(Color(nsColor: Tako.LivingTokens.chrome))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color(nsColor: Tako.LivingTokens.ghostBorder).opacity(0.85)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.36), radius: 24, y: 12)
            .tint(Color(nsColor: Tako.LivingTokens.ember))
            .shellScheme()
    }
}

struct LeaderHints: View {
    let surface: Tako.SurfaceView
    @ObservedObject private var leader = TerminalLeader.shared
    @Environment(\.accessibilityReduceTransparency) private var solid
    private typealias T = Tako.LivingTokens
    var body: some View {
        if let path = leader.prefix, leader.showHints, leader.surface === surface {
            let hints = leader.hints
            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 9) {
                    Image(systemName: "command").foregroundStyle(Color(nsColor: T.ember))
                    Text("Leader").font(.system(size: 14, weight: .semibold))
                    Text(leader.legend).font(.caption).foregroundStyle(.secondary)
                    if !path.isEmpty {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        Text(path == "g" ? "Git" : path.uppercased()).font(.callout.bold())
                    }
                    Spacer(minLength: 4)
                    Text("esc").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), alignment: .leading)], spacing: 12) {
                    ForEach(hints, id: \.0) { key, title in
                        let active = leader.active(key)
                        HStack(spacing: 9) {
                            Text(key.uppercased())
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5).frame(minWidth: 26, minHeight: 26)
                                .foregroundStyle(active ? Color.white : Color(nsColor: T.text))
                                .background(active ? Color(nsColor: T.ember) : Color.primary.opacity(0.09),
                                            in: RoundedRectangle(cornerRadius: 7))
                            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            if active {
                                Circle().fill(Color(nsColor: T.ember)).frame(width: 5, height: 5)
                                    .accessibilityLabel("Open")
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: hints.count <= 2 ? 356 : 544)
            .foregroundStyle(Color(nsColor: T.text))
            .background(Color(nsColor: T.chrome).opacity(solid ? 1 : 0.57))
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 25, y: 10)
            .shellScheme()
            .padding(.horizontal)
        }
    }
}
