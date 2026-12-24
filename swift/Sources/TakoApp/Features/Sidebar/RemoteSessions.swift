// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import SwiftUI
import TakoCoreUI
import TakoRemote

/// Remember addresses, but connect only when the user explicitly selects a host.
@MainActor
final class RemoteSessions: ObservableObject {
    static let shared: RemoteSessions = {
        let store = RemoteSessions(defaults: .tako)
        store.loadServerLayout = { try await SharedLayoutSync.shared.load($0, in: $1) }
        return store
    }()

    var loadServerLayout: (Host, NSWindow) async throws -> Void = { _, _ in }

    struct Host: Hashable, Identifiable {
        let address: String
        let port: String
        var id: String { port.isEmpty ? address : "\(address) · \(port)" }
        var prefix: [String] { port.isEmpty ? [] : ["--ssh-port", port] }

        init?(_ address: String, _ port: String) {
            guard address.utf8.count <= 256, !address.hasPrefix("-"),
                  address.range(of: #"\A(?:[A-Za-z0-9_.-]+@)?(?!-)[A-Za-z0-9_.:-]+\z"#, options: .regularExpression) != nil,
                  port.isEmpty || (port.allSatisfy(\.isNumber) && (UInt16(port) ?? 0) > 0) else { return nil }
            self.address = address
            self.port = UInt16(port).map(String.init) ?? ""
        }
    }

    typealias Row = RemoteSession

    struct Group: Identifiable, Equatable {
        var host: Host
        var id: String { host.id }
        var rows: [Row] = []
        var loading = false
        var failure: String?
        var refreshDelay: Duration { failure == nil ? .seconds(3) : .seconds(15) }
    }

    @Published private(set) var groups: [Group] = []
    private var requests = [Host: Task<Void, Never>]()
    let tool: () -> String?
    let defaults: UserDefaults?
    @Published var saved: [Host] = []
    static let pausedKey = "TakoDisconnectedServers.v1"
    @Published private(set) var paused = Set<Host>()
    private var epochs: [Host: Int] = [:]

    func epoch(_ host: Host) -> Int { epochs[host, default: 0] }

    func pause(_ host: Host, _ value: Bool) {
        if value { paused.insert(host) } else { paused.remove(host) }
        defaults?.set(paused.map(\.destination).sorted(), forKey: Self.pausedKey)
    }
    @Published var bindings = [String: Connection]()
    @Published var collapsed = Set<Host>()
    @Published var creating = Set<Host>()
    @Published var order: [String] = []
    @Published var pending: Set<Host> = []
    @Published var forgetting: Set<Host> = []
    @Published var updating: Set<Host> = []
    /// The hosts whose tools are older than the ones this Tako brings.
    @Published var outdated: [Host: Probe] = [:]
    /// Those that were asked about their tools since they can be reached, and
    /// those that the user did not want to update.
    var probed: Set<Host> = []
    var postponed: Set<Host> = []
    private let interval: (Group) -> Duration

    init(defaults: UserDefaults? = nil, tool: @escaping () -> String? = { CommandLineTool.bundled },
         interval: @escaping (Group) -> Duration = { $0.refreshDelay }) {
        self.tool = tool
        self.defaults = defaults
        self.interval = interval
        paused = Set((defaults?.stringArray(forKey: Self.pausedKey) ?? []).compactMap(Host.parse))
        order = defaults?.stringArray(forKey: "RemoteSidebarOrder") ?? []
        var seen = Set<Host>()
        saved = (defaults?.stringArray(forKey: Self.savedKey) ?? []).compactMap(Host.parse)
            .filter { seen.insert($0).inserted }
    }

    func ensureObserved(_ host: Host) {
        if !groups.contains(where: { $0.host == host }) { observe(host) }
    }

    func observe(_ host: Host) {
        if paused.contains(host) {
            pause(host, false)
            for (key, link) in bindings where key.hasPrefix(host.id + "/") {
                guard let pane = link.pane, pane.pty == nil, pane.remoteSession?.host == host,
                      pane.openWindow != nil else { continue }
                link.wait()
                pane.crab.reconnecting()
            }
        }
        if let index = groups.firstIndex(where: { $0.host == host }) {
            groups[index].failure = nil
        } else {
            groups.append(Group(host: host))
        }
        refresh(host)
    }

    func select(host: String, port: String, surface: Tako.SurfaceView,
                reply: @escaping (Any?, String?) -> Void) {
        guard let host = Host(host, port), let window = surface.window else {
            reply(nil, "Invalid SSH address or port"); return
        }
        Task { @MainActor in
            let choice = await TerminalDialogView.choose(
                in: window, title: "Connect to Tako Server?",
                lines: TUIText.plain("Refresh sessions on \(host.id) over shared SSH until hidden. This starts the installed broker if needed.", width: 52),
                choices: [.init(title: "Cancel", kind: .normal), .init(title: "Connect", kind: .normal)],
                selected: 0, cancelIndex: 0, theme: nil)
            guard choice == 1, surface.window === window else { reply(false, nil); return }
            let connected = await connect(host, in: window)
            reply(connected, nil)
        }
    }

    func hide(_ host: Host) {
        epochs[host, default: 0] += 1
        pause(host, true)
        requests.removeValue(forKey: host)?.cancel()
        for (identity, link) in bindings where identity.hasPrefix(host.id + "/") {
            guard let pane = link.pane else { continue }
            link.pendingRestore = false
            park(pane)
        }
        groups.removeAll { $0.host == host }
    }

    /// Apply one host's response only while that host remains observed.
    func receive(_ next: Group) {
        guard let i = groups.firstIndex(where: { $0.host == next.host }) else { return }
        var snapshot = next
        if snapshot.failure != nil { snapshot.rows = groups[i].rows }
        if groups[i] != snapshot { groups[i] = snapshot }
        resumePending(snapshot)
        if snapshot.failure == nil { lookForUpdate(snapshot.host) } else { probed.remove(snapshot.host) }
    }

    func refresh(_ host: Host, automatic: Bool = false) {
        guard let cli = tool(), let index = groups.firstIndex(where: { $0.host == host }),
              !groups[index].loading else { return }
        requests.removeValue(forKey: host)?.cancel()
        if !automatic { groups[index].loading = true }
        requests[host] = Task {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = RemoteCLI.listArguments(host: host.address)
            var env = ProcessInfo.processInfo.environment
            env["TAKO_REMOTE_PORT"] = host.port.isEmpty ? nil : host.port
            env["TAKO_REMOTE_BATCH"] = "1"
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            var next = Group(host: host)
            do {
                let answer = try await PanelLaunch.collect(process, timeout: 20)
                guard answer.status == 0 else {
                    throw PanelSnapshot.Failure(message: String(answer.stderr.prefix(320)))
                }
                next.rows = try RemoteCLI.sessions(from: Data(answer.stdout.utf8))
            } catch {
                next.failure = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            receive(next)
            do { try await Task.sleep(for: interval(next)) } catch { return }
            guard !Task.isCancelled else { return }
            requests[host] = nil
            refresh(host, automatic: true)
        }
    }

    func open(_ host: Host, row: Row?, as join: SessionJoin = .attach, in window: NSWindow?) {
        guard !paused.contains(host), let window, let controller = window.windowController as? BaseTerminalController,
              let surface = controller.focusedSurface ?? controller.surfaceTree.first else { return }
        if let row {
            attach(host, row, as: join, beside: surface, in: window)
            return
        }
        guard !forgetting.contains(host), creating.insert(host).inserted else { return }
        let generation = epoch(host)
        Task {
            defer { creating.remove(host) }
            do {
                // Omit the program so Tako Server uses the account's login shell.
                let name = "shell-" + UUID().uuidString.prefix(8).lowercased()
                let created = try await run(host, ["remote", "create"], as: Row.self, afterHost: [name],
                                            width: surface.theme.graphemeWidthMethod)
                guard epoch(host) == generation, let i = groups.firstIndex(where: { $0.host == host }) else { return }
                requests.removeValue(forKey: host)?.cancel()
                groups[i].loading = false
                if !groups[i].rows.contains(where: { $0.name == created.name }) {
                    groups[i].rows.append(created)
                }
                collapsed.remove(host)
                refresh(host, automatic: true)
                guard surface.window === window else { return }
                attach(host, created, beside: surface, in: window)
            } catch {
                await TerminalDialogView.alert(in: window, title: "Remote Session",
                                               message: error.localizedDescription, theme: nil)
            }
        }
    }
}
