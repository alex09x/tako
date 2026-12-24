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

/// Scope targeted by an appearance override. Resolution order is
/// global -> workspace -> session -> pane.
///
/// A session is one native tab window, identified by its persisted
/// `NSWindow.stableTabIdentifier` (restored with the window), never by its
/// title or by whichever pane happens to be focused.
public enum AppearanceScope: Equatable, Hashable, Sendable {
    case workspace(UUID)
    case session(String)
    case pane(UUID)

    /// Canonical storage key: UUID-shaped identifiers are uppercased so a
    /// restored lowercase copy addresses the same record.
    public static func sessionKey(_ id: String) -> String {
        UUID(uuidString: id).map { $0.uuidString.uppercased() } ?? id
    }
}

/// Permitted appearance keys.
public enum AppearanceKey: String, CaseIterable, Sendable {
    case theme = "theme"
    case fontFamily = "font-family"
    case fontSize = "font-size"
    case background = "background"
    case foreground = "foreground"
    case cursorColor = "cursor-color"
    case selectionBackground = "selection-background"
    /// The colors of some numbers: `0=#1d1f21,1=#cc6666`.
    case palette = "palette"
}

/// Errors thrown by scoped appearance operations.
public enum AppearanceStoreError: Error, LocalizedError, CustomStringConvertible, Equatable {
    case invalidKey(String)
    case invalidValue(key: String, value: String, reason: String)
    case corruptedFile(URL, String)
    case unsupportedVersion(Int, URL)
    case persistenceFailed(String)

    public var errorDescription: String? {
        description
    }

    public var description: String {
        switch self {
        case .invalidKey(let key):
            return "Unsupported appearance key '\(key)'. Allowed keys: \(AppearanceKey.allCases.map(\.rawValue).joined(separator: ", "))."
        case .invalidValue(let key, let value, let reason):
            return "Invalid value '\(value)' for key '\(key)': \(reason)."
        case .corruptedFile(let url, let reason):
            return "Appearance file at '\(url.path)' is corrupt: \(reason). Writes refused to prevent data loss."
        case .unsupportedVersion(let version, let url):
            return "Appearance file at '\(url.path)' has unsupported version \(version). Writes refused to prevent data loss."
        case .persistenceFailed(let message):
            return "Failed to persist appearance state: \(message)."
        }
    }
}

/// Input validators for appearance keys.
public enum AppearanceValidator {
    /// Nonempty and control-free names (preserves user theme and font names with spaces).
    public static func isValidName(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return false
            }
        }
        return true
    }

    /// Valid six-digit RGB color hex string (e.g. "#112233" or "112233").
    public static func isValidRGBColor(_ value: String) -> Bool {
        var hex = value
        if hex.hasPrefix("#") {
            hex = String(hex.dropFirst())
        }
        guard hex.count == 6 else { return false }
        return hex.allSatisfy { char in
            char.isHexDigit && char.isASCII
        }
    }

    /// The colors of a palette value by their numbers, nil if it is not one.
    public static func palette(_ value: String) -> [Int: String]? {
        var colors: [Int: String] = [:]
        for item in value.components(separatedBy: ",") {
            let pair = item.components(separatedBy: "=")
            guard pair.count == 2, let number = Int(pair[0]), (0...255).contains(number),
                  isValidRGBColor(pair[1]), colors.updateValue(pair[1], forKey: number) == nil else { return nil }
        }
        return colors
    }

    public static func palette(_ colors: [Int: String]) -> String {
        colors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    /// Finite font size between 6 and 72 inclusive.
    public static func isValidFontSize(_ value: String) -> Bool {
        guard let size = Double(value.trimmingCharacters(in: .whitespaces)),
              size.isFinite,
              size >= 6.0,
              size <= 72.0 else {
            return false
        }
        return true
    }

    public static func validate(value: String, for key: AppearanceKey) throws {
        switch key {
        case .theme:
            guard isValidName(value) else {
                throw AppearanceStoreError.invalidValue(key: key.rawValue, value: value, reason: "Theme name must be non-empty and control-free")
            }
        case .fontFamily:
            guard isValidName(value) else {
                throw AppearanceStoreError.invalidValue(key: key.rawValue, value: value, reason: "Font family must be non-empty and control-free")
            }
        case .fontSize:
            guard isValidFontSize(value) else {
                throw AppearanceStoreError.invalidValue(key: key.rawValue, value: value, reason: "Font size must be a finite number between 6 and 72")
            }
        case .background, .foreground, .cursorColor, .selectionBackground:
            guard isValidRGBColor(value) else {
                throw AppearanceStoreError.invalidValue(key: key.rawValue, value: value, reason: "Color must be a valid 6-digit RGB hex string")
            }
        case .palette:
            guard palette(value) != nil else {
                throw AppearanceStoreError.invalidValue(key: key.rawValue, value: value, reason: "Palette must be a list like 0=#1d1f21,1=#cc6666")
            }
        }
    }
}

extension Notification.Name {
    /// Broadcast when scoped appearance overrides are mutated.
    public static let takoScopedAppearanceDidChange = Notification.Name("takoScopedAppearanceDidChange")
}
