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
import TakoCoreUI

extension Tako.SurfaceView {
    /// Keep URL handling (including OSC 8) ahead of file detection, as in TakoCoreUI.
    func previewDocumentClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              !isSecureInput, outputFilterState == nil, !OverlayStore.shared.hasOverlay(paneId: id)
        else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return false }
        let cell = cellAt(point)
        guard linkRange(at: cell) == nil, let target = semanticPath(at: cell),
              target.line == nil else { return false }
        let file = URL(fileURLWithPath: target.resolvedPath)
        switch OverlayFileType.infer(from: file) {
        case .pdf, .markdown, .image: break
        default: return false
        }
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return false
        }
        // A user-selected document can live outside the shell's current directory.
        // Restrict its relative assets to its own directory. CLI requests still use pwd.
        do {
            try OverlayStore.shared.openOverlay(paneId: id, path: file.path,
                                                surfacePwd: file.deletingLastPathComponent().path)
            window?.makeFirstResponder(self)
        } catch {
            NSSound.beep()
        }
        return true
    }

    func didGainSurfaceFocus(flushTitle: Bool) {
        if flushTitle { publishCurrentTitle() }
        let isSeen = window?.isKeyWindow == true
        if let controller = window?.windowController as? TerminalController {
            // Outside the key window the tab's focus moves only logically:
            // assigning it outright would read the pane before the gate below.
            if isSeen { controller.focusedSurface = self } else { controller.setFocusedSurfaceUnseen(self) }
        }
        BroadcastInputStore.shared.setLeader(paneId: id)
        if isSecureInput { SecureInput.shared.setScoped(self, isSecure: true, focused: true) }
        // Seen only in the key window. A restored tab's pane takes its focus
        // back as its canvas lays out -- behind the selected tab, or in a
        // workspace not shown -- and nobody saw it; when its window becomes
        // key, `focusDidChange(true)` acknowledges it then.
        if isSeen { acknowledgeSeen() }
        reflowToCurrentBounds(forcePtyResize: true)
    }

    /// The user looked at this pane: what waited for them is read.
    func acknowledgeSeen() {
        crab.focused()
        withdrawAllProgramStatusNotifications()
        NotificationStore.shared.markRead(surfaceId: self.id)
    }

    func didLoseSurfaceFocus() {
        if TerminalLeader.shared.surface === self { TerminalLeader.shared.cancel() }
        if isSecureInput { SecureInput.shared.setScoped(self, isSecure: true, focused: false) }
        crab.unfocused()
    }

    func interceptSurfaceKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53 && mods.isEmpty {
            if OverlayStore.shared.overlay(for: id) != nil {
                OverlayStore.shared.closeOverlay(paneId: id)
                return true
            }
            if DiffReviewStore.shared.session(for: id) != nil {
                DiffReviewStore.shared.closeReview(paneId: id)
                return true
            }
            let plugins = PanelPlugins.shared
            let controller = window?.windowController as? BaseTerminalController
            let owner = controller?.surfaceTree.first(where: { plugins.pinned.contains($0.id) })?.id ?? id
            if plugins.managers.contains(owner) {
                plugins.close(owner)
                return true
            }
            if let top = plugins.panels(owner, floating: true).last {
                plugins.close(owner, plugin: top.id)
                return true
            }
        }
        if Tako.InterruptKeystroke.isInterrupt(keyCode: event.keyCode,
                                               character: event.charactersIgnoringModifiers,
                                               modifiers: event.modifierFlags) {
            withdrawAllProgramStatusNotifications()
            notifyProgramStatusInterrupted()
            crab.userInterrupted()
        }
        return false
    }
}
