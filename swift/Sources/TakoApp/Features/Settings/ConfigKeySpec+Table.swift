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

extension ConfigKeySpec {
    static let all: [String: ConfigKeySpec] = {
        var table = Dictionary(uniqueKeysWithValues: (own + ownFonts).map { ($0.key, $0) })
        for item in TerminalSettingRegistry.allSettings where table[item.id] == nil {
            table[item.id] = ConfigKeySpec(item)
        }
        for (alias, key) in aliases {
            guard let spec = table[key] else { continue }
            table[alias] = ConfigKeySpec(key: alias, form: spec.form, fallback: .note("another name for \(key)"))
        }
        return table
    }()

    /// Other names a key goes by.
    static let aliases = [
        "workspace-inherit-window-frame": "workspace-sync-window-frame",
        "background-blur-radius": "background-blur",
        "cell_width": "cell-width",
        "cell_height": "cell-height",
        "snapshot-redaction-pattern": "snapshot-redact-pattern",
    ]

    /// A setting Settings shows: its registry entry says what it takes.
    private init(_ item: TerminalSettingItem) {
        // DesktopPreferences reads these in any case, the app appearance aside.
        let anyCase = item.id != "app-appearance"
            && TerminalSettingRegistry.desktopSettings.contains { $0.id == item.id }
        let form: Form
        switch item.type {
        case .boolean: form = .bool(anyCase: anyCase)
        case .options(let options, _): form = .words(options, anyCase: anyCase)
        case .number(_, let low, let high, _): form = .whole(low...high)
        case .color: form = .color
        }
        self.init(key: item.id, form: form, fallback: .value(item.type.defaultStringValue))
    }

    private init(_ key: String, _ form: Form, _ value: String) {
        self.init(key: key, form: form, fallback: .value(value))
    }

    private init(_ key: String, _ form: Form, note: String) {
        self.init(key: key, form: form, fallback: .note(note))
    }

    private static let unused = "has no effect in this version"

    /// Keys Settings does not show, and those whose file takes more than
    /// Settings offers.
    private static let own: [ConfigKeySpec] = [
        // Windows and tabs
        .init("initial-window", .bool(), "true"),
        .init("quit-after-last-window-closed", .bool(), "false"),
        .init("title", .text, note: "the title the program sets"),
        .init("maximize", .bool(), "false"),
        .init("window-width", .whole(1...Int.max), note: "Tako picks the size"),
        .init("window-height", .whole(1...Int.max), note: "Tako picks the size"),
        .init("window-position-x", .whole(-32768...32767), note: "macOS places the window"),
        .init("window-position-y", .whole(-32768...32767), note: "macOS places the window"),
        .init("window-step-resize", .bool(), "false"),
        .init("window-decoration", .words(["auto", "client", "server", "none"]), "auto"),
        .init("window-new-tab-position", .words(["current", "end"]), "current"),
        .init("window-save-state", .words(["always", "never", "default"], anyCase: true), "always"),
        .init("window-save-content", .bool(), "true"),
        .init("window-save-content-limit", .number(0...Double.infinity), "64"),
        .init("window-title-font-family", .text, note: "the system font"),
        .init("macos-titlebar-style", .words(["tabs", "transparent", "native", "hidden"]), "tabs"),
        .init("macos-titlebar-proxy-icon", .words(["visible", "hidden"]), "visible"),
        .init("macos-window-buttons", .words(["visible", "hidden"]), "visible"),
        .init("macos-window-shadow", .bool(), "true"),
        .init("macos-hidden", .words(["never", "always"]), "never"),
        .init("macos-icon", .words(["official", "custom", "custom-style"]), "official"),
        .init("macos-icon-frame", .words(["aluminum", "beige", "plastic", "chrome"]), "aluminum"),
        .init("macos-icon-ghost-color", .color, note: "Tako's own color"),
        .init("macos-icon-screen-color", .checked("a comma list of colors such as #14100e") { list in
            list.split(separator: ",").allSatisfy { TerminalTheme.parseColor(String($0)) != nil }
        }, note: "Tako's own gradient"),
        .init("scrollbar", .words(["system", "never"]), note: unused),
        .init("progress-style", .checked("all, none or a comma list of dock, tab and window") { value in
            let words = value.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            // The last seven are what older files hold; they still read.
            let single = ["all", "none", "true", "false", "yes", "no", "1", "0"]
            return (words.count == 1 && single.contains(words[0]))
                || words.allSatisfy { ["dock", "tab", "tabs", "window", "header", "pane"].contains($0) }
        }, "all"),

        // Splits and the quick terminal
        .init("focus-follows-mouse", .bool(), "false"),
        .init("unfocused-split-opacity", .number(0...1), note: unused),
        .init("unfocused-split-fill", .color, note: unused),
        .init("resize-overlay", .words(["after-first", "always", "never"]), note: unused),
        .init("resize-overlay-position", .words(["center", "top-left", "top-center", "top-right",
                                                 "bottom-left", "bottom-center", "bottom-right"]),
              note: unused),
        .init("quick-terminal-screen", .words(["main", "mouse", "macos-menu-bar"]), "main"),
        .init("quick-terminal-animation-duration", .number(0...Double.infinity), "0.2"),
        .init("quick-terminal-space-behavior", .words(["move", "remain"]), "move"),

        // Keyboard, mouse and clipboard
        .init("keybind", .checked("TRIGGER=ACTION with one key, such as cmd+t=new_tab", Tako.Config.isUsableKeybind),
              note: "Tako's own shortcuts"),
        .init("macos-option-as-alt", .words(["false", "true", "left", "right"]), "false"),
        .init("macos-auto-secure-input", .bool(), note: unused),
        .init("macos-secure-input-indication", .bool(), note: unused),
        .init("mouse-shift-capture", .words(["false", "true", "always", "never"]), "false"),
        .init("cursor-click-to-move", .bool(), "true"),
        .init("link-url", .bool(), "true"),
        .init("clipboard-read", .bool(), "false"),
        .init("editor", .text, note: "$EDITOR, then $VISUAL, then code"),

        // Shell, sessions and commands
        .init("command", .text, note: unused),
        .init("working-directory", .text, note: "home, or the shell's directory when Tako is started from one"),
        .init("shell-integration", .words(["detect", "none", "bash", "elvish", "fish", "zsh"]), "detect"),
        .init("shell-integration-features", .toggles(PTY.knownShellFeatures.sorted()),
              PTY.defaultShellFeatures.joined(separator: ",")),
        .init("scrollback-limit", .whole(0...Int.max), "10000000"),
        .init("session-persistence", .bool(), "false"),
        .init("remote-control", .words(["local", "on", "off"], anyCase: true), "local"),
        .init("command-marks", .bool(), "true"),
        .init("command-durations", .bool(), "false"),
        .init("command-timestamps", .bool(), "false"),
        .init("sticky-command-header", .bool(), "true"),
        .init("notify-on-command-finish", .words(["never", "unfocused", "always"], anyCase: true), "never"),
        .init("notify-on-command-finish-action", .toggles(["bell", "notify"]), "bell"),
        .init("notify-on-command-finish-after", .checked("a duration such as 10s or 1m30s") {
            Tako.parseDuration($0) != nil
        }, "5s"),
        .init("quiet-commands", .text, note: "only the built-in list"),
        .init("busy-commands", .text, note: "only the built-in list"),
        .init("trigger", .checked("REGEX or REGEX = ACTION:COLOR:STYLE:TITLE") {
            TerminalRegexTrigger.parse(line: $0).map { isPattern($0.pattern) } ?? false
        }, note: "none"),
        .init("passive-regex-triggers", .bool(), "true"),
        .init("snapshot-redact-pattern", .checked("a regular expression", isPattern), note: "only the built-in patterns"),

        // Updates
        .init("auto-update", .words(["on", "off", "check", "download"], anyCase: true), "on"),
        .init("auto-update-channel", .words(["stable", "tip"]), note: unused),
    ]

    /// Appearance keys, which a theme may set too.
    private static let ownFonts: [ConfigKeySpec] = [
        .init("theme", .checked("an installed theme", isInstalledTheme), "TakoCore"),
        .init("palette", .checked("INDEX=COLOR with an index from 0 to 255, such as 1=#d54e53") { value in
            let parts = value.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let index = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { return false }
            return (0...255).contains(index) && TerminalTheme.parseColor(String(parts[1])) != nil
        }, note: "the theme's palette"),
        .init("selection-foreground", .color, note: "the text keeps its color"),
        .init("selection-invert-fg-bg", .bool(), "false"),
        .init("bold-is-bright", .bool(), "false"),
        .init("cursor-style", .words(["block", "block_hollow", "bar", "underline"]), "block"),
        .init("cursor-opacity", .number(0...1), "1"),
        .init("cursor-thickness", .positive, note: "Tako's own thickness"),
        .init("background-opacity", .number(0...1), "1"),
        .init("background-blur", .whole(0...Int.max), "0"),
        .init("font-family", .text, note: "the theme's font"),
        .init("font-family-bold", .text, note: "font-family"),
        .init("font-family-italic", .text, note: "font-family"),
        .init("font-family-bold-italic", .text, note: "font-family"),
        .init("font-size", .positive, "13"),
        .init("font-style", .text, "default"),
        .init("font-style-bold", .text, "default"),
        .init("font-style-italic", .text, "default"),
        .init("font-style-bold-italic", .text, "default"),
        .init("font-synthetic-style", .checked("true, false or a comma list of bold, italic and bold-italic, each also with `no-`") {
            ["true", "false"].contains($0) || Form.toggles(["bold", "italic", "bold-italic"]).accepts($0)
        }, "true"),
        .init("font-feature", .checked("a list of four-letter features such as -calt, ss01") {
            appearanceAccepts("font-feature", $0)
        }, note: "the font's own features"),
        .init("adjust-cell-width", metric, note: "no adjustment"),
        .init("adjust-cell-height", metric, note: "no adjustment"),
        .init("adjust-font-baseline", metric, note: "no adjustment"),
        .init("adjust-underline-position", metric, note: "no adjustment"),
        .init("adjust-underline-thickness", metric, note: "no adjustment"),
        .init("cell-width", .positive, note: "measured from the font"),
        .init("cell-height", .positive, note: "measured from the font"),
        .init("grapheme-width-method", .words(["unicode", "legacy"]), "unicode"),
        .init("window-padding-x", padding, "0"),
        .init("window-padding-y", padding, "0"),
        .init("window-padding-balance", .bool(), "false"),
        .init("window-padding-color", .words(["background", "extend", "extend-always"]), "background"),
        .init("window-colorspace", .words(["srgb", "display-p3"]), "srgb"),
        .init("custom-shader", .text, note: "none"),
        .init("custom-shader-animation", .words(["true", "false", "always"]), "true"),
    ]

    private static let metric = Form.checked("whole points or a percentage, such as 2, -1 or 10%") {
        appearanceAccepts("adjust-cell-width", $0)
    }
    private static let padding = Form.checked("a number, or two with a comma between, such as 8 or 8,12") {
        appearanceAccepts("window-padding-x", $0)
    }

    private static func isPattern(_ text: String) -> Bool {
        (try? NSRegularExpression(pattern: text)) != nil
    }

    /// The theme editor's own check of one line.
    private static func appearanceAccepts(_ key: String, _ value: String) -> Bool {
        (try? ThemePresetConfig.validate("\(key) = \(value)")) != nil
    }

    /// Also `light:NAME,dark:NAME`: both have to be there.
    private static func isInstalledTheme(_ value: String) -> Bool {
        let installed = Set(TerminalAppearanceCatalog.themeNames().map { $0.lowercased() })
        // A build without its bundled themes cannot tell.
        guard installed.contains("takocore") else { return true }
        return [true, false].allSatisfy { dark in
            let name = TerminalTheme.themeName(for: value, darkAppearance: dark)
            return installed.contains(TerminalTheme.canonicalThemeName(name).lowercased())
        }
    }
}

extension Tako.Config {
    /// Whether a `keybind` line does anything: `clear`, a shortcut a menu
    /// item can carry, or a leader. The rules are `parseKeybindOverrides`'.
    static func isUsableKeybind(_ line: String) -> Bool {
        if line == "clear" { return true }
        guard let separator = triggerSeparator(in: line) else { return false }
        let trigger = line[..<separator].trimmingCharacters(in: .whitespaces)
        let action = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        if action == "leader" { return LeaderPreset.valid(trigger) }
        return !action.isEmpty && parseTrigger(trigger) != nil
    }
}
