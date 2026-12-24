/*
 * tako — Portable session appearance: what a moved or detached session carries
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Foundation
import TakoCoreUI

extension ScopedAppearanceStore {
    /// Color keys a scope record can state explicitly.
    static let carriedColorKeys: Set<String> = [AppearanceKey.background, .foreground, .cursorColor, .selectionBackground]
        .reduce(into: []) { $0.insert($1.rawValue) }

    /// The appearance fields a preset file states, as `key = value` pairs.
    /// Nil when no preset of that name is installed. Its palette, a line for
    /// each color, is one field as a scope record has it.
    static func presetFields(named name: String, searchPaths: [String]) -> [String: String]? {
        for directory in searchPaths {
            let path = (directory as NSString).appendingPathComponent(name)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            var fields: [String: String] = [:], palette: [Int: String] = [:]
            for line in text.components(separatedBy: .newlines) {
                guard let item = KeybindConfigFile.parseConfigKeyValue(line) else { continue }
                fields[item.key] = item.value
                guard item.key == AppearanceKey.palette.rawValue, let split = item.value.firstIndex(of: "="),
                      let number = Int(item.value[..<split].trimmingCharacters(in: .whitespaces)),
                      let color = TerminalTheme.parseColor(String(item.value[item.value.index(after: split)...])) else { continue }
                palette[number] = ThemePresetConfig.hex(for: color)
            }
            if !palette.isEmpty { fields[AppearanceKey.palette.rawValue] = AppearanceValidator.palette(palette) }
            return fields
        }
        return nil
    }

    /// `own` on top of `parent`. Of two palettes every color is kept.
    static func overlay(_ parent: [String: String], _ own: [String: String]) -> [String: String] {
        var all = parent.merging(own) { _, own in own }
        let key = AppearanceKey.palette.rawValue
        if let below = parent[key].flatMap(AppearanceValidator.palette), let above = own[key].flatMap(AppearanceValidator.palette) {
            all[key] = AppearanceValidator.palette(below.merging(above) { _, own in own })
        }
        return all
    }

    /// What is left of `fields` under a style that states `above`. A palette
    /// loses only the colors that are stated there.
    private static func rest(of fields: [String: String], under above: [String: String]) -> [String: String] {
        var rest = fields.filter { above[$0.key] == nil }
        let key = AppearanceKey.palette.rawValue
        if let below = fields[key].flatMap(AppearanceValidator.palette), let own = above[key].flatMap(AppearanceValidator.palette) {
            let left = below.filter { own[$0.key] == nil }
            rest[key] = left.isEmpty ? nil : AppearanceValidator.palette(left)
        }
        return rest
    }

    /// Only values a scope record accepts may be carried.
    private static func valid(_ key: String, _ value: String) -> Bool {
        guard let typed = AppearanceKey(rawValue: key) else { return false }
        return (try? AppearanceValidator.validate(value: value, for: typed)) != nil
    }

    /// The session record that renders, in any destination workspace, what
    /// the session rendered under `inherited` (the source workspace record).
    ///
    /// A partial (legacy, colors-only) session preset merges onto whatever
    /// its parents resolved, so carrying only fonts lets the destination's
    /// background, palette and typography leak in. When the source has a
    /// full preset and every color the session preset states can be written
    /// explicitly, the session record adopts the source preset and states
    /// the legacy colors explicitly. Otherwise the session preset is kept and
    /// every source value the session preset does not restate is carried.
    func portableSessionFields(inherited: [String: String], local: [String: String]) -> [String: String] {
        let paths = themeSearchPaths ?? TerminalTheme.themeSearchPaths
        guard let preset = local["theme"] else { return Self.overlay(inherited, local) }
        if TerminalTheme.presetContainsTypography(named: preset, searchPaths: paths) { return local }
        let legacy = Self.presetFields(named: preset, searchPaths: paths) ?? [:]
        // A legacy preset never changes fonts; it replaces the colors it states.
        let restated = legacy.filter { !$0.key.hasPrefix("font") }
        var carried = Self.rest(of: inherited.filter { $0.key != "theme" }, under: restated)
        guard let source = inherited["theme"],
              TerminalTheme.presetContainsTypography(named: source, searchPaths: paths) else {
            return Self.overlay(carried, local)
        }
        let expressible = restated.allSatisfy { key, value in
            Self.carriedColorKeys.contains(key) && Self.valid(key, value)
        }
        if expressible {
            carried["theme"] = source
            carried.merge(restated) { _, color in color }
            return Self.overlay(carried, local.filter { $0.key != "theme" })
        }
        // Keep the session's preset reference; carry the source preset's
        // expressible values under it.
        let below = (Self.presetFields(named: source, searchPaths: paths) ?? [:])
            .filter { $0.key != "theme" && Self.valid($0.key, $0.value) }
        carried = Self.overlay(Self.rest(of: below, under: restated), carried)
        return Self.overlay(carried, local)
    }

    /// Detaching a pane into a new window gives it a new session identity.
    /// Carry the old session's fields into the pane's own record, under the
    /// pane's explicit fields, so the detached pane keeps its look. A pane
    /// with its own preset is left as its owner wrote it. One atomic write.
    @discardableResult
    func carrySessionStyle(from sessionID: String, toPane paneID: UUID) throws -> Bool {
        try verifyDiskIsCurrent()
        guard let session = document.overrides(for: .session(sessionID)), !session.isEmpty else { return false }
        let local = document.overrides(for: .pane(paneID)) ?? [:]
        guard local["theme"] == nil else { return false }
        let portable = Self.overlay(session, local)
        guard portable != local else { return false }
        var draft = document
        for (key, value) in portable { draft.setOverride(value, for: key, scope: .pane(paneID)) }
        try commitDocument(draft)
        return true
    }

    /// The fields a pane inherits from a workspace and session pair, as a
    /// session record would state them.
    func parentFields(workspace workspaceID: UUID?, session sessionID: String?) -> [String: String] {
        let workspace = workspaceID.flatMap { document.overrides(for: .workspace($0)) } ?? [:]
        let session = sessionID.flatMap { document.overrides(for: .session($0)) } ?? [:]
        return portableSessionFields(inherited: workspace, local: session)
    }

    /// Moving a pane into another tab changes its parents: the destination
    /// session, and maybe another workspace. When the old and new parents
    /// state anything differently, the old parents' whole portable layer --
    /// preset and fields together, since a preset resets what came before
    /// it -- goes into the pane's own record, under its explicit fields, so
    /// it keeps its look. A pane with its own preset is left as its owner
    /// wrote it. Boundary: a field only the new parents state, which the
    /// pane took from the global config before, is not frozen.
    /// One atomic write; throws, writing nothing, when it cannot be stored.
    @discardableResult
    func carryMovedPaneStyle(from source: (workspace: UUID?, session: String?),
                             to destination: (workspace: UUID?, session: String?),
                             toPane paneID: UUID) throws -> Bool {
        let local = document.overrides(for: .pane(paneID)) ?? [:]
        guard local["theme"] == nil else { return false }
        let old = parentFields(workspace: source.workspace, session: source.session)
        let new = parentFields(workspace: destination.workspace, session: destination.session)
        guard old != new else { return false }
        let portable = Self.overlay(old, local)
        guard portable != local else { return false }
        try verifyDiskIsCurrent()
        var draft = document
        for (key, value) in portable { draft.setOverride(value, for: key, scope: .pane(paneID)) }
        try commitDocument(draft)
        return true
    }
}
