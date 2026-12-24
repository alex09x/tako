/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Foundation
import Testing
@testable import Tako

/// What a program in a local session is told. The session has the environment
/// of its server, so everything else comes with the command.
@MainActor @Suite(.serialized)
struct LocalPaneLaunchTests {
    private let cli = "/client"

    /// Runs the part of the command that the session runs, with `env` as the
    /// program, in an environment as empty as the server's may be.
    private func told(_ argv: [String]) throws -> [String: String] {
        let start = try #require(argv.firstIndex(of: "/usr/bin/env"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: argv[start])
        process.arguments = Array(argv[(start + 1)...])
        process.environment = ["TAKO_SOCKET": "", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\0").map {
            $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        }
        return Dictionary(lines.map { ($0[0], $0.count > 1 ? $0[1] : "") }) { $1 }
    }

    private func served<T>(_ body: () throws -> T) rethrows -> T {
        let previous = ControlCommands.socketPath
        ControlCommands.socketPath = "/tmp/tako control.sock"
        defer { ControlCommands.socketPath = previous }
        return try body()
    }

    @Test func aProgramHasTheVariablesOfItsPane() throws {
        let id = UUID()
        let given = ["PATH": "/opt/tools:/usr/bin", "NOTE": "two words = \"one\" value\nand a line",
                     "TERM_PROGRAM": "other", "TAKO_SOCKET": "/elsewhere", "TAKO_SURFACE_ID": "another"]
        let argv = served {
            LocalPaneLaunch.command(["/usr/bin/env", "-0"], cli: cli, id: id, environment: given)
        }
        #expect(Array(argv.prefix(6)) == [cli, "session", "run", LocalPaneLaunch.task(of: id), "--no-detach-key", "--"])
        let env = try told(argv)
        #expect(env["PATH"] == "/opt/tools:/usr/bin")
        #expect(env["NOTE"] == given["NOTE"])
        #expect(env["TERM_PROGRAM"] == "other")
        #expect(env["COLORTERM"] == "truecolor")
        #expect(env["SHELL"] == PTY.loginShell)
        // takoctl in the program finds this copy of Tako and this pane,
        // whatever a layout says.
        #expect(env["TAKO_SOCKET"] == "/tmp/tako control.sock")
        #expect(env["TAKO_SURFACE_ID"] == id.uuidString.lowercased())
    }

    @Test func aShellHasTheVariablesOfItsPane() throws {
        let id = UUID()
        let plan = served {
            LocalPaneLaunch(id: id, saved: nil, cli: cli, config: nil, environment: ["TAKO_QUICK_TERMINAL": "1"])
        }
        #expect(Array(plan.argv.prefix(3)) == [cli, "__local-pane", plan.name])
        let shell = PTY.shellLaunchPlan(config: nil)
        #expect(Array(plan.argv.suffix(shell.arguments.count)) == shell.arguments)
        let env = try told(Array(plan.argv.dropLast(shell.arguments.count)) + ["/usr/bin/env", "-0"])
        #expect(env["TAKO_QUICK_TERMINAL"] == "1")
        #expect(env["TAKO_SOCKET"] == "/tmp/tako control.sock")
        #expect(env["TAKO_SURFACE_ID"] == id.uuidString.lowercased())
        #expect(env["TERM_PROGRAM"] == TakoPTYEnvironment.terminalIdentity(appVersion: nil).first {
            $0.0 == "TERM_PROGRAM"
        }?.1)
        for (key, value) in shell.environment { #expect(env[key] == value) }
    }

    @Test func aClientOfASessionIsNotPutIntoAnotherOne() {
        for args in [["session", "attach", "work"], ["session", "view", "work"], ["remote", "view", "host", "work"],
                     ["remote", "attach", "host", "work"], ["remote", "run", "host", "--", "make"],
                     ["--share-ssh", "--ssh-port", "2222", "remote", "view", "host", "work"]] {
            #expect(LocalPaneLaunch.command([cli] + args, cli: cli, id: UUID()) == [cli] + args)
        }
        for program in [[cli, "session", "list"], ["/other", "session", "view", "work"], [cli]] {
            #expect(LocalPaneLaunch.command(program, cli: cli, id: UUID()).starts(with: [cli, "session", "run"]))
        }
    }

    @Test func onlyAnAttachingClientMakesASession() throws {
        let id = UUID()
        let name = LocalPaneLaunch.session(of: id)
        #expect(LocalPaneLaunch.isPaneSession(name) && !LocalPaneLaunch.isPaneSession(name + "0"))
        #expect(!LocalPaneLaunch.isPaneSession(LocalPaneLaunch.task(of: id)))
        func argv(_ join: SessionJoin, saved: String? = nil) -> [String] {
            LocalPaneLaunch(id: id, saved: saved, cli: cli, config: nil, join: join).argv
        }
        #expect(argv(.attach)[1] == "__local-pane")
        for (saved, session) in [(nil, name), ("work", "work")] as [(String?, String)] {
            for join in [SessionJoin.takeOver, .watch] {
                #expect(argv(join, saved: saved) == join.local(session, cli: cli))
            }
        }

        let mark = try #require(SessionMark(pid: 42, created: 100))
        func bound(_ join: SessionJoin, saved: String?) -> [String] {
            LocalPaneLaunch(id: id, saved: saved, cli: cli, config: nil, join: join, only: mark).argv
        }
        for join in [SessionJoin.attach, .takeOver, .watch] {
            #expect(bound(join, saved: "work") == join.local("work", cli: cli, only: mark))
        }
        #expect(bound(.takeOver, saved: nil).contains("42@100"))
        #expect(bound(.attach, saved: nil) == argv(.attach), "that one can be a new session")
        // The session of another pane is made anew only if nobody has chosen it.
        let other = LocalPaneLaunch.session(of: UUID())
        #expect(bound(.attach, saved: other) == SessionJoin.attach.local(other, cli: cli, only: mark))
        #expect(argv(.attach, saved: other).starts(with: [cli, "__local-pane", other]))
    }
}
