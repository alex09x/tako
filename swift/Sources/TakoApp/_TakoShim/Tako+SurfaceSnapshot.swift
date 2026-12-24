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
import Foundation
import SwiftUI
import TakoCoreUI

extension Tako.SurfaceView {
        func exportSnapshotState(maxBytes: UInt64, unlessGeneration generation: UInt64?) -> SnapshotExport {
            guard pluginCard == nil else { return .unchanged }
            guard !self.isSecureInput && !SecureInput.shared.isSecure(for: self) else {
                return .tooLarge
            }
            let current = generationLock.withLock { contentGeneration }
            guard current != generation else { return .unchanged }
            guard let blob = try? core.checkpointExport(flags: 0, maxBytes: maxBytes) else { return .tooLarge }
            return .exported(blob, generation: current)
        }

        /// Full scrollback text, recomputed on demand. Upstream caches it
        /// because Shortcuts and Accessibility can ask for it repeatedly.
        func showSnapshot(_ snapshot: SessionSnapshot) {
            guard (try? core.checkpointImport(blob: snapshot.checkpoint)) != nil else { return }
            _ = core.drainProgramStatusUpdates(maxUpdates: UInt32.max)
            applyProgramStatusEvent(.restored(programStatusSnapshot()))
            if let geom = snapshot.checkpointGeometry {
                self.cols = geom.cols
                self.rows = geom.rows
            } else if let info = try? core.checkpointInspect(blob: snapshot.checkpoint), info.cols > 0, info.rows > 0 {
                self.cols = Int(info.cols)
                self.rows = Int(info.rows)
            }
            // Painted at the saved size; the first layout resizes it to the
            // window like any other grid. Resizing here, before there is a
            // frame, would squeeze the saved screen into a 1x1 grid.
            if core.modes().alternateScreen {
                core.feed(bytes: Data(SessionSnapshot.leaveAlternateScreen))
            }
            core.feed(bytes: Data(SessionSnapshot.separator(
                savedAt: snapshot.savedAt, cursorRow: core.cursorRow(), cursorCol: core.cursorCol())))
            // Imported straight into the engine, past the view's content
            // callback: a colour the saved session carried reaches the card here.
            refreshDrawnColors()
            reflowToCurrentBounds(forcePtyResize: true)
        }

        func handleConfirmedProcessExit() {
            notifyProgramStatusProcessExited()
            if programStatusSnapshot().effective == nil {
                self.progressReport = nil
                self.crab.progressReported(state: 0, value: nil)
                self.updateProgressBar(state: .none, progress: nil)
            }
            (NSApp?.delegate as? AppDelegate)?.setDockBadge()
            Tako.TabBarController.refreshAll()
        }

        /// The process ended. A persistent session's client may end on
        /// purpose (a reattach check); only otherwise is the surface closed.
        func childDidExit(_ process: PTY?) {
            // Only the current process decides: one replaced since (a
            // reattach check, a session that started anew) is history.
            guard let process, process === pty else { return }
            if persistence?.clientExited(self) == true { return }
            handleConfirmedProcessExit()
            onExit?(self)
        }

        /// Nothing runs in the pane any more, so there is nothing to confirm.
        func closeAfterExit() {
            NotificationCenter.default.post(name: Tako.Notification.takoCloseSurface, object: self,
                                            userInfo: ["process_alive": false])
        }

        func afterPendingOutput(_ work: @escaping () -> Void) {
            parserQueue.async(execute: work)
        }

        public func close() {
            withdrawAllProgramStatusNotifications()
            BroadcastInputStore.shared.paneClosed(id)
            InputOwnershipStore.shared.remove(paneId: id)
            OverlayStore.shared.closeOverlay(paneId: id)
            SecureInput.shared.removeScoped(ObjectIdentifier(self))
            pty?.terminate()
        }

        /// The app this surface belongs to, for the session code.
        // MARK: - Resume Agent Sessions (Track C6)

        public func checkAndApplyResumeOnRestore(restoredDir: String?, store: ResumeSessionStore = .shared) {
            // A persistent pane may still be attached to the original
            // process. Never type a resume command into it automatically.
            guard !hadPersistentSession, let record = store.record(for: id) else { return }
            let dir = record.cwd.isEmpty ? (restoredDir ?? "") : record.cwd
            if !record.isImported && ResumeTrustStore.shared.isApproved(argv: record.argv, cwd: dir) {
                executeResume(record: record)
            } else {
                showResumeBanner(record: record, dir: dir)
            }
        }

        public func showResumeBanner(record: ResumeSessionRecord, dir: String) {
            guard resumeBannerHostingView == nil else { return }
            let cmdLine = record.argv.joined(separator: " ")
            let banner = ResumeBannerView(
                command: cmdLine,
                cwd: dir,
                isImported: record.isImported,
                onResume: { [weak self] alwaysAllow in
                    guard let self else { return }
                    if alwaysAllow {
                        let cmdString = record.argv.map { ResumeSessionStore.shellQuote($0) }.joined(separator: " ")
                        ResumeTrustStore.shared.approve(prefix: cmdString, cwd: dir)
                    }
                    self.dismissResumeBanner()
                    self.executeResume(record: record)
                },
                onDismiss: { [weak self] in
                    self?.dismissResumeBanner()
                }
            )
            let hosting = NSHostingView(rootView: banner)
            hosting.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                hosting.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                hosting.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            ])
            self.resumeBannerHostingView = hosting
        }

        public func dismissResumeBanner() {
            resumeBannerHostingView?.removeFromSuperview()
            resumeBannerHostingView = nil
        }

        public func executeResume(record: ResumeSessionRecord) {
            guard !record.argv.isEmpty else { return }
            let cmdString = record.argv.map { ResumeSessionStore.shellQuote($0) }.joined(separator: " ")
            sendText(cmdString + "\n")
        }

        static func decodeRestorationConfig(
            savedID: String?,
            savedPwd: String?,
            persistent: Bool
        ) -> (Tako.App?, Tako.SurfaceConfiguration, UUID) {
            let app = (NSApp?.delegate as? AppDelegate)?.tako
            let uuid = savedID.flatMap(UUID.init(uuidString:))
            var base = Tako.SurfaceConfiguration()
            base.isRestored = uuid != nil
            base.hadPersistentSession = persistent
            base.workingDirectory = Self.restoredWorkingDirectory(
                savedPwd, fallback: app.map { Tako.resolvedWorkingDirectory($0.config) })
            if let uuid, !SessionPlaces.isSelfTest, app?.config.windowSaveContent ?? true {
                base.restoredSnapshot = SessionSnapshotStore.shared.read(id: uuid)
            }
            return (app, base, uuid ?? UUID())
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(String(describing: id), forKey: .id)
            try container.encodeIfPresent(pwd, forKey: .pwd)
            try container.encodeIfPresent(pluginCard, forKey: .pluginCard)
            try container.encodeIfPresent(localSessionName, forKey: .localSessionName)
            try container.encodeIfPresent(remoteSession, forKey: .remoteSession)
            if watching { try container.encode(true, forKey: .watching) }
            if hadPersistentSession { try container.encode(true, forKey: .persistent) }
        }

        /// Where a restored surface's new shell starts: the directory its old
        /// shell reported, if it still exists; otherwise the configured one,
        /// or home. Never the focused tab's -- that would put a restored tab
        /// somewhere it never was.
        static func restoredWorkingDirectory(_ saved: String?, fallback: String?) -> String {
            var isDirectory: ObjCBool = false
            if let saved, FileManager.default.fileExists(atPath: saved, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return saved
            }
            return fallback ?? NSHomeDirectory()
        }

}
