// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

struct PluginPanel: View {
    @ObservedObject var surface: Tako.SurfaceView
    @ObservedObject var engine: PanelPlugins
    let plugin: PanelPlugin?
    let floating: Bool
    let windowVisible: Bool
    var embedded = false
    @State private var revision = UUID()
    @GestureState private var drag: CGSize = .zero
    @State private var opacity: Double?
    @State private var travel = CGSize.zero
    private var id: UUID { surface.pluginCard?.owner ?? surface.id }
    private var placement: PanelPlugins.Placement {
        engine.settings(id).layout[plugin?.id ?? ""] ?? .init()
    }

    private func update(_ change: (inout PanelPlugins.Placement) -> Void) {
        guard let plugin else { return }
        engine.edit(id) { change(&$0.layout[plugin.id, default: .init()]) }
    }

    var body: some View {
        if embedded {
            panel
        } else if floating {
            GeometryReader { proxy in
                let size = CGSize(width: min(380, proxy.size.width * 0.92),
                                  height: min(560, proxy.size.height * 0.85))
                let dx = max(0, (proxy.size.width - size.width) / 2)
                let dy = max(0, (proxy.size.height - size.height) / 2)
                let x = placement.offset.width
                let y = placement.offset.height
                panel
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.orange.opacity(0.45)).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.35), radius: 16)
                    .position(x: proxy.size.width / 2 + min(dx, max(-dx, x + drag.width)),
                              y: proxy.size.height / 2 + min(dy, max(-dy, y + drag.height)))
                    .onChange(of: proxy.size, initial: true) { _, _ in travel = CGSize(width: dx, height: dy) }

            }
        } else {
            panel.frame(width: 300).clipped()
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            if !embedded {
            HStack(spacing: 10) {
                Label(plugin?.name ?? "Plugins", systemImage: plugin?.icon ?? "puzzlepiece.extension")
                .font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            if floating {
                                update {
                                    $0.offset.width = min(travel.width, max(-travel.width, $0.offset.width + value.translation.width))
                                    $0.offset.height = min(travel.height, max(-travel.height, $0.offset.height + value.translation.height))
                                }
                            }
                        })
                if plugin != nil {
                    Button {
                        if engine.pinned.contains(id) { engine.pinned.remove(id) }
                        else { engine.pinned.insert(id) }
                    } label: { Image(systemName: engine.pinned.contains(id) ? "pin.fill" : "pin") }
                    .help("Pin to this pane")
                    Button {
                        let count = engine.panels(id, floating: true).count
                        update {
                            $0.floating.toggle()
                            if $0.floating, count > 0, $0.offset == .zero {
                                $0.offset = CGSize(width: 28 * count, height: 26 * count)
                            }
                        }
                    } label: {
                        Image(systemName: floating ? "sidebar.right" : "rectangle.on.rectangle")
                    }.accessibilityLabel(floating ? "Dock right" : "Float panel")
                        .help(floating ? "Dock right" : "Float panel")
                }
                Button {
                    engine.refreshCatalog()
                    revision = UUID()
                } label: { Image(systemName: "arrow.clockwise") }.help("Reload plugins")
                Button {
                    engine.close(id, plugin: plugin?.id)
                    surface.window?.makeFirstResponder(surface)
                } label: { Image(systemName: "xmark") }.help("Close panel")
            }
            .padding(12).buttonStyle(.plain)
            Divider()
            }
            if let plugin {
                if plugin.apiVersion == 2 {
                    ExtensionPanel(plugin: plugin, directory: surface.pwd, visible: windowVisible, surface: surface)
                        .id(plugin.fingerprint + revision.uuidString + (surface.pwd ?? ""))
                } else if plugin.source == .system {
                    PluginMetrics(plugin: plugin, visible: windowVisible).id(revision)
                } else if let cwd = surface.pwd, cwd.hasPrefix("/") {
                    Text((cwd as NSString).abbreviatingWithTildeInPath)
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 8)
                    PluginContent(plugin: plugin, surface: surface, root: URL(fileURLWithPath: cwd))
                        .id(cwd + revision.uuidString)
                } else {
                    Text("Waiting for the shell directory").padding()
                    Spacer()
                }
                if floating {
                    Slider(value: Binding(get: { opacity ?? placement.opacity }, set: { opacity = $0 }),
                           in: 0.45...1, onEditingChanged: { active in
                        if !active, let value = opacity { update { $0.opacity = value } }
                    }) { Text("Background") }
                    .font(.caption).padding(12)
                }
            } else {
                ScrollView { manager.pluginScrollTrack() }.scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(embedded ? Color.clear : Color(nsColor: Tako.LivingTokens.body).opacity(floating ? (opacity ?? placement.opacity) : 1))
        .shellScheme()
        .onExitCommand {
            if !embedded { engine.close(id, plugin: plugin?.id) }
            surface.window?.makeFirstResponder(surface)
        }
    }

    private var manager: some View {
        VStack(alignment: .leading, spacing: 14) {
            SidebarPluginPicker()
            Divider()
            Text("Enabled for this terminal").foregroundStyle(.secondary)
            ForEach(engine.catalog) { item in
                Toggle(isOn: Binding(get: { engine.settings(id).allows(item) }, set: { enabled in
                    engine.edit(id) {
                        $0.enabled[item.approvalKey] = enabled
                        if !enabled { $0.remove(item.id) }
                    }
                })) {
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text((item.local ? "Local" : "Built-in") + " · " + item.source.rawValue)
                            .font(.caption).foregroundStyle(.secondary)
                        if let commands = item.permissions?.exec, !commands.isEmpty {
                            Text("Full command access: " + commands.values.sorted().joined(separator: ", "))
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if item.permissions?.workspaces == true {
                            Text("List and switch Tako workspaces").font(.caption)
                        }
                    if item.permissions?.openDirectory == true {
                        Text("Open a directory in a new terminal tab with confirmation").font(.caption)
                    }
                    if item.permissions?.sessions == true {
                        Text("Read session titles, paths and status").font(.caption)
                    }
                    if item.permissions?.focus == true { Text("Switch terminal focus").font(.caption) }
                    if let programs = item.permissions?.terminal {
                        if item.palette?.isEmpty == false {
                            Text("Adds actions to the command palette").font(.caption)
                        }
                        Text("New tab with confirmation · " + programs.values.sorted().joined(separator: ", "))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let slots = item.permissions?.indicators {
                        Text("Indicators · " + slots.joined(separator: ", ")).font(.caption)
                    }
                        if let programs = item.programs, !programs.isEmpty {
                            Text("Runs as you: " + programs.keys.sorted().compactMap {
                                programs[$0]?.joined(separator: " ")
                            }.joined(separator: " · "))
                            .font(.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.toggleStyle(.switch).accessibilityLabel("Enable " + item.name)
                if item.source != .terminal {
                    PluginPlacementPicker(item: item)
                }
                if engine.settings(id).allows(item) {
                    Button("Open " + item.name) { engine.open(item, in: surface) }
                }
                Divider()
            }
            Button("Open Plugins Folder") {
                try? FileManager.default.createDirectory(at: PanelPlugin.home, withIntermediateDirectories: true)
                NSWorkspace.shared.open(PanelPlugin.home)
            }
            Text("Plugins refresh automatically. Enable only trusted code. Changes to a local v2 plugin require approval again.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }
}
