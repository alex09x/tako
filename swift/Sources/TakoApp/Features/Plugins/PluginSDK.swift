// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import TakoCoreUI

@MainActor
final class PluginIndicators: ObservableObject {
    static let shared = PluginIndicators()
    struct Entry: Identifiable {
        let id: UUID
        weak var window: NSWindow?
        let slot: String
        let name: String
        let text: String
    }
    @Published private var entries = [Entry]()

    func values(_ window: NSWindow?, slot: String) -> [Entry] {
        guard let window else { return [] }
        return entries.filter { $0.window === window && $0.slot == slot }
    }

    func publish(_ entry: Entry) {
        let index = entries.firstIndex { $0.slot == entry.slot && $0.id == entry.id }
        if let index {
            if entry.text.isEmpty { entries.remove(at: index) }
            else if entries[index].text == entry.text && entries[index].window === entry.window { return }
            else { entries[index] = entry }
        } else if !entry.text.isEmpty { entries.append(entry) }
        else { return }
        if entry.slot == "tab" { Tako.TabBarController.refreshAll() }
    }

    func remove(_ token: UUID) {
        let old = entries.filter { $0.id == token }
        guard !old.isEmpty else { return }
        entries.removeAll { $0.id == token }
        if old.contains(where: { $0.slot == "tab" }) { Tako.TabBarController.refreshAll() }
    }
}

struct PluginIndicatorStrip: View {
    let window: NSWindow?
    let slot: String
    @ObservedObject private var indicators = PluginIndicators.shared

    var body: some View {
        let values = indicators.values(window, slot: slot)
        if !values.isEmpty {
            HStack(spacing: 12) {
                ForEach(values) { item in
                    HStack(spacing: 5) {
                        Circle().fill(Color(nsColor: Tako.LivingTokens.ember)).frame(width: 5, height: 5)
                        Text(item.text).lineLimit(1).help(item.name)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .padding(.horizontal, 12).frame(height: 24)
            .background(Color.primary.opacity(0.045))
        }
    }
}

extension WebPluginView.Bridge {
    func handleSDK(_ op: String, key: String, reply: @escaping (Any?, String?) -> Void) {
        guard !retired, let surface, let window = surface.window else { reply(nil, "Panel closed"); return }
        let access = plugin.permissions
        switch op {
        case "openDirectory" where access?.openDirectory == true:
            guard !confirming, key.hasPrefix("/"), key.utf8.count <= 1024,
                  key.rangeOfCharacter(from: .controlCharacters) == nil else {
                reply(nil, "Invalid directory or confirmation pending"); return
            }
            confirming = true
            Task { @MainActor in
                defer { self.confirming = false }
                let answer = await TerminalDialogView.choose(in: window, title: "Open a terminal tab?",
                    lines: TUIText.plain(self.plugin.name + "\n" + key, width: 52),
                    choices: [.init(title: "Cancel", kind: .normal), .init(title: "Open", kind: .normal)],
                    selected: 0, cancelIndex: 0, theme: nil)
                let engine = PanelPlugins.shared
                guard answer == 1, !self.retired, surface.window === window,
                      engine.settings(surface.pluginCard?.owner ?? surface.id).allows(self.plugin),
                      engine.catalog.contains(where: { $0.id == self.plugin.id && $0.fingerprint == self.plugin.fingerprint })
                else { reply(false, nil); return }
                do {
                    _ = try ControlLayout.newTab(beside: surface, args: ["cwd": .string(key)])
                    reply(true, nil)
                } catch { reply(nil, error.localizedDescription) }
            }
        case "sessions" where access?.sessions == true:
            let rows = ControlCommands.panes().compactMap { pane -> [String: Any]? in
                let view = pane.surface
                guard view.pluginCard == nil else { return nil }
                var data: [String: Any] = [
                    "id": view.id.uuidString, "title": pane.controller?.titleOverride ?? view.title,
                    "cwd": view.pwd ?? "", "status": view.crab.paneStatus.rawValue,
                    "detail": view.crab.statusText ?? "", "unread": view.crab.unread,
                    "exited": view.processExited
                ]
                data["progress"] = view.crab.progress
                return data
            }
            reply(rows, nil)
        case "focus" where access?.focus == true:
            guard let target = ControlCommands.panes().first(where: {
                $0.surface.id.uuidString == key && $0.surface.pluginCard == nil
            }) else { reply(nil, "Session closed"); return }
            reply(true, nil)
            if surface.pluginCard?.placement == .overlay,
               let controller = PanelPlugins.shared.cardController(surface),
               !controller.floatingCanvas.isTiled(surface.id) {
                controller.closeFloatingPane(surface)
            }
            ControlLayout.focus(target.surface)
        case "indicator":
            guard key.utf8.count < 1024,
                  let pair = try? JSONDecoder().decode([String].self, from: Data(key.utf8)),
                  pair.count == 2, ["sidebar", "tab"].contains(pair[0]),
                  access?.indicators?.contains(pair[0]) == true,
                  pair[1].count <= (pair[0] == "tab" ? 12 : 64),
                  pair[1].rangeOfCharacter(from: .controlCharacters) == nil else {
                reply(nil, "Invalid or undeclared indicator"); return
            }
            PluginIndicators.shared.publish(.init(id: instance, window: window, slot: pair[0],
                                                   name: plugin.name, text: pair[1]))
            reply(true, nil)
        case "terminal":
            guard !confirming, key.utf8.count <= 2048,
                  let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)),
                  let alias = parts.first, let path = access?.terminal?[alias], path.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: path) else {
                reply(nil, "Unavailable program or confirmation pending"); return
            }
            confirming = true
            Task { @MainActor in
                defer { self.confirming = false }
                do {
                    let opened = try await PluginTerminal.open(self.plugin, beside: surface, alias: alias,
                        arguments: Array(parts.dropFirst())) { !self.retired }
                    reply(opened, nil)
                } catch { reply(nil, error.localizedDescription) }
            }
        default: reply(nil, "Access denied")
        }
    }
}
