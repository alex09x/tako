// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI

enum LeaderPreset: String, CaseIterable {
    static let standard = LeaderPreset.doubleShift
    case original = "cmd+semicolon"
    case tmux = "ctrl+b"
    case space = "ctrl+space"
    case editor = "cmd+k"
    case doubleCommand = "double-command"
    case doubleShift = "double-shift"
    case modal = "double-shift-space"
    case off

    var label: String {
        switch self {
        case .original: "⌘;"
        case .tmux: "⌃B  ·  tmux"
        case .space: "⌃Space  ·  Check input sources"
        case .editor: "⌘K  ·  Replaces session search in terminal"
        case .doubleCommand: "Double Command"
        case .doubleShift: "Double Shift"
        case .modal: "Double Shift → Space"
        case .off: "Off"
        }
    }

    var special: Bool {
        switch self {
        case .doubleCommand, .doubleShift, .modal, .off: true
        default: false
        }
    }

    static func valid(_ trigger: String) -> Bool {
        if LeaderPreset(rawValue: trigger)?.special == true { return true }
        guard let key = Tako.MenuShortcutManager.MenuShortcutKey(trigger: trigger) else { return false }
        return !key.modifierFlags.intersection([.control, .option, .command]).isEmpty ||
            key.keyEquivalent.unicodeScalars.first.map { (NSF1FunctionKey...NSF35FunctionKey).contains(Int($0.value)) } == true
    }

    static func specialBinding(_ lines: [String]) -> Self? {
        for line in lines.reversed() {
            let value = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            if value == "clear" { return nil }
            guard let sep = Tako.Config.triggerSeparator(in: value),
                  value[value.index(after: sep)...].trimmingCharacters(in: .whitespaces) == "leader" else { continue }
            let trigger = value[..<sep].trimmingCharacters(in: .whitespaces)
            if let preset = Self(rawValue: trigger), preset.special { return preset }
            if valid(trigger) { return nil }
        }
        return standard
    }
}

/// Only complete, unaccompanied modifier taps in the same pane count.
struct LeaderTaps {
    private var down: TimeInterval?
    private var lastUp: TimeInterval?
    private var owner: UUID?
    private var code: UInt16?

    mutating func accept(_ event: NSEvent, preset: LeaderPreset, pane: UUID) -> Bool {
        let command = preset == .doubleCommand
        let flag: NSEvent.ModifierFlags = command ? .command : .shift
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option, .function])
        guard (command ? [54,55] : [56,60]).contains(Int(event.keyCode)),
              modifiers.isEmpty || modifiers == flag else { self = Self(); return false }
        if owner != pane || code != event.keyCode { self = Self() }
        let time = event.timestamp
        if modifiers == flag {
            owner = pane
            code = event.keyCode
            down = time
            return false
        }
        guard let start = down, time >= start, time - start <= 0.35 else { self = Self(); return false }
        down = nil
        if let lastUp, start >= lastUp, time - lastUp <= 0.45 {
            self = Self()
            return true
        }
        lastUp = time
        return false
    }
}

struct LeaderPresetControls: View {
    @ObservedObject var recorder: DesktopShortcutRecorder
    @ObservedObject var file: KeybindConfigFile
    let onCustom: () -> Void
    @AppStorage("leader.showHints", store: UserDefaults.tako) private var hints = true
    @AppStorage("leader.delay", store: UserDefaults.tako) private var delay = 0
    @AppStorage("leader.timeout", store: UserDefaults.tako) private var timeout = 3000

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Leader Key").font(.headline)
                Spacer()
                Menu {
                    ForEach(LeaderPreset.allCases, id: \.rawValue) { choice in
                        Button(choice.label) { recorder.chooseLeader(choice) }
                    }
                    Divider()
                    Button("Record Custom Shortcut…", action: onCustom)
                } label: {
                    Text(LeaderPreset(rawValue: file.customOverrides["leader"] ?? LeaderPreset.standard.rawValue)?.label
                         ?? recorder.display(for: "leader") ?? "Custom")
                }.fixedSize().accessibilityIdentifier("LeaderPreset")
            }
            Text("Space types immediately. With Double Shift → Space, tap Shift twice first. Esc cancels.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("Hints", isOn: $hints).toggleStyle(.switch)
                Picker("Delay", selection: $delay) {
                    ForEach([0, 200, 500, 1000], id: \.self) { Text("\($0) ms").tag($0) }
                }.disabled(!hints)
                Picker("Timeout", selection: $timeout) {
                    ForEach([2, 3, 5, 10], id: \.self) { Text("\($0) s").tag($0 * 1000) }
                }
            }.controlSize(.small)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
}
