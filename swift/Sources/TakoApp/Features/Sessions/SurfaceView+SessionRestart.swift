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

extension Tako.SurfaceView {
    /// The Mac restarted after this terminal's session was made, so nothing
    /// of it runs any more. The terminal gets a new session on the runtime
    /// this Tako carries, in the same directory, below the saved screen. The
    /// old record is archived, not deleted. Whatever cannot be done is said,
    /// and Return tries again.
    func restartAfterReboot(_ previous: SessionRecord, workingDir: String?, snapshot: SessionSnapshot?) {
        let records = SessionPlaces.records
        let registry = SessionPlaces.registry
        let name = SessionNamespace.sessionName(for: id)
        let retry: () -> Void = { [weak self] in
            guard let self else { return }
            self.sessionRetry = nil
            self.launchPersistentSession(workingDir: workingDir, snapshot: snapshot, restored: true,
                                         hadPersistentSession: true)
        }
        sessionRetry = retry

        let runtimeID: String
        do {
            let bundled = try SessionRuntimeRegistry.bundled(in: Bundle.main.bundleURL)
            runtimeID = try registry.install(manifest: bundled.manifest, from: bundled.executable)
        } catch {
            if let snapshot { showSnapshot(snapshot) }
            sessionNotice("The Mac restarted, so this terminal's session ended, but the session runtime is unavailable (\(error)). Nothing was started. Press Return to try again.")
            return
        }
        guard let opened = openSession(registry: registry, runtimeID: runtimeID, name: name, snapshot: snapshot) else {
            return
        }
        // Daemons that ended with the Mac left their socket files behind, and
        // a new session cannot be made where one is. Cleared, and checked the
        // way createSession checks, before the record changes: whatever would
        // stop the new session leaves the old record as it was.
        SessionBoot.removeStaleSockets(named: name, home: SessionPlaces.home)
        if SessionCollisionGuard.mayContainSession(id: id, home: SessionPlaces.home) {
            if let snapshot { showSnapshot(snapshot) }
            sessionNotice("The Mac restarted, so this terminal's session ended, but something is still where its new session would go. Nothing was started. Use File → Recover Sessions to review it, or press Return to try again.")
            return
        }
        let record = SessionBoot.successor(of: previous, runtimeID: runtimeID)
        do {
            // Refused when the record changed since it was read.
            try records.recover(record, replacing: previous)
        } catch {
            if let snapshot { showSnapshot(snapshot) }
            sessionNotice("The Mac restarted, so this terminal's session ended, but its record could not be replaced (\(error)). Nothing was started. Press Return to try again.")
            return
        }

        let session = SurfaceSession(runtime: opened.runtime, guardedRuntime: opened.guardedRuntime,
                                     namespace: opened.namespace, name: name, owner: opened.owner,
                                     records: records, record: record)
        persistence = session
        session.register()
        sessionRetry = nil
        if let snapshot {
            showSnapshot(snapshot)
            sessionNotice("Saved screen from before the Mac restarted. The programs that ran here ended with it; this is a new shell.")
        } else {
            sessionNotice("The Mac restarted, and the programs that ran here ended with it; this is a new shell.")
        }
        createSession(session, workingDir: workingDir ?? previous.workingDirectory)
    }

    /// Return on a terminal whose session could not be reached. A session
    /// still being created may never have started: then checking whether it
    /// is running can only fail, so it is created again -- create-only never
    /// replaces a session that is there. Anything else is checked again.
    func retrySession(_ session: SurfaceSession, workingDir: String?, snapshot: SessionSnapshot?) {
        guard session.record.state == .creating, let runtime = session.guardedRuntime else {
            return reattach(session, workingDir: workingDir, snapshot: snapshot)
        }
        let name = session.name, env = session.environment, generation = session.record.generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let get = RuntimeCommand.run(runtime, ["get", name], environment: env)
            let running = get.flatMap { $0.status == 0 ? Reattach.labels(from: $0.output) : nil }?["tako-gen"]
            DispatchQueue.main.async {
                guard let self, self.persistence === session, self.pty == nil else { return }
                switch SessionRetry.plan(state: session.record.state, generation: generation, running: running) {
                case .reattach: self.reattach(session, workingDir: workingDir, snapshot: snapshot)
                case .create: self.createSession(session, workingDir: workingDir ?? session.record.workingDirectory)
                }
            }
        }
    }
}

/// What Return does for a terminal whose session could not be reached.
enum SessionRetry: Equatable {
    case reattach
    case create

    /// `running` is the generation the runtime reports under this name, if any.
    static func plan(state: SessionRecord.State, generation: String, running: String?) -> SessionRetry {
        guard state == .creating, running != generation else { return .reattach }
        return .create
    }
}
