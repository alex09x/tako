/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import CryptoKit
import Foundation

/// The screens that were stored before the patterns for secrets changed, or by
/// an older Tako, which did not find every secret.
extension SessionSnapshotStore {
    /// Tells for which patterns everything here was searched.
    private var mark: URL { directory.appendingPathComponent("Searched") }

    /// Hides what the patterns match in every stored screen. Nil if that was
    /// done before, or if there are no patterns or screens.
    @MainActor
    func search(for patterns: SessionSnapshotRedactor.Patterns,
                failed: @escaping @MainActor (Error) -> Void) -> Task<Void, Never>? {
        // The number changes with the way to search.
        let digest = SHA256.hash(data: Data((["1"] + patterns.texts).joined(separator: "\0").utf8))
        let done = Data(digest.map { String(format: "%02x", $0) }.joined().utf8)
        guard (try? Data(contentsOf: mark)) != done else { return nil }
        try? FileManager.default.removeItem(at: mark)
        guard !patterns.texts.isEmpty, FileManager.default.fileExists(atPath: directory.path) else { return nil }
        return Task {
            do {
                var problem = try await hide(patterns, inAllOf: directory)
                // Only now: a pane that saves its screen for the first time
                // puts the one from before into the history.
                let history = directory.appendingPathComponent("History", isDirectory: true)
                if Self.isOwnedHistory(history) {
                    problem = try await hide(patterns, inAllOf: history) ?? problem
                }
                if let problem { throw problem }
                try? done.write(to: mark, options: .atomic)
            } catch is CancellationError {
            } catch {
                failed(error)
            }
        }
    }

    /// Returns what went wrong with one of them. The others are searched.
    @MainActor
    private func hide(_ patterns: SessionSnapshotRedactor.Patterns, inAllOf folder: URL) async throws -> Error? {
        var problem: Error?
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "snapshot" {
            do {
                try await hide(patterns, in: file)
            } catch CocoaError.fileReadNoSuchFile {
                // Its pane is closed by now.
            } catch let error where !(error is CancellationError) {
                problem = error
            }
        }
        return problem
    }

    /// A screen that cannot be searched goes, as it does when it is saved.
    @MainActor
    private func hide(_ patterns: SessionSnapshotRedactor.Patterns, in file: URL) async throws {
        guard let number = Self.number(of: file) else { return }
        let found = try await Task.detached(priority: .utility) { () -> (stored: SessionSnapshot, redacted: Data?)? in
            guard let stored = try Self.read(file) else { return nil }
            return (stored, patterns.redact(checkpoint: stored.checkpoint))
        }.value
        try Task.checkCancellation()
        // Its pane may have saved another screen by now, or be closed.
        guard let found, found.redacted != found.stored.checkpoint, Self.number(of: file) == number else { return }
        if let checkpoint = found.redacted {
            try Self.write(SessionSnapshot(savedAt: found.stored.savedAt, checkpoint: checkpoint), to: file)
        } else {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// A file that is written again gets another one. Nil for a link.
    private static func number(of file: URL) -> ino_t? {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return nil }
        return info.st_ino
    }
}
