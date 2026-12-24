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

/// The shell of a pane. With a session the process that Tako has started is
/// only the session's client, and the shell has a terminal of its own.
extension Tako.SurfaceView {
    /// The session of Tako Server on this Mac that the pane shows.
    var sessionOnThisMac: String? { localSessionName ?? taskSessionName }

    /// Whether the shell runs in a session, on this Mac or on another computer.
    var showsSession: Bool { persistence != nil || sessionOnThisMac != nil || remoteSession != nil }

    /// The process in front on the terminal the shell runs on -- the running
    /// command, or the shell itself -- and that terminal. Nil until Tako knows
    /// the shell of a session, and always if that is on another computer.
    var foregroundProcess: (pid: Int, tty: String?)? {
        guard showsSession else {
            guard let pty, let pid = pty.foregroundPID else { return nil }
            return (pid, pty.ttyName)
        }
        guard let sessionShell else { return nil }
        return SessionShell.terminal(ofShell: sessionShell).map { ($0.foregroundPID, $0.ttyName) }
    }

    /// The shell's own process.
    var shellProcessID: Int? {
        showsSession ? sessionShell.map(Int.init) : pty.map { Int($0.child) }
    }

    private var sessionShell: pid_t? {
        if let persistence { return persistence.shellPID }
        return pty?.alive == true ? sessionShellPID : nil
    }

    /// Whether the program in front reads a line without showing it, as `sudo`
    /// reads a password. ssh does so on the pane's own terminal.
    var asksForPassword: Bool {
        currentProcess?.isPasswordMode == true
            || sessionShell.map(SessionShell.asksForPassword(ofShell:)) == true
    }

    /// Asks the runtime which process the session's shell is, once it is
    /// attached. A session reattached may have a command running that
    /// another Tako saw start: `adoptingItsCommand` takes it on.
    func learnShellPID(_ session: SurfaceSession, adoptingItsCommand: Bool = false) {
        guard let runtime = session.guardedRuntime else { return }
        let name = session.name, env = session.environment
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pid = RuntimeCommand.sessionPID(runtime, name: name, environment: env)
            let running = adoptingItsCommand ? pid.flatMap(SessionShell.runningCommand(ofShell:)) : nil
            DispatchQueue.main.async {
                guard let self, self.persistence === session else { return }
                session.shellPID = pid
                if let running { self.adoptRunningCommand(running, quietSince: session.record.quietSince) }
            }
        }
    }

    /// A quiet program -- ssh, `tail -f`, an agent -- runs on as it did
    /// before Tako restarted, and its tab shows it live again, quiet since
    /// `quietSince` -- when the last Tako saw it print -- not since now. A
    /// job is left alone: its clock would start now, not when it did.
    func adoptRunningCommand(_ line: String, quietSince: Date? = nil) {
        guard !isCommandRunning else { return }
        let kind = commandKind(of: line)
        guard kind != .batch else { return }
        crab.isFocused = isBeingLookedAt
        crab.commandStarted(kind: kind, probe: liveProbe(for: line), quietSince: quietSince)
        commandStarted()
        Tako.TabBarController.refreshAll()
    }
}
