/*
 * tako — Live scoped terminal appearance
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import AppKit
import SwiftUI
import TakoCoreUI

extension Tako.App {
    /// The themes of the active profile come first.
    var themeSearchPaths: [String] {
        let profile = URL(fileURLWithPath: activeConfigPath).deletingLastPathComponent()
        return [profile.appendingPathComponent("themes").path] + TerminalTheme.themeSearchPaths
    }
}

extension Tako.SurfaceView {
    func applyScopedTheme(_ global: TerminalTheme, store: ScopedAppearanceStore, workspaceID: UUID?) {
        applyScopedTheme(global, store: store, workspaceID: workspaceID, sessionID: appearanceSessionID)
    }

    func applyScopedTheme(_ global: TerminalTheme, store: ScopedAppearanceStore, workspaceID: UUID?, sessionID: String?) {
        let effective = store.effectiveTheme(global: global, workspaceID: workspaceID, sessionID: sessionID, paneID: id,
            themeSearchPaths: store.themeSearchPaths ?? appearanceThemeSearchPaths)
        configuredTheme = effective
        applyTheme(effective)
        derivedConfig.backgroundColor = Color(nsColor: NSColor(cgColor: effective.background) ?? .black)
    }

    var appearanceThemeSearchPaths: [String] { app?.themeSearchPaths ?? TerminalTheme.themeSearchPaths }

    var appearanceWorkspaceID: UUID? {
        let controller = window?.windowController as? TerminalController
            ?? TerminalController.all.first { $0.surfaceTree.contains { $0 === self } }
        guard let tab = controller?.window?.stableTabIdentifier else { return nil }
        return WorkspaceStore.shared.workspace(forTab: tab)?.id ?? WorkspaceStore.shared.activeWorkspaceId
    }

    /// The owning tab window's persisted stable identifier. Every pane of
    /// a tab, including one split later, shares it; titles and focus do not
    /// participate. Unmounted panes are found through their controller.
    var appearanceSessionID: String? {
        if let controller = window?.windowController as? BaseTerminalController {
            return controller.window?.stableTabIdentifier
        }
        return ThemeControlService.liveSessionIdentity(ofPane: id)
    }
}

/// Held in the surface's existing configObserver slot. This keeps all tokens
/// tied to its lifetime, including panes that have not mounted in a window.
@MainActor final class SurfaceAppearanceObservation: NSObject {
    private weak var surface: Tako.SurfaceView?
    private var tokens: [NSObjectProtocol] = []
    private var lastOverrides: [String?]?
    private let initialTheme: TerminalTheme
    private let store: ScopedAppearanceStore
    private let workspace: () -> UUID?
    private let session: () -> String?

    var hasScopedFontSize: Bool {
        guard let surface else { return false }
        let scopes = [AppearanceScope.pane(surface.id)] + (session().map { [.session($0)] } ?? [])
            + (workspace().map { [.workspace($0)] } ?? [])
        return scopes.contains { scope in
            if store.value(for: "font-size", scope: scope) != nil { return true }
            guard let preset = store.value(for: "theme", scope: scope) else { return false }
            return TerminalTheme.presetContainsTypography(named: preset, searchPaths: store.themeSearchPaths ?? surface.appearanceThemeSearchPaths)
        }
    }

    init(surface: Tako.SurfaceView, store: ScopedAppearanceStore = .shared, workspaceID: (() -> UUID?)? = nil,
         sessionID: (() -> String?)? = nil) {
        self.surface = surface
        self.initialTheme = surface.theme
        self.store = store
        self.workspace = workspaceID ?? { [weak surface] in surface?.appearanceWorkspaceID }
        self.session = sessionID ?? { [weak surface] in surface?.appearanceSessionID }
        super.init()
        for name in [Notification.Name.takoConfigDidChange, .takoScopedAppearanceDidChange,
                     .takoWorkspaceDidChange, .takoTabsDidChange] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.receive(note) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(note) } }
                }
            })
        }
        // The controller assigns a new pane to a workspace after constructing
        // it. Resolve after that assignment, before its first visible frame.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func receive(_ note: Notification) {
        if note.name == .takoConfigDidChange {
            if let config = note.userInfo?[Notification.Name.TakoConfigChangeKey] as? Tako.Config {
                surface?.configDidReload(config)
            }
        } else if note.name == .takoScopedAppearanceDidChange {
            refresh()
        } else {
            refresh()
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
    }

    private func refresh() {
        guard let surface else { return }
        let document = store.document
        let hadOverrides = lastOverrides?.contains { $0 != nil } ?? false
        // With no scoped styles, resolving a pane's scope cannot affect what
        // it draws. In particular, a detached pane would scan every window.
        guard hadOverrides || !document.workspaces.isEmpty ||
                !document.sessions.isEmpty || !document.panes.isEmpty else { return }
        let workspaceID = workspace(), sessionID = session()
        let keys = ScopedAppearanceContext.keys.sorted()
        let values = keys.map { key in workspaceID.flatMap { store.value(for: key, scope: .workspace($0)) } }
            + keys.map { key in sessionID.flatMap { store.value(for: key, scope: .session($0)) } }
            + keys.map { store.value(for: $0, scope: .pane(surface.id)) }
        guard values != lastOverrides else { return }
        lastOverrides = values
        // Unstyled terminals retain transient zoom when unrelated tabs move.
        guard hadOverrides || values.contains(where: { $0 != nil }) else { return }
        surface.applyScopedTheme(surface.app?.config.theme ?? initialTheme, store: store,
                                 workspaceID: workspaceID, sessionID: sessionID)
        (surface.window?.windowController as? TerminalController)?.syncAppearance()
    }

    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
}
