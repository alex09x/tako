// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

enum PluginPlacement: String, Codable, CaseIterable, Sendable {
    case automatic, overlay, floating, left, right, top, bottom

    var isOverlay: Bool { self == .overlay || self == .floating }
    var direction: SplitTree<Tako.SurfaceView>.NewDirection {
        switch self {
        case .left: .left
        case .top: .up
        case .bottom: .down
        default: .right
        }
    }
    var title: String {
        switch self {
        case .automatic: "Auto · stack right"
        case .overlay: "Overlay · full canvas"
        case .floating: "Floating window"
        default: rawValue.capitalized
        }
    }
}

extension PanelPlugin {
    var placementKey: String { "plugin.opening." + id }
    var opening: PluginPlacement {
        UserDefaults.tako.string(forKey: placementKey).flatMap(PluginPlacement.init(rawValue:))
            ?? presentation ?? .automatic
    }
}

struct PluginPlacementPicker: View {
    let item: PanelPlugin
    @AppStorage private var choice: String

    init(item: PanelPlugin) {
        self.item = item
        _choice = AppStorage(wrappedValue: "", item.placementKey, store: UserDefaults.tako)
    }

    var body: some View {
        Picker("Open in", selection: $choice) {
            Text("Default · " + (item.presentation ?? .automatic).title).tag("")
            ForEach(PluginPlacement.allCases, id: \.rawValue) { mode in
                Text(mode.title).tag(mode.rawValue)
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .accessibilityLabel("Open " + item.name + " in")
        .help("Applies the next time you open this plugin")
    }
}
