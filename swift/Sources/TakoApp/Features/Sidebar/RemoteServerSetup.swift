// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit
import TakoCoreUI

extension RemoteSessions.Host {
    var destination: String {
        guard !port.isEmpty else { return address }
        let pieces = address.split(separator: "@")
        let user = pieces.count == 2 ? "\(pieces[0])@" : ""
        let name = String(pieces.last ?? "")
        return user + (name.contains(":") ? "[\(name)]" : name) + ":" + port
    }

    static func parse(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let raw = parts.last, !raw.isEmpty else { return nil }
        let prefix = parts.count == 2 ? "\(parts[0])@" : ""
        if raw.first == "[", let end = raw.firstIndex(of: "]") {
            let address = raw[raw.index(after: raw.startIndex)..<end]
            let tail = raw[raw.index(after: end)...]
            guard address.contains(":"), tail.isEmpty || (tail.first == ":" && tail.count > 1) else { return nil }
            return Self(prefix + address, String(tail.dropFirst()))
        }
        let pieces = raw.split(separator: ":", omittingEmptySubsequences: false)
        if pieces.count == 2 {
            guard !pieces[0].isEmpty, !pieces[1].isEmpty else { return nil }
            return Self(prefix + pieces[0], String(pieces[1]))
        }
        return Self(text, "")
    }
}

extension RemoteSessions {
    static let savedKey = "TakoRemoteHosts.v1"

    var disconnected: [Host] {
        saved.filter { host in !pending.contains(host) && !groups.contains { $0.host == host } }
    }

    func remember(_ host: Host) {
        if !saved.contains(host) { saved.append(host) }
        defaults?.set(saved.map(\.destination), forKey: Self.savedKey)
    }

    func addMenuItems(to menu: NSMenu, in window: NSWindow?) {
        menu.addItem(.separator())
        let add = SidebarMenuAction("Add Remote Server…", binding: "") { [weak self, weak window] in
            self?.prompt(in: window)
        }
        add.identifier = .init("AddRemoteServer")
        menu.addItem(add)
        let targets = saved + groups.map(\.host).filter { !saved.contains($0) }
        guard !targets.isEmpty else { return }
        let manage = NSMenuItem(title: "Manage Servers", action: nil, keyEquivalent: "")
        let options = NSMenu()
        options.autoenablesItems = false
        for host in targets {
            let server = NSMenuItem(title: host.id, action: nil, keyEquivalent: "")
            let actions = NSMenu()
            actions.autoenablesItems = false
            let active = groups.contains { $0.host == host }
            actions.addItem(SidebarMenuAction(active ? "Disconnect" : "Connect", binding: "") { [weak self, weak window] in
                if active { self?.hide(host) } else { self?.start(host, in: window) }
            })
            if outdated[host] != nil {
                actions.addItem(SidebarMenuAction("Update Tako Server…", binding: "") { [weak self, weak window] in
                    self?.promptUpdate(host, in: window)
                })
            }
            actions.addItem(SidebarMenuAction("Forget Server…", binding: "") { [weak self, weak window] in
                self?.promptForget(host, in: window)
            })
            server.submenu = actions
            server.isEnabled = !isBusy(host)
            options.addItem(server)
        }
        manage.submenu = options
        menu.addItem(manage)
    }

    func isBusy(_ host: Host) -> Bool {
        [pending, creating, forgetting, updating].contains { $0.contains(host) }
    }

    func prompt(in window: NSWindow?) {
        guard let window else { return }
        Task { @MainActor in
            guard let input = await TerminalDialogView.askText(
                in: window, title: "Add Remote Server",
                label: "SSH host or alias", value: "", hint: "build-mac or user@host:2222 · Uses SSH keys",
                confirm: "Connect", theme: nil) else { return }
            guard let host = Host.parse(input) else {
                await TerminalDialogView.alert(in: window, title: "Invalid SSH address",
                    message: "Enter an SSH alias or user@host with an optional port from 1 to 65535.", theme: nil)
                return
            }
            _ = await connect(host, in: window)
        }
    }

    func start(_ host: Host, in window: NSWindow?) {
        guard let window else { return }
        Task { @MainActor in _ = await connect(host, in: window) }
    }

    func connect(_ host: Host, in window: NSWindow) async -> Bool {
        guard !forgetting.contains(host), !updating.contains(host), pending.insert(host).inserted else { return false }
        let generation = epoch(host)
        defer { pending.remove(host) }
        do {
            let ready = try await prepare(host) { target, version in
                guard window.isVisible else { return false }
                let message = "\(host.id) · \(target)\nTako Remote requires Tako Server \(version). Install tako and tako-session in ~/.local/bin on this host? No administrator access is needed."
                return await TerminalDialogView.choose(in: window, title: "Install Tako Server?",
                    lines: TUIText.plain(message, width: 52),
                    choices: [.init(title: "Cancel", kind: .normal), .init(title: "Install", kind: .primary)],
                    selected: 0, cancelIndex: 0, theme: nil) == 1
            } update: {
                if !postponed.contains(host) { await offerUpdate(host, in: window) }
                return window.isVisible && epoch(host) == generation
            }
            guard ready, window.isVisible, epoch(host) == generation else { return false }
            await beginConnection(host, in: window)
            return epoch(host) == generation
        } catch {
            if window.isVisible {
                await TerminalDialogView.alert(in: window, title: "Cannot connect to \(host.id)",
                    message: error.localizedDescription + "\nCheck SSH access and the host key in SSH Manager.", theme: nil)
            }
            return false
        }
    }

    /// Only an explicit connection may open server windows. A periodic
    /// refresh must never reopen a pane the user has just detached.
    func beginConnection(_ host: Host, in window: NSWindow) async {
        remember(host)
        observe(host)
        let hasPanes = bindings.values.contains { link in
            link.pane.map { $0.remoteSession?.host == host && $0.openWindow != nil } ?? false
        }
        guard !hasPanes else { return }
        // A fresh or older broker can legitimately have no layout.
        do { try await loadServerLayout(host, window) }
        catch SharedLayoutSync.Failure.openTabs { return }
        catch { NSLog("Tako: server layout unavailable, keeping session list") }
    }

    /// Tools that are there can be too old for this Tako, so `update` comes
    /// before their check. It says whether to go on.
    func prepare(_ host: Host, confirm: (String, String) async -> Bool,
                 update: () async -> Bool = { true }) async throws -> Bool {
        struct Status: Decodable { let runtime: Bool; let version: Int }
        let check = try await probe(host)
        if check.installed {
            guard await update() else { return false }
        } else {
            guard await confirm(check.target, check.availableVersion) else { return false }
            struct Installed: Decodable { let target: String }
            _ = try await run(host, ["server", "install"], as: Installed.self, timeout: 120)
        }
        let status = try await run(host, ["remote", "status"], as: Status.self)
        guard status.runtime, status.version == 1 else {
            throw PanelSnapshot.Failure(message: "Update tako and tako-session in ~/.local/bin on this host. Tako requires TRP 1 and a working runtime.")
        }
        return true
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let result: T?
        let error: Failure?
    }

    /// `width` is how the panes place characters that are made of several. A
    /// session that is made here does the same.
    func run<T: Decodable>(_ host: Host, _ args: [String], as: T.Type, timeout: Int = 20,
                           afterHost: [String] = [], input: Data? = nil,
                           width: FfiGraphemeWidthMethod = .unicode) async throws -> T {
        guard let cli = tool() else { throw PanelSnapshot.Failure(message: "Missing bundled takoctl.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["--share-ssh", "--json"] + args + [host.address] + afterHost
        var env = ProcessInfo.processInfo.environment
        env["TAKO_REMOTE_PORT"] = host.port.isEmpty ? nil : host.port
        env["TAKO_REMOTE_BATCH"] = "1"
        env[TakoPTYEnvironment.graphemeWidth] = width == .legacy ? "legacy" : nil
        process.environment = env
        var handle: FileHandle?
        defer { try? handle?.close() }
        if let input {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try input.write(to: url, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: url) }
            handle = try FileHandle(forReadingFrom: url)
        }
        process.standardInput = handle ?? FileHandle.nullDevice
        let response = try await PanelLaunch.collect(process, timeout: timeout)
        let decoded = try? JSONDecoder().decode(Envelope<T>.self, from: Data(response.stdout.utf8))
        guard response.status == 0, let value = decoded?.result else {
            let detail = decoded?.error?.message ?? response.stderr
            throw PanelSnapshot.Failure(message: detail.isEmpty ? "No response from Tako Server." : String(detail.prefix(320)))
        }
        return value
    }
}
