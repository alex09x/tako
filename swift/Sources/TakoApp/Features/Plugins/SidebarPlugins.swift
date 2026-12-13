// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

/// Pure data. Files are decoded on the catalog queue, never by a row's animation clock.
struct SidebarPlugin: Decodable, Equatable, Identifiable, Sendable {
    enum Group: String, Decodable, Sendable { case workspace, status, directory }
    struct Layout: Decodable, Hashable, Sendable {
        let groupBy: Group
        let style: SidebarStyle?
        let textSize: SidebarTextSize?
        let secondaryText: SidebarSecondaryText?
        let radius: Int?
        let gap: Int?
        let accent: String?
        let order: [String]?
        let labels: [String: String]?

        var valid: Bool {
            let known = Set(["waiting", "running", "done", "quiet"])
            let keys = order ?? []
            return (0...16).contains(radius ?? 0) && (0...10).contains(gap ?? 0)
                && (accent.map { $0.count == 7 && $0.first == "#" && $0.dropFirst().allSatisfy(\.isHexDigit) } ?? true)
                && Set(keys).isSubset(of: known) && Set(keys).count == keys.count
                && (labels ?? [:]).allSatisfy { known.contains($0.key) && (1...42).contains($0.value.count) }
        }

        var tint: Color? {
            guard let accent, let n = UInt32(accent.dropFirst(), radix: 16) else { return nil }
            return Color(.sRGB, red: Double(n >> 16) / 255, green: Double(n >> 8 & 255) / 255,
                         blue: Double(n & 255) / 255)
        }
    }

    let id: String
    let name: String
    let apiVersion: Int
    let source: String
    let sidebar: Layout

    static func discover() -> [Self] {
        var results = [Self]()
        for root in [Bundle.main.resourceURL?.appendingPathComponent("PanelPlugins"), PanelPlugin.home] {
            guard let root, let dirs = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            for dir in dirs.sorted(by: { $0.path < $1.path }) {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                      let entry = try? JSONDecoder().decode(Self.self, from: data),
                      entry.source == "sidebar", entry.apiVersion == 2, entry.sidebar.valid,
                      entry.id == dir.lastPathComponent, (1...64).contains(entry.name.count),
                      entry.id.range(of: "^[a-zA-Z0-9_.-]{1,64}$", options: .regularExpression) != nil,
                      !results.contains(where: { $0.id == entry.id }) else { continue }
                results.append(entry)
            }
        }
        return results
    }
}

@MainActor
final class SidebarPlugins: ObservableObject {
    static let shared = SidebarPlugins()
    @Published var layouts: [SidebarPlugin] = []
    @Published var selected = UserDefaults.tako.string(forKey: "plugins.sidebar") ?? "" {
        didSet { UserDefaults.tako.set(selected, forKey: "plugins.sidebar") }
    }
    var active: SidebarPlugin.Layout? { layouts.first { $0.id == selected }?.sidebar }

    var commands: [CommandOption] {
        [command("Default", "")] + layouts.map { command($0.name, $0.id) }
    }

    private func command(_ title: String, _ key: String) -> CommandOption {
        CommandOption(title: "Sidebar " + title, subtitle: "Sessions · All windows", leadingIcon: "sidebar.left") {
            self.selected = key
        }
    }
}

struct SidebarPluginPicker: View {
    @ObservedObject private var library = SidebarPlugins.shared
    var body: some View {
        Picker("Session sidebar", selection: Binding(
            get: { library.active == nil ? "" : library.selected },
            set: { library.selected = $0 }
        )) {
            Text("Default").tag("")
            ForEach(library.layouts) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.menu)
        .help("Applies to all windows")
    }
}

extension SessionSidebarView {
    var layout: SidebarPlugin.Layout? { library.active }
    var sidebarPreferences: DesktopPreferences {
        var prefs = presentation.preferences
        guard let layout else { return prefs }
        prefs.sidebarGrouping = layout.groupBy == .workspace ? .workspace : .status
        prefs.sidebarStyle = layout.style ?? prefs.sidebarStyle
        prefs.sidebarTextSize = layout.textSize ?? prefs.sidebarTextSize
        prefs.sidebarSecondaryText = layout.secondaryText ?? prefs.sidebarSecondaryText
        return prefs
    }

    func groupedRows(_ groups: [SessionSidebarWorkspaceGroup]) -> [SidebarStatusBucket]? {
        guard sidebarPreferences.sidebarGrouping == .status else { return nil }
        if layout?.groupBy == .directory { return SidebarStatusBucket.directories(groups) }
        let buckets = SidebarStatusBucket.buckets(from: groups)
        guard let layout else { return buckets }
        let order = layout.order ?? []
        return buckets.map { bucket in
            var copy = bucket
            copy.heading = layout.labels?[bucket.key]
            return copy
        }.sorted { (order.firstIndex(of: $0.key) ?? order.count) < (order.firstIndex(of: $1.key) ?? order.count) }
    }
}
