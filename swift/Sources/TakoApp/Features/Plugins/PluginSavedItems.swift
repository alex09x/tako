// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Foundation

/// Saved actions keep a stable identity across label and argument edits.
struct PluginSavedItem: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let marked: Bool
    let args: [String]
    let fields: [String: String]
}

extension PanelPlugin {
    private var itemsKey: String { "plugin.items." + id }

    var savedItems: [PluginSavedItem] {
        guard let data = UserDefaults.tako.data(forKey: itemsKey) else { return [] }
        return (try? JSONDecoder().decode([PluginSavedItem].self, from: data)) ?? []
    }

    @MainActor func updateItems(_ op: String, key: String) throws -> String {
        var items = savedItems
        var marks = paletteMarks
        if op == "saveItem" {
            guard key.utf8.count <= 4096,
                  let item = try? JSONDecoder().decode(PluginSavedItem.self, from: Data(key.utf8)),
                  !item.id.isEmpty, item.id.utf8.count <= 256,
                  !item.title.isEmpty, item.title.utf8.count <= 256,
                  item.title.rangeOfCharacter(from: .controlCharacters) == nil,
                  item.args.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil })
            else { throw PanelSnapshot.Failure(message: "Invalid saved item") }
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index] = item
            } else {
                guard items.count < 512 else { throw PanelSnapshot.Failure(message: "Saved item limit reached") }
                items.append(item)
            }
            marks.removeAll { $0 == item.id }
            if marks.count + items.filter(\.marked).count > 256 && item.marked {
                throw PanelSnapshot.Failure(message: "Palette full")
            }
        } else if op == "removeItem" {
            items.removeAll { $0.id == key }
            marks.removeAll { $0 == key }
        }
        let data = try JSONEncoder().encode(items)
        if op != "items" {
            UserDefaults.tako.set(data, forKey: itemsKey)
            UserDefaults.tako.set(marks, forKey: "plugin.marks." + id)
            PanelPlugins.shared.objectWillChange.send()
        }
        return String(decoding: data, as: UTF8.self)
    }
}
