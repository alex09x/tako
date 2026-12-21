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
@testable import TakoKit

/// What each setting takes: the table, the parsers that read the values, the
/// errors a user sees and docs/configuration.md have to agree.
@MainActor @Suite(.serialized)
struct ConfigKeySpecTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func document(_ name: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(name), encoding: .utf8)
    }

    /// The ```ini blocks of a document.
    private func examples(_ text: String) -> [String] {
        text.components(separatedBy: "```ini\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
    }

    @Test func everyKeyHasASpecWhoseDefaultItAccepts() {
        #expect(ControlConfig.knownKeys.subtracting(ConfigKeySpec.all.keys).isEmpty)
        #expect(Set(ConfigKeySpec.all.keys).subtracting(ControlConfig.knownKeys).isEmpty)
        for spec in ConfigKeySpec.all.values {
            guard case .value(let value) = spec.fallback else { continue }
            #expect(spec.problem(value) == nil)
        }
    }

    @Test func noNumberMayBeInfinite() {
        let numbers = ConfigKeySpec.all.values.filter { if case .number = $0.form { true } else { false } }
        #expect(!numbers.isEmpty)
        for spec in numbers {
            #expect(spec.problem("inf") != nil)
            #expect(spec.problem("1e999") != nil)
        }
    }

    /// A word the table offers but the parser ignores would be accepted and do nothing.
    @Test func theParsersReadEveryWordTheTableOffers() throws {
        func words(_ key: String) -> [String] {
            guard case .words(let words, _)? = ConfigKeySpec.all[key]?.form else { return [] }
            return words
        }
        let parsers: [(String, (String) -> Bool)] = [
            ("copy-on-select", { Tako.Config.CopyOnSelect(rawValue: $0) != nil }),
            ("confirm-close-surface", { Tako.Config.ConfirmCloseSurface(rawValue: $0) != nil }),
            ("mouse-shift-capture", { MouseShiftCapture(rawValue: $0) != nil }),
            ("macos-option-as-alt", { OptionAsAlt(rawValue: $0) != nil }),
            ("macos-titlebar-style", { Tako.Config.MacOSTitlebarStyle(rawValue: $0) != nil }),
            ("macos-titlebar-proxy-icon", { Tako.MacOSTitlebarProxyIcon(rawValue: $0) != nil }),
            ("macos-window-buttons", { Tako.MacOSWindowButtons(rawValue: $0) != nil }),
            ("macos-hidden", { Tako.Config.MacHidden(rawValue: $0) != nil }),
            ("macos-icon", { Tako.MacOSIcon(rawValue: $0) != nil }),
            ("macos-icon-frame", { Tako.MacOSIconFrame(rawValue: $0) != nil }),
            ("scrollbar", { Tako.Config.Scrollbar(rawValue: $0) != nil }),
            ("tab-style", { Tako.Config.TabStyle(rawValue: $0) != nil }),
            ("window-decoration", { Tako.Config.WindowDecoration(rawValue: $0) != nil }),
            ("resize-overlay", { Tako.Config.ResizeOverlay(rawValue: $0) != nil }),
            ("resize-overlay-position", { Tako.Config.ResizeOverlayPosition(rawValue: $0) != nil }),
            ("quick-terminal-position", { QuickTerminalPosition(rawValue: $0) != nil }),
            ("quick-terminal-screen", { QuickTerminalScreen(fromTakoConfig: $0) != nil }),
            ("quick-terminal-space-behavior", { QuickTerminalSpaceBehavior(fromTakoConfig: $0) != nil }),
            ("notify-on-command-finish", { Tako.Config.NotifyOnCommandFinish(rawValue: $0) != nil }),
            ("remote-control", { RemoteControlMode(rawValue: $0) != nil }),
            ("shell-integration", { Tako.Config.ShellIntegration(rawValue: $0) != nil }),
            ("auto-update-channel", { Tako.AutoUpdateChannel(rawValue: $0) != nil }),
            ("window-padding-color", { TerminalTheme.WindowPaddingColor(rawValue: $0) != nil }),
            ("window-colorspace", { TerminalTheme.ColorSpace(rawValue: $0) != nil }),
        ]
        for (key, reads) in parsers {
            #expect(!words(key).isEmpty, "\(key) has no words")
            for word in words(key) { #expect(reads(word), "\(key) = \(word) is not read") }
        }
    }

    @Test func aValueASettingCannotTakeIsReportedWithItsLine() throws {
        let bad: [(String, String)] = [
            ("maximize = yes", "maximize: expected true or false, found `yes`"),
            ("copy-on-select = yes", "copy-on-select: expected true, clipboard or false, found `yes`"),
            ("font-size = 14 # big", "font-size: expected a number above 0, found `14 # big`"),
            ("background = red", "background: expected a color such as #f4581c, found `red`"),
            ("background-opacity = 2", "background-opacity: expected a number from 0 to 1, found `2`"),
            ("background-blur = true", "background-blur: expected a whole number of at least 0, found `true`"),
            ("font-weight = 50", "font-weight: expected a whole number from 100 to 900, found `50`"),
            ("notify-on-command-finish-after = soon", "notify-on-command-finish-after: expected a duration such as 10s or 1m30s, found `soon`"),
            ("notify-on-command-finish-action = beep", "notify-on-command-finish-action: expected a comma list of bell, notify, each also with `no-`, found `beep`"),
            ("snapshot-redact-pattern = (", "snapshot-redact-pattern: expected a regular expression, found `(`"),
            ("trigger = ( = notify", "trigger: expected REGEX or REGEX = ACTION:COLOR:STYLE:TITLE, found `( = notify`"),
            ("keybind = ctrl+a>n=new_tab", "keybind: expected TRIGGER=ACTION with one key, such as cmd+t=new_tab, found `ctrl+a>n=new_tab`"),
        ]
        let config = try TemporaryConfig(bad.map(\.0).joined(separator: "\n"))
        #expect(config.errors.count == bad.count)
        for (index, line) in zip(bad.indices, config.errors) {
            #expect(line == "line \(index + 1): \(bad[index].1)")
        }
    }

    @Test func valuesTheParsersReadAreNotReported() throws {
        let good = """
        background = 20,16,14
        foreground = ede6df
        font-size = 13.5
        cursor-style = block_hollow
        shell-integration = elvish
        progress-style = dock,tab
        progress-style = false
        font-feature = -calt, ss01
        adjust-cell-height = 10%
        window-padding-x = 8,12
        palette = 1=#d54e53
        activity-sound-done = hero
        sidebar-style = Compact
        window-save-state = Never
        shell-integration-features = no-sudo,cursor
        keybind = clear
        keybind = cmd+==increase_font_size:1
        keybind = cmd+d=unbind
        keybind = double-shift=leader
        trigger = TODO
        font-family =
        """
        #expect(try TemporaryConfig(good).errors == [])
    }

    @Test func aConfigWithWindowsLineEndingsReachesTheTheme() throws {
        let config = try TemporaryConfig("# mine\r\nbackground = #010203\r\nmaximize = true\r\n")
        #expect(config.errors == [] && config.maximize)
        #expect(config.theme.background == TerminalTheme.parseColor("#010203"))
    }

    @Test func theReferenceNamesEveryKeyAndItsDefault() throws {
        let text = try document("docs/configuration.md")
        for key in ControlConfig.knownKeys.sorted() {
            #expect(text.contains("`\(key)`"), "docs/configuration.md does not mention \(key)")
        }
        // Rows of a single key whose default is a value: | `key` | values | `default` | … |
        var compared = 0
        for line in text.components(separatedBy: "\n") where line.hasPrefix("| `") {
            let cells = line.components(separatedBy: " | ")
            let key = cells[0].dropFirst(3).dropLast()
            guard cells.count >= 4, let spec = ConfigKeySpec.all[String(key)] else { continue }
            if case .value(let value) = spec.fallback, !cells[2].contains(";") {
                #expect(cells[2] == "`\(value)`", "\(key)")
                compared += 1
            }
        }
        #expect(compared > 70, "only \(compared) defaults compared; did the tables change shape?")
    }

    @Test func theExamplesInTheDocumentsLoadCleanly() throws {
        for name in ["README.md", "docs/configuration.md"] {
            let blocks = examples(try document(name))
            #expect(!blocks.isEmpty, "\(name)")
            for block in blocks { #expect(try TemporaryConfig(block).errors == [], "\(name)") }
        }
    }
}
