// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

struct PluginContent: View {
    let plugin: PanelPlugin
    let surface: Tako.SurfaceView
    let root: URL
    @State private var path: [URL] = []
    @State private var rows: [PanelSnapshot.Row] = []
    @State private var branch = ""
    @State private var query = ""
    @State private var error: String?
    @State private var loading = true
    @State private var selected: PanelSnapshot.Row?
    @State private var diff: String?
    @State private var limit = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selected {
                HStack {
                    Button { self.selected = nil } label: { Image(systemName: "chevron.left") }
                    Text(selected.label).lineLimit(1).truncationMode(.middle)
                }
                ScrollView([.horizontal, .vertical]) {
                    VStack {
                        if let diff {
                            Text(verbatim: diff).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        } else { ProgressView().controlSize(.small) }
                    }.pluginScrollTrack(horizontal: true)
                }
                .scrollIndicators(.never)
                .task(id: selected.id) {
                    diff = nil
                    let value = await Task.detached(priority: .userInitiated) {
                        do { return try PanelSnapshot.diff(selected.entry) }
                        catch { return error.localizedDescription }
                    }.value
                    if !Task.isCancelled { diff = value.isEmpty ? "No textual diff" : value }
                }
            } else {
                if let child = path.last {
                    Button { path.removeLast(); query = "" } label: {
                        Label(child.lastPathComponent, systemImage: "chevron.left").lineLimit(1)
                    }
                }
                if !branch.isEmpty {
                    Label(branch, systemImage: "arrow.triangle.branch").lineLimit(1).foregroundStyle(.orange)
                }
                TextField("Filter", text: $query).textFieldStyle(.roundedBorder)
                if loading {
                    ProgressView().controlSize(.small)
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else {
                    let filtered = rows.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query)
                        || $0.detail.localizedCaseInsensitiveContains(query) }
                    if filtered.isEmpty {
                        Text(query.isEmpty ? (plugin.source == .changes ? "Working tree clean" : "Empty") : "No matches")
                            .foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(filtered.prefix(limit)) { row in
                                PluginListButton(row: row) { activate(row) }
                            }
                            if filtered.count > limit { Button("Show more") { limit += 150 } }
                        }
                        .pluginScrollTrack()
                    }
                    .scrollIndicators(.never)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .task(id: path) {
            loading = true
            error = nil
            branch = ""
            limit = 150
            let folder = path.last ?? root
            let source = plugin
            let base = root
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try PanelSnapshot.load(source, root: base, folder: folder)
                }.value
                guard !Task.isCancelled else { return }
                (branch, rows) = snapshot
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func activate(_ row: PanelSnapshot.Row) {
        let item = row.entry
        guard let url = item.url else { return }
        switch item.kind {
        case "folder":
            path.append(url)
            query = ""
        case "change" where item.status != "??":
            diff = nil
            selected = row
        case "worktree":
            NSWorkspace.shared.activateFileViewerSelecting([url])
        default:
            switch OverlayFileType.infer(from: url) {
            case .markdown, .image, .pdf, .diff:
                do {
                    try OverlayStore.shared.openOverlay(paneId: surface.id, path: url.path, surfacePwd: item.base?.path)
                    surface.window?.makeFirstResponder(surface)
                    if surface.pluginCard == nil && PanelPlugins.shared.settings(surface.id).layout[plugin.id]?.floating == true {
                        PanelPlugins.shared.close(surface.id, plugin: plugin.id)
                    }
                } catch { self.error = error.localizedDescription }
            default:
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
}

private struct PluginListButton: View {
    let row: PanelSnapshot.Row
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: row.entry.kind == "folder" ? "folder" :
                        (row.entry.kind == "worktree" ? "arrow.triangle.branch" : "doc"))
                    .foregroundStyle(row.entry.kind == "folder" ? Color.orange : Color.secondary)
                    .frame(width: 15)
                Text(row.label).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 0)
                Text(row.detail).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(row.entry.kind == "change" ? Color.orange : Color.secondary)
            }
            .padding(5)
            .background(hovered ? Color.orange.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.label + " " + row.detail)
        .onHover { hovered = $0 }
        .help(row.entry.url?.path ?? row.label)
    }
}
