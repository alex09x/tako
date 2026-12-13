// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import JavaScriptCore

/// Small, value-only tree. JS never receives Swift references or a view handle.
private struct Widget: Decodable, Sendable {
    let type: String
    let text: String?
    let value: Double?
    let action: String?
    let children: [Widget]?
}

private actor NativePanelScript {
    private var context: JSContext?
    struct Event: Encodable, Sendable {
        let cwd: String?
        let action: String
        let result: PanelLaunch.Result?
    }
    struct Page: Decodable, Sendable {
        let widgets: [Widget]
        let exec: String?
        let after: Int?
    }

    func render(_ plugin: PanelPlugin, event: Event) throws -> Page {
        let failure = PanelSnapshot.Failure(message: "Invalid native plugin. Check render(event) in main.js.")
        if context == nil {
            guard let js = JSContext() else { throw failure }
            js.evaluateScript(plugin.script)
            guard js.exception == nil else { throw failure }
            context = js
        }
        guard let js = context else { throw failure }
        let data = try JSONEncoder().encode(event)
        js.setObject(String(decoding: data, as: UTF8.self), forKeyedSubscript: "eventJSON" as NSString)
        guard let json = js.evaluateScript("JSON.stringify(render(JSON.parse(eventJSON)))")?.toString(),
              js.exception == nil, json.utf8.count <= 2_097_152,
              let page = try? JSONDecoder().decode(Page.self, from: Data(json.utf8)) else { throw failure }
        return page
    }
}

struct ExtensionPanel: View {
    let plugin: PanelPlugin
    let directory: String?
    let visible: Bool
    let surface: Tako.SurfaceView

    var body: some View {
        if visible {
            if plugin.source == .web {
                WebPluginView(plugin: plugin, directory: directory, surface: surface)
            } else {
                NativePanelView(plugin: plugin, directory: directory)
            }
        } else { Spacer() }
    }
}

private struct NativePanelView: View {
    let plugin: PanelPlugin
    let directory: String?
    @State private var script = NativePanelScript()
    @State private var widgets: [Widget] = []
    @State private var request = UUID()
    @State private var action = "open"
    @State private var errorText: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let errorText { Text(errorText).foregroundStyle(.red) }
                ForEach(widgets.indices, id: \.self) { index in
                    NativeWidgetView(widget: widgets[index], depth: 0) { next in
                        action = next
                        request = UUID()
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .pluginScrollTrack()
        }
        .scrollIndicators(.never)
        .task(id: request) {
            errorText = nil
            var event = NativePanelScript.Event(cwd: directory, action: action, result: nil)
            do {
                while !Task.isCancelled {
                    let page = try await script.render(plugin, event: event)
                    try Task.checkCancellation()
                    widgets = page.widgets
                    if let program = page.exec {
                        if event.action == "result" { throw PanelSnapshot.Failure(message: "Use after to repeat a command") }
                        let output = try await PanelLaunch.execute(program, plugin: plugin, directory: directory)
                        event = .init(cwd: directory, action: "result", result: output)
                    } else if let ms = page.after {
                        try await Task.sleep(for: .milliseconds(max(500, ms)))
                        event = .init(cwd: directory, action: "tick", result: nil)
                    } else { break }
                }
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}

private struct NativeWidgetView: View {
    let widget: Widget
    let depth: Int
    let send: (String) -> Void
    private var text: String { widget.text ?? "" }

    @ViewBuilder var body: some View {
        switch widget.type {
        case "heading": Text(text).font(.headline)
        case "caption": Text(text).font(.caption).foregroundStyle(.secondary)
        case "text": Text(verbatim: text).textSelection(.enabled)
        case "code": Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
        case "progress": ProgressView(value: min(1, max(0, widget.value ?? 0))) { Text(text) }.tint(.orange)
        case "button": Button(text) { send(widget.action ?? text) }.buttonStyle(.bordered)
        case "divider": Divider()
        case "row", "column":
            let layout = widget.type == "row" ? AnyLayout(HStackLayout(spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            if let children = widget.children, depth < 8 {
                layout {
                    ForEach(children.indices, id: \.self) { index in
                        NativeWidgetView(widget: children[index], depth: depth + 1, send: send)
                    }
                }
            }
        default: Text("Unknown widget: " + widget.type).foregroundStyle(.secondary)
        }
    }
}
