// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import Foundation

/// Runs independently of the windowed application in the user's Aqua session.
@MainActor
final class ServerMenu: NSObject, NSApplicationDelegate {
    private let appURL = (0..<4).reduce(Bundle.main.bundleURL) { url, _ in url.deletingLastPathComponent() }
    private var item: NSStatusItem!
    private var checking = false
    private var online = false
    private var summary = "Starting Tako Server…"
    private var rows: [Session] = []
    private var labels: [String: String] = [:]

    private struct Response<Value: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let result: Value?
        let error: Failure?
    }
    private struct Hello: Decodable { let pid: Int; let version: Int; let runtime: Bool }
    private struct Session: Decodable {
        let name: String
        let clients: Int
        let pid: Int
        let cwd: String?
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(show)
        updateIcon()
        refresh(start: true)
    }

    // The ten-column Tako mark, aligned to whole points at both 1x and 2x.
    // Single filled runs keep the eyes and claws crisp at menu-bar size.
    private static let mark: NSImage = {
        let rows: [[Range<Int>]] = [
            [0..<2, 8..<10],
            [0..<1, 9..<10],
            [1..<2, 8..<9],
            [2..<8],
            [2..<3, 4..<6, 7..<8],
            [2..<8],
            [1..<2, 3..<4, 6..<7, 8..<9]
        ]
        let icon = NSImage(size: NSSize(width: 20, height: 16), flipped: true) { _ in
            NSColor.black.setFill()
            for (y, spans) in rows.enumerated() {
                for span in spans {
                    let rect = NSRect(x: span.lowerBound * 2, y: 1 + y * 2, width: span.count * 2, height: 2)
                    NSBezierPath(roundedRect: rect, xRadius: 0.4, yRadius: 0.4).fill()
                }
            }
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Tako Server"
        return icon
    }()

    private func updateIcon() {
        item.button?.image = Self.mark
        item.button?.appearsDisabled = !checking && !online
        item.button?.toolTip = summary
        item.button?.setAccessibilityLabel("Tako Server")
        item.button?.setAccessibilityValue(summary)
    }

    private nonisolated static func call<T: Decodable>(_ tool: URL, _ args: [String]) throws -> T {
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--json"] + args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let answer = try JSONDecoder().decode(Response<T>.self, from: data)
        guard let value = answer.result, process.terminationStatus == 0 else {
            throw NSError(domain: "TakoServer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: answer.error?.message ?? "Server unavailable"
            ])
        }
        return value
    }

    private func refresh(start: Bool, present: Bool = false) {
        guard !checking else { if present { displayMenu() }; return }
        checking = true
        let tool = appURL.appendingPathComponent("Contents/MacOS/takoctl")
        Task {
            do {
                let result = try await Task.detached(priority: .utility) {
                    let hello: Hello = try Self.call(tool, ["server", start ? "start" : "status"])
                    guard hello.runtime, hello.version == 1 else {
                        throw NSError(domain: "TakoServer", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "Missing tako-session or incompatible TRP"
                        ])
                    }
                    let sessions: [Session] = try Self.call(tool, ["session", "list"])
                    return (hello, sessions)
                }.value
                online = true
                summary = "Running · TRP \(result.0.version) · PID \(result.0.pid)"
                rows = result.1
                labels = SessionDisplay.labels(rows.map(\.name))
            } catch {
                online = false
                rows = []
                summary = String(error.localizedDescription.prefix(120))
            }
            checking = false
            updateIcon()
            if present { displayMenu() }
        }
    }

    @objc private func show() { refresh(start: false, present: true) }
    @objc private func start() { refresh(start: true) }
    @objc private func openTako() {
        NSWorkspace.shared.openApplication(at: appURL, configuration: .init(), completionHandler: nil)
    }
    @objc private func quitMenu() { NSApp.terminate(nil) }

    private func update(_ entry: NSMenuItem, row: Session) {
        let context = SessionDisplay.context(pid: row.pid, cwd: row.cwd)
        let name = labels[row.name] ?? SessionDisplay.nickname(row.name)
        let text = [name, context, row.clients == 0 ? "Detached" : ""]
            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
        if entry.title != text { entry.title = text }
    }

    private func displayMenu() {
        guard let button = item.button else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector? = nil) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        add("Tako Server · This Mac")
        add(summary)
        if !online && !checking { add("Start Server", #selector(start)) }
        var entries: [(NSMenuItem, Session)] = []
        if online {
            menu.addItem(.separator())
            add(rows.count == 1 ? "1 session" : "\(rows.count) sessions")
            for row in rows.prefix(12) {
                let entry = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
                entry.image = NSImage(systemSymbolName: row.clients == 0 ? "circle" : "circle.fill",
                                      accessibilityDescription: row.clients == 0 ? "Detached" : "Connected")
                update(entry, row: row)
                entries.append((entry, row))
            }
            if rows.count > 12 { add("… and \(rows.count - 12) more") }
        }
        menu.addItem(.separator())
        add("Open Tako", #selector(openTako))
        add("Quit Menu Bar App", #selector(quitMenu))
        // Only sample the foreground job while AppKit is tracking this menu.
        let visible = entries
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                for (entry, row) in visible { self?.update(entry, row: row) }
            }
        }
        if !visible.isEmpty { RunLoop.main.add(timer, forMode: .eventTracking) }
        defer { timer.invalidate() }
        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = ServerMenu()
    application.setActivationPolicy(.accessory)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
