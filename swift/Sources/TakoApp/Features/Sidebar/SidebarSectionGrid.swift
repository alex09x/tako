// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import SwiftUI

/// Use the row's disclosure, ring and title columns for both kinds of header.
struct SidebarSectionGrid {
    let leading: CGFloat
    let trailing: CGFloat
    let gap: CGFloat
    let disclosure: CGFloat = 12
    let glyph: CGFloat = 14
    let height: CGFloat = 15

    init(_ style: SidebarStyle) {
        let row = SidebarRowMetrics.of(style)
        let chrome = SidebarChromeMetrics.of(style)
        leading = row.rowMarginHorizontal + chrome.rowLeading
        trailing = row.rowMarginHorizontal + chrome.rowTrailing
        gap = row.gap
    }
}

struct SidebarSectionChevron: View {
    let collapsed: Bool
    let grid: SidebarSectionGrid

    var body: some View {
        Text(collapsed ? "▸" : "▾")
            .font(Font(Tako.LivingTokens.monoFont(size: 9, weight: .regular)))
            .foregroundColor(Color(nsColor: Tako.LivingTokens.faint))
            .frame(width: grid.disclosure, height: grid.height)
            .contentShape(Rectangle())
    }
}

struct SidebarSectionCount: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(Font(Tako.LivingTokens.monoFont(size: 10.5, weight: .medium)))
            .foregroundColor(Color(nsColor: Tako.LivingTokens.dim))
            .lineLimit(1)
            .fixedSize()
    }
}

enum SidebarServerIcon: String, CaseIterable {
    case rack, terminal, cloud, globe, dot

    var symbol: String {
        switch self {
        case .rack: return "server.rack"
        case .terminal: return "terminal"
        case .cloud: return "cloud.fill"
        case .globe: return "globe"
        case .dot: return "circle.fill"
        }
    }
}

struct SidebarServerMark: View {
    enum State: String {
        case connected = "Connected"
        case offline = "Disconnected"
        case busy = "Connecting"
        case failed = "Connection failed"

        var slashed: Bool { self == .offline || self == .failed }

        var tint: Color {
            switch self {
            case .connected: return Color(nsColor: Tako.LivingTokens.claw)
            case .busy: return Color(nsColor: .systemGray)
            case .offline, .failed: return Color(nsColor: .systemRed)
            }
        }
    }

    let state: State
    var icon: SidebarServerIcon = .rack

    private var rack: some View {
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.color(state.tint)
            for y: CGFloat in [0.65, 7.0] {
                let tray = Path(roundedRect: CGRect(x: 0.75, y: y, width: 12.5, height: 4.35),
                                cornerRadius: 1.45)
                context.stroke(tray, with: ink, lineWidth: 1.25)
                context.fill(Path(ellipseIn: CGRect(x: 2.55, y: y + 1.35, width: 1.65, height: 1.65)), with: ink)
                context.fill(Path(roundedRect: CGRect(x: 8, y: y + 1.55, width: 3.35, height: 1.25),
                                  cornerRadius: 0.625), with: ink)
            }
        }
    }

    var body: some View {
        ZStack {
            if icon == .rack {
                rack
            } else {
                Image(systemName: icon.symbol)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: icon == .dot ? 7 : 12, weight: .medium))
                    .foregroundStyle(state.tint)
            }
            if state.slashed {
                let slash = Path { path in
                    path.move(to: CGPoint(x: 1, y: 0.5))
                    path.addLine(to: CGPoint(x: 13, y: 11.5))
                }
                slash.stroke(.black, style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
                    .blendMode(.destinationOut)
                slash.stroke(state.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        .frame(width: 14, height: 12)
        .compositingGroup()
        .accessibilityHidden(true)
    }
}
