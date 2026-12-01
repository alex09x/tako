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
import Testing
@testable import Tako

/// After a restart of the Mac a terminal's session is gone and its socket
/// file stays behind. These pin how Tako tells that from a live session.
struct SessionBootTests {
    private func makeHome() throws -> URL {
        let home = URL(fileURLWithPath: "/tmp/tkb-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// A real Unix socket file at `path`, born now, with nothing listening.
    private func leaveSocket(at path: String) throws {
        close(try bound(at: path))
    }

    /// A socket listening at `path` until the returned descriptor is closed.
    private func listening(at path: String) throws -> Int32 {
        let fd = try bound(at: path)
        try #require(listen(fd, 4) == 0)
        return fd
    }

    private func bound(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound != 0 { close(fd) }
        try #require(bound == 0)
        return fd
    }

    private func info(_ path: String) -> stat {
        var info = stat()
        _ = lstat(path, &info)
        return info
    }

    @Test func aSessionMadeBeforeTheMacStartedIsOver() {
        let record = SessionRecord(id: UUID(), runtimeID: "0.1.0-0000000000000000", generation: "g",
                                   state: .detached, createdAt: Date(timeIntervalSince1970: 1_000))
        #expect(SessionBoot.outlived(record, bootTime: Date(timeIntervalSince1970: 2_000)))
        #expect(!SessionBoot.outlived(record, bootTime: Date(timeIntervalSince1970: 500)))
        // Without a boot time nothing is proven.
        #expect(!SessionBoot.outlived(record, bootTime: nil, bootSession: nil))
        // The real boot time and start are known, the time in the past.
        #expect(SessionBoot.time.map { $0 < Date() } == true)
        #expect(SessionBoot.session?.isEmpty == false)
    }

    @Test func aRecordThatNamesItsStartIsJudgedByItNotByTheClock() {
        var record = SessionRecord(id: UUID(), runtimeID: "0.1.0-0000000000000000", generation: "g",
                                   state: .detached, createdAt: Date(timeIntervalSince1970: 1_000))
        record.bootSession = "start-a"
        let afterTheClockWentBack = Date(timeIntervalSince1970: 2_000)
        // Made in this start, though the clock now says before it: running.
        #expect(!SessionBoot.outlived(record, bootTime: afterTheClockWentBack, bootSession: "start-a"))
        // Made in another start: over, whatever the clock says.
        #expect(SessionBoot.outlived(record, bootTime: Date(timeIntervalSince1970: 500), bootSession: "start-b"))
        // This start unknown: the time decides.
        #expect(SessionBoot.outlived(record, bootTime: afterTheClockWentBack, bootSession: nil))
    }

    @Test func aSessionThatAnswersIsNeverOverWhateverItsRecordSays() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runtimeID = "0.8.1-0000000000000000"
        let namespace = try SessionNamespace.open(runtimeID: runtimeID, home: home)
        // A record written by hand, or before a clock step: it claims to predate the boot.
        let old = SessionRecord(id: UUID(), runtimeID: runtimeID, generation: "g", state: .detached,
                                createdAt: Date(timeIntervalSinceReferenceDate: 0))
        let name = SessionNamespace.sessionName(for: old.id)
        #expect(SessionBoot.outlived(old))
        // Nothing where its socket would be: over.
        #expect(!SessionBoot.isListening(runtimeID: runtimeID, name: name, home: home))
        #expect(SessionBoot.isOver(old, name: name, home: home))
        // A socket nobody listens on: still over.
        try leaveSocket(at: namespace.socketPath(for: name))
        #expect(SessionBoot.isOver(old, name: name, home: home))
        try FileManager.default.removeItem(atPath: namespace.socketPath(for: name))
        // Its daemon answers: not over.
        let live = try listening(at: namespace.socketPath(for: name))
        defer { close(live) }
        #expect(SessionBoot.isListening(runtimeID: runtimeID, name: name, home: home))
        #expect(!SessionBoot.isOver(old, name: name, home: home))
        // A record made in this start is never over.
        let recent = SessionRecord(id: UUID(), runtimeID: runtimeID, generation: "g", state: .detached,
                                   createdAt: Date(), bootSession: SessionBoot.session)
        #expect(!SessionBoot.isOver(recent, name: SessionNamespace.sessionName(for: recent.id), home: home))
    }

    @Test func onlyASocketMadeBeforeTheMacStartedWithNothingListeningIsStale() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let socketPath = home.appendingPathComponent("s").path
        try leaveSocket(at: socketPath)
        let filePath = home.appendingPathComponent("f").path
        try Data().write(to: URL(fileURLWithPath: filePath))
        let livePath = home.appendingPathComponent("l").path
        let live = try listening(at: livePath)
        defer { close(live) }
        let before = Date().addingTimeInterval(60)

        #expect(SessionBoot.isStaleSocket(at: socketPath, info(socketPath), bootTime: before))
        #expect(!SessionBoot.isStaleSocket(at: socketPath, info(socketPath), bootTime: Date().addingTimeInterval(-60)))
        #expect(!SessionBoot.isStaleSocket(at: socketPath, info(socketPath), bootTime: nil))
        // A regular file is not a socket, whenever it was made.
        #expect(!SessionBoot.isStaleSocket(at: filePath, info(filePath), bootTime: before))
        // Something listens: not stale, whatever its birth time says.
        #expect(!SessionBoot.nothingListens(at: livePath))
        #expect(!SessionBoot.isStaleSocket(at: livePath, info(livePath), bootTime: before))
    }

    @Test func aStaleSocketNoLongerBlocksTheTerminalsNewSession() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let pane = UUID()
        let namespace = try SessionNamespace.open(runtimeID: "0.8.1-0000000000000000", home: home)
        try leaveSocket(at: namespace.socketPath(for: SessionNamespace.sessionName(for: pane)))

        // Made before the Mac started: not a session.
        #expect(!SessionCollisionGuard.mayContainSession(id: pane, home: home, bootTime: Date().addingTimeInterval(60)))
        // Made since: it may be one.
        #expect(SessionCollisionGuard.mayContainSession(id: pane, home: home, bootTime: Date().addingTimeInterval(-60)))
        #expect(SessionCollisionGuard.mayContainSession(id: pane, home: home, bootTime: nil))

        // Anything that is not a socket still counts, however old.
        let other = UUID()
        try Data().write(to: URL(fileURLWithPath: namespace.socketPath(for: SessionNamespace.sessionName(for: other))))
        #expect(SessionCollisionGuard.mayContainSession(id: other, home: home, bootTime: Date().addingTimeInterval(60)))
    }

    @Test func onlyStaleSocketsOfThatTerminalAreRemoved() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let old = try SessionNamespace.open(runtimeID: "0.8.1-0000000000000000", home: home)
        let current = try SessionNamespace.open(runtimeID: "0.1.0-0000000000000000", home: home)
        let name = SessionNamespace.sessionName(for: UUID())
        let otherName = SessionNamespace.sessionName(for: UUID())
        try leaveSocket(at: old.socketPath(for: name))
        try leaveSocket(at: current.socketPath(for: name))
        try leaveSocket(at: old.socketPath(for: otherName))
        // A namespace that is a link to a directory elsewhere is never entered.
        let elsewhere = try SessionNamespace.open(runtimeID: "0.8.1-2222222222222222", home: try makeHome())
        defer { try? FileManager.default.removeItem(at: elsewhere.directory.deletingLastPathComponent().deletingLastPathComponent()) }
        try leaveSocket(at: elsewhere.socketPath(for: name))
        try FileManager.default.createSymbolicLink(
            atPath: old.directory.deletingLastPathComponent().appendingPathComponent("0.8.1-1111111111111111").path,
            withDestinationPath: elsewhere.directory.path)
        // A namespace whose socket is listened on keeps it.
        let busy = try SessionNamespace.open(runtimeID: "0.8.1-3333333333333333", home: home)
        let live = try listening(at: busy.socketPath(for: name))
        defer { close(live) }

        // Made since the Mac started: kept.
        SessionBoot.removeStaleSockets(named: name, home: home, bootTime: Date().addingTimeInterval(-60))
        #expect(FileManager.default.fileExists(atPath: old.socketPath(for: name)))
        #expect(FileManager.default.fileExists(atPath: current.socketPath(for: name)))

        SessionBoot.removeStaleSockets(named: name, home: home, bootTime: Date().addingTimeInterval(60))
        #expect(!FileManager.default.fileExists(atPath: old.socketPath(for: name)))
        #expect(!FileManager.default.fileExists(atPath: current.socketPath(for: name)))
        // Another terminal's socket, and the namespaces themselves, stay.
        #expect(FileManager.default.fileExists(atPath: old.socketPath(for: otherName)))
        #expect(FileManager.default.fileExists(atPath: old.directory.appendingPathComponent("runtime-id").path))
        #expect(FileManager.default.fileExists(atPath: elsewhere.socketPath(for: name)))
        #expect(FileManager.default.fileExists(atPath: busy.socketPath(for: name)))
    }

    @Test func theNewSessionTakesOverTheRecordOnTheCurrentRuntime() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let records = SessionRecordStore(directory: home.appendingPathComponent("SessionRecords"))
        var previous = SessionRecord(id: UUID(), runtimeID: "0.8.1-0000000000000000", generation: SessionRecord.newGeneration(),
                                     state: .error("the attach client exited without an answer"),
                                     createdAt: Date(timeIntervalSince1970: 1_000))
        previous.workspaceID = UUID()
        previous.tabIdentifier = "tab-1"
        previous.workingDirectory = "/tmp"
        previous.windowTabIdentifiers = ["tab-1", "tab-2"]
        previous.quietSince = Date(timeIntervalSince1970: 1_500)
        try records.write(previous)

        let next = SessionBoot.successor(of: previous, runtimeID: "0.1.0-0000000000000000")
        #expect(next.id == previous.id)
        #expect(next.runtimeID == "0.1.0-0000000000000000")
        #expect(next.generation != previous.generation)
        #expect(next.state == .creating)
        #expect(next.bootSession == SessionBoot.session)
        #expect(!SessionBoot.outlived(next))
        #expect(next.workspaceID == previous.workspaceID && next.tabIdentifier == "tab-1")
        #expect(next.workingDirectory == "/tmp" && next.windowTabIdentifiers == ["tab-1", "tab-2"])
        #expect(next.quietSince == nil)

        // A record that changed since it was read is not replaced.
        var changed = previous
        changed.state = .detached
        #expect(throws: (any Error).self) { try records.recover(next, replacing: changed) }

        try records.recover(next, replacing: previous)
        #expect(records.read(previous.id) == .record(next))
        // The old record is archived, not deleted.
        let history = try FileManager.default.contentsOfDirectory(
            atPath: records.directory.appendingPathComponent("History").path)
        #expect(history.contains { $0.hasPrefix(previous.id.uuidString) })
    }

    @Test func returnCreatesASessionThatNeverStartedAndChecksAnyOther() {
        // Being created, and the runtime has nothing of this generation: it never started.
        #expect(SessionRetry.plan(state: .creating, generation: "g1", running: nil) == .create)
        #expect(SessionRetry.plan(state: .creating, generation: "g1", running: "g0") == .create)
        // Being created, and it did start: connect to it.
        #expect(SessionRetry.plan(state: .creating, generation: "g1", running: "g1") == .reattach)
        // A session that was running is only ever checked again.
        #expect(SessionRetry.plan(state: .attached, generation: "g1", running: nil) == .reattach)
        #expect(SessionRetry.plan(state: .detached, generation: "g1", running: nil) == .reattach)
        #expect(SessionRetry.plan(state: .error("x"), generation: "g1", running: nil) == .reattach)
    }

    @Test func sessionRecoveryDoesNotOfferSessionsTheRestartEnded() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let records = SessionRecordStore(directory: home.appendingPathComponent("SessionRecords"))
        let registry = SessionRuntimeRegistry(root: home.appendingPathComponent("support"))
        let ended = SessionRecord(id: UUID(), runtimeID: "0.8.1-0000000000000000", generation: SessionRecord.newGeneration(),
                                  state: .detached, createdAt: .distantPast)
        let recent = SessionRecord(id: UUID(), runtimeID: "0.8.1-0000000000000000", generation: SessionRecord.newGeneration(),
                                   state: .detached, createdAt: Date())
        try records.write(ended)
        try records.write(recent)
        let found = SessionRecoveryInventory.scan(records: records, registry: registry, guardedRuntime: nil,
                                                  home: home, openIDs: [])
        #expect(found.map(\.id) == [recent.id])
    }
}
