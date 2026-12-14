// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import ServiceManagement

@MainActor
enum ServerLogin {
    private static var identifier: String {
        (Bundle.main.bundleIdentifier ?? "com.tako-core.terminal") + ".server-menu"
    }
    private static var service: SMAppService { .loginItem(identifier: identifier) }
    private static var helper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Tako Server.app")
    }

    static func launchIfRequested() {
        guard !SessionPlaces.isSelfTest, ProcessInfo.processInfo.environment["TAKO_SESSIONS_HOME"] == nil,
              FileManager.default.fileExists(atPath: helper.path),
              FileManager.default.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask])
                .contains(where: { Bundle.main.bundleURL.path.hasPrefix($0.path + "/") }) else { return }
        enable()
    }

    private static func enable() {
        do {
            let login = service
            // macOS may report .notFound before the first registration.
            let previous = login.status
            if previous != .enabled && previous != .requiresApproval { try login.register() }
            NSLog("Tako Server login status %ld", login.status.rawValue)
            if login.status == .requiresApproval {
                // Respect a system-level opt-out. The current login still needs a broker.
                Task { await LocalSessionServer.shared.refresh(start: true) }
            } else if login.status != .enabled {
                present("macOS could not register Tako Server. Check the installed application.")
            } else {
                if NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty {
                    showMenu()
                } else {
                    Task { await LocalSessionServer.shared.refresh(start: true) }
                }
            }
        } catch {
            NSLog("Tako Server registration failed: %@", String(describing: error))
            present(error.localizedDescription)
        }
    }

    private static func showMenu() {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: helper, configuration: config) { _, error in
            if let error { Task { @MainActor in present(error.localizedDescription) } }
        }
    }

    private static func present(_ message: String) {
        Task {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
                NSLog("Tako Server login: %@", message)
                return
            }
            await TerminalDialogView.alert(in: window, title: "Tako Server", message: message, theme: nil)
        }
    }

}
