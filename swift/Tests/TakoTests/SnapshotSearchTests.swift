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
import TakoCoreUI
import Testing
@testable import Tako

/// Screens that were stored before the patterns for secrets changed.
@MainActor @Suite(.serialized)
struct SnapshotSearchTests {
    @MainActor private final class Fixture {
        let store = SessionSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        let redactor = SessionSnapshotRedactor.shared
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000.25)
        var failures = 0

        init() { redactor.clearPatterns() }

        func close() {
            redactor.clearPatterns()
            try? FileManager.default.removeItem(at: store.directory)
        }

        func screen(_ text: String) -> SessionSnapshot {
            let core = TakoCore(cols: 60, rows: 4)
            core.feed(bytes: Data(text.utf8))
            return SessionSnapshot(savedAt: savedAt, checkpoint: core.checkpoint())
        }

        /// The first lines of the stored screens.
        func texts(_ folder: String = "") throws -> [String] {
            let folder = store.directory.appendingPathComponent(folder)
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            return try files.filter { $0.pathExtension == "snapshot" }.map { file in
                let core = TakoCore(cols: 60, rows: 4)
                try core.checkpointImport(blob: try #require(try SessionSnapshotStore.read(file)).checkpoint)
                return String(core.bufferText().prefix { $0 != "\n" })
            }.sorted()
        }

        var isDone: Bool { FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("Searched").path) }

        func search(_ patterns: String...) -> Task<Void, Never>? {
            redactor.setPatterns(patterns)
            return store.search(for: redactor.current) { _ in self.failures += 1 }
        }

        func save(_ saver: SessionSnapshotSaver) {
            saver.save([], settings: .init(enabled: true, limit: 64 << 20, secureInput: false), asynchronous: true)
        }
    }

    /// The tab of these screens is not open. Nobody saves them again.
    @Test func theyAreSearchedOnceForThePatterns() async throws {
        let fixture = Fixture(), id = UUID()
        defer { fixture.close() }
        let store = fixture.store, saver = SessionSnapshotSaver(store: fixture.store)
        try store.write(fixture.screen("older sk-123"), id: id)
        try store.preservePrevious(id: id)
        try store.write(fixture.screen("sk-456 pw-abc"), id: id)
        fixture.save(saver)
        #expect(!fixture.isDone)

        fixture.redactor.setPatterns(["sk-[0-9]+"])
        fixture.save(saver)
        await waitAsync { fixture.isDone }
        #expect(try fixture.texts() == ["****** pw-abc"] && fixture.texts("History") == ["older ******"])
        #expect(store.read(id: id)?.savedAt == fixture.savedAt)
        let mode = try FileManager.default.attributesOfItem(atPath: store.url(for: id).path)[.posixPermissions]
        #expect((mode as? NSNumber)?.intValue == 0o600)

        // The next launch has the same patterns, and then others.
        #expect(fixture.search("sk-[0-9]+") == nil && fixture.isDone)
        fixture.redactor.setPatterns(["pw-[a-z]+"])
        fixture.save(SessionSnapshotSaver(store: store))
        #expect(!fixture.isDone)
        await waitAsync { fixture.isDone }
        #expect(try fixture.texts() == ["****** ******"])

        // What is stored without patterns was not searched.
        fixture.redactor.clearPatterns()
        fixture.save(SessionSnapshotSaver(store: store))
        #expect(fixture.search() == nil && !fixture.isDone)
        try store.write(fixture.screen("pw-def"), id: id)
        await fixture.search("pw-[a-z]+")?.value
        #expect(try fixture.texts() == ["******"])

        await fixture.search("a\nb")?.value
        #expect(fixture.isDone)
        #expect(fixture.search("a", "b") != nil, "these are two patterns")
    }

    /// Somebody changes the patterns and takes that back before the next
    /// screen is saved.
    @Test(arguments: [[], ["pw-[a-z]+"]])
    func aSearchKeepsItsPatterns(others: [String]) async throws {
        let fixture = Fixture(), id = UUID()
        defer { fixture.close() }
        try fixture.store.write(fixture.screen("sk-123 pw-abc"), id: id)
        let search = try #require(fixture.search("sk-[0-9]+"))
        // It has not read the file yet.
        fixture.redactor.setPatterns(others)
        await search.value
        #expect(try fixture.texts() == ["****** pw-abc"] && fixture.isDone)
        #expect(fixture.search("sk-[0-9]+") == nil && fixture.failures == 0)
    }

    @Test func aScreenThatCannotBeSearchedGoes() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let store = fixture.store
        let ids = (0..<5).map { _ in UUID() }
        try store.write(fixture.screen("sk-1"), id: ids[0])
        // This one was searched before, for other patterns.
        fixture.redactor.setPatterns(["pw-[a-z]+"])
        let nothing = fixture.screen("nothing secret").checkpoint
        let searched = try #require(fixture.redactor.current.redact(checkpoint: nothing))
        try store.write(SessionSnapshot(savedAt: fixture.savedAt, checkpoint: searched), id: ids[4])
        func number() throws -> NSNumber? {
            try FileManager.default.attributesOfItem(atPath: store.url(for: ids[4]).path)[.systemFileNumber] as? NSNumber
        }
        let unchanged = try number()
        try store.write(SessionSnapshot(savedAt: fixture.savedAt, checkpoint: Data("damaged".utf8)), id: ids[1])
        // The rest is not Tako's.
        let foreign = Data("TKS9 sk-1 of another program".utf8)
        try foreign.write(to: store.url(for: ids[2]))
        let folder = store.directory.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let elsewhere = folder.appendingPathComponent("elsewhere.snapshot")
        try SessionSnapshotStore.write(fixture.screen("sk-1"), to: elsewhere)
        let before = try Data(contentsOf: elsewhere)
        try FileManager.default.createSymbolicLink(at: store.url(for: ids[3]), withDestinationURL: elsewhere)
        try FileManager.default.createSymbolicLink(at: store.directory.appendingPathComponent("History"),
                                                   withDestinationURL: folder)

        await fixture.search("sk-[0-9]+")?.value
        #expect(fixture.isDone && fixture.failures == 0)
        #expect(store.read(id: ids[1]) == nil && !FileManager.default.fileExists(atPath: store.url(for: ids[1]).path))
        #expect(try Data(contentsOf: store.url(for: ids[2])) == foreign)
        #expect(try Data(contentsOf: elsewhere) == before)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: store.url(for: ids[3]).path) == elsewhere.path)
        #expect(store.read(id: ids[0]).map { $0.checkpoint != fixture.screen("sk-1").checkpoint } == true)
        #expect(try number() == unchanged, "it is not written for nothing")
    }

    /// Nobody can tell what is in a file or a folder that cannot be read.
    @Test func whatCannotBeReadIsSearchedLater() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        for _ in 0..<3 { try fixture.store.write(fixture.screen("sk-123"), id: UUID()) }
        let folder = fixture.store.directory
        func allow(_ mode: Int, _ file: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let first = try #require(files.first), last = try #require(files.last)
        try fixture.store.preservePrevious(id: try #require(UUID(uuidString: last.deletingPathExtension().lastPathComponent)))
        try allow(0o000, first)
        await fixture.search("sk-[0-9]+")?.value
        try allow(0o600, first)
        #expect(!fixture.isDone && fixture.failures == 1)
        #expect(try fixture.texts() == ["******", "******", "sk-123"], "the others are searched")

        try allow(0o300, folder)
        await fixture.search("sk-[0-9]+")?.value
        try allow(0o700, folder)
        #expect(!fixture.isDone && fixture.failures == 2)

        await fixture.search("sk-[0-9]+")?.value
        #expect(try fixture.isDone && fixture.failures == 2 && fixture.texts() == ["******", "******", "******"])
    }

    @Test func beforeTheFirstScreenThereIsNothingToSearch() {
        let fixture = Fixture()
        defer { fixture.close() }
        #expect(fixture.search("sk-[0-9]+") == nil && fixture.failures == 0)
    }

    @Test func aPaneCanCloseMeanwhile() async throws {
        let fixture = Fixture(), id = UUID()
        defer { fixture.close() }
        try fixture.store.write(fixture.screen("sk-123"), id: id)
        // The search has found the file and gets no thread to read it on.
        for _ in 0..<ProcessInfo.processInfo.activeProcessorCount * 2 {
            Task.detached(priority: .utility) { usleep(20_000) }
        }
        let search = try #require(fixture.search("sk-[0-9]+"))
        await Task.yield()
        fixture.store.remove(id: id)
        await search.value
        #expect(fixture.isDone && fixture.failures == 0)
    }

    @Test func aPaneCanSaveItsScreenMeanwhile() async throws {
        let fixture = Fixture(), id = UUID()
        defer { fixture.close() }
        try fixture.store.write(fixture.screen("older sk-123"), id: id)
        let search = try #require(fixture.search("sk-[0-9]+"))
        // The search is reading the old one.
        await Task.yield()
        try fixture.store.preservePrevious(id: id)
        try fixture.store.write(fixture.screen("newer"), id: id)
        await search.value
        #expect(try fixture.texts() == ["newer"] && fixture.texts("History") == ["older ******"])
        #expect(fixture.isDone)
    }

    @Test func aSearchThatEndsEarlyIsMadeAgain() async throws {
        let fixture = Fixture(), id = UUID()
        defer { fixture.close() }
        try fixture.store.write(fixture.screen("sk-123"), id: id)
        let search = try #require(fixture.search("sk-[0-9]+"))
        await Task.yield()
        search.cancel()
        await search.value
        #expect(try !fixture.isDone && fixture.failures == 0 && fixture.texts() == ["sk-123"])

        // Nothing can be written there.
        let folder = fixture.store.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        await fixture.search("sk-[0-9]+")?.value
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(try !fixture.isDone && fixture.failures == 1 && fixture.texts() == ["sk-123"])

        await fixture.search("sk-[0-9]+")?.value
        #expect(try fixture.isDone && fixture.failures == 1 && fixture.texts() == ["******"])
    }
}
