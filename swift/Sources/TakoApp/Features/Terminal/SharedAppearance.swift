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

/// The style of a workspace, a tab or a pane in a shared layout. A theme is a
/// file on one computer. Its colors and its font go with its name, and a
/// computer that does not have the theme shows those.
@MainActor final class SharedAppearance {
    typealias Look = SharedLayout.Object
    /// What `ScopedAppearanceStore` keeps for a scope.
    typealias Record = [String: String]

    /// What a document says about a scope, and about the one it inherits from
    /// if that has no place on this computer.
    struct Style {
        var own: Look
        var parent: Look = [:]
    }

    private struct Theme {
        /// It leaves nothing of the style it is applied to.
        let full: Bool
        let fields: Record
    }

    private static let colors: [(key: AppearanceKey, member: String)] = [
        (.foreground, "foreground"), (.background, "background"),
        (.cursorColor, "cursor"), (.selectionBackground, "selection"),
    ]

    private let store: ScopedAppearanceStore
    private var themes: [String: Theme?] = [:]

    init(store: ScopedAppearanceStore = .shared) {
        self.store = store
    }

    /// The style of `scope` for a document. A tab has that of its workspace
    /// with it if the document has no workspaces.
    func look(of scope: AppearanceScope, in workspace: UUID? = nil) -> Look {
        let document = store.document
        let parent = workspace.flatMap { document.overrides(for: .workspace($0)) } ?? [:]
        let all = join(parent, document.overrides(for: scope) ?? [:])
        var look = Look()
        look["theme"] = all["theme"].flatMap { Self.isTheme($0) ? $0 : nil }
        for (key, member) in Self.colors { look[member] = all[key.rawValue].map(Self.digits) }
        look["palette"] = all["palette"].flatMap(AppearanceValidator.palette).map { palette in
            Dictionary(uniqueKeysWithValues: palette.map { (String($0.key), Self.digits($0.value)) })
        }
        look["fontFamily"] = all["font-family"]
        look["fontSize"] = all["font-size"].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return look
    }

    /// Takes the styles of a document over, in one write. A scope without one
    /// in the document keeps what it has here. Returns what there was before if
    /// that is something else.
    @discardableResult
    func adopt(_ styles: [AppearanceScope: Style]) throws -> AppearanceDocument? {
        let before = store.document
        var draft = before
        for (scope, style) in styles {
            draft.reset(scope)
            for (key, value) in record(style) { draft.setOverride(value, for: key, scope: scope) }
        }
        guard draft != before else { return nil }
        try store.commitDocument(draft)
        return before
    }

    func goBack(to document: AppearanceDocument) throws {
        try store.commitDocument(document)
    }

    /// What this computer has to keep of a style. The rest comes from the
    /// theme if it is installed here.
    private func record(_ style: Style) -> Record {
        let all = join(Self.fields(style.parent), Self.fields(style.own))
        guard let theme = all["theme"].flatMap(self.theme) else { return all }
        return all.filter { theme.fields[$0.key] != $0.value }
    }

    /// `own` on top of `parent`, both with what their themes state.
    private func join(_ parent: Record, _ own: Record) -> Record {
        func complete(_ record: Record) -> Record {
            record["theme"].flatMap(theme).map { ScopedAppearanceStore.overlay($0.fields, record) } ?? record
        }
        if own["theme"].flatMap(theme)?.full == true { return complete(own) }
        return ScopedAppearanceStore.overlay(complete(parent), complete(own))
    }

    /// The members that mean something here. The document is another
    /// computer's, and a name in it is not a path.
    private static func fields(_ look: Look) -> Record {
        var record = Record()
        if let name = look["theme"] as? String, isTheme(name) { record["theme"] = name }
        for (key, member) in colors { record[key.rawValue] = color(look[member]) }
        var palette: [Int: String] = [:]
        for (number, value) in look["palette"] as? Look ?? [:] {
            if let number = Int(number), (0...255).contains(number) { palette[number] = color(value) }
        }
        if !palette.isEmpty { record["palette"] = AppearanceValidator.palette(palette) }
        if let family = look["fontFamily"] as? String, AppearanceValidator.isValidName(family) {
            record["font-family"] = family
        }
        if let points = look["fontSize"] as? Double, (6...72).contains(points) { record["font-size"] = size(points) }
        return record
    }

    private func theme(_ name: String) -> Theme? {
        if let known = themes[name] { return known }
        let theme = read(name)
        themes.updateValue(theme, forKey: name)
        return theme
    }

    private func read(_ name: String) -> Theme? {
        let paths = store.searchPaths
        guard Self.isTheme(name), let stated = store.installedTheme(name) else { return nil }
        let full = TerminalTheme.presetContainsTypography(named: name, searchPaths: paths)
        let theme = TerminalTheme.takoDefault.applyingTheme(named: name, searchPaths: paths)
        var fields = Record()
        let colors = [theme.foreground, theme.background, theme.cursorColor, theme.selectionBackground]
        for ((key, _), color) in zip(Self.colors, colors) where full || stated[key.rawValue] != nil {
            fields[key.rawValue] = ThemePresetConfig.hex(for: color)
        }
        fields["palette"] = stated["palette"]
        if full {
            fields["font-family"] = theme.fontFamily
            fields["font-size"] = Self.size(Double(theme.fontSize))
        }
        return Theme(full: full, fields: fields)
    }

    private static func isTheme(_ name: String) -> Bool {
        (try? ThemePresetStore.validatePresetName(name)) != nil
    }

    private static func color(_ value: Any?) -> String? {
        guard let text = value as? String, AppearanceValidator.isValidRGBColor(text) else { return nil }
        return "#" + digits(text)
    }

    private static func digits(_ color: String) -> String {
        color.trimmingCharacters(in: ["#"]).lowercased()
    }

    private static func size(_ points: Double) -> String {
        points == points.rounded() ? String(Int(points)) : String(points)
    }
}

extension ScopedAppearanceStore {
    var searchPaths: [String] {
        themeSearchPaths ?? (NSApp?.delegate as? AppDelegate)?.tako.themeSearchPaths ?? TerminalTheme.themeSearchPaths
    }

    /// The fields that a theme of this computer states, nil if there is none
    /// of that name.
    func installedTheme(_ name: String) -> [String: String]? {
        Self.presetFields(named: name, searchPaths: searchPaths)
            ?? Self.presetFields(named: TerminalTheme.canonicalThemeName(name), searchPaths: searchPaths)
    }
}
