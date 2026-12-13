// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

struct PluginDock: View {
    let owner: Tako.SurfaceView
    @ObservedObject var engine: PanelPlugins
    let panels: [PanelPlugin]
    let manager: Bool
    let visible: Bool

    var body: some View {
        GeometryReader { geometry in
            let height = (geometry.size.height - CGFloat(max(0, panels.count - 1))) / CGFloat(max(1, panels.count))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(panels) { item in
                            PluginPanel(surface: owner, engine: engine, plugin: item,
                                        floating: false, windowVisible: visible && !manager)
                                .frame(height: max(240, height))
                                .id(item.id)
                            if item.id != panels.last?.id { Divider() }
                        }
                    }
                    .pluginScrollTrack()
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: panels.last?.id, initial: true) { _, id in
                    if let id { reader.scrollTo(id, anchor: .top) }
                }
            }
            .opacity(manager ? 0 : 1)
            .allowsHitTesting(!manager)
            .accessibilityHidden(manager)
            if manager {
                PluginPanel(surface: owner, engine: engine, plugin: nil,
                            floating: false, windowVisible: visible)
            }
        }
        .frame(width: 300)
        .overlay(alignment: .leading) { Divider() }
    }
}
