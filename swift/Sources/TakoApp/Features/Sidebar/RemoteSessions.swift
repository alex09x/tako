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
    static let shared = RemoteSessions(defaults: .tako)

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
    @Published var pending: Set<Host> = []
    private let interval: (Group) -> Duration

    init(defaults: UserDefaults? = nil, tool: @escaping () -> String? = { CommandLineTool.bundled },
         interval: @escaping (Group) -> Duration = { $0.refreshDelay }) {
        self.tool = tool
        self.defaults = defaults
        self.interval = interval
        var seen = Set<Host>()
        saved = (defaults?.stringArray(forKey: Self.savedKey) ?? []).compactMap(Host.parse)
            .filter { seen.insert($0).inserted }
    }

    func observe(_ host: Host) {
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
            let connected = await connect(host, in: window, newShell: false)
            reply(connected, nil)
        }
    }

    func hide(_ host: Host) {
        requests.removeValue(forKey: host)?.cancel()
        groups.removeAll { $0.host == host }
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
            guard !Task.isCancelled, let i = groups.firstIndex(where: { $0.host == host }) else { return }
            if groups[i] != next { groups[i] = next }
            do { try await Task.sleep(for: interval(next)) } catch { return }
            guard !Task.isCancelled else { return }
            requests[host] = nil
            refresh(host, automatic: true)
        }
    }

    func open(_ host: Host, row: Row?, in window: NSWindow?) {
        guard groups.contains(where: { $0.host == host && $0.failure == nil }) else { return }
        guard let cli = CommandLineTool.bundled,
              let controller = window?.windowController as? BaseTerminalController,
              let surface = controller.focusedSurface ?? controller.surfaceTree.first else { return }
        let args = row.map { ["attach", host.address, $0.name, "--reconnect"] } ?? ["run", host.address, "--", "/bin/sh", "-l"]
        let argv = [cli, "--share-ssh"] + host.prefix + ["remote"] + args
        do { _ = try ControlLayout.newTab(beside: surface, args: ["argv": .array(argv.map(JSON.string))]) }
        catch {
            guard let window else { return }
            Task { await TerminalDialogView.alert(in: window, title: "Remote Session",
                                                   message: error.localizedDescription, theme: nil) }
        }
    }
}

struct RemoteSessionRows: View {
    let window: NSWindow?
    @ObservedObject private var store = RemoteSessions.shared
    @State private var collapsed = Set<RemoteSessions.Host>()

    private var listHeight: CGFloat {
        var height = 12 + 28 * (store.disconnected.count + store.pending.count)
        for group in store.groups {
            height += collapsed.contains(group.host) ? 28 : 52 + group.rows.count * 24
        }
        return min(200, CGFloat(height))
    }

    var body: some View {
        if !store.groups.isEmpty || !store.saved.isEmpty || !store.pending.isEmpty {
            HStack {
                Text("REMOTE SERVERS").font(.system(size: 10, weight: .semibold, design: .monospaced))
                Spacer()
                Button { store.prompt(in: window) } label: { Image(systemName: "plus") }
                    .help("Add Remote Server").accessibilityLabel("Add Remote Server")
            }.foregroundStyle(.secondary).buttonStyle(.plain).padding(.horizontal, 12).padding(.top, 8)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.disconnected) { host in
                        Button { store.start(host, in: window) } label: {
                            HStack {
                                Image(systemName: "network")
                                Text(host.id).lineLimit(1)
                                Spacer()
                                Text("Connect")
                            }
                        }
                    }
                    ForEach(store.pending.sorted(by: { $0.id < $1.id })) { host in
                        Text("Checking \(host.id)…").foregroundStyle(.secondary).lineLimit(1)
                    }
                    ForEach(store.groups) { group in server(group) }
                }.padding(10)
            }
            .font(.system(size: 11, design: .monospaced)).buttonStyle(.plain)
            .frame(height: listHeight)
            Divider()
        }
    }

    @ViewBuilder private func server(_ group: RemoteSessions.Group) -> some View {
        let host = group.host
        HStack {
            Button {
                if !collapsed.insert(host).inserted { collapsed.remove(host) }
            } label: {
                HStack {
                    Image(systemName: collapsed.contains(host) ? "chevron.right" : "chevron.down")
                    Text(host.id).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text("\(group.rows.count)").foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { store.refresh(host) } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh remote sessions").disabled(group.loading)
            Button { store.open(host, row: nil, in: window) } label: { Image(systemName: "plus") }
                .help("New remote shell").disabled(group.loading || group.failure != nil)
            Button { store.hide(host) } label: { Image(systemName: "xmark") }
                .help("Disconnect and keep sessions running")
        }
        if !collapsed.contains(host) {
            if group.loading {
                Text("Connecting…").foregroundStyle(.secondary)
            } else if let error = group.failure {
                Button("Offline · Check server") { store.start(host, in: window) }
                    .help(error).foregroundStyle(.orange)
            } else if group.rows.isEmpty {
                Text("No remote sessions").foregroundStyle(.secondary)
            }
            ForEach(group.rows) { row in session(row, host: host) }
        }
    }

    private func session(_ row: RemoteSession, host: RemoteSessions.Host) -> some View {
        Button { store.open(host, row: row, in: window) } label: {
            HStack {
                Image(systemName: "terminal")
                Text(row.name).lineLimit(1)
                Spacer()
                if let progress = row.signal?.progress, let n = Int(progress) {
                    Text("\(n)%").foregroundStyle(.orange)
                }
                Text(row.signal?.status ?? (row.clients > 0 ? "Attached" : "PID \(row.pid)"))
                    .foregroundStyle(.secondary).lineLimit(1)
            }.contentShape(Rectangle())
        }.help("Attach to \(row.name) on \(host.id)").disabled(row.clients > 0)
    }
}
