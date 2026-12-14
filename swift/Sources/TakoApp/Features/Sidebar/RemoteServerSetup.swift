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

    func forget(_ host: Host) {
        hide(host)
        saved.removeAll { $0 == host }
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
        if targets.isEmpty {
            menu.addItem(SidebarMenuAction("New Remote Session…", binding: "") { [weak self, weak window] in
                self?.prompt(in: window, newShell: true)
            })
            return
        }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for host in targets {
            let item = SidebarMenuAction(host.id, binding: "") { [weak self, weak window] in
                self?.start(host, in: window, newShell: true)
            }
            item.isEnabled = !pending.contains(host)
            submenu.addItem(item)
        }
        let new = NSMenuItem(title: "New Remote Session", action: nil, keyEquivalent: "")
        new.submenu = submenu
        menu.addItem(new)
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
            actions.addItem(SidebarMenuAction("Forget Server", binding: "") { [weak self] in self?.forget(host) })
            server.submenu = actions
            server.isEnabled = !pending.contains(host)
            options.addItem(server)
        }
        manage.submenu = options
        menu.addItem(manage)
    }

    func prompt(in window: NSWindow?, newShell: Bool = false) {
        guard let window else { return }
        Task { @MainActor in
            guard let input = await TerminalDialogView.askText(
                in: window, title: newShell ? "New Remote Session" : "Add Remote Server",
                label: "SSH host or alias", value: "", hint: "build-mac or user@host:2222 · Uses SSH keys",
                confirm: "Connect", theme: nil) else { return }
            guard let host = Host.parse(input) else {
                await TerminalDialogView.alert(in: window, title: "Invalid SSH address",
                    message: "Enter an SSH alias or user@host with an optional port from 1 to 65535.", theme: nil)
                return
            }
            _ = await connect(host, in: window, newShell: newShell)
        }
    }

    func start(_ host: Host, in window: NSWindow?, newShell: Bool = false) {
        guard let window else { return }
        Task { @MainActor in _ = await connect(host, in: window, newShell: newShell) }
    }

    func connect(_ host: Host, in window: NSWindow, newShell: Bool) async -> Bool {
        guard pending.insert(host).inserted else { return false }
        defer { pending.remove(host) }
        do {
            let ready = try await prepare(host) { target, version in
                guard window.isVisible else { return false }
                let message = "\(host.id) · \(target)\nTako Remote requires Tako Server \(version). Install tako and tako-session in ~/.local/bin on this host? No administrator access is needed."
                return await TerminalDialogView.choose(in: window, title: "Install Tako Server?",
                    lines: TUIText.plain(message, width: 52),
                    choices: [.init(title: "Cancel", kind: .normal), .init(title: "Install", kind: .primary)],
                    selected: 0, cancelIndex: 0, theme: nil) == 1
            }
            guard ready, window.isVisible else { return false }
            remember(host)
            observe(host)
            if newShell { open(host, row: nil, in: window) }
            return true
        } catch {
            if window.isVisible {
                await TerminalDialogView.alert(in: window, title: "Cannot connect to \(host.id)",
                    message: error.localizedDescription + "\nCheck SSH access and the host key in SSH Manager.", theme: nil)
            }
            return false
        }
    }

    func prepare(_ host: Host, confirm: (String, String) async -> Bool) async throws -> Bool {
        struct Probe: Decodable { let installed: Bool; let target: String; let version: String }
        struct Status: Decodable { let runtime: Bool; let version: Int }
        let check = try await run(host, ["server", "probe"], as: Probe.self)
        if !check.installed {
            guard await confirm(check.target, check.version) else { return false }
            struct Installed: Decodable { let target: String }
            _ = try await run(host, ["server", "install"], as: Installed.self, timeout: 120)
        }
        let status = try await run(host, ["remote", "status"], as: Status.self)
        guard status.runtime, status.version == 1 else {
            throw PanelSnapshot.Failure(message: "Tako Server needs a working session runtime and TRP 1.")
        }
        return true
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let result: T?
        let error: Failure?
    }

    private func run<T: Decodable>(_ host: Host, _ args: [String], as: T.Type, timeout: Int = 20) async throws -> T {
        guard let cli = tool() else { throw PanelSnapshot.Failure(message: "Missing bundled takoctl.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["--share-ssh", "--json"] + args + [host.address]
        var env = ProcessInfo.processInfo.environment
        env["TAKO_REMOTE_PORT"] = host.port.isEmpty ? nil : host.port
        env["TAKO_REMOTE_BATCH"] = "1"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let response = try await PanelLaunch.collect(process, timeout: timeout)
        let decoded = try? JSONDecoder().decode(Envelope<T>.self, from: Data(response.stdout.utf8))
        guard response.status == 0, let value = decoded?.result else {
            let detail = decoded?.error?.message ?? response.stderr
            throw PanelSnapshot.Failure(message: detail.isEmpty ? "No response from Tako Server." : String(detail.prefix(320)))
        }
        return value
    }
}
