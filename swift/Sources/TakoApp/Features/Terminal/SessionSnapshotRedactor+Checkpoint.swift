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

extension SessionSnapshotRedactor.Patterns {
    /// The same checkpoint with stars in the place of all text that a pattern
    /// matches. The engine reads and writes its own format and asks for the
    /// matches.
    ///
    /// Nil if nobody can tell what is secret in it: the data is damaged, or
    /// the search is not done after `timeout` seconds.
    func redact(checkpoint: Data, timeout: TimeInterval = 10) -> Data? {
        guard !regexes.isEmpty else { return checkpoint }
        let matches = PatternMatches(regexes, timeout: timeout)
        let redacted = try? redactCheckpoint(blob: checkpoint, finder: matches)
        return matches.areComplete ? redacted : nil
    }
}

/// Finds the patterns in the texts of one checkpoint, on one thread.
private final class PatternMatches: SecretFinder, @unchecked Sendable {
    private let regexes: [NSRegularExpression]
    private let deadline: ContinuousClock.Instant
    private(set) var areComplete = true

    init(_ regexes: [NSRegularExpression], timeout: TimeInterval) {
        self.regexes = regexes
        deadline = .now + .seconds(timeout)
    }

    func find(text: String) -> [FfiTextRange] {
        var found: [FfiTextRange] = []
        let whole = NSRange(text.startIndex..., in: text)
        for regex in regexes where areComplete {
            regex.enumerateMatches(in: text, options: [.reportProgress, .reportCompletion], range: whole) { match, flags, stop in
                if let range = match?.range {
                    found.append(.init(start: UInt32(range.lowerBound), end: UInt32(range.upperBound)))
                }
                // The search gives up by itself when it needs too much memory,
                // which a very long line can bring about.
                if flags.contains(.internalError) || .now >= deadline {
                    areComplete = false
                    stop.pointee = true
                }
            }
        }
        return found
    }
}
