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
import Testing
@testable import Tako

/// A session keeps the id of the pane it was made for. Its programs reach the
/// pane that shows it now.
@MainActor @Suite(.serialized)
struct ControlSessionRequestTests {
    private func pane(_ session: String?) -> ControlCommands.Pane {
        var configuration = Tako.SurfaceConfiguration()
        configuration.allowsSessionPersistence = false
        configuration.program = ["/bin/sleep", "60"]
        let surface = Tako.SurfaceView(Tako.App(), baseConfig: configuration, uuid: UUID())
        surface.localSessionName = session
        return .init(surface: surface, windowID: "w", tabID: "t")
    }

    @Test func aResumedSessionSpeaksForItsPane() throws {
        let gone = UUID()
        for name in [LocalPaneLaunch.session(of: gone), LocalPaneLaunch.task(of: gone)] {
            let all = [pane(nil), pane("work"), pane(name)]
            defer { all.forEach { $0.surface.close() } }
            let id = all[2].surface.id
            var request = ControlRequest(cmd: "title", args: ["title": .string("Build")], from: gone, client: "takoctl")
            request.clientPID = 77
            request.clientFD = 5
            request.clientGone = { true }
            request.onStreamClose = {}
            let mapped = request.fromShownPane(all)
            #expect(mapped.from == id && mapped.args == request.args)
            #expect(mapped.cmd == "title" && mapped.client == "takoctl" && mapped.clientPID == 77)
            #expect(mapped.clientFD == 5 && mapped.clientGone() && mapped.onStreamClose != nil)

            // takoctl names the pane by the id that its shell has.
            for text in [gone.uuidString, gone.uuidString.lowercased()] {
                let named = ControlRequest(cmd: "text", args: ["target": .string(text)], from: gone).fromShownPane(all)
                #expect(try ControlCommands.target(named, all) === all[2].surface)
            }
            let other = ControlRequest(cmd: "text", args: ["target": .string(all[0].surface.id.uuidString)], from: gone)
            #expect(try ControlCommands.target(other.fromShownPane(all), all) === all[0].surface)
        }
    }

    @Test func everybodyElseSpeaksForThemselves() {
        let id = UUID()
        let all = [pane(LocalPaneLaunch.session(of: id)), pane(nil)]
        defer { all.forEach { $0.surface.close() } }
        for from in [nil, all[0].surface.id, all[1].surface.id, UUID()] {
            let request = ControlRequest(cmd: "tree", from: from)
            #expect(request.fromShownPane(all) == request)
        }
    }

    @Test func theSocketAnswersAResumedSession() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        defer { window.close(); TerminalTestSupport.tearDown(controller, window) }
        let surface = try #require(controller.focusedSurface)
        let gone = UUID()
        surface.localSessionName = LocalPaneLaunch.session(of: gone)
        let previous = ControlCommands.mode
        ControlCommands.mode = .local
        defer { ControlCommands.mode = previous }
        func answer(_ from: UUID) async -> ControlResponse {
            await withCheckedContinuation { next in
                ControlCommands.handle(ControlRequest(cmd: "pane", from: from)) { next.resume(returning: $0) }
            }
        }
        guard case .ok(let result) = await answer(gone) else { Issue.record("refused"); return }
        #expect(result["id"] == .string(surface.id.uuidString.lowercased()))
        guard case .failure(let error) = await answer(UUID()) else { Issue.record("answered"); return }
        #expect(error.code == .disabled)
    }
}
