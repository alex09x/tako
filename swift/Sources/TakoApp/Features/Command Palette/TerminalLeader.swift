// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import TakoKit

@MainActor
final class TerminalLeader: ObservableObject {
    static let shared = TerminalLeader()
    private typealias Key = Tako.MenuShortcutManager.MenuShortcutKey
    weak var surface: Tako.SurfaceView?
    @Published private(set) var prefix: String?
    @Published private(set) var showHints = false
    private(set) var awaitingSpace = false
    private var taps = LeaderTaps()
    private var reveal: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var closing: NSObjectProtocol?
    private var bindings = [String: String]()
    private var plugins = [String: PanelPlugin]()
    private(set) var legend = ""
    private static let defaults = [
        "p": "toggle_command_palette", "e": "plugin:files", "f": "plugin:files", "m": "plugin:monitor",
        "a": "manage", "s": "new_split:right", "d": "new_split:down",
        "v": "new_split:right", "h": "new_split:down",
        "z": "toggle_split_zoom", "x": "hide", "t": "new_tab"
    ]

    func cancel() {
        taps = LeaderTaps()
        guard prefix != nil else { return }
        reveal?.cancel()
        showHints = false
        awaitingSpace = false
        timeout?.cancel()
        timeout = nil
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        surface = nil
        prefix = nil
    }

    private func arm(_ path: String) {
        timeout?.cancel()
        prefix = path
        let defaults = UserDefaults.tako
        let duration = defaults.integer(forKey: "leader.timeout")
        let ms = [2000,3000,5000,10000].contains(duration) ? duration : 3000
        reveal?.cancel()
        if awaitingSpace || defaults.object(forKey: "leader.showHints") as? Bool != false {
            let delay = min(1000, max(0, defaults.integer(forKey: "leader.delay")))
            if delay == 0 || !path.isEmpty || awaitingSpace { showHints = true }
            else {
                reveal = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(delay))
                    if !Task.isCancelled { self?.showHints = true }
                }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            if !Task.isCancelled { self?.cancel() }
        }
    }

    private func configure(_ pane: Tako.SurfaceView, _ config: Tako.Config) {
        let store = PanelPlugins.shared
        let settings = store.settings(pane.pluginCard?.owner ?? pane.id)
        plugins = Dictionary(uniqueKeysWithValues: store.catalog.filter { settings.allows($0) }.map { ($0.id, $0) })
        bindings = Self.defaults
        func assign(_ raw: String, _ action: String, replace: Bool) {
            let parts = raw.lowercased().split(separator: ">", omittingEmptySubsequences: false)
            guard (1...4).contains(parts.count),
                  parts.allSatisfy({ $0.count == 1 && $0.first?.isASCII == true && $0.first?.isLetter == true })
            else { return }
            let key = parts.joined()
            let conflicts = bindings.keys.filter { $0.hasPrefix(key) || key.hasPrefix($0) }
            if !replace && !conflicts.isEmpty { return }
            for old in conflicts { bindings.removeValue(forKey: old) }
            if action != "unbind" { bindings[key] = action }
        }
        for plugin in store.catalog where plugins[plugin.id] != nil {
            if let key = plugin.leader { assign(key, "plugin:" + plugin.id, replace: false) }
        }
        for line in TakoKit.configStorage(config.config)?.keybindLines ?? [] {
            guard line.hasPrefix("leader>"), let eq = line.firstIndex(of: "=") else { continue }
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("plugin:") || ["manage", "hide", "unbind"].contains(value)
                || Tako.SurfaceView.isBindingActionSupported(value) else { continue }
            assign(String(line[..<eq].dropFirst(7)).trimmingCharacters(in: .whitespaces), value, replace: true)
        }
        bindings = bindings.filter { !$0.value.hasPrefix("plugin:") || plugins[String($0.value.dropFirst(7))] != nil }
    }

    func active(_ key: String) -> Bool {
        guard let surface, let prefix, let action = bindings[prefix + key] else { return false }
        let store = PanelPlugins.shared
        if action == "manage" {
            if let controller = store.cardController(surface) {
                return store.cards(in: controller).contains { $0.pluginCard?.key == PluginCard.manager }
            }
            return store.managers.contains(surface.id)
        }
        guard action.hasPrefix("plugin:"), let plugin = plugins[String(action.dropFirst(7))] else { return false }
        return store.isShowing(plugin, in: surface)
    }

    var hints: [(String, String)] {
        if awaitingSpace { return [("Space", "Show commands")] }
        guard let prefix else { return [] }
        var labels = [String: String]()
        let aliases = ["f": "e", "s": "v", "d": "h"]
        for (path, action) in bindings where path.hasPrefix(prefix) {
            if let canonical = aliases[path], bindings[canonical] == action { continue }
            let key = String(path.dropFirst(prefix.count).prefix(1))
            if path.count > prefix.count + 1 {
                labels[key] = path.hasPrefix("g") ? "Git ›" : "More ›"
            } else if action.hasPrefix("plugin:") {
                labels[key] = ["plugin:files": "Explorer", "plugin:monitor": "Monitor"][action]
                    ?? plugins[String(action.dropFirst(7))]?.name
            } else {
                labels[key] = ["manage":"Add-ons", "hide":"Hide all", "toggle_split_zoom":"Zoom",
                               "toggle_command_palette":"Palette", "new_tab":"Tab",
                               "new_split:right":"Vertical split", "new_split:down":"Horizontal split"][action]
                    ?? DesktopKeysCopy.title(action)
            }
        }
        return labels.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // AppKit asks SwiftUI menu equivalents (including sidebar search) before sendEvent.
    func claimShortcut(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, let controller = window.windowController as? BaseTerminalController,
              let shortcut = controller.tako.config.keyboardShortcut(for: "leader"),
              let key = Key(shortcut),
              key == Key(event: event) || key == Key(keyCode: event.keyCode, modifiers: event.modifierFlags)
        else { return false }
        return handle(event, in: window)
    }

    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard window.isKeyWindow, let pane = window.firstResponder as? Tako.SurfaceView,
              let controller = window.windowController as? BaseTerminalController,
              !controller.commandPaletteIsShowing, !controller.paneOverviewIsShowing,
              !controller.findAllIsShowing, !controller.notificationCenterIsShowing else {
            cancel()
            return false
        }
        if surface != nil && surface !== pane { cancel() }
        let config = controller.tako.config
        let mods = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let trigger: String?
        if event.type == .flagsChanged {
            guard let preset = config.leaderPreset, preset != .off,
                  taps.accept(event, preset: preset, pane: pane.id) else { return false }
            trigger = preset.label
        } else {
            taps = LeaderTaps()
            if config.leaderPreset == nil, let shortcut = config.keyboardShortcut(for: "leader"),
               let key = Key(shortcut), key == Key(event: event) || key == Key(keyCode: event.keyCode, modifiers: mods) {
                trigger = KeybindRegistry.format(shortcut: shortcut)
            } else { trigger = nil }
        }
        // The terminal is asked whether this is a password, so not for every key.
        if trigger != nil || prefix != nil, SecureInput.shared.isSecure(for: pane) {
            cancel()
            return false
        }
        if let trigger {
            if event.type == .keyDown && event.isARepeat { return true }
            if prefix != nil { cancel(); return true }
            configure(pane, config)
            surface = pane
            legend = trigger
            awaitingSpace = config.leaderPreset == .modal
            closing = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
            arm("")
            return event.type == .keyDown
        }
        guard let prefix else { return false }
        if event.keyCode == 53 { cancel(); return true }
        if awaitingSpace {
            guard event.keyCode == 49 && mods.isEmpty else { cancel(); return false }
            awaitingSpace = false
            showHints = true
            arm("")
            return true
        }
        guard mods.isEmpty || mods == [.shift] else { cancel(); return false }
        if event.isARepeat { return true }
        if event.characters == "?" { arm(""); return true }
        let key = KeybindRegistry.canonicalKeyEquivalent(for: event.keyCode) ?? event.charactersIgnoringModifiers ?? ""
        let next = prefix + key.lowercased()
        guard let action = bindings[next] else {
            if bindings.keys.contains(where: { $0.hasPrefix(next) }) { arm(next) }
            else { cancel(); NSSound.beep() }
            return true
        }
        cancel()
        let store = PanelPlugins.shared
        if action.hasPrefix("plugin:"), let plugin = plugins[String(action.dropFirst(7))] {
            store.toggle(plugin, in: pane)
        } else if action == "manage" {
            store.manage(pane)
        } else if action == "hide" {
            if controller.usesFloatingCanvas { store.hideCards(controller); return true }
            let owner = controller.surfaceTree.first { store.pinned.contains($0.id) }?.id ?? pane.id
            store.hideAll(owner)
        } else if action == "toggle_command_palette" {
            controller.toggleCommandPalette(nil)
        } else {
            _ = pane.performBindingAction(action)
        }
        return true
    }
}
