// Tako — native remote servers
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import SwiftUI

struct ServerIconPicker: View {
    @ObservedObject var preferences: DesktopPreferenceStore
    let palette: DesktopPalette
    private let key = "sidebar-server-icon"

    var body: some View {
        let copy = DesktopSettingCopy.of(key)
        let chosen = SidebarServerIcon(rawValue: preferences.value(key)) ?? .rack
        VStack(alignment: .leading, spacing: 8) {
            DesktopPrefRow(title: copy?.title ?? "Remote server icon", detail: copy?.detail ?? "",
                           key: "\(key) · immediately", palette: palette) {
                if preferences.isOverridden(key) {
                    Button("↺") { preferences.reset(key) }.buttonStyle(.plain)
                        .accessibilityIdentifier("DesktopSettingReset-\(key)").help("Restore Default")
                }
            }
            HStack(spacing: 6) {
                ForEach(SidebarServerIcon.allCases, id: \.self) { icon in
                    Button { preferences.set(key, icon.rawValue) } label: {
                        VStack(spacing: 6) {
                            SidebarServerMark(state: .connected, icon: icon)
                            Text(icon.rawValue.capitalized).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color(icon == chosen ? palette.text : palette.secondary))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(palette.hover).opacity(icon == chosen ? 1 : 0.35)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(icon == chosen ? Color(palette.accent) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("DesktopSetting-\(key)-\(icon.rawValue)")
                    .accessibilityAddTraits(icon == chosen ? .isSelected : [])
                }
            }
        }
        .id(DesktopRegistryRow.identifier(key))
    }
}
