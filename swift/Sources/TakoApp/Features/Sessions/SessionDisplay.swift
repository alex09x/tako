// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import Darwin
import Foundation

/// Shared by the GUI and the independent menu bar app. The broker key stays
/// opaque. Never use the displayed name to identify an attachment.
enum SessionDisplay {
    // Keep this order so existing sessions retain their first word.
    private static let names = [
        "Apollo", "Venus", "Mercury", "Saturn", "Titan", "Jupiter", "Neptune", "Pluto",
        "Europa", "Atlas", "Luna", "Triton", "Io", "Dione", "Cosmos", "Helios",
        "Andromeda", "Sirius", "Polaris", "Lyra", "Mars", "Artemis", "Altair", "Draco",
        "Phoenix", "Vega", "Cygnus", "Rigel", "Deneb", "Cassiopeia", "Aries", "Leo",
        "Pegasus", "Gemini", "Hubble", "Kepler", "Galileo", "Voyager", "Orion", "Pioneer",
        "Discovery", "Eclipse", "Satellite", "Rocket", "Comet", "Aurora", "Cosmonaut", "Meteor",
        "Starship", "Space", "Gravity", "Solaris", "Nebula", "Horizon", "Quasar", "Equinox",
        "Nova", "Lander", "Pulsar", "Galaxy", "Cosmodrome", "Shuttle", "Odyssey", "Zenith"
    ]

    static func nickname(_ key: String) -> String {
        guard key.range(of: #"\A(?:(?:pane|task)-[0-9a-fA-F]{32}|shell-[0-9a-fA-F]{8}|run-\d+-\d+)\z"#,
                        options: .regularExpression) != nil else { return key }
        let bits = key.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return names[Int(bits & 63)]
    }

    static func labels(_ keys: [String]) -> [String: String] {
        var result = [String: String]()
        var used = Set(keys.filter { nickname($0) == $0 })
        for key in keys.sorted() {
            let base = nickname(key)
            var label = base
            if base != key {
                var number = 1
                while !used.insert(label).inserted {
                    number += 1
                    label = "\(base) \(number)"
                }
            }
            result[key] = label
        }
        return result
    }

    static func program(_ path: String, script: String? = nil) -> String {
        let executable = (path as NSString).lastPathComponent
        if path.contains("/claude/versions/") { return "Claude Code" }
        let name = executable.lowercased()
        var tool = name
        if ["node", "bun", "deno"].contains(name), let script {
            tool = ((script as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        }
        switch tool {
        case "claude", "claude-code": return "Claude Code"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        case "agy": return "Antigravity"
        case "nvim": return "Neovim"
        case "mc": return "Midnight Commander"
        default: return executable
        }
    }

    static func folder(_ cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "" }
        let path = cwd.hasPrefix("file:") ? URL(string: cwd)?.path ?? "" : cwd
        if path == NSHomeDirectory() { return "~" }
        if path == "/" { return "/" }
        return String((path as NSString).lastPathComponent.prefix(36))
    }

    static func context(pid: Int, cwd: String?) -> String {
        guard let shell = pid_t(exactly: pid), shell > 0,
              let terminal = SessionShell.terminal(ofShell: shell),
              let front = pid_t(exactly: terminal.foregroundPID), front > 0 else { return folder(cwd) }
        var path = [CChar](repeating: 0, count: 4096)
        var executable = ""
        if proc_pidpath(front, &path, UInt32(path.count)) > 0 {
            let binary = String(cString: path)
            let runner = (binary as NSString).lastPathComponent
            let script = ["node", "bun", "deno"].contains(runner)
                ? SessionShell.arguments(ofProcess: front)?.dropFirst().first : nil
            executable = program(binary, script: script)
        }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        var directory = cwd
        if proc_pidinfo(front, PROC_PIDVNODEPATHINFO, 0, &info, size) == size {
            let live = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if !live.isEmpty { directory = live }
        }
        return [folder(directory), executable].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
