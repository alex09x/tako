// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import Foundation

/// Only interactive local shells go through this path. A layout carries the
/// broker key, never executable arguments supplied by a previous process.
struct LocalPaneLaunch {
    let name: String
    let argv: [String]

    // Test hosts have no broker. Never let an isolated UI test reach the user's server.
    static var isolatedTest: Bool {
        let env = ProcessInfo.processInfo.environment
        return SessionPlaces.isSelfTest || NSClassFromString("XCTestCase") != nil ||
            (env["TAKO_SESSIONS_HOME"] != nil && env["TAKO_SERVER_DIR"] == nil)
    }

    static func needsSavedScreen(localName: String?, remote: Bool) -> Bool {
        localName == nil && !remote
    }

    static func command(_ program: [String], cli: String, id: UUID) -> [String] {
        // An existing TRP client already represents a session on its own host.
        if program.first == cli {
            let args = program.dropFirst()
            if args.starts(with: ["session", "attach"]) || args.starts(with: ["--share-ssh"]) ||
                args.starts(with: ["remote", "attach"]) || args.starts(with: ["remote", "run"]) {
                return program
            }
        }
        let key = "task-" + id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return [cli, "session", "run", key, "--"] + program
    }

    static var available: Bool {
        guard CommandLineTool.bundled != nil else { return false }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        return ["tako-server", "tako-session"].allSatisfy {
            FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent($0).path)
        }
    }

    init(id: UUID, saved: String?, cli: String, config: Tako.Config?) {
        let generated = "pane-" + id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let valid = saved.flatMap {
            $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,47}\z"#, options: .regularExpression) != nil ? $0 : nil
        }
        name = valid ?? generated
        if name.range(of: #"\Apane-[0-9a-f]{32}\z"#, options: .regularExpression) == nil {
            argv = [cli, "session", "attach", name, "--reconnect"]
            return
        }
        let plan = PTY.shellLaunchPlan(config: config)
        let variables = plan.environment + TakoPTYEnvironment.terminalIdentity(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        argv = [cli, "__local-pane", name, "/usr/bin/env"] + variables.map { "\($0.0)=\($0.1)" } + plan.arguments
    }
}
