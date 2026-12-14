// Tako — local TRP sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT


import AppKit
import Testing
import TakoRemote
@testable import Tako

@MainActor
struct LocalSessionServerTests {
    @Test func standaloneSnapshotsAreShownOnlyWithoutServerReplay() {
        #expect(LocalPaneLaunch.needsSavedScreen(localName: nil, remote: false))
        #expect(!LocalPaneLaunch.needsSavedScreen(localName: "pane-abc", remote: false))
        #expect(!LocalPaneLaunch.needsSavedScreen(localName: nil, remote: true))
    }

    @Test func oldLayoutAndExplicitProgramsUseTheServer() throws {
        let id = UUID()
        let (_, layout, restored) = Tako.SurfaceView.decodeRestorationConfig(
            savedID: id.uuidString, savedPwd: "/", persistent: true)
        let plan = LocalPaneLaunch(id: restored, saved: layout.localSessionName, cli: "/client", config: nil)
        #expect(plan.name == "pane-" + id.uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        #expect(plan.argv[1] == "__local-pane")
        let task = LocalPaneLaunch.command(["/bin/sh", "-l"], cli: "/client", id: id)
        #expect(Array(task.prefix(3)) == ["/client", "session", "run"])
        #expect(Array(task.suffix(2)) == ["/bin/sh", "-l"])
        for args in [["/client", "session", "attach", "demo"],
                     ["/client", "--share-ssh", "remote", "attach", "host", "demo"]] {
            #expect(LocalPaneLaunch.command(args, cli: "/client", id: id) == args)
        }
    }

    @Test func localPaneUsesStableKeyAndRestoresResumedShell() throws {
        let id = UUID()
        let plan = LocalPaneLaunch(id: id, saved: nil, cli: "/tmp/client", config: nil)
        #expect(plan.argv[1] == "__local-pane")
        #expect(plan.name.count == 37)
        #expect(LocalPaneLaunch(id: UUID(), saved: plan.name, cli: "/tmp/client", config: nil).name == plan.name)
        #expect(LocalPaneLaunch(id: id, saved: "../bad", cli: "/tmp/client", config: nil).name == plan.name)
        let resumed = LocalPaneLaunch(id: id, saved: "work", cli: "/tmp/client", config: nil)
        #expect(resumed.argv == ["/tmp/client", "session", "attach", "work", "--reconnect"])
        let view = Tako.SurfaceView(frame: .zero)
        view.localSessionName = plan.name
        let data = try JSONEncoder().encode(view)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["localSessionName"] as? String == plan.name)
    }

    @Test func statusDoesNotLaunchAndBusySessionsCannotResume() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tool = directory.appendingPathComponent("fixture")
        let script = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        test "$1" = --json
        case "$2 $3" in
          "server status"|"server start")
            if [ "$3" = start ]; then touch active; fi
            [ -f active ] || { echo '{"error":{"message":"broker not running"}}'; exit 1; }
            echo '{"result":{"version":1,"pid":321,"runtime":true}}';;
          "session list")
            [ -f active ] || exit 2
            echo '{"result":[{"name":"build","pid":123,"clients":0},{"name":"busy","pid":100,"clients":1}]}';;
          *) exit 4;;
        esac
        """#
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath: tool.path)
        let server = LocalSessionServer(cli: tool.path)
        await server.refresh()
        #expect(server.summary == "Tako Server · Stopped")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("active").path))
        await server.refresh(start: true)
        #expect(server.status?.pid == 321)
        #expect(server.sessions.count == 2)
        let menu = server.resumeMenu(in: nil)
        #expect(menu.items.contains { $0.title.contains("Resume") && $0.isEnabled })
        #expect(menu.items.contains { $0.title.contains("busy") && !$0.isEnabled })
    }
}
