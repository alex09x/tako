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
import SwiftUI
import TakoKit

extension SessionSidebarRowView {
    // MARK: - Helpers

    var isNavSelected: Bool { selectedIndex == index }
    var isTabActive: Bool { item.isSelected }
    /// What the row draws; calm where `status-show = false` hides the status.
    var state: Tako.SurfaceState { showsStatus ? item.surfaceState : .idle }
    /// The second line's ordinary colour (`sidebar-secondary-text`).
    private var quiet: Color { Color(nsColor: secondaryText.color) }

    var sessionTitleColor: Color {
        if state == .offline {
            return Color(nsColor: T.faint)
        }
        return Color(nsColor: isTabActive ? T.textActive : T.textInactive)
    }

    var rowBackgroundColor: Color {
        if isTabActive {
            if let tint = pluginLayout?.tint { return tint.opacity(0.18) }
            return Color(nsColor: T.surfaceActive)
        }
        if isNavSelected {
            return Color(nsColor: T.surfaceHover)
        }
        return Color.clear
    }

    /// The session's workspace, grouped by status: its colour (the automatic
    /// one when none was chosen) and its name on hover and for VoiceOver.
    func workspaceBadge(_ ws: SidebarStatusBucket.WorkspaceBadge) -> some View {
        Circle()
            .fill(Color(nsColor: T.workspaceColor(for: ws.color)))
            .frame(width: 6, height: 6)
            .help(ws.name)
            .accessibilityElement()
            .accessibilityLabel("Workspace \(ws.name)")
            .accessibilityIdentifier("SidebarRowWorkspace-\(ws.id.uuidString.lowercased())")
    }

    func closeRowButton(action: @escaping () -> Void, isChild: Bool) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(Color(nsColor: T.dim))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("SessionSidebarCloseButton")
        .accessibilityLabel(isChild ? "Close pane" : "Close session")
        .help(isChild ? "Close pane" : "Close session")
    }

    @ViewBuilder
    func keyboardSelectionBorder(cornerRadius: CGFloat) -> some View {
        if isNavSelected && !isTabActive {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(nsColor: T.ember).opacity(0.6), lineWidth: 1.0)
        }
    }

    var sessionSecondLineContent: (text: String, color: Color, truncation: Text.TruncationMode)? {
        // Words, not an indicator: a question or an error is told either way.
        let state = item.surfaceState
        // §5.5: For waiting session, show the agent question in Claw #FF7A3D instead of path
        if state == .waiting {
            let prompt = item.latestNotification
                ?? item.userDescription
                ?? (item.status == .needsApproval ? "Approval required" : "Waiting for input…")
            return (prompt, Color(nsColor: T.claw), .tail)
        }

        // Sessions UI 5a: a live program says where it runs while its
        // output arrives, and how long it has been quiet otherwise.
        if let text = item.liveSecondLine {
            return (text, quiet, state == .live(flowing: true) ? .middle : .tail)
        }

        // §5.5: For failed session, show error message / exit info in #D54E53 if available
        if state == .failed, let errNote = item.latestNotification ?? item.userDescription, !errNote.isEmpty {
            return (errNote, Color(nsColor: T.error), .tail)
        }

        var parts: [String] = []
        if let pwd = item.workingDirectory, !pwd.isEmpty {
            parts.append(Tako.formatCompactDirectory(pwd))
        }
        if let branch = item.gitBranch, !branch.isEmpty {
            let dirtySuffix = branch.contains("±") ? "" : item.gitDirtySuffix
            parts.append("⎇ \(branch)\(dirtySuffix)")
        }
        if let ports = item.listeningPorts, !ports.isEmpty {
            parts.append(ports.map { ":\($0)" }.joined(separator: ", "))
        }
        if parts.isEmpty, let notif = item.latestNotification, !notif.isEmpty {
            return (notif, quiet, .tail)
        }
        guard !parts.isEmpty else { return nil }
        return (parts.joined(separator: " · "), quiet, .middle)
    }

    @ViewBuilder
    var descriptionSection: some View {
        if editingItemId == item.id {
            HStack(spacing: 4) {
                TextField("Add description...", text: $editingDescriptionText, onCommit: {
                    store.setDescription(editingDescriptionText, for: item.id)
                    editingItemId = nil
                })
                .textFieldStyle(.plain)
                .font(Font(T.monoFont(size: 10)))
                .foregroundColor(Color(nsColor: T.textActive))
                .onKeyPress(.escape) {
                    editingItemId = nil
                    return .handled
                }

                Button(action: {
                    store.setDescription(editingDescriptionText, for: item.id)
                    editingItemId = nil
                }) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color(nsColor: T.ok))
                }
                .buttonStyle(.plain)
            }
        } else if let desc = item.userDescription, !desc.isEmpty {
            HStack(spacing: 4) {
                Text(desc)
                    .font(Font(T.monoFont(size: 10)))
                    .foregroundColor(Color(nsColor: T.dim))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }
}
