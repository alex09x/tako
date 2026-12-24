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
import Testing
@testable import Tako

/// "Watching · Take Over" above a pane, and the same for scripts.
@MainActor @Suite(.serialized)
struct SessionWatchBarTests {
    @Test func theBarHidesNoLineOfTheSession() async throws {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/sleep", "60"]
        let pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Tako.InspectableSurface(surfaceView: pane, isSplit: false))
        window.contentView = host
        defer { pane.close(); window.close() }
        func top() -> CGFloat {
            host.layoutSubtreeIfNeeded()
            return host.bounds.height - pane.convert(pane.bounds, to: host).height
        }
        await waitAsync { pane.window === window && top() < 2 }
        #expect(top() < 2)
        pane.watching = true
        await waitAsync { top() > 14 }
        #expect((15...30).contains(top()), "one line of its own, \(top()) points")
        pane.watching = false
        await waitAsync { top() < 2 }
        #expect(top() < 2)
    }

    @Test func aScriptTakesOverWhatIsWatchedOrLost() throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { window.close(); TerminalTestSupport.tearDown(controller, window) }
        let pane = try #require(controller.focusedSurface)
        let all = [ControlCommands.Pane(surface: pane, windowID: "w", tabID: "t", controller: controller)]
        func ask(_ action: String) throws -> [String: JSON] {
            try ControlCommands.paneCommand(ControlRequest(cmd: "pane", args: ["action": .string(action)], from: pane.id),
                                            all: all)
        }
        #expect(try ask("state")["watching"] == .bool(false))
        #expect(throws: ControlError.self) { try ask("takeover") }
        let host = try #require(RemoteSessions.Host("watched.invalid", ""))
        let row = try sessionRow()
        pane.remoteSession = RemotePaneIdentity(host: host, row: row)
        pane.sessionRetry = nil
        #expect(throws: ControlError.self, "it has the session") { try ask("takeover") }

        let store = RemoteSessions.shared
        store.observe(host)
        defer { store.hide(host); store.pause(host, false) }
        pane.sessionRetry = {}
        #expect(throws: ControlError.self, "the server does not list it") { try ask("takeover") }
        store.receive(.init(host: host, rows: [row]))

        // Without a client to run the pane says so, in the place where its
        // session comes from.
        for lost in [false, true] {
            pane.watching = !lost
            pane.sessionRetry = lost ? {} : nil
            pane.core.reset()
            #expect(try ask("state")["watching"] == .bool(!lost))
            #expect(try ask("takeover")["id"] == .string(pane.id.uuidString.lowercased()))
            #expect(pane.core.bufferText().contains("Missing bundled takoctl"))
        }

        // It waits for something else.
        pane.watching = false
        pane.remoteSession = nil
        #expect(throws: ControlError.self) { try ask("takeover") }
        pane.localSessionName = "work"
        #expect(throws: Never.self) { try ask("takeover") }
    }

    @Test func aScriptIsToldThatItsKeysWouldNotArrive() throws {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/cat"]
        let pane = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        defer { pane.close() }
        func type() throws {
            try ControlInput.send(pane, text: "ls", enter: false)
            try ControlInput.key(pane, chord: "enter")
        }
        try type()
        pane.watching = true
        for refused in [{ try ControlInput.send(pane, text: "ls", enter: true) },
                        { try ControlInput.key(pane, chord: "enter") }] {
            let error = #expect(throws: ControlError.self) { try refused() }
            #expect(error?.message.contains("takoctl pane takeover") == true)
        }
        pane.watching = false
        try type()
    }
}
