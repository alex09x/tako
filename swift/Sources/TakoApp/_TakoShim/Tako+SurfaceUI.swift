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
import UniformTypeIdentifiers

// The SwiftUI face of a surface. Upstream's split views compose these, so the
// shapes and names are its own; the contents are our `SurfaceView`.

extension UTType {
    /// Drag payload identifying a surface being dragged between splits.
    static let takoSurfaceId = UTType(exportedAs: "com.tako.surface-id")
}

extension Tako {
    /// Hosts a `SurfaceView` in SwiftUI.
    struct SurfaceWrapper: NSViewRepresentable {
        let surfaceView: SurfaceView
        var isSplit: Bool = false

        func makeNSView(context: Context) -> SurfaceHostingView {
            surfaceView.setContentHuggingPriority(.defaultLow, for: .horizontal)
            surfaceView.setContentHuggingPriority(.defaultLow, for: .vertical)
            surfaceView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            surfaceView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            focusIfNeeded()
            return SurfaceHostingView(surfaceView: surfaceView)
        }

        private func focusIfNeeded() {
            DispatchQueue.main.async { [weak surfaceView] in
                guard let surfaceView, let window = surfaceView.window else { return }
                let controller = window.windowController as? TerminalController
                if let pending = controller?.floatingCanvas.pendingFocus,
                   pending.surfaceId != surfaceView.id {
                    return
                }
                if window.firstResponder == nil || window.firstResponder === window.contentView || window.firstResponder is NSWindow {
                    if controller?.focusedSurface == nil || controller?.focusedSurface === surfaceView {
                        window.makeFirstResponder(surfaceView)
                    }
                }
            }
        }

        func updateNSView(_ nsView: SurfaceHostingView, context: Context) {
            if nsView.mount(surfaceView) { focusIfNeeded() }
            nsView.needsLayout = true
        }
    }

    /// The surface plus whatever debugging chrome the inspector adds. With the
    /// inspector closed this is just the surface.
    ///
    /// It also publishes the focused surface's state upward. That is how the
    /// window learns its title, its proxy icon and its cell size: upstream's
    /// controller reads these focused values, and with nothing publishing
    /// them a window keeps the placeholder title forever.
    struct InspectableSurface: View {
        @ObservedObject var surfaceView: SurfaceView
        @ObservedObject var attentionManager: AttentionManager = .shared
        @ObservedObject var overlayStore: OverlayStore = .shared
        @ObservedObject var diffReviewStore: DiffReviewStore = .shared
        var isSplit: Bool = false
        @State private var draggingPane = false

        init(surfaceView: SurfaceView, isSplit: Bool = false) {
            self.surfaceView = surfaceView
            self.isSplit = isSplit
        }

        /// Which of the overlays that cover the pane show: a file's, a review's.
        private var coveringOverlays: [Bool] {
            [overlayStore.overlay(for: surfaceView.id) != nil,
             diffReviewStore.session(for: surfaceView.id) != nil]
        }

        var body: some View {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if isSplit {
                        PaneDragHandle(surfaceView: surfaceView) { draggingPane = $0 }
                            .frame(height: 14)
                    }
                    SurfaceWrapper(surfaceView: surfaceView, isSplit: isSplit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(surfaceView.pluginCard == nil ? 1 : 0)
                        .allowsHitTesting(surfaceView.pluginCard == nil)
                        .overlay {
                            if let card = surfaceView.pluginCard {
                                PluginCardBody(surface: surfaceView, card: card)
                            }
                        }
                }
                VStack(spacing: 4) {
                    BroadcastInputBannerView(paneId: surfaceView.id)
                    InputOwnershipHeaderView(
                        paneId: surfaceView.id,
                        isSecureInput: SecureInput.shared.isSecure(for: surfaceView) || surfaceView.isSecureInput
                    )
                }
                if let searchState = surfaceView.searchState,
                   !(SecureInput.shared.isSecure(for: surfaceView) || surfaceView.isSecureInput) {
                    HStack {
                        Spacer()
                        SurfaceSearchBar(surfaceView: surfaceView, searchState: searchState)
                            .padding(8)
                    }
                }
                if let filterState = surfaceView.outputFilterState {
                    HStack {
                        Spacer()
                        OutputFilterBar(surfaceView: surfaceView, filterState: filterState)
                            .padding(8)
                    }
                }
                // A split already owns its own surface. Its direction only records how it opened.
                if let overlay = overlayStore.overlay(for: surfaceView.id) {
                    ArtifactOverlayView(overlay: overlay, surfaceView: surfaceView)
                        .transition(.opacity)
                }
                if let reviewSession = diffReviewStore.session(for: surfaceView.id) {
                    DiffReviewView(session: reviewSession, surfaceView: surfaceView)
                        .id("diff_review_\(surfaceView.id)_\(reviewSession.comments.count)_\(reviewSession.selectedFile ?? "")")
                        .transition(.opacity)
                }
            }
            // Their .transition(.opacity) plays only inside an animation:
            // the overlays that cover the pane fade in and out over 0.15 s.
            .animation(.easeInOut(duration: 0.15), value: coveringOverlays)
            .focusedValue(\.takoSurfaceView, surfaceView)
            .focusedValue(\.takoSurfacePwd, surfaceView.pwd ?? "")
            .focusedValue(\.takoSurfaceCellSize, surfaceView.cellSize)
            .preference(key: DraggingSurfaceKey.self, value: draggingPane ? surfaceView.id : nil)
        }
    }

    /// The find bar over a surface. Return goes to the next (older) match,
    /// shift-return to the previous one, escape closes the bar.
    struct SurfaceSearchBar: View {
        let surfaceView: SurfaceView
        @ObservedObject var searchState: Tako.OSSurfaceView.SearchState
        @FocusState private var fieldFocused: Bool

        init(surfaceView: SurfaceView, searchState: Tako.OSSurfaceView.SearchState) {
            self.surfaceView = surfaceView
            self.searchState = searchState
        }

        var body: some View {
            HStack(spacing: 6) {
                TextField("Find", text: $searchState.needle)
                    .accessibilityIdentifier("TerminalFindField")
                    .textFieldStyle(.plain)
                    .frame(width: 180)
                    .focused($fieldFocused)
                    .onSubmit { submit(shift: NSEvent.modifierFlags.contains(.shift)) }
                    .onExitCommand { surfaceView.findHide(surfaceView) }
                Text(Self.counter(selected: searchState.selected, total: searchState.total))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { surfaceView.findPrevious(surfaceView) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless)
                    .help("Next Match Below")
                Button { surfaceView.findNext(surfaceView) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless)
                    .help("Next Match Above")
                Button { surfaceView.findHide(surfaceView) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Hide Find Bar")
            }
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .onAppear { DispatchQueue.main.async { fieldFocused = true } }
            .onReceive(NotificationCenter.default.publisher(for: .takoSearchFocus)) { note in
                if note.object as? SurfaceView === surfaceView { fieldFocused = true }
            }
        }

        func submit(shift: Bool) {
            if shift {
                surfaceView.findPrevious(surfaceView)
            } else {
                surfaceView.findNext(surfaceView)
            }
        }

        /// "2/5" with a match selected, "0/0" with none, blank before the
        /// first search has run.
        static func counter(selected: UInt?, total: UInt?) -> String {
            guard let total else { return "" }
            guard let selected, total > 0 else { return "0/\(total)" }
            return "\(selected + 1)/\(total)"
        }
    }

    /// The output filter bar over a surface (Focus mode - E5).
    /// Text or regex query filters scrollback in-place without buffer mutation.
    /// Escape closes the bar, restoring complete scrollback immediately.
    struct OutputFilterBar: View {
        let surfaceView: SurfaceView
        @ObservedObject var filterState: OutputFilterState
        @FocusState private var fieldFocused: Bool

        init(surfaceView: SurfaceView, filterState: OutputFilterState) {
            self.surfaceView = surfaceView
            self.filterState = filterState
        }

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                TextField("Focus filter (text or regex)", text: $filterState.query)
                    .textFieldStyle(.plain)
                    .frame(width: 200)
                    .focused($fieldFocused)
                    .onChange(of: filterState.query) { newQuery in
                        surfaceView.updateOutputFilter(query: newQuery, isRegex: filterState.isRegex)
                    }
                    .onExitCommand {
                        surfaceView.closeOutputFilter()
                    }
                Toggle("Regex", isOn: $filterState.isRegex)
                    .toggleStyle(.button)
                    .font(.caption2)
                    .onChange(of: filterState.isRegex) { isRegex in
                        surfaceView.updateOutputFilter(query: filterState.query, isRegex: isRegex)
                    }
                Text("\(filterState.matchCount)/\(filterState.totalCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button {
                    surfaceView.closeOutputFilter()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Exit Focus Mode (Esc)")
            }
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .onAppear { fieldFocused = true }
        }
    }

    /// Reports which surface is currently being dragged, so a split can hide
    /// its own drop zone.
    struct DraggingSurfaceKey: PreferenceKey {
        static var defaultValue: SurfaceView.ID? { nil }
        static func reduce(value: inout SurfaceView.ID?, nextValue: () -> SurfaceView.ID?) {
            value = nextValue() ?? value
        }
    }
}

extension Tako.SurfaceView: Transferable {
    /// A dragged surface travels as its identifier; the receiving window
    /// looks up the live view rather than moving a serialized copy.
    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .takoSurfaceId) { surface in
            Data(surface.id.uuidString.utf8)
        } importing: { data in
            guard let value = String(data: data, encoding: .utf8), let id = UUID(uuidString: value),
                  let surface = await MainActor.run(body: { Tako.SurfaceView.find(for: id) }) else {
                throw PaneTransferError.unavailable
            }
            return surface
        }
    }
}

private enum PaneTransferError: Error { case unavailable }

// MARK: - Focused values

// SwiftUI carries the focused surface's state up to the window chrome, which
// is how the title bar knows the working directory and the resize overlay
// knows the cell size.

struct TakoSurfaceViewKey: FocusedValueKey {
    typealias Value = Tako.SurfaceView
}

struct TakoSurfacePwdKey: FocusedValueKey {
    typealias Value = String
}

struct TakoSurfaceCellSizeKey: FocusedValueKey {
    typealias Value = NSSize
}

extension FocusedValues {
    var takoSurfaceView: TakoSurfaceViewKey.Value? {
        get { self[TakoSurfaceViewKey.self] }
        set { self[TakoSurfaceViewKey.self] = newValue }
    }

    var takoSurfacePwd: TakoSurfacePwdKey.Value? {
        get { self[TakoSurfacePwdKey.self] }
        set { self[TakoSurfacePwdKey.self] = newValue }
    }

    var takoSurfaceCellSize: TakoSurfaceCellSizeKey.Value? {
        get { self[TakoSurfaceCellSizeKey.self] }
        set { self[TakoSurfaceCellSizeKey.self] = newValue }
    }
}

// MARK: - Last focused surface

/// The surface that most recently had focus, kept even after focus is lost so
/// menu actions still have a target.
struct TakoLastFocusedSurfaceKey: EnvironmentKey {
    static let defaultValue: Weak<Tako.SurfaceView>? = nil
}

extension EnvironmentValues {
    var takoLastFocusedSurface: Weak<Tako.SurfaceView>? {
        get { self[TakoLastFocusedSurfaceKey.self] }
        set { self[TakoLastFocusedSurfaceKey.self] = newValue }
    }
}

extension View {
    func takoLastFocusedSurface(_ surface: Weak<Tako.SurfaceView>?) -> some View {
        environment(\.takoLastFocusedSurface, surface)
    }
}
