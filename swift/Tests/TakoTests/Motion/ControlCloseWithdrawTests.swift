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
import Testing
@testable import Tako

/// `takoctl close` asks the way closing by hand does, polls the question every
/// 0.1 s and, if nobody answers within `closeWait`, withdraws it: an abort is
/// not a yes, and a late click must not close what takoctl was told it kept.
@Suite(.serialized) @MainActor
struct ControlCloseWithdrawTests {
    final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ControlResponse?
        var response: ControlResponse? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ r: ControlResponse) { lock.lock(); value = r; lock.unlock() }
        var state: String? {
            if case .ok(let result)? = response, case .string(let s)? = result["state"] { return s }
            return nil
        }
    }

    @Test func anUnansweredCloseQuestionIsWithdrawnAndTakoctlHearsCancelled() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let surface = try #require(controller.surfaceTree.first)
        // A pane with a sub-agent asks before it closes, with no process needed.
        SubagentHierarchyStore.shared.registerChild(childId: UUID(), parentId: surface.id)
        defer { SubagentHierarchyStore.shared.unregister(paneId: surface.id) }

        let reply = Reply()
        let start = Date()
        var instant = start
        ControlLayout.close(surface, now: { instant }) { reply.set($0) }
        for _ in 0..<200 where TerminalDialogView.pending(in: window) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(TerminalDialogView.pending(in: window) != nil, "no question was asked")
        instant = start.addingTimeInterval(ControlLayout.closeWait - 0.01)
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(reply.response == nil, "takoctl was answered while the question was still up")
        #expect(TerminalDialogView.pending(in: window) != nil, "the question went away before its time")

        instant = start.addingTimeInterval(ControlLayout.closeWait)
        for _ in 0..<100 where reply.response == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(reply.state == "cancelled", "got \(String(describing: reply.response))")
        #expect(TerminalDialogView.pending(in: window) == nil, "the question stayed up after takoctl was told")
        #expect(controller.surfaceTree.contains(surface), "the pane closed")
    }

    /// A yes takes the question away at once, and the pane with the next turn of the
    /// main thread. If that was busy, takoctl's look at both comes between the two.
    @Test func aYesIsReportedAsClosedAlsoByABusyTako() async throws {
        let (controller, window) = TerminalTestSupport.loaded()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); TerminalTestSupport.tearDown(controller, window) }
        let kept = try #require(controller.surfaceTree.first)
        let surface = try #require(controller.newSplit(at: kept, direction: .right))
        SubagentHierarchyStore.shared.registerChild(childId: UUID(), parentId: surface.id)
        defer { SubagentHierarchyStore.shared.unregister(paneId: surface.id) }

        let reply = Reply()
        ControlLayout.close(surface) { reply.set($0) }
        for _ in 0..<200 where TerminalDialogView.pending(in: window) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        // Until the first look is due.
        Thread.sleep(forTimeInterval: 0.3)
        #expect(TerminalDialogView.pending(in: window)?.press("Close") == true)
        for _ in 0..<100 where reply.response == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(reply.state == "closed", "got \(String(describing: reply.response))")
        #expect(Array(controller.surfaceTree) == [kept])
    }
}
