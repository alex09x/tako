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

/// Tabs and splits for `takoctl tab-new|split|focus|close|title`.
@MainActor
enum ControlLayout {
    /// `cwd` from a request: a directory that exists, or nothing.
    static func config(_ args: [String: JSON]) throws -> Tako.SurfaceConfiguration? {
        var config: Tako.SurfaceConfiguration?
        if let cwd = args["cwd"] {
            guard let path = cwd.string else { throw ControlError(.invalid, "\"cwd\" is not a string") }
            let expanded = (path as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
                throw ControlError(.invalid, "\"cwd\" is not a directory: \(path)")
            }
            config = Tako.SurfaceConfiguration(workingDirectory: expanded)
        }
        if let argv = args["argv"] {
            guard case .array(let items) = argv, !items.isEmpty else {
                throw ControlError(.invalid, "\"argv\" must be a non-empty list of strings")
            }
            let program = try items.map { item -> String in
                guard let s = item.string, !s.isEmpty || item != items[0] else {
                    throw ControlError(.invalid, "\"argv\" must be a non-empty list of strings")
                }
                return s
            }
            var withProgram = config ?? Tako.SurfaceConfiguration()
            withProgram.program = program
            // The client's PATH, so the program finds what the user's shell
            // would: an app started from the Finder has only the system's.
            if let path = args["path"]?.string, !path.isEmpty {
                withProgram.environmentVariables["PATH"] = path
            }
            config = withProgram
        }
        return config
    }

    static func controller(of surface: Tako.SurfaceView) throws -> BaseTerminalController {
        guard let controller = BaseTerminalController.owningController(for: surface) else {
            throw ControlError(.notFound, "the pane is not in a window")
        }
        return controller
    }

    /// A new tab in the window of `beside`, its pane's id returned. `select`
    /// false keeps the tab the user is looking at in front.
    static func newTab(beside: Tako.SurfaceView, args: [String: JSON], client: String? = nil) throws -> Tako.SurfaceView {
        guard let app = NSApp.delegate as? AppDelegate else {
            throw ControlError(.internalError, "no app delegate")
        }
        let config = try config(args)
        let select = args["select"] != .bool(false)
        let ownerController = try controller(of: beside)
        guard !(ownerController is QuickTerminalController) else {
            throw ControlError(.invalid, "the Quick Terminal has no tabs")
        }
        // Unselected, the tab joins hidden and is never shown: showing it and
        // handing the front back afterwards left it on screen under the
        // chosen tab, and with no key window (Tako in the background) left
        // it chosen -- and brought Tako forward over the user's app.
        guard let created = TerminalController.newTab(app.tako, from: ownerController.window, withBaseConfig: config, select: select),
              let pane = created.surfaceTree.first else {
            throw ControlError(.internalError, "the tab was not created")
        }
        if let creator = client ?? args["client"]?.string {
            InputOwnershipStore.shared.setCreatorClient(paneId: pane.id, client: creator)
        }
        return pane
    }

    static func split(_ surface: Tako.SurfaceView, args: [String: JSON], client: String? = nil) throws -> Tako.SurfaceView {
        let direction: SplitTree<Tako.SurfaceView>.NewDirection
        let dirStr = args["direction"]?.string ?? "right"
        switch dirStr.lowercased() {
        case "right": direction = .right
        case "left": direction = .left
        case "down": direction = .down
        case "up": direction = .up
        default: throw ControlError(.invalid, "\"direction\" must be right, left, down or up")
        }
        let config = try config(args)
        // `--no-select`: the new pane opens beside, the keyboard stays put.
        let focus = args["select"] != .bool(false)
        guard let pane = try controller(of: surface).newSplit(at: surface, direction: direction, baseConfig: config,
                                                              focus: focus) else {
            throw ControlError(.internalError, "the split was not created")
        }
        if let creator = client ?? args["client"]?.string {
            InputOwnershipStore.shared.setCreatorClient(paneId: pane.id, client: creator)
        }

        // C5: Subagent pane hierarchy
        if let childOf = args["child_of"]?.string {
            let parentSurface: Tako.SurfaceView
            if childOf == "self" || childOf == "active" {
                parentSurface = surface
            } else {
                guard let parentId = UUID(uuidString: childOf),
                      let found = ControlCommands.panes().first(where: { $0.surface.id == parentId })?.surface else {
                    throw ControlError(.notFound, "parent pane \"\(childOf)\" not found")
                }
                parentSurface = found
            }
            let label = args["label"]?.string
            SubagentHierarchyStore.shared.registerChild(childId: pane.id, parentId: parentSurface.id, label: label)
        } else if let label = args["label"]?.string {
            SubagentHierarchyStore.shared.setLabel(for: pane.id, label: label)
        }

        return pane
    }

    /// Brings the pane's window and tab forward and gives it the keyboard.
    static func focus(_ surface: Tako.SurfaceView) {
        NotificationCenter.default.post(name: Tako.Notification.takoPresentTerminal, object: surface)
    }

    /// The tab's title; empty restores the program's own.
    static func title(_ surface: Tako.SurfaceView, _ title: String) throws {
        try controller(of: surface).titleOverride = title.isEmpty ? nil : title
    }

    /// How long a close may wait for the user to answer its question: well
    /// inside takoctl's own 30 s, so the client always hears the outcome --
    /// never a timeout while the question is still up. TAKO_CLOSE_WAIT
    /// (seconds) shortens it for a test.
    static var closeWait: TimeInterval {
        ProcessInfo.processInfo.environment["TAKO_CLOSE_WAIT"].flatMap(Double.init).map { min($0, 20) } ?? 20
    }

    /// Closes the pane the way closing it by hand does: asking first exactly
    /// when that would (a running process), never skipping a persistent
    /// session's own question. Answers once, with what happened: `closed`,
    /// or `cancelled` when the user said no -- or did not answer within
    /// `closeWait`, in which case the question is withdrawn so a late click
    /// cannot close it after takoctl was told it did not.
    static func close(_ surface: Tako.SurfaceView, now: @escaping @MainActor () -> Date = { Date() },
                      reply: @escaping @Sendable (ControlResponse) -> Void) {
        let id = surface.id
        let idString = id.uuidString.lowercased()
        let controller: BaseTerminalController
        do { controller = try self.controller(of: surface) } catch let e as ControlError {
            reply(.failure(e)); return
        } catch { reply(.failure(ControlError(.internalError, "\(error)"))); return }
        if controller is QuickTerminalController, Array(controller.surfaceTree).count == 1 {
            // Its last pane is hidden with the Quick Terminal, not closed.
            reply(.failure(ControlError(.invalid, "the Quick Terminal's last pane is hidden, not closed")))
            return
        }
        let window = controller.window
        controller.closeSurface(surface, withConfirmation: surface.needsConfirmClose || SubagentHierarchyStore.shared.hasChildren(surface.id))
        let deadline = now().addingTimeInterval(closeWait)
        func answer(_ state: String, _ note: String? = nil) {
            var result: [String: JSON] = ["id": .string(idString), "state": .string(state)]
            if let note { result["note"] = .string(note) }
            reply(.ok(result))
        }
        func exists() -> Bool { ControlCommands.panes().contains { $0.surface.id == id } }
        func check(again: Bool = false) {
            if !exists() { return answer("closed") }
            // The question is a dialog drawn in the window, or a sheet.
            let dialog = TerminalDialogView.pending(in: window)
            let sheet = window?.attachedSheet
            if dialog != nil || sheet != nil {
                guard now() < deadline else {
                    // Withdraw the question: an abort is not a yes.
                    if let dialog { dialog.withdraw() } else if let sheet { window?.endSheet(sheet, returnCode: .abort) }
                    DispatchQueue.main.async {
                        exists() ? answer("cancelled", "no answer within \(Int(closeWait)) s") : answer("closed")
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }
                return
            }
            // A yes takes the question away at once and the pane on the next turn.
            // This look can be between the two.
            guard again else { return DispatchQueue.main.async { check(again: true) } }
            answer("cancelled")
        }
        // The question, when there is one, goes up on the next turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check() }
    }
}
