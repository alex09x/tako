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
import OSLog

/// Keeps the layout journal current while Tako runs, and rebuilds windows
/// from it after a run that did not end cleanly. See `LayoutJournal`.
@MainActor
enum LayoutRecorder {
    /// Where this launch's windows come from; decided once, before AppKit
    /// restores anything.
    private(set) static var source: LayoutJournal.Source = .appKit
    private(set) static var persistenceAvailable = true
    /// Every write goes through this, on `io` only.
    private static var committer: JournalCommitter?
    private static var pending: LayoutJournal.Journal?
    /// On the AppKit path, the layout the last run left: AppKit brings each
    /// tab back as a window of its own, and this says how they were grouped.
    private static var previousLayout: LayoutJournal.Journal?
    private static var timer: Timer?
    private static let io = DispatchQueue(label: "tako.layout-journal")
    /// How many windows AppKit's restoration was asked to rebuild this
    /// launch -- zero whenever the journal is the source.
    static var appKitRestoreCalls = 0

    /// How often the layout is checked for changes; a change is written
    /// within this, and only a change is written. A failed write is tried
    /// again on the next check.
    static let interval: TimeInterval = 0.5

    /// When the app delegate is created, before AppKit restores windows.
    static func begin(bundleID: String, enabled: Bool, keepsWindows: Bool) {
        timer?.invalidate()
        timer = nil
        source = .appKit
        committer = nil
        pending = nil
        previousLayout = nil
        armed = false
        persistenceAvailable = true
        guard enabled else { return }
        let dir: URL
        do { dir = try LayoutJournal.directory(bundleID: bundleID) } catch {
            AppDelegate.logger.error("layout journal off: \(String(describing: error), privacy: .public)")
            persistenceAvailable = false
            return
        }
        let previous = LayoutJournal.readLaunch(in: dir)
        let named = dir.appendingPathComponent(LayoutJournal.journalName(previous.journalGeneration))
        var canWrite = true
        let previousData: Data?
        do { previousData = try LayoutRecoveryArchive.readPrevious(named) }
        catch {
            previousData = nil
            canWrite = false
            AppDelegate.logger.error("previous layout cannot be preserved: \(String(describing: error), privacy: .public)")
        }
        let (read, journal) = LayoutJournal.check(previousData,
                                                  expected: previous.journalGeneration)
        if let previousData {
            do {
                guard previousData.count <= LayoutJournal.maxFileBytes else {
                    throw LayoutJournal.JournalError("previous layout exceeds the recovery limit")
                }
                try LayoutRecoveryArchive.preserve(previousData, generation: previous.journalGeneration, in: dir)
            } catch {
                // Do not overwrite the previous layout when its recovery
                // copy could not be written.
                AppDelegate.logger.error("layout recovery copy failed: \(String(describing: error), privacy: .public)")
                canWrite = false
            }
        }
        persistenceAvailable = canWrite
        source = LayoutJournal.decide(previous: previous.state, journal: read, keepsWindows: keepsWindows)
        if source == .appKit, read == .valid { previousLayout = journal }
        if case .invalid(let why) = read, previous.state != .clean {
            AppDelegate.logger.error("layout journal unusable, AppKit restores instead: \(why, privacy: .public)")
        }
        let c = canWrite ? JournalCommitter(directory: dir, generation: previous.journalGeneration, state: previous.state) : nil
        committer = c
        if source == .journal {
            pending = journal
            // AppKit stays out of it entirely: a restore from the journal
            // never mixes its windows with AppKit's.
            var args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            args["ApplePersistenceIgnoreState"] = true
            UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
            if let c, !io.sync(execute: { c.setState(.restoring) }) {
                persistenceAvailable = false
                committer = nil
            }
        }
        // On the AppKit path nothing is written yet: the run becomes `dirty`
        // -- and its journal the one a crash restores -- only once the
        // windows AppKit restored are in it (see `arm`). Until then a crash
        // leaves the previous record, and AppKit restores again.
    }

    /// At `applicationDidFinishLaunching`: build the journal's windows, if it
    /// is the source, then start recording.
    static func finishLaunching(app: Tako.App) {
        if source == .journal, let journal = pending {
            restore(journal, app: app)
            // AppKit is kept from restoring, not from saving: without this
            // the next normal quit would save nothing and lose the layout.
            var args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            args.removeValue(forKey: "ApplePersistenceIgnoreState")
            UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
            // Still not clean: a crash from here restores from the journal again.
            if let c = committer {
                armed = io.sync { c.setState(.dirty) }
                if !armed { persistenceFailed() }
            }
        } else {
            // AppKit has restored its windows by now -- each tab on its own,
            // where it last stood. Put them back in their groups, then record
            // them, in full, before anything says a crash should come back
            // to the journal.
            if let previous = previousLayout { regroup(previous) }
            if let c = committer {
                let now = capture()
                armed = io.sync { arm(c, with: now) }
                if !armed { persistenceFailed() }
            }
        }
        pending = nil
        previousLayout = nil
        guard persistenceAvailable, committer != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { record() }
        }
    }

    /// At `applicationWillTerminate`, after snapshots and session detach.
    /// `clean` only if the final layout is on disk; otherwise the state
    /// stays dirty and the next launch uses the last journal that was.
    static func finish() {
        guard persistenceAvailable, let c = committer else { return }
        timer?.invalidate()
        timer = nil
        let final = capture()
        let clean = io.sync { c.finish(final) }
        if !clean {
            AppDelegate.logger.error("final layout not written; this quit is not recorded as clean")
        }
    }

    /// Writes the layout if it changed since the last successful write, and
    /// arms crash recovery once a full layout is on disk.
    static func record() {
        guard persistenceAvailable, let c = committer else { return }
        let journal = capture()
        SharedLayoutSync.shared.capture(journal)
        let wasArmed = armed
        io.async {
            if wasArmed {
                if !c.commit(journal) { DispatchQueue.main.async { persistenceFailed() } }
            } else if arm(c, with: journal) {
                DispatchQueue.main.async { armed = true }
            } else {
                DispatchQueue.main.async { persistenceFailed() }
            }
        }
    }

    private static func persistenceFailed() {
        guard persistenceAvailable else { return }
        persistenceAvailable = false
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.post(name: .takoLayoutPersistenceFailed, object: nil)
    }

    /// True once the journal holds this run's layout and the run is `dirty`
    /// -- from here a crash restores from the journal.
    private static var armed = false

    /// On `io`: commit `journal`, and only if that succeeded mark the run
    /// dirty. A failed commit leaves the previous record -- clean, or a
    /// journal AppKit's fallback already distrusts -- and is tried again.
    nonisolated private static func arm(_ c: JournalCommitter, with journal: LayoutJournal.Journal) -> Bool {
        c.commit(journal) && c.setState(.dirty)
    }

    // MARK: - Recording

    static func capture(controllers: [TerminalController] = TerminalController.all) -> LayoutJournal.Journal {
        var groups: [Tako.CustomTabGroup] = []
        for controller in controllers {
            guard let window = controller.window else { continue }
            let group = Tako.CustomTabGroup.group(for: window)
            if WorkspaceStore.shared.persistenceAvailable {
                let tabID = window.stableTabIdentifier
                let workspaceID = WorkspaceStore.shared.workspace(forTab: tabID)?.id
                let windowTabIDs = group.windows.filter { !Tako.CustomTabGroup.isClosed($0) }.map(\.stableTabIdentifier)
                for surface in controller.surfaceTree {
                    guard let session = surface.persistence else { continue }
                    // Not for a password prompt: the terminal would be asked
                    // twice a second, and the directory is no secret then.
                    let privateInput = SecureInput.shared.isSecure(for: ObjectIdentifier(surface))
                    session.rememberPlacement(workspaceID: workspaceID, tabIdentifier: tabID,
                        workingDirectory: privateInput ? nil : surface.pwd, windowTabIdentifiers: windowTabIDs)
                }
            }
            if !groups.contains(where: { $0 === group }) { groups.append(group) }
        }
        let encoder = JSONEncoder()
        var windows: [LayoutJournal.Window] = []
        for group in groups {
            // Ordered-out tabs in other workspaces are still open and must
            // be in the journal so their sessions can be restored.
            let controllers = group.windows.filter { !Tako.CustomTabGroup.isClosed($0) }
                .compactMap { $0.windowController as? TerminalController }
            let tabs: [Any] = controllers.compactMap { controller in
                guard let data = try? encoder.encode(TerminalRestorableState(from: controller)) else { return nil }
                return try? JSONSerialization.jsonObject(with: data)
            }
            guard !tabs.isEmpty, let first = controllers.first?.window else { continue }
            let selected = group.selectedWindow.flatMap { s in controllers.firstIndex { $0.window === s } } ?? 0
            windows.append(LayoutJournal.Window(
                frame: (group.selectedWindow ?? first).frame,
                isKey: group.windows.contains { $0.isKeyWindow },
                selectedTab: selected,
                tabs: tabs))
        }
        return LayoutJournal.Journal(generation: 0, windows: windows)
    }

    // MARK: - Restoring

    /// How a journal restore gets a controller's window and brings Tako to
    /// the front. Tests substitute it: their host has no `Terminal.xib`, and
    /// must not take the front from whoever uses the test Mac.
    struct Presentation {
        var loadWindow: (TerminalController) -> NSWindow? = { $0.window }
        var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    }

    static var presentation = Presentation()

    static func restore(_ journal: LayoutJournal.Journal, app: Tako.App, into destination: NSWindow? = nil) {
        let decoder = JSONDecoder()
        var keyWindow: NSWindow?
        for entry in journal.windows {
            var anchor: NSWindow? = destination
            var selected: NSWindow?
            var restoredWindows: [NSWindow] = []
            for (index, tab) in entry.tabs.enumerated() {
                // Every tab was checked to decode before this journal was
                // chosen; a failure here would be a bug, not damage.
                guard let data = try? JSONSerialization.data(withJSONObject: tab),
                      let state = try? decoder.decode(TerminalRestorableState.self, from: data) else {
                    AppDelegate.logger.fault("layout journal: a checked tab did not decode")
                    continue
                }
                let controller = TerminalController(app, withSurfaceTree: state.surfaceTree)
                // The saved identifier before the window loads (see TerminalController).
                controller.restoredTabIdentifier = state.tabIdentifier
                guard let window = presentation.loadWindow(controller) else { continue }
                controller.titleOverride = state.titleOverride
                if let tabId = state.tabIdentifier { window.stableTabIdentifier = tabId }
                if let color = state.tabColor { (window as? TerminalWindow)?.tabColor = color }
                controller.floatingCanvas.loadRestoredSnapshot(
                    state.floatingCanvas,
                    for: controller.surfaceTree,
                    fallbackSize: controller.estimatedFloatingCanvasSize()
                )
                controller.syncSurfaceTreeOcclusionState()
                if let focused = state.focusedSurface,
                   let view = controller.surfaceTree.first(where: { $0.id.uuidString == focused }),
                   !controller.isMinimizedInFloatingCanvas(view.id) {
                    // Logical only: restoring is not reading (see TerminalRestorable).
                    controller.setFocusedSurfaceUnseen(view)
                    controller.floatingCanvas.requestPendingFocus(for: view.id)
                }
                // As undoing a closed window rebuilds its tabs: shown, then
                // joined to the first, in order.
                if destination == nil { controller.showWindow(nil) }
                if let anchor {
                    Tako.CustomTabGroup.join(window, to: anchor, select: false)
                } else {
                    window.setFrame(onScreen(entry.frame), display: false)
                    anchor = window
                }
                restoredWindows.append(window)
                if index == entry.selectedTab { selected = window }
            }
            if let anchor {
                let group = Tako.CustomTabGroup.group(for: anchor)
                if destination == nil { group.setWindowOrder(restoredWindows) }
                // WorkspaceStore already persisted each workspace's order.
                // The group can contain tabs from several workspaces.
                if let selected, destination == nil || entry.isKey || keyWindow == nil {
                    if destination == nil { group.select(selected) }
                    if entry.isKey || destination != nil { keyWindow = selected }
                }
            }
            for win in restoredWindows {
                if let controller = win.windowController as? TerminalController {
                    controller.reflowSurfaces(forcePtyResize: true)
                }
            }
        }
        if let destination {
            // An import adds tabs to the caller. It never repositions local windows.
            if let keyWindow { Tako.CustomTabGroup.group(for: destination).select(keyWindow) }
            return
        }
        for group in Tako.CustomTabGroup.allGroups { group.syncWithActiveWorkspace() }
        Tako.CustomTabGroup.hideAllInactiveWindows()
        if let keyWindow,
           (WorkspaceStore.shared.workspace(forTab: keyWindow.stableTabIdentifier)?.id
                ?? WorkspaceStore.defaultWorkspaceId) == WorkspaceStore.shared.activeWorkspaceId {
            keyWindow.makeKeyAndOrderFront(nil)
        }
        presentation.activate()
    }

    /// Groups the windows AppKit restored as `journal` recorded them: each
    /// recorded window's tabs joined behind the tab that was selected, in
    /// their order, the others out of sight. Tabs are matched by their
    /// stable identifier; one AppKit did not bring back is skipped.
    static func regroup(_ journal: LayoutJournal.Journal) {
        let decoder = JSONDecoder()
        let recordedIDs = Set(journal.windows.flatMap(\.tabs).compactMap { ($0 as? [String: Any])?["tabIdentifier"] as? String })
        var byTab: [String: NSWindow] = [:]
        for controller in TerminalController.all {
            if let window = controller.window { byTab[window.stableTabIdentifier] = window }
        }
        for entry in journal.windows {
            var windows: [NSWindow] = []
            var selected: NSWindow?
            for (index, tab) in entry.tabs.enumerated() {
                guard let data = try? JSONSerialization.data(withJSONObject: tab),
                      let state = try? decoder.decode(TerminalRestorableState.InternalState<LayoutJournal.PaneShape>.self, from: data),
                      let id = state.tabIdentifier,
                      let window = byTab.removeValue(forKey: id) else { continue }
                if let controller = window.windowController as? TerminalController,
                   let snapshot = state.floatingCanvas {
                    controller.floatingCanvas.loadRestoredSnapshot(
                        snapshot,
                        for: controller.surfaceTree,
                        fallbackSize: controller.estimatedFloatingCanvasSize()
                    )
                    controller.syncSurfaceTreeOcclusionState()
                    if let focused = state.focusedSurface,
                       let view = controller.surfaceTree.first(where: { $0.id.uuidString == focused }),
                       !controller.isMinimizedInFloatingCanvas(view.id) {
                        controller.setFocusedSurfaceUnseen(view)
                        controller.floatingCanvas.requestPendingFocus(for: view.id)
                    }
                }
                windows.append(window)
                if index == entry.selectedTab { selected = window }
            }
            guard !windows.isEmpty else { continue }
            // A partial journal cannot tell us where an unrecorded member of
            // an existing group belongs. Keep that group intact.
            guard windows.allSatisfy({ window in
                guard let group = Tako.CustomTabGroup.existingGroup(for: window) else { return true }
                return group.windows.filter { !Tako.CustomTabGroup.isClosed($0) }
                    .allSatisfy { recordedIDs.contains($0.stableTabIdentifier) }
            }) else { continue }
            let anchor = selected ?? windows[0]
            // AppKit may have already put this window in another group.
            // Rebuild each recorded group without closing or unassigning tabs.
            Tako.CustomTabGroup.isolateForRegroup(anchor)
            // Where the group stood, not where AppKit put this one tab.
            anchor.setFrame(onScreen(entry.frame), display: false)
            for window in windows where window !== anchor {
                Tako.CustomTabGroup.join(window, to: anchor, select: false)
            }
            let group = Tako.CustomTabGroup.group(for: anchor)
            group.setWindowOrder(windows)
            group.select(anchor)
        }
    }

    /// `frame`, moved onto the main screen when no screen shows it any more.
    static func onScreen(_ frame: CGRect) -> CGRect {
        if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { return frame }
        guard let main = NSScreen.main?.visibleFrame else { return frame }
        return CGRect(x: main.midX - frame.width / 2, y: main.midY - frame.height / 2,
                      width: min(frame.width, main.width), height: min(frame.height, main.height))
    }
}
