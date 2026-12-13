// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import CryptoKit

struct PanelPlugin: Decodable, Identifiable, Sendable {
    enum Source: String, Decodable, Sendable { case files, changes, worktrees, system, native, web, terminal }
    let id: String
    let name: String
    let apiVersion: Int
    let source: Source
    var script = ""
    let module: String?
    let presentation: PluginPlacement?
    let palette: [PluginPaletteAction]?
    struct Permissions: Decodable, Sendable {
        let exec: [String: String]?
        let workspaces: Bool?
        let openDirectory: Bool?
        let sessions: Bool?
        let focus: Bool?
        let terminal: [String: String]?
        let indicators: [String]?
    }
    let permissions: Permissions?
    var local = false
    let programs: [String: [String]]?
    let leader: String?
    var fingerprint = ""
    var approvalKey: String { local && apiVersion == 2 ? id + ":" + fingerprint : id }
    var summary: String {
        if source == .system { return "CPU · Memory · Network" }
        if source == .terminal { return "Launch in a new terminal split" }
        return source == .web ? "Web panel" : "Native panel"
    }
    enum CodingKeys: CodingKey { case id, name, apiVersion, source, programs, leader, permissions, module, presentation, palette }
    var icon: String {
        switch source {
        case .files: "folder"
        case .changes: "plus.forwardslash.minus"
        case .worktrees: "arrow.triangle.branch"
        case .system: "waveform.path.ecg"
        case .native: "rectangle.grid.1x2"
        case .web: "globe"
        case .terminal: "terminal"
        }
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tako/plugins")
    static func discover() -> [Self] {
        var found = [Self]()
        for (base, local) in [(Bundle.main.resourceURL?.appendingPathComponent("PanelPlugins"), false), (home, true)] {
            guard let base, let folders = try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            for folder in folders.sorted(by: { $0.path < $1.path }) {
                guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                      var plugin = try? JSONDecoder().decode(Self.self, from: data),
                      plugin.apiVersion == ([Source.native, .web, .terminal].contains(plugin.source) ? 2 : 1),
                      plugin.id == folder.lastPathComponent, !plugin.name.isEmpty,
                      plugin.id.range(of: "^[a-zA-Z0-9_.-]{1,64}$", options: .regularExpression) != nil,
                      !found.contains(where: { $0.id == plugin.id })
                else { continue }
                if plugin.source == .terminal {
                    guard let program = plugin.programs?["start"]?.first, program.hasPrefix("/") else { continue }
                } else {
                    let file = folder.appendingPathComponent(plugin.source == .web ? "index.html" : "main.js")
                    guard let code = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    plugin.script = code
                    if let module = plugin.module {
                        guard plugin.source == .web, module == "main.js",
                              let source = try? String(contentsOf: folder.appendingPathComponent(module), encoding: .utf8)
                        else { continue }
                        plugin.script = "<script>\n" + source + "\n</script>\n" + code
                    }
                }
                let signed = data + Data([0]) + Data(plugin.script.utf8)
                plugin.fingerprint = Data(SHA256.hash(data: signed)).base64EncodedString()
                plugin.local = local
                found.append(plugin)
            }
        }
        return found
    }
}

@MainActor
final class PanelPlugins: ObservableObject {
    static let shared = PanelPlugins()
    struct Placement: Codable {
        var floating = false
        var opacity = 0.94
        var offset = CGSize.zero
    }
    struct Settings: Codable {
        var selected: String?
        var opened: [String]?
        var order: [String] { opened ?? selected.map { [$0] } ?? [] }
        mutating func remove(_ key: String) {
            opened = order.filter { $0 != key }
            selected = opened?.last
        }
        var enabled = [String: Bool]()
        var layout = [String: Placement]()
        func allows(_ plugin: PanelPlugin) -> Bool { enabled[plugin.approvalKey] ?? !plugin.local }
    }
    @Published private(set) var catalog = PanelPlugin.discover()
    private var watcher: PluginCatalogWatch?

    init() {
        watcher = PluginCatalogWatch { [weak self] next in
            guard let self, !self.catalog.elementsEqual(next, by: {
                $0.local == $1.local && $0.fingerprint == $1.fingerprint
            }) else { return }
            self.catalog = next
        }
    }

    func refreshCatalog() { watcher?.refresh() }
    @Published private var cache = [UUID: Settings]()
    @Published var managers = Set<UUID>()
    @Published var pinned = Set<UUID>()

    func settings(_ id: UUID) -> Settings {
        if let saved = cache[id] { return saved }
        guard let data = UserDefaults.tako.data(forKey: "plugins." + id.uuidString),
              let saved = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return saved
    }

    func edit(_ id: UUID, _ change: (inout Settings) -> Void) {
        var value = settings(id)
        change(&value)
        cache[id] = value
        UserDefaults.tako.set(try? JSONEncoder().encode(value), forKey: "plugins." + id.uuidString)
    }

    func panels(_ id: UUID, floating: Bool? = nil) -> [PanelPlugin] {
        let prefs = settings(id)
        return prefs.order.compactMap { key in
            if let floating, (prefs.layout[key]?.floating ?? false) != floating { return nil }
            return catalog.first { $0.id == key && $0.source != .terminal && prefs.allows($0) }
        }
    }

    func visibleOwner(for surface: Tako.SurfaceView) -> UUID {
        let controller = surface.window?.windowController as? BaseTerminalController
        return controller?.surfaceTree.first(where: { pinned.contains($0.id) })?.id ?? surface.id
    }

    func isShowing(_ plugin: PanelPlugin, in surface: Tako.SurfaceView) -> Bool {
        if let controller = cardController(surface) {
            return cards(in: controller).contains { $0.pluginCard?.key == plugin.id && !controller.isMinimizedInFloatingCanvas($0.id) }
        }
        let id = visibleOwner(for: surface)
        guard !managers.contains(id) || settings(id).layout[plugin.id]?.floating == true else { return false }
        return panels(id).contains { $0.id == plugin.id }
    }

    func toggle(_ plugin: PanelPlugin, in surface: Tako.SurfaceView) {
        if plugin.source != .terminal, cardController(surface) != nil {
            showCard(plugin.id, in: surface, toggle: true)
            return
        }
        if isShowing(plugin, in: surface) {
            close(visibleOwner(for: surface), plugin: plugin.id)
        } else {
            open(plugin, in: surface)
        }
    }

    func open(_ plugin: PanelPlugin, in surface: Tako.SurfaceView) {
        guard catalog.contains(where: { $0.id == plugin.id && $0.fingerprint == plugin.fingerprint }),
              settings(surface.pluginCard?.owner ?? surface.id).allows(plugin) else { return }
        if plugin.source != .terminal, cardController(surface) != nil {
            showCard(plugin.id, in: surface, toggle: false)
            return
        }
        clearPin(surface)
        managers.remove(surface.id)
        if plugin.source == .terminal, let argv = plugin.programs?["start"], let path = argv.first {
            guard FileManager.default.isExecutableFile(atPath: path) else {
                PanelLaunch.notice("Executable not found: " + path, surface: surface)
                return
            }
            var args: [String: JSON] = ["argv": .array(argv.map(JSON.string)), "direction": .string("right")]
            if let pwd = surface.pwd, pwd.hasPrefix("/") { args["cwd"] = .string(pwd) }
            do { _ = try ControlLayout.split(surface, args: args) }
            catch { PanelLaunch.notice(error.localizedDescription, surface: surface) }
            return
        }
        edit(surface.id) {
            $0.remove(plugin.id)
            $0.opened?.append(plugin.id)
            $0.selected = plugin.id
        }
    }

    func clearPin(_ surface: Tako.SurfaceView) {
        if let controller = surface.window?.windowController as? BaseTerminalController {
            pinned.subtract(controller.surfaceTree.map { $0.id })
        }
    }

    func close(_ id: UUID, plugin key: String? = nil) {
        if let key { edit(id) { $0.remove(key) } }
        else { managers.remove(id) }
        if panels(id).isEmpty { pinned.remove(id) }
    }

    func hideAll(_ owner: UUID) {
        edit(owner) { $0.opened = []; $0.selected = nil }
        pinned.remove(owner)
        managers.remove(owner)
    }

    func manage(_ surface: Tako.SurfaceView) {
        if cardController(surface) != nil {
            refreshCatalog()
            showCard(PluginCard.manager, in: surface, toggle: true)
            return
        }
        if managers.contains(surface.id) { close(surface.id); return }
        refreshCatalog()
        clearPin(surface)
        managers.insert(surface.id)
    }

    func commands(for surface: Tako.SurfaceView) -> [CommandOption] {
        let id = surface.pluginCard?.owner ?? surface.id
        let prefs = settings(id)
        var result = catalog.filter { prefs.allows($0) }.map { plugin in
            CommandOption(title: plugin.name, subtitle: isShowing(plugin, in: surface) ? "Close panel" : plugin.summary,
                          leadingIcon: plugin.icon, badge: "Plugin") {
                self.toggle(plugin, in: surface)
            }
        }
        for plugin in catalog where prefs.allows(plugin) && plugin.palette != nil {
            result += paletteOptions(plugin, surface: surface)
        }
        result += SidebarPlugins.shared.commands
        result.append(CommandOption(title: "Plugins: Manage", subtitle: "Enable, disable or reload panels",
                                    leadingIcon: "puzzlepiece.extension") {
            self.manage(surface)
        })
        if let controller = cardController(surface) {
            if let card = cards(in: controller).first(where: { $0 === surface }) ?? cards(in: controller).last {
                let tiled = controller.floatingCanvas.isTiled(card.id)
                result.append(CommandOption(title: tiled ? "Panel: Float" : "Panel: Return to Grid") {
                    controller.togglePaneFloating(card)
                })
                result.append(CommandOption(title: "Panel: Hide", subtitle: card.titleText) { controller.closeFloatingPane(card) })
                result.append(CommandOption(title: "Panel: Hide All") { self.hideCards(controller) })
            }
            return result
        }
        let controller = surface.window?.windowController as? BaseTerminalController
        let owner = controller?.surfaceTree.first(where: { pinned.contains($0.id) })?.id ?? id
        if let plugin = panels(owner).last, !managers.contains(owner) {
            for floating in [false, true] {
                result.append(CommandOption(title: floating ? "Panel: Float" : "Panel: Dock Right") {
                    self.edit(owner) { $0.layout[plugin.id, default: Placement()].floating = floating }
                })
            }
            result.append(CommandOption(title: "Panel: Hide", subtitle: plugin.name) { self.close(owner, plugin: plugin.id) })
            result.append(CommandOption(title: "Panel: Hide All") {
                self.hideAll(owner)
            })
        }
        return result
    }
}
