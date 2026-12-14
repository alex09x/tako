// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit

extension ControlCommands {
    static func pluginCommand(_ request: ControlRequest, all: [Pane]) throws -> [String: JSON] {
        let surface = try target(request, all)
        let engine = PanelPlugins.shared
        let owner = surface.pluginCard?.owner ?? surface.id
        let action = request.args["action"]?.string ?? "list"
        var catalog = engine.catalog
        if action != "list" {
            guard let id = request.args["id"]?.string,
                  let item = catalog.first(where: { $0.id == id }) else {
                throw ControlError(.notFound, "Unknown plugin")
            }
            switch action {
            case "disable", "enable":
                guard action == "disable" || !item.local else {
                    throw ControlError(.invalid, "Review and enable local code in Plugins: Manage")
                }
                engine.edit(owner) {
                    $0.enabled[item.approvalKey] = action == "enable"
                    if action == "disable" { $0.remove(id) }
                }
            case "open", "toggle":
                guard engine.settings(owner).allows(item) else {
                    throw ControlError(.disabled, "Plugin disabled")
                }
                if action == "toggle" { engine.toggle(item, in: surface) }
                else { engine.open(item, in: surface) }
            default: throw ControlError(.invalid, "Unknown plugin action")
            }
            catalog = [item]
        }
        let prefs = engine.settings(owner)
        return ["plugins": .array(catalog.map { plugin in
            .object(["id": .string(plugin.id), "name": .string(plugin.name),
                     "local": .bool(plugin.local), "enabled": .bool(prefs.allows(plugin))])
        })]
    }
}
