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
    let cli: String?
    private var revision = 0
    @Published private(set) var status: Status?
    @Published private(set) var sessions: [RemoteSession] = []
    @Published private(set) var failure: String?
    private(set) lazy var shells = LocalSessionShells { [weak self] in try await self?.liveSessions() ?? [] }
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

    func info(_ session: String) async throws -> RemoteSession {
        try await call(["session", "info-live", session])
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
            let menu = resumeMenu(in: window)
            guard !menu.items.isEmpty else {
                await TerminalDialogView.alert(in: window, title: "Local Sessions",
                    message: failure ?? "There are no local sessions.", theme: nil)
                return
            }
            // A menu that opens here would keep this task busy until it is
            // closed, and with it the main queue: no terminal would go on.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { Self.open(menu, in: window) }
            }
        }
    }

    private static func open(_ menu: NSMenu, in window: NSWindow) {
        if let anchor = SidebarWorkspaceActions.anchor("SessionSidebarHeaderNewSession", in: window) {
            SidebarWorkspaceActions.popUp(menu, under: anchor)
        } else if let content = window.contentView {
            menu.popUp(positioning: nil, at: CGPoint(x: content.bounds.midX, y: content.bounds.midY), in: content)
        }
    }

    /// First the sessions that nobody has, then those of other clients, then
    /// the ones that a pane here shows already.
    func resumeMenu(in window: NSWindow?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let labels = SessionDisplay.labels(sessions.map(\.name))
        let open = Set(sessions.map(\.name).filter { Self.pane(showing: $0) != nil })
        for (verb, belongs) in [
            ("Resume", { !open.contains($0.name) && $0.clients == 0 }),
            ("In use", { !open.contains($0.name) && $0.clients > 0 }),
            ("Open", { open.contains($0.name) }),
        ] as [(String, (RemoteSession) -> Bool)] {
            for row in sessions where row.exit == nil && belongs(row) {
                let label = labels[row.name] ?? SessionDisplay.nickname(row.name)
                let title = [verb, label, SessionDisplay.context(pid: row.pid, cwd: row.cwd)]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                let item = SidebarMenuAction(title, binding: "") { [weak window] in
                    if let window { self.open(row, named: label, in: window) }
                }
                // The runtime of an older Tako lets go of a session only there.
                item.isEnabled = verb != "In use" || row.sessionId != nil
                menu.addItem(item)
            }
        }
        return menu
    }

    private func open(_ row: RemoteSession, named label: String, in window: NSWindow) {
        if let pane = Self.pane(showing: row.name) {
            ControlLayout.focus(pane)
            // As Return in a pane that has lost its client.
            pane.sessionRetry?()
            return
        }
        guard let controller = window.windowController as? TerminalController else { return }
        func live() async throws -> RemoteSession {
            let live = try await info(row.name)
            guard live.pid == row.pid, live.created == row.created else {
                throw PanelSnapshot.Failure(message: "This session has ended.")
            }
            return live
        }
        Task {
            do {
                let now = try await live()
                guard let mark = SessionMark(now) else {
                    throw PanelSnapshot.Failure(message: "Tako Server does not tell which session this is.")
                }
                var config = Tako.SurfaceConfiguration()
                config.localSessionName = row.name
                config.sessionMark = mark
                if now.clients > 0 {
                    guard let join = await SessionJoin.ask(about: now, named: label, in: window) else { return }
                    // It may have ended since.
                    _ = try await live()
                    config.sessionJoin = join
                }
                guard controller.window === window else { return }
                _ = TerminalController.newTab(controller.tako, from: window, withBaseConfig: config)
            } catch {
                await TerminalDialogView.alert(in: window, title: "Tako Server", message: error.localizedDescription, theme: nil)
            }
        }
    }
}
