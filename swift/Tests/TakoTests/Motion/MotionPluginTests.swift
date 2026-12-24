// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Foundation
import Testing

extension MotionCensusTests {
    static let pluginSites: [Site] = [
        Site(file: "SurfaceView+SessionClient.swift", code: "Task.sleep(for: .milliseconds(5))",
             what: "wait for the exit status of a session's client before deciding whether to reconnect",
             coveredBy: ["theEndOfATerminalIsNotYetTheEndOfTheClient"]),
        Site(file: "LocalSessionPane.swift", code: "Task.sleep(for: .milliseconds(500))",
             what: "ask again whether another client has the session",
             coveredBy: ["theServerMayStillCountTheClientThatHasGone"]),
        Site(file: "LocalSessionShells.swift", code: "Task.sleep(for: pause)",
             what: "ask the server for the shells of new panes", coveredBy: ["panesThatStartTogetherShareALook"]),
        Site(file: "RemoteSessions.swift", code: "Task.sleep(for: interval(next))",
             what: "poll the SSH session list until the user hides the host",
             coveredBy: ["refreshTracksChangesAndHideStopsRequests"]),
        Site(file: "TerminalLeader.swift", code: "Task.sleep(for: .milliseconds(delay))",
             what: "wait before displaying the leader hints", coveredBy: [delayedAction]),
        Site(file: "TerminalLeader.swift", code: "Task.sleep(for: .milliseconds(ms))",
             what: "expire an incomplete key sequence", coveredBy: [delayedAction]),
        Site(file: "PluginCatalogWatch.swift", code: "queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)",
             what: "coalesce plugin saves", coveredBy: [notMotion]),
        Site(file: "PanelLaunch.swift", code: "Task.sleep(for: .milliseconds(2))",
             what: "wait for process exit after both pipes close", coveredBy: [notMotion]),
        Site(file: "PanelSnapshot.swift", code: "asyncAfter(deadline: .now() + 12)",
             what: "expire a snapshot command", coveredBy: [notMotion]),
        Site(file: "ExtensionPanel.swift", code: "Task.sleep(for: .milliseconds(max(500, ms)))",
             what: "schedule the next native plugin update", coveredBy: [notMotion]),
        Site(file: "PluginMetrics.swift", code: "Task.sleep(for: .seconds(1))",
             what: "sample the local Mac while visible", coveredBy: ["monitorUpdatesOnlyWhileVisibleAndRunning"]),
        Site(file: "PluginMetrics.swift", code: "ProgressView().controlSize(.small)",
             what: "wait for the first monitor sample", coveredBy: ["monitorUpdatesOnlyWhileVisibleAndRunning"]),
        Site(file: "PluginContent.swift", code: "ProgressView().controlSize(.small)",
             what: "wait for the file list or a patch", coveredBy: ["panelSpinnersEndWhenContentArrives"]),
        Site(file: "ExtensionPanel.swift", code: "ProgressView(value: min(1, max(0, widget.value ?? 0)))",
             what: "bounded native progress", coveredBy: ["nativeProgressStaysInRange"])
    ]
}

@Suite struct MotionPluginTests {
    private func source(_ file: String) throws -> String {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/TakoApp/Features/Plugins")
        return try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    @Test func monitorUpdatesOnlyWhileVisibleAndRunning() throws {
        let code = try source("PluginMetrics.swift")
        #expect(code.contains("visible && !paused"))
        #expect(code.contains(".task(id: running)"))
        #expect(code.contains("guard running else { return }"))
        #expect(code.contains("while !Task.isCancelled"))
        #expect(code.contains("else if let cards = history.last"))
        #expect(code.contains("history = Array(history.suffix(59)) + [frame]"))
    }

    @Test func panelSpinnersEndWhenContentArrives() throws {
        let code = try source("PluginContent.swift")
        #expect(code.components(separatedBy: "ProgressView().controlSize(.small)").count == 3)
        #expect(code.contains("if let diff {"))
        #expect(code.contains("if loading {"))
        #expect(code.contains("loading = false"))
    }

    @Test func nativeProgressStaysInRange() throws {
        let code = try source("ExtensionPanel.swift")
        #expect(code.contains("min(1, max(0, widget.value ?? 0))"))
    }
}
