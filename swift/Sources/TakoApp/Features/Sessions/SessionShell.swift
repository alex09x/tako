/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Darwin
import Foundation
import os

/// What runs on a persistent session's terminal. The pty Tako holds is the
/// session client's, so asking it for its foreground answers "the client";
/// the shell runs on a terminal of the session runtime's own. From the
/// shell's pid the kernel tells that terminal and what is in front on it.
enum SessionShell {
    struct Terminal: Equatable {
        /// The process group in front: the running command, or the shell.
        let foregroundPID: Int
        /// `/dev/ttysNNN`.
        let ttyName: String?
    }

    static func terminal(ofShell pid: pid_t) -> Terminal? {
        guard let info = info(ofProcess: pid) else { return nil }
        // A program that Tako Server has started is in the group of the
        // server's own process around it.
        let front = info.e_tpgid, itself = front == info.pbi_pgid
        return Terminal(foregroundPID: front > 0 && !itself ? Int(front) : Int(pid),
                        ttyName: ttyName(device: info.e_tdev))
    }

    /// The program of a session of Tako Server whose first process is `pid`.
    /// `session run` keeps a process of the server around the program, to pass
    /// on how it ends. Nil until that one has started it.
    static func program(ofSession pid: pid_t) -> pid_t? {
        guard arguments(ofProcess: pid)?.dropFirst().first == "__remote_child" else { return pid }
        var children = [pid_t](repeating: 0, count: 4)
        let count = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        return count > 0 ? children[0] : nil
    }

    /// Whether the terminal of the shell takes a line without showing it.
    static func asksForPassword(ofShell pid: pid_t) -> Bool {
        guard let name = terminal(ofShell: pid)?.ttyName else { return false }
        let terminal = open(name, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard terminal >= 0 else { return false }
        defer { close(terminal) }
        return asksForPassword(onTerminal: terminal)
    }

    /// The same for an open terminal: whole lines, and no echo.
    static func asksForPassword(onTerminal descriptor: Int32) -> Bool {
        var attributes = termios()
        guard tcgetattr(descriptor, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ICANON) != 0 && attributes.c_lflag & tcflag_t(ECHO) == 0
    }

    /// The command in front of the shell, as a command line: what a Tako
    /// that restarted under a running `tail -f` or ssh never saw marked.
    /// Nil while the shell itself is in front, or a copy of it that has not
    /// started the command yet or is a subshell.
    static func runningCommand(ofShell pid: pid_t) -> String? {
        guard let front = terminal(ofShell: pid)?.foregroundPID, front != Int(pid),
              let info = info(ofProcess: pid_t(front)), info.pbi_flags & UInt32(PROC_FLAG_EXEC) != 0
        else { return nil }
        return commandLine(ofProcess: pid_t(front))
    }

    private static func info(ofProcess pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// A process's arguments, quoted where the shell would need it.
    static func commandLine(ofProcess pid: pid_t) -> String? {
        guard let arguments = arguments(ofProcess: pid), !arguments.isEmpty else { return nil }
        return arguments.map(quoted).joined(separator: " ")
    }

    /// KERN_PROCARGS2: argc, the executable's path, padding, then argv.
    static func arguments(ofProcess pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    private static func quoted(_ argument: String) -> String {
        let plain = CharacterSet(charactersIn: "@%+=:,./-_~").union(.alphanumerics)
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(plain.contains) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static let ttyNames = OSAllocatedUnfairLock(initialState: [UInt32: String]())

    /// No controlling terminal is NODEV (all bits set). `devname` reads all of
    /// `/dev`, which takes half a millisecond; a terminal keeps its name.
    static func ttyName(device: UInt32) -> String? {
        guard device != UInt32.max else { return nil }
        return ttyNames.withLock { names in
            if let known = names[device] { return known }
            guard let found = devname(dev_t(bitPattern: device), S_IFCHR) else { return nil }
            let text = String(cString: found)
            guard !text.isEmpty, text != "??" else { return nil }
            names[device] = "/dev/" + text
            return names[device]
        }
    }
}
