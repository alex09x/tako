// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Security

@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(_ pid: pid_t) -> pid_t

/// The windowless Tako process the session server runs under.
///
/// macOS grants file access to the process responsible for a program. For the
/// server and everything in its sessions that is this process, so they keep
/// the access given to Tako after its windows close. `takoctl` starts it (see
/// `anchor.rs`) and makes it responsible for itself.
enum ServerHost {
    static let argument = "__server-host"

    /// - Parameter broker: The server this process already runs, after it was
    ///   started again from an updated app; 0 when that server has ended.
    static func run(broker: pid_t?) -> Never {
        signal(SIGHUP, SIG_IGN)
        chdir(NSHomeDirectory())
        guard let program = Bundle.main.executableURL?.resolvingSymlinksInPath() else { exit(1) }
        let started = FileVersion(program)
        let signature = Signature.ofRunningApp()
        var server = broker ?? start(program)
        if broker == nil, server == 0 { exit(1) }

        while true {
            poll(nil, 0, server == 0 ? 2_000 : 10_000)
            if server != 0, waitpid(server, nil, WNOHANG) != 0 { server = 0 }
            // Sessions outlive a stopped server and still need this process.
            if server == 0, !isResponsibleForOthers() { exit(0) }
            // macOS no longer recognizes a program whose file was replaced.
            // Running the updated one in place keeps the process id, and with
            // it the responsibility for every session.
            if let now = FileVersion(program), now != started,
               let signature, signature == Signature.ofIntactApp(at: Bundle.main.bundleURL) {
                restart(program, server: server)
            }
        }
    }

    /// The file behind a path: an update puts another one in its place.
    struct FileVersion: Equatable {
        let inode: UInt64
        let modified: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            inode = info.st_ino
            modified = info.st_mtimespec.tv_sec
        }
    }

    /// Whose app it is.
    struct Signature: Equatable {
        let identifier: String?
        let team: String?

        static func ofRunningApp() -> Signature? {
            var code: SecCode?
            var file: SecStaticCode?
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
                  SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return nil }
            return read(file)
        }

        /// Nil for a copy that is still being written.
        static func ofIntactApp(at url: URL) -> Signature? {
            var file: SecStaticCode?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &file) == errSecSuccess, let file,
                  SecStaticCodeCheckValidity(file, [], nil) == errSecSuccess else { return nil }
            return read(file)
        }

        private static func read(_ file: SecStaticCode) -> Signature? {
            var info: CFDictionary?
            let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
            guard SecCodeCopySigningInformation(file, flags, &info) == errSecSuccess,
                  let info = info as? [String: Any] else { return nil }
            return Signature(identifier: info[kSecCodeInfoIdentifier as String] as? String,
                             team: info[kSecCodeInfoTeamIdentifier as String] as? String)
        }
    }

    private static func start(_ program: URL) -> pid_t {
        let tool = program.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Helpers/tako-server").path
        var pid: pid_t = 0
        let status = withArguments([tool, "server", "serve"]) { posix_spawn(&pid, tool, nil, nil, $0, environ) }
        return status == 0 ? pid : 0
    }

    private static func restart(_ program: URL, server: pid_t) {
        _ = withArguments([CommandLine.arguments[0], argument, String(server)]) { execv(program.path, $0) }
    }

    private static func withArguments(
        _ words: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    ) -> Int32 {
        var arguments = words.map { strdup($0) }
        arguments.append(nil)
        defer { arguments.forEach { free($0) } }
        return arguments.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    private static func isResponsibleForOthers() -> Bool {
        let own = getpid()
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        // An unreadable process table is no reason to drop the sessions.
        guard count > 0 else { return true }
        return pids.prefix(Int(count)).contains { $0 > 0 && $0 != own && responsiblePID($0) == own }
    }
}
