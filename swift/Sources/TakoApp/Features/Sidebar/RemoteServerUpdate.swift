/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import AppKit

/// The tools that an older Tako has installed on a host stay there until the
/// user wants newer ones.
extension RemoteSessions {
    /// What `takoctl server probe` tells about the tools of a host.
    struct Probe: Decodable, Equatable {
        let target: String
        let installed: Bool
        /// Tools before 0.4 do not tell it.
        let version: String?
        let availableVersion: String
        /// Whether the tools there are older than the ones this Tako brings.
        let outdated: Bool
    }

    @discardableResult
    func probe(_ host: Host) async throws -> Probe {
        probed.insert(host)
        let before = (epoch(host), outdated[host])
        let probe = try await run(host, ["server", "probe"], as: Probe.self)
        // Not if the host was updated or given up in the meantime.
        if before == (epoch(host), outdated[host]), !updating.contains(host) {
            outdated[host] = probe.outdated ? probe : nil
        }
        return probe
    }

    /// Looks once after each launch and each outage, for the menu. A failure
    /// says nothing that the list of sessions does not show.
    func lookForUpdate(_ host: Host) {
        guard probed.insert(host).inserted else { return }
        Task { _ = try? await probe(host) }
    }

    /// Updates the tools there if they are older and `confirm` agrees. Returns
    /// what is left to do for the user.
    func update(_ host: Host, confirm: (Probe) async -> Bool) async throws -> String? {
        guard let probe = outdated[host], !updating.contains(host) else { return nil }
        let agrees = await confirm(probe)
        // Another window may have been faster, or the host is forgotten.
        guard outdated[host] == probe else { return nil }
        guard agrees else {
            postponed.insert(host)
            return nil
        }
        guard updating.insert(host).inserted else { return nil }
        defer { updating.remove(host) }
        struct Updated: Decodable { let server: String }
        let done = try await run(host, ["server", "update"], as: Updated.self, timeout: 180)
        outdated[host] = nil
        refresh(host, automatic: true)
        guard done.server == "other" else { return nil }
        return "The server that runs there belongs to a Tako app. Update that app too."
    }

    func offerUpdate(_ host: Host, in window: NSWindow) async {
        guard window.isVisible else { return }
        let title: String, message: String
        do {
            let left = try await update(host) { probe in
                var text = "\(host.id) · \(probe.target)\nThis host has an older Tako Server. Tako Server \(probe.availableVersion) replaces it in ~/.local/bin. Sessions keep running, and open terminals reconnect by themselves."
                if probe.version == nil {
                    text += " Sessions from before the update cannot be watched or taken over."
                }
                return await TerminalDialogView.choose(in: window, title: "Update Tako Server?",
                    lines: TUIText.plain(text, width: 52),
                    choices: [.init(title: "Not Now", kind: .normal), .init(title: "Update", kind: .primary)],
                    selected: 0, cancelIndex: 0, theme: nil) == 1
            }
            guard let left else { return }
            (title, message) = ("Tako Server is updated", left)
        } catch {
            (title, message) = ("Cannot update \(host.id)", error.localizedDescription)
        }
        guard window.isVisible else { return }
        await TerminalDialogView.alert(in: window, title: title, message: message, theme: nil)
    }

    func promptUpdate(_ host: Host, in window: NSWindow?) {
        guard let window else { return }
        Task { @MainActor in await offerUpdate(host, in: window) }
    }
}
