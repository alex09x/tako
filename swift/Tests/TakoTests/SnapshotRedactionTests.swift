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
import TakoCoreUI
import Testing
@testable import Tako

/// What a saved screen keeps of the text that `snapshot-redact-pattern` hides.
@MainActor @Suite(.serialized)
struct SnapshotRedactionTests {
    private static let key = "sk-1234567890"

    private func redactor(_ patterns: String...) throws -> SessionSnapshotRedactor.Patterns {
        let redactor = SessionSnapshotRedactor()
        for pattern in patterns { try #require(try redactor.addPattern(pattern)) }
        return redactor.current
    }

    private func terminal(_ output: String, columns: UInt32 = 40) -> TakoCore {
        let core = TakoCore(cols: columns, rows: 6)
        core.feed(bytes: Data(output.utf8))
        return core
    }

    private func restored(_ checkpoint: Data?) throws -> TakoCore {
        let core = TakoCore(cols: 40, rows: 6)
        try core.checkpointImport(blob: try #require(checkpoint))
        return core
    }

    /// The first line is wrapped inside of the key. An image, the state of a
    /// program or a command in the same terminal changes nothing about it.
    @Test(arguments: [
        "",
        "\u{1b}_Ga=T,f=24,s=1,v=1;AAAA\u{1b}\\",
        "\u{1b}]7501;state=working:id=a\u{7}",
        "\u{1b}]133;C;cmdline=echo%20sk-1234567890\u{7}",
        "\u{1b}]2;echo sk-1234567890\u{7}",
    ])
    func aKeyIsHiddenWhateverElseTheTerminalHas(_ other: String) throws {
        let core = terminal(String(repeating: "x", count: 34) + " \(Self.key) end\r\n" + other)
        let redacted = try #require(try redactor("sk-[0-9]+").redact(checkpoint: core.checkpoint()))
        let restored = try restored(redacted)

        let hidden = { (text: String) in text.replacingOccurrences(of: Self.key, with: "*************") }
        #expect(core.getLine(row: 1).hasPrefix("34567890 end"))
        #expect(restored.getLine(row: 0).hasSuffix(" *****") && restored.getLine(row: 1).hasPrefix("******** end"))
        #expect(restored.bufferText() == hidden(core.bufferText()) && restored.title() == hidden(core.title()))
        #expect(redacted.range(of: Data(Self.key.utf8)) == nil)
        #expect(restored.programStatusSnapshot().effective == core.programStatusSnapshot().effective)
    }

    /// A pattern can name the end of a line or the space after a word.
    @Test(arguments: ["sk-[0-9]+$", "sk-[0-9]+\\s", "^sk-.*", "sk-\\d+(?=\\s|$)"])
    func aKeyAtTheEndOfItsLineIsFound(_ pattern: String) throws {
        let checkpoint = terminal("\(Self.key)\r\nnext").checkpoint()
        let redacted = try redactor(pattern).redact(checkpoint: checkpoint)
        #expect(try restored(redacted).bufferText().hasPrefix("*************\nnext\n"))
    }

    @Test func whatNoPatternMatchesStays() throws {
        let core = terminal(Self.key), checkpoint = core.checkpoint()
        #expect(try redactor().redact(checkpoint: checkpoint) == checkpoint)
        let redacted = try redactor("ab+", "sk-[a-z]+").redact(checkpoint: checkpoint)
        #expect(try restored(redacted).bufferText() == core.bufferText())
    }

    /// Where nobody can tell what is secret there is no checkpoint at all.
    @Test func whatCannotBeSearchedIsNotKept() throws {
        let checkpoint = terminal("no key").checkpoint()
        let redactor = try redactor("sk-[0-9]+")
        #expect(redactor.redact(checkpoint: checkpoint) != nil)
        #expect(redactor.redact(checkpoint: checkpoint, timeout: 0) == nil)
        #expect(redactor.redact(checkpoint: checkpoint.dropLast()) == nil)
        #expect(redactor.redact(checkpoint: Data("something else".utf8)) == nil)

        // Foundation gives up on this one and tells it only when asked.
        let endless = terminal(Self.key + String(repeating: "0", count: 600_000), columns: 1000).checkpoint()
        #expect(try self.redactor("sk-[0-9]{8,}").redact(checkpoint: endless) == nil)
        #expect(redactor.redact(checkpoint: endless) != nil)
    }

    private func store() -> SessionSnapshotStore {
        SessionSnapshotStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    /// A pane whose program says nothing: what it shows is what the test wrote.
    private func pane(_ output: String, columns: UInt32 = 80) -> Tako.SurfaceView {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/cat"]
        let pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        pane.core.resize(cols: columns, rows: 24)
        pane.core.feed(bytes: Data(output.utf8))
        return pane
    }

    private func savedText(_ store: SessionSnapshotStore, _ pane: Tako.SurfaceView) throws -> String? {
        try store.read(id: pane.id).map { try restored($0.checkpoint).bufferText() }
    }

    private let settings = SessionSnapshotSaver.Settings(enabled: true, limit: 64 << 20, secureInput: false)

    @Test(arguments: [false, true])
    func aScreenIsSavedAgainWhenThePatternsChange(asynchronous: Bool) async throws {
        let store = store(), pane = pane("the key \(Self.key)\r\n")
        let redactor = SessionSnapshotRedactor.shared
        defer {
            redactor.clearPatterns()
            pane.close()
            try? FileManager.default.removeItem(at: store.directory)
        }
        redactor.clearPatterns()
        let saver = SessionSnapshotSaver(store: store)
        saver.save([pane], settings: settings, asynchronous: asynchronous)
        await waitAsync { store.read(id: pane.id) != nil }
        #expect(try savedText(store, pane)?.contains(Self.key) == true)

        try redactor.addPattern("sk-[0-9]+")
        saver.save([pane], settings: settings, asynchronous: asynchronous)
        await waitAsync { (try? savedText(store, pane)?.contains(Self.key)) == false }
        #expect(try savedText(store, pane)?.contains("the key *************") == true)
    }

    /// A screen is searched a little later, on another thread. By then the
    /// patterns can be others, for good or for a moment.
    @Test(arguments: [false, true])
    func aScreenIsSavedWithThePatternsOfItsMoment(forGood: Bool) async throws {
        let store = store()
        // The first one keeps the thread busy, and the other one waits.
        let long = String(repeating: String(repeating: "x", count: 79) + "\r\n", count: 9000)
        let panes = [pane(long), pane("the key \(Self.key)\r\n")]
        let redactor = SessionSnapshotRedactor.shared
        defer {
            redactor.clearPatterns()
            for pane in panes { pane.close() }
            try? FileManager.default.removeItem(at: store.directory)
        }
        redactor.setPatterns(["sk-[0-9]+"])
        let saver = SessionSnapshotSaver(store: store)
        saver.save(panes, settings: settings, asynchronous: true)
        redactor.setPatterns(["the"])
        // Nothing is written as long as this thread is busy.
        usleep(700_000)
        if !forGood { redactor.setPatterns(["sk-[0-9]+"]) }
        await waitAsync(timeout: forGood ? 0.5 : 4) { store.read(id: panes[1].id) != nil }
        guard forGood else {
            #expect(try savedText(store, panes[1])?.contains("the key *************") == true)
            return
        }
        #expect(store.read(id: panes[1].id) == nil, "it would show what is to be hidden now")
        saver.save(panes, settings: settings, asynchronous: true)
        await waitAsync { store.read(id: panes[1].id) != nil }
        #expect(try savedText(store, panes[1])?.contains("*** key \(Self.key)") == true)
    }

    @Test(arguments: [false, true])
    func aScreenThatCannotBeSearchedLeavesNoFile(asynchronous: Bool) async throws {
        let store = store()
        let pane = pane(Self.key + String(repeating: "0", count: 600_000), columns: 1000)
        let redactor = SessionSnapshotRedactor.shared
        defer {
            redactor.clearPatterns()
            pane.close()
            try? FileManager.default.removeItem(at: store.directory)
        }
        redactor.setPatterns(["sk-[0-9]{8,}"])
        try store.write(SessionSnapshot(savedAt: Date(), checkpoint: terminal("the last launch").checkpoint()), id: pane.id)
        let saver = SessionSnapshotSaver(store: store)
        var failures = 0
        saver.onSaveFailure = { _ in failures += 1 }
        saver.save([pane], settings: settings, asynchronous: asynchronous)
        await waitAsync { store.read(id: pane.id) == nil }
        #expect(store.read(id: pane.id) == nil && failures == 0)
        let history = store.directory.appendingPathComponent("History")
        let kept = try FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)
        let older = try kept.map { try restored(try #require(try SessionSnapshotStore.read($0)).checkpoint).bufferText() }
        #expect(older.count == 1 && older[0].hasPrefix("the last launch\n"))

        // Nobody tries it again before there is something new to save.
        try store.write(SessionSnapshot(savedAt: Date(), checkpoint: Data("a mark".utf8)), id: pane.id)
        saver.save([pane], settings: settings, asynchronous: asynchronous)
        try await Task.sleep(for: .milliseconds(asynchronous ? 700 : 0))
        #expect(store.read(id: pane.id) != nil)
    }
}
