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

/// What a config key takes and what it is when the file does not set it.
/// The table is in ConfigKeySpec+Table.swift; `takoctl config list`, the
/// check of a loaded file and docs/configuration.md all follow it.
struct ConfigKeySpec {
    enum Form {
        case bool(anyCase: Bool = false)
        /// One of these words.
        case words([String], anyCase: Bool = false)
        /// A comma list of these words, each also with `no-` in front.
        case toggles([String])
        case number(ClosedRange<Double>)
        case whole(ClosedRange<Int>)
        /// Greater than zero.
        case positive
        case color
        /// Anything else a function can judge; the text completes "expected …".
        case checked(String, (String) -> Bool)
        /// Any text.
        case text
    }

    /// The value when the file does not set the key.
    enum Fallback {
        case value(String)
        /// No single value: what happens instead.
        case note(String)
    }

    let key: String
    let form: Form
    let fallback: Fallback

    /// Why Tako cannot use `value`, or nil. An empty value is an unset one.
    func problem(_ value: String) -> String? {
        guard !value.isEmpty, !form.accepts(value) else { return nil }
        return "\(key): expected \(form.expected), found `\(value)`"
    }
}

extension ConfigKeySpec.Form {
    func accepts(_ value: String) -> Bool {
        switch self {
        case .bool(let anyCase):
            return Self.contains(["true", "false"], value, anyCase)
        case .words(let words, let anyCase):
            return Self.contains(words, value, anyCase)
        case .toggles(let words):
            return value.split(separator: ",").allSatisfy {
                let word = $0.trimmingCharacters(in: .whitespaces).lowercased()
                return words.contains(word.hasPrefix("no-") ? String(word.dropFirst(3)) : word)
            }
        case .number(let range):
            return Double(value).map { $0.isFinite && range.contains($0) } ?? false
        case .whole(let range):
            return Int(value).map(range.contains) ?? false
        case .positive:
            return Double(value).map { $0.isFinite && $0 > 0 } ?? false
        case .color:
            return TerminalTheme.parseColor(value) != nil
        case .checked(_, let accepts):
            return accepts(value)
        case .text:
            return true
        }
    }

    var expected: String {
        switch self {
        case .bool: return "true or false"
        case .words(let words, _): return Self.either(words)
        case .toggles(let words): return "a comma list of \(words.joined(separator: ", ")), each also with `no-`"
        case .number(let range):
            guard range.upperBound.isFinite else { return "a number of at least \(Self.short(range.lowerBound))" }
            return "a number from \(Self.short(range.lowerBound)) to \(Self.short(range.upperBound))"
        case .whole(let range):
            guard range.lowerBound > Int.min || range.upperBound < Int.max else { return "a whole number" }
            guard range.upperBound < Int.max else { return "a whole number of at least \(range.lowerBound)" }
            return "a whole number from \(range.lowerBound) to \(range.upperBound)"
        case .positive: return "a number above 0"
        case .color: return "a color such as #f4581c"
        case .checked(let text, _): return text
        case .text: return "any text"
        }
    }

    private static func contains(_ words: [String], _ value: String, _ anyCase: Bool) -> Bool {
        anyCase ? words.contains { $0.lowercased() == value.lowercased() } : words.contains(value)
    }

    private static func either(_ words: [String]) -> String {
        guard let last = words.last, words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " or " + last
    }

    private static func short(_ number: Double) -> String {
        number == number.rounded() ? String(Int(number)) : String(number)
    }
}
