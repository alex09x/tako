// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import WebKit
import CryptoKit

/// A separate disposable page per plugin. Document previews keep JS disabled.
struct WebPluginView: NSViewRepresentable {
    let plugin: PanelPlugin
    let directory: String?

    let surface: Tako.SurfaceView
    func makeCoordinator() -> Bridge { Bridge(plugin: plugin, directory: directory, surface: surface) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let content = config.userContentController
        content.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "panel")
        let sdk = """
        (() => {
          const request = (op, key) => window.webkit.messageHandlers.panel.postMessage({op,key});
          window.tako = Object.freeze({
                version: "1.0",
                remoteSessions: (host, port = "") => request("remoteSessions", JSON.stringify([host, port])),
                sessions: () => request("sessions", ""),
                openDirectory: path => request("openDirectory", path),
                focus: id => request("focus", id),
                indicator: (slot, text) => request("indicator", JSON.stringify([slot, text])),
                terminal: (key, args) => request("terminal", JSON.stringify([key, ...args])),
                on: (event, listener) => {
                    if (event !== "sessions.changed") throw Error("Unknown event");
                    let last, timer, active = true;
                    const tick = async () => {
                        try {
                            const list = await request("sessions", "");
                            const value = JSON.stringify(list);
                            if (active && last !== value) { last = value; listener(list); }
                        } catch (error) { console.error(error); }
                        if (active) timer = setTimeout(tick, 1500);
                    };
                    tick();
                    return () => { active = false; clearTimeout(timer); };
                },
            cwd: () => request('cwd', ''),
            expand: () => request('canvas','expand'),
            restore: () => request('canvas','restore'),
            dismiss: () => request('canvas','dismiss'),
            marks: () => request('marks',''),
                savedItems: () => request('items', '').then(JSON.parse),
                saveItem: item => request('saveItem', JSON.stringify(item)).then(JSON.parse),
                removeItem: id => request('removeItem', id).then(JSON.parse),
            mark: (key, value) => request(value ? 'mark' : 'unmark',key),
            digest: text => request('digest',text),
            exec: (key, args) => args === undefined ? request('exec', key)
              : window.webkit.messageHandlers.panel.postMessage({op:'exec', key, args:JSON.stringify(args)}),
            workspaces: () => request('workspaces', ''),
            switchWorkspace: id => request('switchWorkspace', id),
            spawn: key => request('spawn', key),
            stop: () => request('stop', '')
          });
        })();
        """
        content.addUserScript(WKUserScript(source: sdk, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        let prefix = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-src 'none'">
        <style>
        :root{color-scheme:light dark;font:13px system-ui}
        ::-webkit-scrollbar{width:10px;height:10px;background:transparent}
        ::-webkit-scrollbar-thumb{background:rgba(244,88,28,.7);border:solid transparent;
          border-width:0 1.5px 0 5.5px;background-clip:padding-box;border-radius:10px}
        ::-webkit-scrollbar-thumb:hover,::-webkit-scrollbar-thumb:active{background-color:#f4581c;border-left-width:3.5px}
        ::-webkit-scrollbar-thumb:horizontal{border-width:5.5px 0 1.5px}
        ::-webkit-scrollbar-thumb:horizontal:hover{border-top-width:3.5px}
        ::-webkit-scrollbar-corner{background:transparent}
        </style>
        """
        view.loadHTMLString(prefix + plugin.script, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Bridge) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "panel", contentWorld: .page)
        coordinator.stop()
        view.stopLoading()
    }

    @MainActor final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
        let plugin: PanelPlugin
        let directory: String?
        private var jobs: [UUID: Task<Void, Never>] = [:]
        private var stream: Task<Void, Never>?
        private var streamID = UUID()

        weak var surface: Tako.SurfaceView?
        let instance = UUID()
        var retired = false
        var confirming = false
        private var ownsExpansion = false
        init(plugin: PanelPlugin, directory: String?, surface: Tako.SurfaceView) {
            self.surface = surface
            self.plugin = plugin
            self.directory = directory
        }

        func stop() {
            retired = true
            let token = instance
            DispatchQueue.main.async { PluginIndicators.shared.remove(token) }
            for job in jobs.values { job.cancel() }
            stream?.cancel()
            termination?()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let allowed = navigationAction.request.url?.absoluteString == "about:blank"
                && navigationAction.targetFrame?.isMainFrame == true
            decisionHandler(allowed ? .allow : .cancel)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let request = message.body as? [String: String],
                  let op = request["op"], let key = request["key"] else {
                replyHandler(nil, "Invalid request")
                return
            }
            switch op {
            case "remoteSessions":
                guard !retired, !plugin.local, plugin.id == "ssh-manager", let surface,
                      let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)), parts.count == 2 else {
                    replyHandler(nil, "Requires the bundled SSH Manager"); return
                }
                RemoteSessions.shared.select(host: parts[0], port: parts[1], surface: surface, reply: replyHandler)
            case "sessions", "focus", "indicator", "terminal", "openDirectory":
                handleSDK(op, key: key, reply: replyHandler)
            case "cwd": replyHandler(directory ?? "", nil)
            case "canvas":
                guard let surface, let controller = PanelPlugins.shared.cardController(surface),
                      let state = controller.floatingCanvas.state(for: surface.id) else {
                    replyHandler(nil, "Panel unavailable"); return
                }
                let full = state.mode == .maximized
                if key == "dismiss" {
                    replyHandler(true, nil)
                    controller.closeFloatingPane(surface)
                    return
                }
                if key == "expand" && !full {
                    ownsExpansion = true
                    controller.floatingCanvas.toggleMaximize(surface.id)
                } else if key == "restore", ownsExpansion {
                    ownsExpansion = false
                    if full { controller.floatingCanvas.toggleMaximize(surface.id) }
                }
                replyHandler(true, nil)
            case "digest":
                replyHandler(Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString(), nil)
            case "items", "saveItem", "removeItem":
                guard !retired, plugin.palette?.contains(where: { $0.savedItems == true }) == true else {
                    replyHandler(nil, "Saved items unavailable"); return
                }
                do { replyHandler(try plugin.updateItems(op, key: key), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            case "marks", "mark", "unmark":
                let name = "plugin.marks." + plugin.id
                var marks = UserDefaults.tako.stringArray(forKey: name) ?? []
                if op != "marks" {
                    guard key.utf8.count <= (plugin.palette == nil ? 96 : 256) else {
                        replyHandler(nil, "Invalid key"); return
                    }
                    marks.removeAll { $0 == key }
                    if op == "mark" { marks.append(key) }
                    UserDefaults.tako.set(Array(marks.suffix(5000)), forKey: name)
                    if plugin.palette != nil { PanelPlugins.shared.objectWillChange.send() }
                }
                replyHandler(marks, nil)
            case "workspaces", "switchWorkspace":
                guard plugin.permissions?.workspaces == true else { replyHandler(nil, "Access denied"); return }
                let store = WorkspaceStore.shared
                if op == "workspaces" {
                    let workspaces: [[String: Any]] = store.workspaces.map {
                        ["id": $0.id.uuidString, "name": $0.name, "active": $0.id == store.activeWorkspaceId]
                    }
                    replyHandler(workspaces, nil)
                } else if let id = UUID(uuidString: key), store.workspace(for: id) != nil {
                    replyHandler(store.switchWorkspace(to: id), nil)
                } else { replyHandler(nil, "Unknown workspace") }
            case "exec":
                guard jobs.count < 6 else { replyHandler(nil, "Panel busy"); return }
                let id = UUID()
                jobs[id] = Task { [weak self, plugin, directory] in
                    defer { self?.jobs[id] = nil }
                    do {
                        let result = try await PanelLaunch.execute(key, plugin: plugin, directory: directory,
                                                                   arguments: request["args"])
                        replyHandler(["output": result.output, "status": Int(result.status),
                                      "stdout": result.stdout, "stderr": result.stderr, "exitCode": Int(result.status)], nil)
                    } catch { replyHandler(nil, error.localizedDescription) }
                }
            case "spawn":
                guard stream == nil, let view = message.webView else { replyHandler(nil, "Stream busy"); return }
                do {
                    let process = try PanelLaunch.process(key, plugin: plugin, directory: directory)
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    let token = UUID()
                    streamID = token
                    stream = Task { [weak self, weak view] in
                        defer {
                            if process.isRunning { process.terminate() }
                            try? pipe.fileHandleForReading.close()
                            if self?.streamID == token { self?.stream = nil }
                        }
                        do {
                            var bytes = [UInt8]()
                            for try await byte in pipe.fileHandleForReading.bytes {
                                guard !Task.isCancelled else { return }
                                if byte != 10 {
                                    guard bytes.count < 65536 else { break }
                                    bytes.append(byte)
                                    continue
                                }
                                guard let view else { return }
                                if bytes.last == 13 { bytes.removeLast() }
                                let line = String(decoding: bytes, as: UTF8.self)
                                bytes.removeAll(keepingCapacity: true)
                                _ = try await view.callAsyncJavaScript(
                                    "window.dispatchEvent(new CustomEvent('stdout',{detail:line})); return true",
                                    arguments: ["line": line], in: nil, contentWorld: .page)
                            }
                        } catch { }
                        if !Task.isCancelled {
                            _ = try? await view?.evaluateJavaScript("window.dispatchEvent(new Event('exit'))")
                        }
                    }
                    termination = { if process.isRunning { process.terminate() } }
                    replyHandler(true, nil)
                } catch { replyHandler(nil, error.localizedDescription) }
            case "stop":
                stream?.cancel()
                termination?()
                stream = nil
                replyHandler(true, nil)
            default: replyHandler(nil, "Unknown operation")
            }
        }
        private var termination: (() -> Void)?
    }
}
