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

/// What a restart of the Mac settles about a session. No process survives
/// it, so a session made before the Mac last started has ended, and its
/// socket file -- which no daemon removes on its way out -- has nothing
/// listening on it. This is the one proof that a session is gone which does
/// not depend on the session answering.
enum SessionBoot {
    /// When this Mac last started, or nil when the kernel does not say.
    static let time: Date? = {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctl(&mib, 2, &value, &size, nil, 0) == 0, value.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(value.tv_sec) + TimeInterval(value.tv_usec) / 1_000_000)
    }()

    /// This start of the Mac's own identifier, which no clock change moves.
    static let session: String? = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: bytes)
        return value.isEmpty ? nil : value
    }()

    /// The session `record` names was made, or found running, before the Mac
    /// last started, so no process of it can still be running. A record
    /// names the start it was made in; older records only say when, and
    /// `createdAt` is taken when a generation is made or adopted.
    static func outlived(_ record: SessionRecord, bootTime: Date? = time, bootSession: String? = session) -> Bool {
        if let made = record.bootSession, let bootSession { return made != bootSession }
        guard let bootTime else { return false }
        return record.createdAt < bootTime
    }

    /// Something listens on the socket `name` in `runtimeID`'s namespace:
    /// direct evidence that the session runs, whatever its record says.
    static func isListening(runtimeID: String, name: String, home: URL) -> Bool {
        guard SessionRuntimeRegistry.isValidID(runtimeID) else { return false }
        let path = home.appendingPathComponent(".tako-sessions", isDirectory: true)
            .appendingPathComponent(runtimeID, isDirectory: true).appendingPathComponent(name).path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return false }
        return !nothingListens(at: path)
    }

    /// The terminal's session is over: made before the Mac last started, and
    /// nothing listens where it would. A judgement by time alone can be wrong
    /// for an older record (a clock stepped forward, a record written by hand);
    /// a session that answers is never replaced.
    static func isOver(_ record: SessionRecord, name: String, home: URL) -> Bool {
        outlived(record) && !isListening(runtimeID: record.runtimeID, name: name, home: home)
    }

    /// The record of the session that takes over from `previous` in the same
    /// terminal: a new generation on `runtimeID`, in the same place. What the
    /// old one ran is not carried over -- nothing of it runs any more.
    static func successor(of previous: SessionRecord, runtimeID: String, now: Date = Date()) -> SessionRecord {
        var record = SessionRecord(id: previous.id, runtimeID: runtimeID, generation: SessionRecord.newGeneration(),
                                   state: .creating, createdAt: now, bootSession: session)
        record.workspaceID = previous.workspaceID
        record.tabIdentifier = previous.tabIdentifier
        record.workingDirectory = previous.workingDirectory
        record.windowTabIdentifiers = previous.windowTabIdentifiers
        return record
    }

    /// A socket file of ours made before the Mac last started, with nothing
    /// listening on it. Both are required: a birth time alone moves with the
    /// clock, and a refused connection alone may be a busy daemon.
    static func isStaleSocket(at path: String, _ info: stat, bootTime: Date? = time) -> Bool {
        guard let bootTime, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { return false }
        let birth = info.st_birthtimespec
        let born = Date(timeIntervalSince1970: TimeInterval(birth.tv_sec) + TimeInterval(birth.tv_nsec) / 1_000_000_000)
        return born < bootTime && nothingListens(at: path)
    }

    /// A connection to `path` is refused outright. Never waits: a listener
    /// that has not accepted yet counts as one.
    static func nothingListens(at path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { return false }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result != 0 && errno == ECONNREFUSED
    }

    /// Removes the socket files named `name` left in the namespaces under
    /// `home` by daemons that ended with the Mac. Only real, private
    /// directories of ours are entered -- never a link -- and anything else
    /// -- a socket made since or still listened on, a regular file, a link --
    /// is left where it is.
    static func removeStaleSockets(named name: String, home: URL, bootTime: Date? = time) {
        let root = home.appendingPathComponent(".tako-sessions", isDirectory: true)
        guard isPrivateDirectory(root.path),
              let namespaces = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for namespace in namespaces where SessionRuntimeRegistry.isValidID(namespace) {
            let directory = root.appendingPathComponent(namespace, isDirectory: true)
            guard isPrivateDirectory(directory.path) else { continue }
            let path = directory.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, isStaleSocket(at: path, info, bootTime: bootTime) else { continue }
            unlink(path)
        }
    }

    /// A real directory (not a link to one), ours, and closed to others.
    static func isPrivateDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
            && info.st_mode & 0o077 == 0
    }
}
