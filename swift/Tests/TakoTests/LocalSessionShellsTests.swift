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
import TakoRemote
import Testing
@testable import Tako

/// The shell of a pane that shows a session of Tako Server. In these tests the
/// client in the pane is `cat`, and the session's terminal belongs to the test.
@MainActor @Suite(.serialized)
struct LocalSessionShellsTests {
    private struct Unavailable: Error {}

    private func pane(_ session: String? = "work") -> Tako.SurfaceView {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/cat"]
        let pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        pane.localSessionName = session
        return pane
    }

    private func terminal(_ program: String..., in directory: URL? = nil) throws -> PTY {
        try #require(PTY(cols: 80, rows: 24, workingDirectory: directory?.path, program: program))
    }

    private func shells(_ rows: @escaping @MainActor () throws -> [RemoteSession]) -> LocalSessionShells {
        LocalSessionShells(pauses: [.milliseconds(60), .milliseconds(60), .milliseconds(60)]) { try rows() }
    }

    private func inTree(_ pane: Tako.SurfaceView) -> [String: JSON]? {
        let shown = ControlCommands.Pane(surface: pane, windowID: "w", tabID: "t", stableTabID: "t")
        return ControlCommands.tree([shown], active: nil)["windows"]?.array?.first?.object?["tabs"]?
            .array?.first?.object?["panes"]?.array?.first?.object
    }

    @Test func aPaneHasTheShellOfItsSessionAndNotTheClient() async throws {
        let shell = try terminal("/bin/cat")
        let pane = pane()
        defer { shell.terminate(); pane.close() }
        // Nobody knows the shell yet, and the client is none.
        #expect(pane.shellProcessID == nil && pane.foregroundProcess == nil)
        #expect(inTree(pane)?["pid"] == .null && inTree(pane)?["tty"] == .null)
        #expect(inTree(pane)?["persistentSession"] == .bool(true))

        let shells = shells { [try sessionRow("other", pid: 1), try sessionRow(pid: Int(shell.child))] }
        shells.find(for: pane)
        await waitAsync { pane.shellProcessID != nil }
        withExtendedLifetime(shells) {}
        #expect(pane.shellProcessID == Int(shell.child))
        #expect(inTree(pane)?["pid"] == .number(Double(shell.child)))
        #expect(inTree(pane)?["tty"]?.string == shell.ttyName && shell.ttyName != pane.pty?.ttyName)

        // The program of a layout or of `takoctl run` has a session as well.
        pane.localSessionName = nil
        pane.taskSessionName = "work"
        #expect(pane.shellProcessID == Int(shell.child))
        // Without one the pane's process is the shell, and one on another
        // computer has no number here.
        pane.taskSessionName = nil
        #expect(pane.shellProcessID == pane.pty.map { Int($0.child) })
        #expect(inTree(pane)?["persistentSession"] == .bool(false))
        let host = try #require(RemoteSessions.Host("box.invalid", ""))
        let remote = self.pane(nil)
        defer { remote.close() }
        remote.remoteSession = RemotePaneIdentity(host: host, row: try sessionRow())
        #expect(remote.foregroundProcess == nil && remote.shellProcessID == nil)
        #expect(inTree(remote)?["persistentSession"] == .bool(true))
    }

    @Test func theShellGoesWithTheClient() async throws {
        let shell = try terminal("/bin/cat")
        let pane = pane()
        defer { shell.terminate(); pane.close() }
        let shells = shells { [try sessionRow(pid: Int(shell.child))] }
        shells.find(for: pane)
        await waitAsync { pane.shellProcessID != nil }
        #expect(pane.shellProcessID != nil)
        pane.sessionClientLost(retry: nil)
        #expect(pane.sessionShellPID == nil && pane.shellProcessID == nil)

        // A client that has ended before the answer leaves nothing behind.
        pane.runSessionClient(["/bin/cat"], as: .attach)
        shells.find(for: pane)
        pane.sessionClientLost(retry: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(pane.sessionShellPID == nil)

        // The next one looks again.
        pane.runSessionClient(["/bin/cat"], as: .attach)
        shells.find(for: pane)
        await waitAsync { pane.shellProcessID != nil }
        #expect(pane.shellProcessID == Int(shell.child))
        pane.pty?.terminate()
        await waitAsync { pane.shellProcessID == nil }
        #expect(pane.shellProcessID == nil && pane.foregroundProcess == nil)
    }

    /// The server is slow, and another pane starts while it answers.
    @Test func aLateAnswerLeavesTheNextSearchAlone() async throws {
        let shell = try terminal("/bin/cat")
        let gone = pane("gone"), pane = pane()
        defer { shell.terminate(); gone.close(); pane.close() }
        var looks = 0
        let shells = LocalSessionShells(pauses: [.milliseconds(400)]) {
            looks += 1
            if looks == 1 {
                await withCheckedContinuation { answer in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { answer.resume() }
                }
            }
            return [try sessionRow(pid: Int(shell.child))]
        }
        shells.find(for: gone)
        await waitAsync { looks == 1 }
        shells.find(for: pane)
        await waitAsync { pane.sessionShellPID != nil }
        #expect(pane.sessionShellPID == shell.child && looks == 2)
        withExtendedLifetime(shells) {}
    }

    @Test func panesThatStartTogetherShareALook() async throws {
        let shell = try terminal("/bin/cat")
        let panes = (0..<3).map { pane("work\($0)") }
        defer { shell.terminate(); panes.forEach { $0.close() } }
        /// Which panes have their shell when somebody looks again.
        var found: [[Bool]] = []
        let shells = shells {
            found.append(panes.map { $0.sessionShellPID == shell.child })
            let look = found.count
            // The server starts, and the last session is there after the others.
            guard look > 1 else { throw Unavailable() }
            return try (0..<look).map { try sessionRow("work\($0)", pid: Int(shell.child), ended: look == 2 && $0 == 1) }
        }
        panes.forEach { shells.find(for: $0) }
        await waitAsync { panes[2].sessionShellPID != nil }
        #expect(panes.allSatisfy { $0.sessionShellPID == shell.child })
        #expect(found == [[false, false, false], [false, false, false], [true, false, false]],
                "after the second look one has ended, and one is not there")
        withExtendedLifetime(shells) {}
    }

    @Test func nobodyLooksWithoutNeed() async throws {
        let shell = try terminal("/bin/cat")
        let found = pane(), plain = pane(nil), lost = pane("gone")
        defer { shell.terminate(); [found, plain, lost].forEach { $0.close() } }
        var looks = 0
        let shells = shells { looks += 1; return [try sessionRow(pid: Int(shell.child))] }
        shells.find(for: plain)
        try await Task.sleep(for: .milliseconds(200))
        #expect(looks == 0, "a pane without a session")
        shells.find(for: found)
        try await Task.sleep(for: .milliseconds(400))
        #expect(looks == 1 && found.sessionShellPID == shell.child)
        shells.find(for: lost)
        try await Task.sleep(for: .milliseconds(600))
        #expect(looks == 4 && lost.sessionShellPID == nil, "three looks, and no more")
        shells.find(for: found)
        try await Task.sleep(for: .milliseconds(400))
        #expect(looks == 5, "nor for the lost one with the next")
        withExtendedLifetime(shells) {}
    }

    /// `tail -f` was there before the client, as after a restart of Tako.
    private func adopted(age: TimeInterval, status: Tako.PaneStatus? = nil) async throws -> Tako.LiveActivity? {
        let shell = try terminal("/bin/sh", "-i")
        let pane = pane()
        defer { shell.terminate(); pane.close() }
        shell.write(Array("tail -f /dev/null\r".utf8))
        await waitAsync { SessionShell.runningCommand(ofShell: shell.child) != nil }
        try #require(SessionShell.runningCommand(ofShell: shell.child) == "tail -f /dev/null")
        if let status { pane.crab.setStatus(status, text: nil) }
        let row = try sessionRow(pid: Int(shell.child), created: Int(Date().timeIntervalSince1970 - age))
        let shells = shells { [row] }
        shells.find(for: pane)
        await waitAsync { pane.shellProcessID != nil }
        withExtendedLifetime(shells) {}
        await waitAsync(timeout: 0.5) { pane.crab.live != nil }
        #expect(pane.shellProcessID == Int(shell.child))
        #expect(status == nil || pane.crab.paneStatus == status)
        return pane.crab.live
    }

    @Test func aCommandFromBeforeTheClientIsShownLive() async throws {
        #expect(try await adopted(age: 60)?.program == "tail")
        #expect(try await adopted(age: 0) == nil, "its start will be marked")
        #expect(try await adopted(age: 60, status: .needsApproval) == nil, "the program's own status stays")
    }

    @Test func aPasswordPromptInASessionIsSeen() async throws {
        let pane = pane()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { pane.close(); try? FileManager.default.removeItem(at: directory) }
        for (mode, asks) in [("-echo", true), ("echo", false), ("raw -echo", false)] {
            let shell = try terminal("/bin/sh", "-c", "stty \(mode); touch ready; cat", in: directory)
            defer { shell.terminate() }
            let ready = directory.appendingPathComponent("ready")
            await waitAsync { FileManager.default.fileExists(atPath: ready.path) }
            try FileManager.default.removeItem(at: ready)
            #expect(!pane.isSecureInput)
            pane.sessionShellPID = shell.child
            #expect(pane.isSecureInput == asks, "stty \(mode)")
            pane.sessionShellPID = nil
        }
        #expect(!SessionShell.asksForPassword(ofShell: 999_999))
    }

    private func echo(_ on: Bool, on terminal: PTY) throws {
        var modes = termios()
        try #require(tcgetattr(terminal.master, &modes) == 0)
        modes.c_lflag = on ? modes.c_lflag | tcflag_t(ECHO) : modes.c_lflag & ~tcflag_t(ECHO)
        try #require(tcsetattr(terminal.master, TCSANOW, &modes) == 0)
    }

    /// ssh asks on the pane's own terminal, before it shows the session.
    @Test func aPasswordPromptOfTheClientIsSeen() throws {
        for session in [nil, "work"] {
            let pane = pane(session)
            defer { pane.close() }
            #expect(!pane.isSecureInput)
            try echo(false, on: try #require(pane.pty))
            #expect(pane.isSecureInput)
        }
    }

    /// Focus comes and goes while `sudo` asks. Its prompt ends without a word,
    /// so nothing of it may stay in the app's secure input.
    @Test func aPasswordPromptLeavesNoSecureInputBehind() async throws {
        let shell = try terminal("/bin/cat")
        let pane = pane()
        let id = ObjectIdentifier(pane)
        defer { shell.terminate(); pane.isSecureInputMode = false; pane.close() }
        /// What macOS is told after each step, nil without secure input.
        func moveFocus() -> [Bool?] {
            [{ pane.focusDidChange(true) }, { pane.focusDidChange(false) },
             { pane.didGainSurfaceFocus(flushTitle: false) }, { pane.didLoseSurfaceFocus() }].map { step in
                step()
                return SecureInput.shared.scoped[id]
            }
        }
        pane.sessionShellPID = shell.child
        try echo(false, on: shell)
        #expect(SecureInput.shared.isSecure(for: pane))
        #expect(moveFocus() == [nil, nil, nil, nil])
        try echo(true, on: shell)
        #expect(!SecureInput.shared.isSecure(for: pane))
        // What somebody has turned on stays until it is turned off.
        pane.isSecureInputMode = true
        #expect(moveFocus() == [true, false, true, false])
        pane.isSecureInputMode = false
        #expect(!SecureInput.shared.isSecure(for: pane))
    }

    @Test func theProgramIsTheChildOfTheServersProcess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Started like the process that the server keeps around a program.
        try "while [ ! -f go ]; do :; done\n/bin/sleep 60\nexit 1\n".write(
            to: directory.appendingPathComponent("__remote_child"), atomically: true, encoding: .utf8)
        let server = try terminal("/bin/sh", "__remote_child", "gate", in: directory)
        let pane = pane()
        defer { server.terminate(); pane.close() }
        #expect(SessionShell.program(ofSession: server.child) == nil, "not started yet")
        let shells = shells { [try sessionRow(pid: Int(server.child))] }
        shells.find(for: pane)
        try await Task.sleep(for: .milliseconds(90))
        #expect(pane.sessionShellPID == nil)
        try Data().write(to: directory.appendingPathComponent("go"))
        await waitAsync { pane.sessionShellPID != nil }
        let program = try #require(pane.sessionShellPID)
        #expect(program != server.child && SessionShell.commandLine(ofProcess: program) == "/bin/sleep 60")
        // Both are in one group, and the program is what is in front.
        #expect(pane.foregroundProcess?.pid == Int(program) && pane.foregroundProcess?.tty == server.ttyName)
        #expect(SessionShell.runningCommand(ofShell: program) == nil)
        #expect(SessionShell.program(ofSession: program) == program)
    }
}
