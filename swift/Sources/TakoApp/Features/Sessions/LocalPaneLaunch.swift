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

    static func command(_ program: [String], cli: String, id: UUID, environment: [String: String] = [:]) -> [String] {
        // An existing TRP client already represents a session on its own host.
        if program.first == cli {
            let args = program.dropFirst()
            let clients = [["--share-ssh"], ["session", "attach"], ["session", "view"],
                           ["remote", "attach"], ["remote", "view"], ["remote", "run"]]
            if clients.contains(where: { args.starts(with: $0) }) { return program }
        }
        return [cli, "session", "run", task(of: id), SessionJoin.everyKey, "--"] + setting(environment, for: id) + program
    }

    static var available: Bool {
        guard CommandLineTool.bundled != nil else { return false }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        return ["tako-server", "tako-session"].allSatisfy {
            FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent($0).path)
        }
    }

    private static func key(_ id: UUID) -> String {
        id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// The session of a pane, unless somebody has named one.
    static func session(of pane: UUID) -> String { "pane-" + key(pane) }

    /// The session of a program that a pane was opened for.
    static func task(of pane: UUID) -> String { "task-" + key(pane) }

    /// Whether the session was made for a pane, and may be made again.
    static func isPaneSession(_ name: String) -> Bool {
        name.range(of: #"\Apane-[0-9a-f]{32}\z"#, options: .regularExpression) != nil
    }

    /// A session has the environment of its server, and of the client only
    /// what comes with the command. The server also keeps out where takoctl
    /// finds a copy of Tako, as the session may belong to another one. A
    /// program that this copy starts is told, and also in which pane.
    private static func setting(_ variables: [String: String], for pane: UUID) -> [String] {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        var all = Dictionary(uniqueKeysWithValues: TakoPTYEnvironment.terminalIdentity(appVersion: version))
        all["SHELL"] = PTY.loginShell
        all["COLORTERM"] = "truecolor"
        all.merge(variables) { _, given in given }
        all["TAKO_SURFACE_ID"] = pane.uuidString.lowercased()
        all["TAKO_SOCKET"] = ControlCommands.socketPath
        return ["/usr/bin/env"] + all.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    }

    init(id: UUID, saved: String?, cli: String, config: Tako.Config?, join: SessionJoin = .attach,
         only mark: SessionMark? = nil, environment: [String: String] = [:]) {
        let valid = saved.flatMap {
            $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,47}\z"#, options: .regularExpression) != nil ? $0 : nil
        }
        name = valid ?? Self.session(of: id)
        // Only a client that attaches makes a session that is missing, for its
        // own pane or after a relaunch. Whoever has chosen one wants that one.
        guard join == .attach, Self.isPaneSession(name), mark == nil || name == Self.session(of: id) else {
            argv = join.local(name, cli: cli, only: mark)
            return
        }
        let plan = PTY.shellLaunchPlan(config: config)
        let variables = Dictionary(uniqueKeysWithValues: plan.environment).merging(environment) { _, given in given }
        argv = [cli, "__local-pane", name] + Self.setting(variables, for: id) + plan.arguments
    }
}
