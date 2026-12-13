// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import TakoCoreUI

/// A literal command, or one command for each favorite saved by the plugin.
/// No WebView, script evaluation or subprocess is required to list commands.
struct PluginPaletteAction: Decodable, Sendable {
    let title: String
    let terminal: String
    let args: [String]
    let savedItems: Bool?

    var usesMarks: Bool { title.contains("{mark}") }

    func resolve(_ mark: String) -> (String, [String])? {
        guard !title.isEmpty, title.count <= 96, !title.contains(where: { $0.isNewline }),
              usesMarks == args.contains("{mark}"),
              !usesMarks || (!mark.isEmpty && mark.utf8.count <= 256 &&
                  mark.rangeOfCharacter(from: .controlCharacters) == nil) else { return nil }
        return (title.replacingOccurrences(of: "{mark}", with: mark),
                args.map { $0 == "{mark}" ? mark : $0 })
    }
}

extension PanelPlugin {
    var paletteMarks: [String] {
        UserDefaults.tako.stringArray(forKey: "plugin.marks." + id) ?? []
    }
}

extension PanelPlugins {
    func paletteOptions(_ plugin: PanelPlugin, surface: Tako.SurfaceView) -> [CommandOption] {
        guard plugin.apiVersion == 2, plugin.source == .web, let actions = plugin.palette else { return [] }
        let favorites = plugin.paletteMarks
        let saved = plugin.savedItems
        var options = [CommandOption]()
        for action in actions where plugin.permissions?.terminal?[action.terminal] != nil {
            let records = action.savedItems == true ? saved : []
            let replaced = Set(records.map(\.id))
            let keys = favorites.filter { !replaced.contains($0) } + records.filter(\.marked).map(\.id)
            let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            for mark in action.usesMarks ? keys : [""] {
                let record = byID[mark]
                guard let (title, fallback) = action.resolve(record?.title ?? mark) else { continue }
                let arguments = record?.args ?? fallback
                options.append(CommandOption(title: title, subtitle: plugin.name + " · New tab",
                                             leadingIcon: "terminal", badge: "Plugin") { [weak surface] in
                    guard let surface else { return }
                    Task { @MainActor in
                        do {
                            _ = try await PluginTerminal.open(plugin, beside: surface,
                                alias: action.terminal, arguments: arguments) {
                                    if !action.usesMarks { return true }
                                    if action.savedItems == true {
                                        let current = plugin.savedItems.first { $0.id == mark }
                                        if current != record { return false }
                                        if let current { return current.marked }
                                    }
                                    return plugin.paletteMarks.contains(mark)
                                }
                        } catch { PanelLaunch.notice(error.localizedDescription, surface: surface) }
                    }
                })
                if options.count == 256 { return options }
            }
        }
        return options
    }
}

@MainActor
enum PluginTerminal {
    static func open(_ plugin: PanelPlugin, beside surface: Tako.SurfaceView, alias: String,
                     arguments: [String], valid: () -> Bool) async throws -> Bool {
        guard let window = surface.window else { return false }
        let owner = surface.pluginCard?.owner ?? surface.id
        func authorized() -> Bool {
            let engine = PanelPlugins.shared
            return surface.window === window && valid() && engine.settings(owner).allows(plugin)
                && engine.catalog.contains { $0.id == plugin.id && $0.local == plugin.local
                    && $0.fingerprint == plugin.fingerprint }
        }
        guard authorized() else { return false }
        guard let path = plugin.permissions?.terminal?[alias], path.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: path) else {
            throw PanelSnapshot.Failure(message: "Unavailable terminal program")
        }
        let argv = [path] + arguments
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard argv.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              let preview = try? encoder.encode(argv), preview.count <= 320 else {
            throw PanelSnapshot.Failure(message: "Invalid launch arguments")
        }
        let choice = await TerminalDialogView.choose(in: window, title: "Open a terminal tab?",
            lines: TUIText.plain(plugin.name + "\n" + String(decoding: preview, as: UTF8.self), width: 52),
            choices: [.init(title: "Cancel", kind: .normal), .init(title: "Open", kind: .normal)],
            selected: 0, cancelIndex: 0, theme: nil)
        guard choice == 1, authorized() else { return false }
        _ = try ControlLayout.newTab(beside: surface, args: ["argv": .array(argv.map(JSON.string))])
        return true
    }
}
