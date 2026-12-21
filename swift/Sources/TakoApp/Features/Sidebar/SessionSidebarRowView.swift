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

/// Row component for an individual session (Level 1) or split pane / subagent (Level 2) in Session Sidebar (Spec 1b §5).
struct SessionSidebarRowView: View {
    let item: SessionSidebarItem
    let index: Int
    let selectedIndex: Int
    let targetWindow: NSWindow?
    @Binding var editingItemId: String?
    @Binding var editingDescriptionText: String
    @Binding var isPresented: Bool
    /// The moment to draw the row at; nil draws it live, with animation
    /// frames only while its state moves.
    var now: Date? = nil
    var reduceMotion: Bool = false
    /// No frames at all: the window is hidden or the app has been away.
    var motionPaused: Bool = false
    var onSelect: () -> Void = {}
    var onClose: (() -> Void)? = nil
    /// `sidebar-style`; the row's sizes come from it (`SidebarRowMetrics`).
    var style: SidebarStyle = .classic
    /// Grouped by status, the row shows its workspace as a dot beside the title.
    var workspace: SidebarStatusBucket.WorkspaceBadge? = nil
    /// `sidebar-text-size` and `sidebar-secondary-text`.
    var textSize: SidebarTextSize = .standard
    var secondaryText: SidebarSecondaryText = .standard
    var pluginLayout: SidebarPlugin.Layout? = nil
    /// `status-show`, read when the row is built so a change draws it again.
    var showsStatus = LivingAnimationState.shared.statusShown
    private var m: SidebarRowMetrics { .of(style, textScale: textSize.scale) }

    @ObservedObject var store = SessionSidebarStore.shared
    @ObservedObject private var subagentStore = SubagentHierarchyStore.shared
    /// Bumped when a state that moves once comes to rest, so the row is
    /// drawn again and its frames stop.
    @State private var restCount = 0
    @State private var isHovering = false

    typealias T = Tako.LivingTokens

    private var animationKey: String { "sidebar-\(item.id)" }

    @ViewBuilder
    var body: some View {
        if now != nil {
            shakingRow(moving: true)
        } else {
            let elapsed = LivingAnimationState.shared.elapsedInState(for: animationKey, state: state, now: Date())
            let moving = LivingMotion.isMoving(state, elapsed: elapsed, reduceMotion: reduceMotion)
            let _ = restCount
            shakingRow(moving: moving)
                .task(id: LivingMotion.RestKey(state: state, reduceMotion: reduceMotion)) {
                    guard let wait = LivingMotion.remaining(state, elapsed: elapsed, reduceMotion: reduceMotion) else { return }
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    if !Task.isCancelled { restCount += 1 }
                }
        }
    }

    /// The parts of the row that move take frames of their own
    /// (`SidebarRowClock`); the rest is drawn once per change.
    private func clock<Content: View>(moving: Bool, @ViewBuilder _ content: @escaping (Date, TimeInterval) -> Content) -> SidebarRowClock<Content> {
        SidebarRowClock(fixed: now, key: animationKey, state: state, moving: moving, paused: motionPaused, content: content)
    }

    /// Who draws a row's ring: SwiftUI, at a snapshot's moment; the row's
    /// status layer, as a pill's draws its own; or a layer of its own, for a
    /// pane row, whose border shows another state than its ring.
    private enum RingPainter { case swiftUI, rowLayer, ownLayer }

    /// The status ring: a fixed 14 pt place in the row's layout, the ring
    /// drawn over it. In the layout itself, every frame of the ring had the
    /// whole list laid out again.
    private func ring(moving: Bool, painter: RingPainter) -> some View {
        Color.clear
            .frame(width: StatusRingSize.small.rawValue, height: StatusRingSize.small.rawValue)
            .anchorPreference(key: SidebarRingAnchorKey.self, value: .bounds) { $0 }
            .overlay {
                switch painter {
                case .swiftUI:
                    clock(moving: moving) { now, elapsedInState in
                        StatusRingView(
                            state: state,
                            size: .small,
                            now: now,
                            elapsedInState: elapsedInState,
                            reduceMotion: reduceMotion,
                            pulses: item.live?.pulses ?? 0
                        )
                        .scaleEffect(m.ringScale)
                    }
                case .ownLayer:
                    SidebarStatusLayerView(state: state, ringCenter: nil, cornerRadius: 0, reduceMotion: reduceMotion,
                                           paused: motionPaused, pulses: item.live?.pulses ?? 0,
                                           ringOnly: StatusRingSize.small.rawValue * m.ringScale, pulseSources: item.surfaceIds)
                case .rowLayer:
                    EmptyView()
                }
            }
    }

    /// A live row's status is drawn by Core Animation, as a pill tab's is
    /// (`SidebarStatusLayerView`): the render server runs it, and SwiftUI
    /// draws the row again only when what it shows changes. A snapshot's, at
    /// its fixed moment, is drawn by SwiftUI.
    private var layered: Bool { now == nil }

    /// A failure shakes the whole row: the one motion with a clock around all
    /// of it, running for its half second and still otherwise. The row is
    /// always inside it: a row that left a wrapper of its own was a new row,
    /// with a new status layer -- a failure fixed while it shook lost the
    /// done pop and glint, and every row was rebuilt as its shake ended.
    private func shakingRow(moving: Bool) -> some View {
        let shakes = state == .failed && !reduceMotion && moving
        return clock(moving: shakes) { _, elapsed in
            rowContent(moving: moving).offset(x: shakes ? LivingAnimationState.failedShakeOffset(elapsed: elapsed) : 0)
        }
    }

    @ViewBuilder
    private func rowContent(moving: Bool) -> some View {
        if item.isChild {
            paneChildRow(moving: moving)
        } else {
            sessionParentRow(moving: moving)
        }
    }

    // MARK: - Level 1: Session Row (§5.5)

    private func sessionParentRow(moving: Bool) -> some View {
        // Reference A01 `.row`: 46 pt, radius 8, padding 5/5/5/3 inside a 1 pt
        // border, title 12.5/500, meta 11 under the title (33 pt in).
        let shape = SidebarChromeMetrics.of(style)
        let radius = pluginLayout?.radius.map { CGFloat($0) } ?? shape.rowRadius
        let vPad = m.rowVerticalPadding
        let glowBacking: NSColor = isTabActive ? T.surfaceActive : (isNavSelected ? T.surfaceHover : T.body)
        let second = m.showsSecondLine(for: item.surfaceState) ? sessionSecondLineContent : nil
        let indent = m.secondLineIndent - (showsStatus ? 0 : StatusRingSize.small.rawValue + m.gap)

        return VStack(alignment: .leading, spacing: 2) {
            // Line 1: chevron (10pt) -> gap -> ring S=14 -> gap -> title -> timer/"NN%" -> Ø5 unread dot
            HStack(spacing: m.gap) {
                if item.hasChildren {
                    Button(action: { store.toggleRowCollapsed(item) }) {
                        Text(item.isCollapsed ? "▸" : "▾")
                            .font(Font(T.monoFont(size: 9, weight: .regular)))
                            .foregroundColor(Color(nsColor: T.faint))
                            .frame(width: 12, height: 16, alignment: .center)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.isCollapsed ? "Expand session panes" : "Collapse session panes")
                    .help(item.isCollapsed ? "Expand session panes" : "Collapse session panes")
                } else {
                    Color.clear.frame(width: 12, height: 16)
                }

                if showsStatus {
                    ring(moving: moving, painter: layered ? .rowLayer : .swiftUI)
                        .help("Status: \(item.status.rawValue)")
                }

                HStack(spacing: 6) {
                    SidebarRowTitle(item: item, targetWindow: targetWindow, font: m.titleFont, color: sessionTitleColor)
                    if let workspace { workspaceBadge(workspace) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if m.inlineSecondLine, let second {
                    Text(second.text)
                        .font(Font(m.metaFont))
                        .foregroundColor(second.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // Up to 45% of the row; the title, flexible, takes the rest.
                        .frame(maxWidth: 110, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let meta = item.metaDisplayText {
                    SessionSidebarMetaLabel(text: meta, style: item.metaStyle)
                }

                if item.unreadCount > 0 || (state == .failed && !isTabActive && item.exitCode == nil) {
                    Circle()
                        .fill(Color(nsColor: T.claw))
                        .frame(width: 5, height: 5)
                }

                if isHovering, let onClose {
                    closeRowButton(action: onClose, isChild: false)
                }
            }
            .frame(height: m.titleHeight)

            SidebarRenameErrorLine(item: item, targetWindow: targetWindow)
                .padding(.leading, indent)

            // Line 2: under the title (33 pt in the reference = 12 + 7 + 14)
            if !m.inlineSecondLine, let secondLine = second {
                HStack(spacing: 6) {
                    Text(secondLine.text)
                        .font(Font(m.metaFont))
                        .foregroundColor(secondLine.color)
                        .lineLimit(1)
                        .truncationMode(secondLine.truncation)
                    Spacer(minLength: 0)
                }
                .frame(height: m.secondLineHeight)
                .padding(.leading, indent)
            }

            if editingItemId == item.id || !(item.userDescription?.isEmpty ?? true) {
                descriptionSection
                    .padding(.leading, indent)
            }
        }
        .padding(.leading, shape.rowLeading)
        .padding(.trailing, shape.rowTrailing)
        .padding(.vertical, vPad)
        // Behind the text, over the row's fill, as the glint is in the design;
        // the ring, the border, the line and the glow do not reach the text.
        .backgroundPreferenceValue(SidebarRingAnchorKey.self) { anchor in
            if layered {
                GeometryReader { geo in
                    SidebarStatusLayerView(
                        state: state,
                        ringCenter: anchor.map { CGPoint(x: geo[$0].midX, y: geo[$0].midY) },
                        cornerRadius: radius,
                        reduceMotion: reduceMotion,
                        paused: motionPaused,
                        pulses: item.live?.pulses ?? 0,
                        progressInset: 8,  // 4a `.pfill` left: 8px
                        cometForProgress: true,
                        pulseSources: item.surfaceIds,
                        ringScale: m.ringScale
                    )
                }
            }
        }
        .background {
            if !layered {
                clock(moving: moving) { _, elapsedInState in
                    DoneGlintBackground(state: state, cornerRadius: radius, elapsedInState: elapsedInState, reduceMotion: reduceMotion)
                }
            }
        }
        .background {
            if !layered {
                clock(moving: moving) { now, _ in
                    LivingSurfaceOuterGlow(
                        state: state,
                        cornerRadius: radius,
                        backingColor: glowBacking,
                        now: now,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: radius)
                .fill(rowBackgroundColor)
        )
        .overlay {
            if !layered {
                clock(moving: moving) { now, elapsedInState in
                    LivingSurfaceEffectsOverlay(
                        state: state,
                        cornerRadius: radius,
                        cometLineWidth: 1.0,
                        showsCometForProgress: true,
                        showsBottomProgressLine: true,
                        progressInsetLeft: 8,
                        drawsDoneGlint: false,
                        now: now,
                        elapsedInState: elapsedInState,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .overlay(keyboardSelectionBorder(cornerRadius: radius))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onPress {
            onSelect()
            SidebarRowTitle.renameIfDoubleClick(item, in: targetWindow)
        }
        .accessibilityAction(named: Text("Close Session")) { onClose?() }
        .padding(.horizontal, m.rowMarginHorizontal)
        .padding(.vertical, pluginLayout?.gap.map { CGFloat($0) / 2 } ?? m.rowMarginVertical)
    }

    // MARK: - Level 2: Split Pane / Subagent Row (§5.6)

    private func paneChildRow(moving: Bool) -> some View {
        let radius = m.childRadius
        let paneEffectState: Tako.SurfaceState = (state == .working || state == .failed) ? state : .idle
        let vPad: CGFloat = m.childVerticalPadding + (paneEffectState == .working ? 1 : 0)
        let hPad: CGFloat = m.childHorizontalPadding + (paneEffectState == .working ? 1 : 0)
        let indent: CGFloat = showsStatus ? 21 : 0

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                if showsStatus { ring(moving: moving, painter: layered ? .ownLayer : .swiftUI) }

                SidebarRowTitle(item: item, targetWindow: targetWindow, font: m.childFont,
                                color: Color(nsColor: state == .offline ? T.faint : T.textInactive))
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let meta = item.metaDisplayText {
                    SessionSidebarMetaLabel(text: meta, style: item.metaStyle)
                }

                if item.unreadCount > 0 || (state == .failed && !isTabActive && item.exitCode == nil) {
                    Circle()
                        .fill(Color(nsColor: T.claw))
                        .frame(width: 5, height: 5)
                }

                if m.showsChildTag, let tag = item.compactPaneTag {
                    Text(tag)
                        .font(Font(T.monoFont(size: 9.5, weight: .semibold)))
                        .foregroundColor(Color(nsColor: T.textInactive))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: T.badge)))
                }

                if isHovering, let onClose {
                    closeRowButton(action: onClose, isChild: true)
                }
            }
            .frame(height: 15)

            SidebarRenameErrorLine(item: item, targetWindow: targetWindow)
                .padding(.leading, indent)

            if let pwd = item.paneDirectoryToShow {
                Text(Tako.formatCompactDirectory(pwd))
                    .font(Font(T.monoFont(size: 10.5 * textSize.scale, weight: .regular)))
                    .foregroundColor(Color(nsColor: secondaryText.color))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, indent)
            }
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(
            RoundedRectangle(cornerRadius: radius)
                .fill(isNavSelected ? Color(nsColor: T.surfaceHover) : Color.clear)
        )
        .overlay {
            if m.showsTreeLines {
                SidebarPaneTreeConnectorShape().stroke(Color(nsColor: T.badge), lineWidth: 1.0)
            }
        }
        .overlay {
            if !layered {
                clock(moving: moving) { now, elapsedInState in
                    LivingSurfaceEffectsOverlay(
                        state: paneEffectState,
                        cornerRadius: radius,
                        cometLineWidth: 1.0,
                        now: now,
                        elapsedInState: elapsedInState,
                        reduceMotion: reduceMotion
                    )
                }
            } else if paneEffectState != .idle {
                SidebarStatusLayerView(state: paneEffectState, ringCenter: nil, cornerRadius: radius,
                                       reduceMotion: reduceMotion, paused: motionPaused, pulses: 0, drawsRing: false)
            }
        }
        .overlay(keyboardSelectionBorder(cornerRadius: radius))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onPress {
            onSelect()
            SidebarRowTitle.renameIfDoubleClick(item, in: targetWindow)
        }
        .accessibilityAction(named: Text(FloatingPaneCopy.close)) { onClose?() }
        .padding(.leading, m.childIndent)
        .padding(.trailing, m.rowMarginHorizontal)
        .padding(.vertical, m.rowMarginVertical)
    }
}
