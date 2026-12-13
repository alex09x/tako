/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import SwiftUI
import TakoKit
import os

/// This delegate is notified of actions and property changes regarding the terminal view. This
/// delegate is optional and can be used by a TerminalView caller to react to changes such as
/// titles being set, cell sizes being changed, etc.
protocol TerminalViewDelegate: AnyObject {
    /// Called when the currently focused surface changed. This can be nil.
    func focusedSurfaceDidChange(to: Tako.SurfaceView?)

    /// The URL of the pwd should change.
    func pwdDidChange(to: URL?)

    /// The cell size changed.
    func cellSizeDidChange(to: NSSize)

    /// Perform an action. At the time of writing this is only triggered by the command palette.
    func performAction(_ action: String, on: Tako.SurfaceView)

    /// A split tree operation
    func performSplitAction(_ action: TerminalSplitOperation)
}

/// The view model is a required implementation for TerminalView callers. This contains
/// the main state between the TerminalView caller and SwiftUI. This abstraction is what
/// allows AppKit to own most of the data in SwiftUI.
protocol TerminalViewModel: ObservableObject {
    /// The tree of terminal surfaces (splits) within the view. This is mutated by TerminalView
    /// and children. This should be @Published.
    var surfaceTree: SplitTree<Tako.SurfaceView> { get set }

    /// The command palette state.
    var commandPaletteIsShowing: Bool { get set }

    /// Whether the Find in All Tabs panel shows.
    var findAllIsShowing: Bool { get set }

    /// Whether the Notification Center panel shows (B4).
    var notificationCenterIsShowing: Bool { get set }

    /// Whether the Session Sidebar panel shows (B5).
    var sessionSidebarIsShowing: Bool { get set }

    /// Whether the Pane Overview overlay shows (B6).
    var paneOverviewIsShowing: Bool { get set }

    /// Whether pane overview rendering is suppressed for negative control tests.
    var paneOverviewRenderSuppressed: Bool { get set }

    /// The window hosting this terminal view, if any.
    var containingWindow: NSWindow? { get }
}

extension TerminalViewModel {
    var containingWindow: NSWindow? { nil }
    var paneOverviewRenderSuppressed: Bool {
        get { false }
        set {}
    }
}

/// The main terminal view. This terminal view supports splits.
struct TerminalView<ViewModel: TerminalViewModel>: View {
    @ObservedObject var tako: Tako.App

    // The required view model
    @ObservedObject var viewModel: ViewModel

    // An optional delegate to receive information about terminal changes.
    weak var delegate: (any TerminalViewDelegate)?

    /// The most recently focused surface, equal to `focusedSurface` when it is non-nil.
    @State private var lastFocusedSurface: Weak<Tako.SurfaceView>?

    /// Canvas focus belongs to its controller; it deliberately does not
    /// update the legacy SwiftUI focused-value state below.
    private var commandPaletteSurface: Tako.SurfaceView? {
        let canvasFocus = (viewModel as? BaseTerminalController)
            .flatMap { $0.usesFloatingCanvas ? $0.focusedSurface : nil }
        return [canvasFocus, lastFocusedSurface?.value].compactMap { $0 }
            .first(where: { viewModel.surfaceTree.contains($0) })
    }

    @State private var fullscreenRevision: Int = 0
    @StateObject private var windowPresentation = TerminalWindowPresentation()
    @ObservedObject private var plugins = PanelPlugins.shared

    // This seems like a crutch after switching from SwiftUI to AppKit lifecycle.
    @FocusState private var focused: Bool

    // Various state values sent back up from the currently focused terminals.
    @AppStorage(SessionSidebarWidth.defaultsKey, store: UserDefaults.tako)
    private var sessionSidebarWidth: Double = Double(SessionSidebarWidth.standard)

    @FocusedValue(\.takoSurfaceView) private var focusedSurface
    @FocusedValue(\.takoSurfacePwd) private var surfacePwd
    @FocusedValue(\.takoSurfaceCellSize) private var cellSize

    // The pwd of the focused surface as a URL
    private var pwdURL: URL? {
        guard let surfacePwd, surfacePwd != "" else { return nil }
        return URL(fileURLWithPath: surfacePwd)
    }

    var body: some View {
        switch tako.readiness {
        case .loading:
            Text("Loading")
        case .error:
            ErrorView()
        case .ready:
            let _ = fullscreenRevision
            let canvas = (viewModel as? BaseTerminalController)?.usesFloatingCanvas == true
            let owner: Tako.SurfaceView? = canvas ? nil : (viewModel.surfaceTree.first(where: { plugins.pinned.contains($0.id) })
                ?? commandPaletteSurface ?? viewModel.surfaceTree.first(where: { _ in true }))
            let manager = owner.map { plugins.managers.contains($0.id) } ?? false
            let docked = owner.map { plugins.panels($0.id, floating: false) } ?? []
            let floating = owner.map { plugins.panels($0.id, floating: true) } ?? []
            let ignoresTopSafeArea = (viewModel is BaseTerminalController || tako.config.macosTitlebarStyle == .hidden)
                && SessionSidebarChrome.ignoresTopSafeArea(for: viewModel.containingWindow)
            ZStack {
                HStack(spacing: 0) {
                    if viewModel.sessionSidebarIsShowing {
                        let controllerFocused = (viewModel as? BaseTerminalController).flatMap { $0.usesFloatingCanvas ? $0.focusedSurface : nil }
                        let activeSidebarSurface = [controllerFocused, focusedSurface, lastFocusedSurface?.value]
                            .compactMap { $0 }
                            .first(where: { viewModel.surfaceTree.contains($0) })
                            ?? viewModel.surfaceTree.first(where: { _ in true })
                        Group {
                            if let sidebarSurface = activeSidebarSurface {
                                TerminalSidebar(
                                    surface: sidebarSurface,
                                    isPresented: $viewModel.sessionSidebarIsShowing,
                                    window: viewModel.containingWindow,
                                    shortcut: tako.config.keyboardShortcut(for: "new_tab"),
                                    windowIsPresented: windowPresentation.isVisible
                                )
                            } else {
                                SessionSidebarView(
                                    isPresented: $viewModel.sessionSidebarIsShowing,
                                    containingWindow: viewModel.containingWindow,
                                    backgroundColor: Color(nsColor: Tako.LivingTokens.body).opacity(tako.config.backgroundOpacity),
                                    newSessionShortcut: tako.config.keyboardShortcut(for: "new_tab"),
                                    windowIsPresented: windowPresentation.isVisible
                                )
                            }
                        }
                        .frame(width: SessionSidebarWidth.clamped(CGFloat(sessionSidebarWidth)))
                        .overlay(alignment: .trailing) {
                            SessionSidebarResizeHandle(width: $sessionSidebarWidth)
                                .frame(width: SessionSidebarResizeHandle.hitWidth)
                                .offset(x: SessionSidebarResizeHandle.overhang)
                        }
                        .zIndex(1)
                    }

                    VStack(spacing: 0) {
                        // If we're running in debug mode we show a warning so that users
                        // know that performance will be degraded.
                        if Tako.info.mode == TAKO_BUILD_MODE_DEBUG || Tako.info.mode == TAKO_BUILD_MODE_RELEASE_SAFE {
                            DebugBuildWarningView()
                        }

                        Group {
                            if let baseController = viewModel as? BaseTerminalController, baseController.usesFloatingCanvas {
                                FloatingTerminalCanvasView(
                                    controller: baseController,
                                    store: baseController.floatingCanvas
                                )
                            } else {
                                TerminalSplitTreeView(
                                    tree: viewModel.surfaceTree,
                                    action: { handleSplitAction($0) }
                                )
                            }
                        }
                        // What finishes or waits out of sight (reference `.toasts`, top right).
                        .overlay(alignment: .topTrailing) { PaneToastStack().shellScheme() }
                        .environmentObject(tako)
                        .takoLastFocusedSurface(lastFocusedSurface)
                        .focused($focused)
                        .onAppear { self.focused = true }
                        .onChange(of: focusedSurface) { handleFocusedSurfaceChange($0) }
                        .onChange(of: pwdURL) { handlePwdChange($0) }
                        .onChange(of: cellSize) { handleCellSizeChange($0) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .overlay {
                        if let owner {
                            ForEach(floating) { item in
                                PluginPanel(surface: owner, engine: plugins, plugin: item, floating: true,
                                            windowVisible: windowPresentation.isVisible)
                                    .id(owner.id.uuidString + item.id)
                            }
                        }
                    }
                    if let owner, manager || !docked.isEmpty {
                        PluginDock(owner: owner, engine: plugins, panels: docked,
                                   manager: manager, visible: windowPresentation.isVisible)
                            .id(owner.id)
                    }
                }

                if let active = commandPaletteSurface {
                    LeaderHints(surface: active)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .allowsHitTesting(false)
                }
                if viewModel.findAllIsShowing {
                    FindAllView(
                        search: tako.crossSessionSearch,
                        isPresented: $viewModel.findAllIsShowing,
                        backgroundColor: tako.config.backgroundColor)
                }

                if let surfaceView = commandPaletteSurface ?? viewModel.surfaceTree.first(where: { _ in true }) {
                    TerminalCommandPaletteView(
                        surfaceView: surfaceView,
                        isPresented: $viewModel.commandPaletteIsShowing,
                        takoConfig: tako.config) { action in
                        handlePerformAction(action, on: surfaceView)
                    }
                }

                if viewModel.notificationCenterIsShowing {
                    NotificationCenterView(
                        isPresented: $viewModel.notificationCenterIsShowing,
                        backgroundColor: Color(nsColor: Tako.LivingTokens.body))
                    .shellScheme()
                }

                // Chrome over the terminals takes the shell's scheme and colours.
                if viewModel.paneOverviewIsShowing && !viewModel.paneOverviewRenderSuppressed {
                    PaneOverviewView(
                        isPresented: $viewModel.paneOverviewIsShowing,
                        backgroundColor: Color(nsColor: Tako.LivingTokens.body))
                    .shellScheme()
                }
            }
            .frame(maxWidth: .greatestFiniteMagnitude, maxHeight: .greatestFiniteMagnitude)
            .ignoresSafeArea(.container, edges: ignoresTopSafeArea ? .top : [])
            .onAppear { windowPresentation.bind(to: viewModel.containingWindow) }
            .onChange(of: viewModel.containingWindow) { _, window in windowPresentation.bind(to: window) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
                fullscreenRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
                fullscreenRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .fullscreenDidExit)) { _ in
                fullscreenRevision &+= 1
            }
        }
    }

    /// Extracted out of the `.onChange` modifier closure so it can be
    /// exercised directly in tests -- SwiftUI only invokes `onChange`
    /// closures during a live view update cycle, which a plain `view.body`
    /// construction in a test host never triggers.
    func handleFocusedSurfaceChange(_ newValue: Tako.SurfaceView?) {
        if let base = viewModel as? BaseTerminalController, base.usesFloatingCanvas {
            return
        }
        // We want to keep track of our last focused surface so even if
        // we lose focus we keep this set to the last non-nil value.
        guard newValue != nil else { return }
        lastFocusedSurface = .init(newValue)
        delegate?.focusedSurfaceDidChange(to: newValue)
    }

    func handlePwdChange(_ newValue: URL?) {
        delegate?.pwdDidChange(to: newValue)
    }

    func handleCellSizeChange(_ newValue: NSSize?) {
        guard let size = newValue else { return }
        delegate?.cellSizeDidChange(to: size)
    }

    func handleSplitAction(_ action: TerminalSplitOperation) {
        delegate?.performSplitAction(action)
    }

    func handlePerformAction(_ action: String, on surfaceView: Tako.SurfaceView) {
        delegate?.performAction(action, on: surfaceView)
    }
}

struct DebugBuildWarningView: View {
    @State var isPopover = false

    var body: some View {
        HStack {
            Spacer()

            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)

            Text("You're running a debug build of Tako! Performance will be degraded.")
                .padding(.all, 8)
                .popover(isPresented: $isPopover, arrowEdge: .bottom) {
                    Text("""
                    Debug builds of Tako are very slow and you may experience
                    performance problems. Debug builds are only recommended during
                    development.
                    """)
                    .padding(.all)
                }

            Spacer()
        }
        .background(Color(.windowBackgroundColor))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Debug build warning")
        .accessibilityValue("Debug builds of Tako are very slow and you may experience performance problems. Debug builds are only recommended during development.")
        .accessibilityAddTraits(.isStaticText)
        .onTapGesture { handleTap() }
    }

    /// Extracted so tests can drive it directly -- `onTapGesture` closures
    /// are only invoked by an actual pointer/tap event on a hosted view.
    func handleTap() {
        isPopover = true
    }
}
