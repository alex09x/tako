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
import Testing
@testable import Tako

/// `status-show = false` leaves no ring behind, and no gap where it was.
@MainActor @Suite(.serialized)
struct StatusHiddenTests {
    private func withStatus<T>(shown: Bool, _ body: () throws -> T) rethrows -> T {
        let anim = LivingAnimationState.shared
        let previous = DesktopPresentation.shared.preferences
        anim.applyStatusPreferences(DesktopPreferences { $0 == "status-show" ? String(shown) : nil })
        defer { anim.applyStatusPreferences(previous) }
        return try body()
    }

    private func layers(_ root: CALayer) -> [Tako.TabStatusLayer] {
        (root.sublayers ?? []).flatMap { ($0 as? Tako.TabStatusLayer).map { [$0] } ?? layers($0) }
    }

    private func hosts(_ root: NSView) -> [StatusLayerHostView] {
        root.subviews.flatMap { ($0 as? StatusLayerHostView).map { [$0] } ?? hosts($0) }
    }

    /// Visible rings in a strip of two tabs, and the widths of the tabs.
    private func strip() -> (rings: Int, widths: [CGFloat]) {
        let a = makeWindow(title: "a tab with a name"), b = makeWindow(title: "another tab here")
        defer { Tako.CustomTabGroup.leave(a); Tako.CustomTabGroup.leave(b); a.close(); b.close() }
        Tako.CustomTabGroup.join(b, to: a, select: false)
        let bar = Tako.TabBarView(frame: NSRect(x: 0, y: 0, width: 700, height: 38))
        a.contentView?.addSubview(bar)
        _ = snapshot(bar)
        let rings = bar.layer.map(layers)?.filter { !$0.isHidden && !$0.ringContainer.isHidden }.count ?? 0
        return (rings, bar.tabs.map(\.frame.width))
    }

    @Test func tabsLoseTheRingAndItsGap() {
        let shown = withStatus(shown: true, strip)
        let hidden = withStatus(shown: false, strip)
        #expect(shown.rings == 2)
        #expect(hidden.rings == 0)
        #expect(shown.widths.count == 2 && hidden.widths.count == 2)
        for (before, after) in zip(shown.widths, hidden.widths) {
            // Widths are rounded to an even number of points.
            #expect(abs(before - after - 21) <= 1, "\(before) to \(after)")
        }
    }

    @Test func sidebarRowsLoseTheRingAndKeepTheirHeight() {
        func row(_ state: Tako.SurfaceState, isChild: Bool) -> (rings: Int, height: CGFloat) {
            let item = MotionSurfaceHarness.item(state, isChild: isChild, pulses: 0)
            // No fixed moment: the row draws its status in layers, as in the app.
            let view = SessionSidebarRowView(item: item, index: 0, selectedIndex: -1, targetWindow: nil,
                                             editingItemId: .constant(nil), editingDescriptionText: .constant(""),
                                             isPresented: .constant(true), now: nil,
                                             reduceMotion: true, onSelect: {})
            let hosting = NSHostingView(rootView: view.frame(width: 248))
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            return (hosts(hosting).filter { !$0.statusLayer.ringContainer.isHidden }.count, hosting.frame.height)
        }
        for isChild in [false, true] {
            let idle = withStatus(shown: true) { row(.idle, isChild: isChild) }
            for state in [Tako.SurfaceState.idle, .working, .waiting, .failed] {
                let shown = withStatus(shown: true) { row(state, isChild: isChild) }
                let hidden = withStatus(shown: false) { row(state, isChild: isChild) }
                #expect(shown.rings > 0, "\(state), child \(isChild): the ring was not found")
                #expect(hidden.rings == 0, "\(state), child \(isChild)")
                #expect(abs(hidden.height - idle.height) < 0.01, "\(state), child \(isChild): not as tall as a calm row")
            }
        }
    }
}
