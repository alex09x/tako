// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoCoreUI
import TakoRemote

@MainActor
final class LocalSessionServer: ObservableObject {
    static let shared = LocalSessionServer()
    struct Status: Codable, Equatable {
        let version: Int
        let pid: Int
        let runtime: Bool
    }
    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let result: T?
        let error: Failure?
    }
    private let cli: String?
    private var revision = 0
    @Published private(set) var status: Status?
    @Published private(set) var sessions: [RemoteSession] = []
    @Published private(set) var failure: String?
    init(cli: String? = CommandLineTool.bundled) {
        self.cli = cli
    }

    var summary: String {
        if let failure { return failure }
        guard let status else { return "Tako Server · Stopped" }
        let count = sessions.count == 1 ? "1 session" : "\(sessions.count) sessions"
        return "Tako Server · TRP \(status.version) · PID \(status.pid) · \(count)"
    }


    private func call<T: Decodable>(_ args: [String]) async throws -> T {
        guard let cli else { throw PanelSnapshot.Failure(message: "Missing bundled takoctl") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["--json"] + args
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        let answer = try await PanelLaunch.collect(process, timeout: 10)
        let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: Data(answer.stdout.utf8))
        guard answer.status == 0, let result = envelope?.result else {
            let detail = envelope?.error?.message ?? answer.stderr
            throw PanelSnapshot.Failure(message: detail.isEmpty ? "No response from Tako Server" : String(detail.prefix(240)))
        }
        return result
    }

    func liveSessions() async throws -> [RemoteSession] {
        try await call(["session", "list"])
    }

    func refresh(start: Bool = false) async {
        revision += 1
        let current = revision
        do {
            let hello: Status = try await call(["server", start ? "start" : "status"])
            guard hello.version == 1, hello.runtime else {
                throw PanelSnapshot.Failure(message: "TRP 1 and tako-session are required")
            }
            let rows = try await liveSessions()
            guard current == revision else { return }
            status = hello
            sessions = rows
            failure = nil
        } catch {
            guard current == revision else { return }
            status = nil
            sessions = []
            failure = !start && error.localizedDescription == "broker not running" ? nil : error.localizedDescription
        }
    }

    func resume(in window: NSWindow) {
        Task {
            await refresh(start: true)
            guard window.isVisible else { return }
            let available = sessions.filter { $0.clients == 0 }
            guard !available.isEmpty else {
                await TerminalDialogView.alert(in: window, title: "Local Sessions",
                    message: failure ?? "All local sessions are already open.", theme: nil)
                return
            }
            let menu = resumeMenu(in: window)
            if let anchor = SidebarWorkspaceActions.anchor("SessionSidebarHeaderNewSession", in: window) {
                SidebarWorkspaceActions.popUp(menu, under: anchor)
            } else if let content = window.contentView {
                menu.popUp(positioning: nil, at: CGPoint(x: content.bounds.midX, y: content.bounds.midY), in: content)
            }
        }
    }

    func resumeMenu(in window: NSWindow?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let labels = SessionDisplay.labels(sessions.map(\.name))
        for row in sessions {
            let context = SessionDisplay.context(pid: row.pid, cwd: row.cwd)
            let display = labels[row.name] ?? SessionDisplay.nickname(row.name)
            let title = [row.clients == 0 ? "Resume" : "In use", display, context].filter { !$0.isEmpty }.joined(separator: " · ")
            let item = SidebarMenuAction(title, binding: "") { [weak window] in
                if let window { self.open(row, in: window) }
            }
            item.isEnabled = row.clients == 0
            menu.addItem(item)
        }
        return menu
    }

    private func open(_ row: RemoteSession, in window: NSWindow) {
        guard let cli, let controller = window.windowController as? TerminalController else { return }
        Task {
            do {
                let live: RemoteSession = try await call(["session", "info-live", row.name])
                guard live.pid == row.pid, live.created == row.created, live.clients == 0 else {
                    throw PanelSnapshot.Failure(message: "Session changed or is already attached.")
                }
                guard controller.window === window else { return }
                var config = Tako.SurfaceConfiguration()
                config.localSessionName = row.name
                config.program = [cli, "session", "attach", row.name, "--reconnect"]
                _ = TerminalController.newTab(controller.tako, from: window, withBaseConfig: config)
            } catch {
                await TerminalDialogView.alert(in: window, title: "Tako Server", message: error.localizedDescription, theme: nil)
            }
        }
    }
}
