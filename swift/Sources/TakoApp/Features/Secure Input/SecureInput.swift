/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Carbon
import Cocoa
import OSLog

// Manages the secure keyboard input state. Secure keyboard input is an old Carbon
// API still in use by applications such as Webkit. From the old Carbon docs:
// "When secure event input mode is enabled, keyboard input goes only to the
// application with keyboard focus and is not echoed to other applications that
// might be using the event monitor target to watch keyboard input."
//
/// An object (like a SurfaceView) that can report whether it is currently in secure input mode (C8).
public protocol SecureInputCheckable: AnyObject {
    var isSecureInput: Bool { get }
}

// Secure input is global and stateful so you need a singleton class to manage
// it. You have to yield secure input on application deactivation (because
// it'll affect other apps) and reacquire on reactivation, and every enable
// needs to be balanced with a disable.
class SecureInput: ObservableObject {
    static let shared = SecureInput()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tako-core.terminal",
        category: String(describing: SecureInput.self)
    )

    // True if you want to enable secure input globally.
    var global: Bool = false {
        didSet {
            apply()
        }
    }

    // The scoped objects and whether they're currently in focus.
    private(set) var scoped: [ObjectIdentifier: Bool] = [:]

    // This is set to true when we've successfully called EnableSecureInput.
    @Published private(set) var enabled: Bool = false

    // This is true if we want to enable secure input. We want to enable
    // secure input if its enabled globally or any of the scoped objects are
    // in focus.
    private var desired: Bool {
        global || scoped.contains(where: { $0.value })
    }

    // What secure input needs from macOS. Tests substitute it: the real
    // calls are process-wide, and a test host is never the active app, so
    // `apply()` would never get past its first guard.
    struct System {
        var isActive: () -> Bool = { NSApp?.isActive ?? false }
        var enable: () -> OSStatus = { EnableSecureEventInput() }
        var disable: () -> OSStatus = { DisableSecureEventInput() }
    }

    private let system: System

    // The app uses `shared`; other instances exist only in tests.
    init(system: System = System()) {
        self.system = system

        // Add notifications for application active/resign so we can disable
        // secure input. This is only useful for global enabling of secure
        // input.
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(onDidResignActive(notification:)),
            name: NSApplication.didResignActiveNotification,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(onDidBecomeActive(notification:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)

        // Reset our state so that we can ensure we set the proper secure input
        // system state
        scoped.removeAll()
        global = false
        apply()
    }

    // Add a scoped object that has secure input enabled. The focused value will
    // determine if the object currently has focus. This is used so that secure
    // input is only enabled while the object is focused.
    func setScoped(_ object: ObjectIdentifier, focused: Bool) {
        scoped[object] = focused
        apply()
    }

    /// Convenience method to register or unregister an object in the scoped secure registry.
    func setScoped(_ object: AnyObject, isSecure: Bool, focused: Bool = true) {
        let id = ObjectIdentifier(object)
        if isSecure {
            scoped[id] = focused
        } else {
            scoped.removeValue(forKey: id)
        }
        apply()
    }

    // Remove a scoped object completely.
    func removeScoped(_ object: ObjectIdentifier) {
        scoped[object] = nil
        apply()
    }

    /// True if secure input is enabled globally or specifically for this object (C8).
    func isSecure(for object: AnyObject) -> Bool {
        if global { return true }
        if scoped[ObjectIdentifier(object)] != nil { return true }
        if let checkable = object as? SecureInputCheckable, checkable.isSecureInput {
            return true
        }
        return false
    }

    /// True if secure input is enabled for an object identifier (C8).
    func isSecure(for objectId: ObjectIdentifier) -> Bool {
        global || scoped[objectId] != nil
    }

    private func apply() {
        // If we aren't active then we don't do anything. The become/resign
        // active notifications will handle applying for us.
        guard system.isActive() else { return }

        // We only need to apply if we're not in our desired state
        guard enabled != desired else { return }

        let err: OSStatus
        if enabled {
            err = system.disable()
        } else {
            err = system.enable()
        }
        if err == noErr {
            enabled = desired
            Self.logger.debug("secure input state=\(self.enabled, privacy: .public)")
            return
        }

        Self.logger.warning("secure input apply failed err=\(err, privacy: .public)")
    }

    // MARK: Notifications

    @objc private func onDidBecomeActive(notification: NSNotification) {
        // We only want to re-enable if we're not already enabled and we
        // desire to be enabled.
        guard !enabled && desired else { return }
        let err = system.enable()
        if err == noErr {
            enabled = true
            Self.logger.debug("secure input enabled on activation")
            return
        }

        Self.logger.warning("secure input apply failed err=\(err, privacy: .public)")
    }

    @objc private func onDidResignActive(notification: NSNotification) {
        // We only want to disable if we're enabled.
        guard enabled else { return }
        let err = system.disable()
        if err == noErr {
            enabled = false
            Self.logger.debug("secure input disabled on deactivation")
            return
        }

        Self.logger.warning("secure input apply failed err=\(err, privacy: .public)")
    }
}
