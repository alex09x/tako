// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import Combine

/// The journal restores only identity, never executable code or a trust decision.
struct PluginCard: Codable, Equatable {
    let key: String
    let owner: UUID
    var pinned = false
    var placement: PluginPlacement?
    var revision = UUID()
    static let manager = ":manager"
}

extension Tako.SurfaceView {
    func preparePluginCard(_ card: PluginCard, directory: String?) {
        pluginCard = card
        pwd = directory
        title = card.key == PluginCard.manager ? "Plugins" :
            PanelPlugins.shared.catalog.first(where: { $0.id == card.key })?.name ?? card.key
        titleText = title
    }
}

extension PanelPlugins {
    func cardController(_ surface: Tako.SurfaceView) -> BaseTerminalController? {
        guard let controller = surface.window?.windowController as? BaseTerminalController,
              controller.usesFloatingCanvas else { return nil }
        return controller
    }

    func cards(in controller: BaseTerminalController) -> [Tako.SurfaceView] {
        controller.surfaceTree.filter { $0.pluginCard != nil }
    }

    func showCard(_ key: String, in surface: Tako.SurfaceView, toggle: Bool) {
        guard let controller = cardController(surface) else { return }
        if let existing = cards(in: controller).first(where: { $0.pluginCard?.key == key }) {
            if toggle && !controller.isMinimizedInFloatingCanvas(existing.id) {
                controller.closeFloatingPane(existing)
            } else { controller.activateFloatingPane(existing) }
            return
        }
        let owner = surface.pluginCard?.owner ?? surface.id
        var config = Tako.SurfaceConfiguration(workingDirectory: surface.pwd)
        let placement = catalog.first(where: { $0.id == key })?.opening ?? .automatic
        config.pluginCard = PluginCard(key: key, owner: owner, placement: placement)
        let anchor = cards(in: controller).last(where: {
            controller.floatingCanvas.isTiled($0.id) && !controller.isMinimizedInFloatingCanvas($0.id)
        })
        let terminal = controller.surfaceTree.first { $0.id == owner && $0.pluginCard == nil } ?? surface
        let target = placement == .automatic ? (anchor ?? terminal) : terminal
        let direction = placement == .automatic && anchor != nil ? .down : placement.direction
        _ = controller.newSplit(at: target, direction: direction, baseConfig: config, focus: placement.isOverlay)
    }

    func hideCards(_ controller: BaseTerminalController) {
        for card in cards(in: controller) { controller.closeFloatingPane(card) }
    }
}

struct PluginDirectoryFollower: View {
    let card: Tako.SurfaceView
    let source: Tako.SurfaceView
    var body: some View {
        Color.clear.allowsHitTesting(false)
            .onReceive(source.$pwd.removeDuplicates()) { path in
                guard let path, path.hasPrefix("/"), card.pwd != path,
                      card.pluginCard?.pinned == false else { return }
                card.pwd = path
            }
    }
}

struct PluginCardBody: View {
    @ObservedObject var surface: Tako.SurfaceView
    let card: PluginCard
    @ObservedObject private var engine = PanelPlugins.shared
    @StateObject private var presentation = TerminalWindowPresentation()

    var body: some View {
        Group {
            if card.key == PluginCard.manager {
                PluginPanel(surface: surface, engine: engine, plugin: nil, floating: false,
                            windowVisible: presentation.isVisible, embedded: true)
            } else if let plugin = engine.catalog.first(where: { $0.id == card.key && $0.source != .terminal }),
                      engine.settings(card.owner).allows(plugin) {
                PluginPanel(surface: surface, engine: engine, plugin: plugin, floating: false,
                            windowVisible: presentation.isVisible, embedded: true)
                    .id(card.revision.uuidString + plugin.fingerprint)
                    .onChange(of: plugin.name, initial: true) { _, name in
                        if surface.title != name { surface.title = name; surface.titleText = name }
                    }
            } else {
                VStack(spacing: 10) {
                    Text(engine.catalog.contains { $0.id == card.key }
                         ? "Plugin changed or disabled. Enable it in Plugins: Manage."
                         : "Plugin not installed. Waiting for its files…")
                    Button("Manage Plugins") {
                        engine.showCard(PluginCard.manager, in: surface, toggle: false)
                    }
                }.padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { DispatchQueue.main.async { presentation.bind(to: surface.window) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            presentation.bind(to: surface.window)
        }
    }
}

extension Tako.SurfaceView {
    func pluginMenuItems() -> [NSMenuItem] {
        guard let card = pluginCard else { return [] }
        var items: [NSMenuItem] = []
        if card.key != PluginCard.manager {
            items.append(SidebarMenuAction(card.pinned ? "Unpin Directory" : "Pin Directory", binding: "") { [weak self] in
                self?.pluginCard?.pinned.toggle()
            })
        }
        items.append(SidebarMenuAction("Reload Plugins", binding: "") { [weak self] in
            PanelPlugins.shared.refreshCatalog()
            self?.pluginCard?.revision = UUID()
        })
        return items + [.separator()]
    }
}
