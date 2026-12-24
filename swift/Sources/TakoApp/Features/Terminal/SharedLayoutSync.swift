// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import TakoRemote

/// Coalesce layout changes independently per host. Never retry a stale
/// write against a newer revision without first reading the new layout.
@MainActor
final class SharedLayoutSync {
    static let shared = SharedLayoutSync()
    typealias Host = RemoteSessions.Host
    typealias Send = @MainActor (Host?, [String], Data?) async throws -> Data
    struct Reply: Decodable {
        let revision: UInt64
    }
    private struct Envelope: Decodable {
        let result: Reply?
    }
    private var queued: [String: Data] = [:]
    private var sent: [String: Data] = [:]
    private var active = [String: Task<Void, Never>]()
    private var importing = Set<String>()
    private var retry: [String: Date] = [:]
    private var conflicts = Set<String>()
    private var revisions: [String: UInt64] = [:]
    private var members: [String: SharedLayoutMembers] = [:]
    /// Stands in for takoctl in a test.
    private let send: Send?

    init(send: Send? = nil) { self.send = send }

    private func storageKey(_ key: String) -> String { "SharedLayoutRevision/" + key }

    func forget(_ host: Host) {
        let key = host.destination
        queued[key] = nil
        sent[key] = nil
        revisions[key] = nil
        members[key] = nil
        retry[key] = nil
        conflicts.remove(key)
        UserDefaults.tako.removeObject(forKey: storageKey(key))
    }

    func capture(_ journal: LayoutJournal.Journal) {
        guard !LocalPaneLaunch.isolatedTest, !journal.windows.isEmpty else { return }
        var titles: [String: String] = [:]
        for controller in TerminalController.all {
            for pane in controller.surfaceTree {
                titles[pane.id.uuidString] = pane.paneTitleOverride
            }
        }
        let online = RemoteSessions.shared.groups.filter { !$0.loading && $0.failure == nil }
        let styles = SharedAppearance()
        for host in [Host?.none] + online.map({ Optional($0.host) }) {
            let key = host?.destination ?? ""
            guard !importing.contains(key), !conflicts.contains(key), (retry[key] ?? .distantPast) <= Date(),
                  let data = try? SharedLayout.document(journal, host: host, titles: titles, styles: styles) else { continue }
            queue(data, for: host)
        }
    }

    func queue(_ document: Data, for host: Host?) {
        let key = host?.destination ?? ""
        if active[key] != nil { queued[key] = document; return }
        guard sent[key] != document else { return }
        queued[key] = document
        active[key] = Task { await self.publish(key, host: host) }
    }

    private func publish(_ key: String, host: Host?) async {
        let epoch = host.map { RemoteSessions.shared.epoch($0) }
        func current() -> Bool { host.map { RemoteSessions.shared.epoch($0) } == epoch }
        defer { active[key] = nil }
        guard queued[key] != nil else { return }
        do {
            var base: UInt64
            if let revision = revisions[key] { base = revision }
            else {
                let initial = try await request(host, ["get"])
                guard current() else { return }
                base = try JSONDecoder().decode(Envelope.self, from: initial).result?.revision ?? 0
                let known = (UserDefaults.tako.object(forKey: storageKey(key)) as? NSNumber)?.uint64Value
                guard base == 0 || base == known else {
                    conflicts.insert(key)
                    NSLog("Tako: newer server layout preserved. Restore it before editing.")
                    return
                }
                revisions[key] = base
                members[key] = SharedLayoutMembers(answer: initial, remote: host != nil)
            }
            while let document = queued.removeValue(forKey: key) {
                if document == sent[key] { continue }
                let payload: Data
                if host == nil {
                    let sessions = try await LocalSessionServer.shared.liveSessions()
                    payload = try Self.identifyLocalPanes(document, sessions: sessions)
                } else {
                    payload = document
                }
                let whole = try members[key]?.added(to: payload) ?? payload
                let result = try await request(host, ["set", String(base)], input: whole)
                guard current() else { return }
                guard let revision = try JSONDecoder().decode(Envelope.self, from: result).result?.revision,
                      revision == base + 1 else { throw Failure.invalid }
                base = revision
                revisions[key] = revision
                UserDefaults.tako.set(NSNumber(value: revision), forKey: storageKey(key))
                sent[key] = document
            }
        } catch {
            retry[key] = Date().addingTimeInterval(30)
            NSLog("Tako: server layout write deferred (%@)", String(describing: error))
        }
    }

    enum Failure: Error { case invalid, unavailable, conflict, openTabs }

    // Local journals carry only the broker key. Publish the identity that
    // another desktop must match before it may reattach to this PTY.
    static func identifyLocalPanes(_ data: Data, sessions: [RemoteSession]) throws -> Data {
        typealias Object = SharedLayout.Object
        let live = Dictionary(sessions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func identify(_ value: Any) throws -> Any {
            if let array = value as? [Any] { return try array.map(identify) }
            guard var object = value as? Object else { return value }
            if let name = object["session"] as? String {
                guard let row = live[name], let created = row.created, row.pid > 0 else {
                    throw Failure.unavailable
                }
                object["created"] = created
                object["pid"] = row.pid
                return object
            }
            return try object.mapValues(identify)
        }
        return try JSONSerialization.data(withJSONObject: identify(JSONSerialization.jsonObject(with: data)),
                                          options: [.sortedKeys])
    }

    func request(_ host: Host?, _ args: [String], input: Data? = nil) async throws -> Data {
        if let host, RemoteSessions.shared.paused.contains(host) { throw Failure.unavailable }
        if let send { return try await send(host, args, input) }
        guard let cli = CommandLineTool.bundled else { throw Failure.unavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        let route = host.map { ["remote", "layout", $0.address] } ?? ["server", "layout"]
        process.arguments = ["--share-ssh", "--json"] + route + args
        var env = ProcessInfo.processInfo.environment
        env["TAKO_REMOTE_PORT"] = host?.port.isEmpty == false ? host?.port : nil
        env["TAKO_REMOTE_BATCH"] = "1"
        process.environment = env
        var handle: FileHandle?
        defer { try? handle?.close() }
        if let input {
            guard input.count <= 786432 else { throw Failure.invalid }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: file.path, contents: input,
                attributes: [.posixPermissions: 0o600]) else { throw Failure.invalid }
            defer { try? FileManager.default.removeItem(at: file) }
            handle = try FileHandle(forReadingFrom: file)
        }
        process.standardInput = handle ?? FileHandle.nullDevice
        let answer = try await PanelLaunch.collect(process, timeout: 15)
        guard answer.status == 0 else {
            if answer.stdout.contains("layout conflict") {
                conflicts.insert(host?.destination ?? "")
                throw Failure.conflict
            }
            throw Failure.unavailable
        }
        return Data(answer.stdout.utf8)
    }

    func duringImport(_ host: Host, operation: () async throws -> Void) async throws {
        let key = host.destination
        guard importing.insert(key).inserted else { throw Failure.unavailable }
        defer { importing.remove(key) }
        await active[key]?.value
        try await operation()
    }

    func accepted(_ host: Host, revision: UInt64, layout: SharedLayout.Object) {
        let key = host.destination
        revisions[key] = revision
        members[key] = SharedLayoutMembers(of: layout, remote: true)
        sent[key] = nil
        conflicts.remove(key)
        retry[key] = nil
        UserDefaults.tako.set(NSNumber(value: revision), forKey: storageKey(key))
    }
}
