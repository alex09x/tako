// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension View {
    /// Attach to the content, so nested scroll views always find their own clip view.
    func pluginScrollTrack(horizontal: Bool = false) -> some View {
        padding(.trailing, 10).padding(.bottom, horizontal ? 10 : 0)
            .background(PluginTrackAnchor(horizontal: horizontal).allowsHitTesting(false))
    }
}

private struct PluginTrackAnchor: NSViewRepresentable {
    let horizontal: Bool

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.horizontal = horizontal
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {
        view.horizontal = horizontal
        view.attach()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        var horizontal = false
        private var tracks: [Track] = []
        private weak var host: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { attach() }
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if window != nil { attach() }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func detach() {
            tracks.forEach { $0.removeFromSuperview() }
            tracks = []
            host = nil
        }

        func attach() {
            guard let scroll = enclosingScrollView, scroll !== host, let doc = scroll.documentView else { return }
            detach()
            host = scroll
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            doc.postsFrameChangedNotifications = true
            for vertical in horizontal ? [true, false] : [true] {
                let track = Track()
                track.vertical = vertical
                track.host = scroll
                track.reserveCorner = horizontal
                scroll.addSubview(track, positioned: .above, relativeTo: nil)
                tracks.append(track)
                for (source, event) in [(clip, NSView.boundsDidChangeNotification),
                                        (clip, NSView.frameDidChangeNotification),
                                        (doc, NSView.frameDidChangeNotification)] {
                    NotificationCenter.default.addObserver(track, selector: #selector(Track.refresh),
                                                           name: event, object: source)
                }
                track.refresh()
            }
        }
    }

    final class Track: NSView {
        weak var host: NSScrollView?
        var vertical = true
        var reserveCorner = false
        private var knob: CGRect = .zero
        private var hovering = false
        private var grab: CGFloat?
        private var area: NSTrackingArea?
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(next)
            area = next
        }

        private var length: CGFloat { vertical ? bounds.height : bounds.width }
        private var extent: CGFloat { vertical ? knob.height : knob.width }
        private var start: CGFloat { vertical ? knob.minY : knob.minX }

        @objc func refresh() {
            guard let host, let doc = host.documentView else { return }
            let clip = host.contentView
            let rect = clip.frame
            let total = vertical ? doc.frame.height : doc.frame.width
            let viewport = vertical ? clip.bounds.height : clip.bounds.width
            isHidden = total <= viewport + 0.5 || viewport < 20
            guard !isHidden else { return }
            let inset: CGFloat = reserveCorner ? 10 : 0
            frame = vertical
                ? CGRect(x: rect.maxX - 10, y: rect.minY + (host.isFlipped ? 0 : inset), width: 10, height: rect.height - inset)
                : CGRect(x: rect.minX, y: host.isFlipped ? rect.maxY - 10 : rect.minY, width: rect.width - inset, height: 10)
            let offset = vertical ? (doc.isFlipped ? clip.bounds.minY : total - clip.bounds.maxY) : clip.bounds.minX
            let size = min(length, max(24, length * viewport / total))
            let pos = (length - size) * min(1, max(0, offset / (total - viewport)))
            let width: CGFloat = hovering || grab != nil ? 5 : 3
            knob = vertical ? CGRect(x: 8.5 - width, y: pos, width: width, height: size)
                            : CGRect(x: pos, y: 8.5 - width, width: size, height: width)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            Tako.LivingTokens.ember.withAlphaComponent(hovering || grab != nil ? 1 : 0.7).setFill()
            NSBezierPath(roundedRect: knob, xRadius: 2.5, yRadius: 2.5).fill()
        }

        override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
        override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
        override func mouseUp(with event: NSEvent) { grab = nil; refresh() }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let delta = (vertical ? point.y : point.x) - start
            grab = (0...extent).contains(delta) ? delta : extent / 2
            mouseDragged(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let host, let doc = host.documentView, let grab, length > extent else { return }
            let point = convert(event.locationInWindow, from: nil)
            let fraction = min(1, max(0, ((vertical ? point.y : point.x) - grab) / (length - extent)))
            let clip = host.contentView
            var origin = clip.bounds.origin
            if vertical {
                origin.y = (doc.isFlipped ? fraction : 1 - fraction) * (doc.frame.height - clip.bounds.height)
            } else {
                origin.x = fraction * (doc.frame.width - clip.bounds.width)
            }
            clip.scroll(to: origin)
            host.reflectScrolledClipView(clip)
            refresh()
        }
    }
}
