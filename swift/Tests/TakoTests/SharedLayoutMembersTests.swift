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

/// Another client of the server may keep more in the layout than Tako knows.
/// It is still there after Tako has written its own.
@MainActor @Suite(.serialized)
struct SharedLayoutMembersTests {
    typealias Object = SharedLayout.Object

    private func bytes(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func object(_ data: Data) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: data) as? Object)
    }

    /// Two tabs, the first with two panes. `more` goes into every object, with
    /// the name of the object as its value.
    private func layout(tabs: [String] = ["t1", "t2"], more: String? = nil) -> Object {
        func with(_ name: String, _ object: Object) -> Object {
            object.merging(more.map { [$0: name] } ?? [:]) { own, _ in own }
        }
        func view(_ id: String) -> Object {
            with(id + " node", ["view": with(id, ["id": id, "session": "s-" + id,
                                                  "appearance": with(id + " style", ["theme": "Ocean"])])])
        }
        let split = with("t1 split", ["direction": "vertical", "ratio": 0.25, "left": view("p1"), "right": view("p2")])
        let all: [String: Object] = [
            "t1": with("t1", ["id": "t1", "root": with("t1 node", ["split": split]),
                              "panes": [with("p1 place", ["id": "p1", "zOrder": 3]), with("p2 place", ["id": "p2"])],
                              "appearance": with("t1 style", [:])]),
            "t2": with("t2", ["id": "t2", "root": view("p3"), "panes": [with("p3 place", ["id": "p3"])]]),
        ]
        return with("layout", [
            "version": 1, "sidebar": with("sidebar", ["width": 200]),
            "windows": [with("window", ["key": true, "tabs": tabs.compactMap { all[$0] }])],
            "workspaces": [with("w", ["id": "w", "name": "Ops", "tabs": tabs, "appearance": with("w style", [:])])],
        ])
    }

    @Test func everyObjectGetsItsMembersBack() throws {
        let members = SharedLayoutMembers(of: layout(more: "note"), remote: false)
        let after = try object(members.added(to: bytes(layout())))
        #expect(NSDictionary(dictionary: after) == NSDictionary(dictionary: layout(more: "note")))
        #expect(members.unknown.count == 22)
        // As the server sends it.
        let answer = SharedLayoutMembers(answer: try bytes(["result": ["revision": 1, "layout": layout(more: "note")] as Object]),
                                         remote: false)
        #expect(answer.unknown.count == 22)
        for none in ["", "[]", "{}", #"{"result":{"revision":0,"layout":null}}"#] {
            #expect(SharedLayoutMembers(answer: Data(none.utf8), remote: true).unknown.isEmpty)
        }
    }

    @Test func whatIsGoneTakesItsMembersAlong() throws {
        let members = SharedLayoutMembers(of: layout(more: "note"), remote: false)
        let after = String(decoding: try members.added(to: bytes(layout(tabs: ["t2"]))), as: UTF8.self)
        #expect(after.contains(#""note":"t2""#) && after.contains(#""note":"p3 style""#) && after.contains(#""note":"layout""#))
        for gone in ["t1", "p1", "p2"] { #expect(!after.contains(gone)) }
        #expect(after.contains(#""note":"window""#), "the window has lost only its first tab")
    }

    private func added(_ before: Object, to after: Object) throws -> Object {
        try object(SharedLayoutMembers(of: before, remote: false).added(to: bytes(after)))
    }

    @Test func aWindowIsTheOneWithMostOfItsTabs() throws {
        func layout(_ windows: [([String], Object)]) -> Object {
            ["windows": windows.map { tabs, more in
                more.merging(["tabs": tabs.map { ["id": $0] }]) { own, _ in own }
            }]
        }
        let before = layout([(["a", "b", "c"], ["first": 1, "both": 1]), (["d"], ["second": 2, "both": 2]), (["e"], ["third": 3])])
        #expect(NSDictionary(dictionary: try added(before, to: layout([(["c", "x"], [:]), (["d", "b", "a"], [:]), (["y"], [:])])))
            == NSDictionary(dictionary: layout([(["c", "x"], [:]), (["d", "b", "a"], ["first": 1, "both": 1, "second": 2]), (["y"], [:])])))
        // Of two halves it is the first one.
        #expect(NSDictionary(dictionary: try added(layout([(["a", "b"], ["first": 1])]), to: layout([(["b"], [:]), (["a"], [:])])))
            == NSDictionary(dictionary: layout([(["b"], ["first": 1]), (["a"], [:])])))
    }

    @Test func aSplitIsKnownByThePanesOnItsSides() throws {
        func pane(_ id: String) -> Object { ["view": ["id": id]] }
        func split(_ left: Object, _ right: Object, _ note: String? = nil) -> Object {
            var node: Object = ["left": left, "right": right]
            node["note"] = note
            return ["split": node]
        }
        func layout(_ root: Object) -> Object { ["windows": [["tabs": [["id": "t", "root": root] as Object]] as Object]] }
        let before = layout(split(split(pane("a"), pane("b"), "inner"), pane("c"), "outer"))
        for (after, expected) in [
            // A pane more on either side.
            (split(split(split(pane("x"), pane("a")), pane("b")), split(pane("c"), pane("y"))),
             split(split(split(pane("x"), pane("a")), pane("b"), "inner"), split(pane("c"), pane("y")), "outer")),
            // A pane less.
            (split(pane("b"), pane("c")), split(pane("b"), pane("c"), "outer")),
            (split(pane("a"), pane("b")), split(pane("a"), pane("b"), "inner")),
            // The other way round.
            (split(pane("c"), split(pane("b"), pane("a"))), split(pane("c"), split(pane("b"), pane("a"), "inner"), "outer")),
            (split(pane("x"), pane("y")), split(pane("x"), pane("y"))),
        ] {
            #expect(NSDictionary(dictionary: try added(before, to: layout(after))) == NSDictionary(dictionary: layout(expected)))
        }
    }

    /// This computer puts the tabs of a server into workspaces of its own. The
    /// server's are for the computer that it runs on, and stay.
    @Test func theWorkspacesOfAnotherComputerStay() throws {
        let host = try #require(RemoteSessions.Host("build", ""))
        let tabs = (0..<3).map { _ in UUID().uuidString }, panes = (0..<3).map { _ in UUID().uuidString }
        func tab(_ i: Int) -> Object {
            ["id": tabs[i], "root": ["view": ["id": panes[i], "session": "s\(i)", "pid": 10 + i, "created": 20] as Object],
             "panes": [["id": panes[i], "rect": [0, 0, 9, 9], "zOrder": 0, "mode": "normal", "restoreMode": "normal"] as Object],
             "tiled": [panes[i]]]
        }
        let groups: [Object] = [
            ["id": "w1", "name": "Ops", "color": "teal", "note": "kept", "tabs": [tabs[0], tabs[1]], "selected": tabs[1],
             "appearance": ["theme": "Ocean", "foreground": "010203", "glow": 7] as Object],
            ["id": "w2", "name": "Web", "tabs": [tabs[2]], "selected": tabs[2]],
        ]
        // As it comes from the server.
        let before = try object(bytes(["version": 1, "activeWorkspace": "w2", "workspaces": groups, "windows": [
            ["frame": [0, 0, 90, 90], "key": true, "selectedTab": 0, "tabs": (0..<3).map(tab)] as Object]]))
        let members = SharedLayoutMembers(of: before, remote: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let looks = SharedAppearance(store: ScopedAppearanceStore(fileURL: directory.appendingPathComponent("Appearance.json")))
        let workspaces = WorkspaceStore(storeURL: directory.appendingPathComponent("workspaces.json"))

        /// The layout is restored here, tabs are closed and a pane gets a title.
        func saved(without closed: [Int]) throws -> Object {
            var journal = try SharedLayout.journal(from: before, host: host).journal
            journal.windows[0].tabs.removeAll { raw in
                closed.contains { (raw as? Object)?["tabIdentifier"] as? String == tabs[$0] }
            }
            let document = try #require(try SharedLayout.document(journal, host: host, titles: [panes[1]: "Logs"],
                                                                  styles: looks, workspaces: workspaces))
            #expect(try object(document)["workspaces"] == nil)
            return try object(members.added(to: document))
        }
        func same(_ value: Any?, _ expected: [Object]) -> Bool { (value as? NSArray) == (expected as NSArray) }

        let all = try saved(without: [])
        #expect(same(all["workspaces"], groups) && all["activeWorkspace"] as? String == "w2")
        #expect(String(decoding: try bytes(all), as: UTF8.self).contains(#""title":"Logs""#))

        // A tab that is gone leaves its workspace, and an empty one goes.
        var first = groups[0]
        first["tabs"] = [tabs[0]]
        first["selected"] = nil
        let less = try saved(without: [1, 2])
        #expect(same(less["workspaces"], [first]) && less["activeWorkspace"] == nil)
        // Until the tab is back.
        #expect(same(try saved(without: [])["workspaces"], groups))

        // Nothing else in the document is foreign.
        let plain: Object = ["workspaces": [["id": "w", "tabs": ["t"]] as Object], "windows": [["tabs": [["id": "t"]]] as Object]]
        let kept = try SharedLayoutMembers(of: plain, remote: true).added(to: bytes(["windows": plain["windows"]!]))
        #expect(NSDictionary(dictionary: try object(kept)) == NSDictionary(dictionary: plain))

        // On this Mac Tako says itself which workspaces there are.
        let own = try object(SharedLayoutMembers(of: before, remote: false).added(to: bytes(["version": 1, "windows": before["windows"]!])))
        #expect(own["workspaces"] == nil && own["activeWorkspace"] == nil)
    }

    /// Whatever Tako writes itself has to be known. A title that the user has
    /// removed would come back otherwise.
    @Test func takoKnowsItsOwnMembers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (tab, pane) = (UUID().uuidString, UUID())
        let workspaces = WorkspaceStore(storeURL: directory.appendingPathComponent("workspaces.json"))
        let workspace = workspaces.createWorkspace(name: "Ops")
        workspaces.assignTab(tabIdentifier: tab, to: workspace.id)
        let store = ScopedAppearanceStore(fileURL: directory.appendingPathComponent("Appearance.json"))
        let style = ["theme": "Mine", "foreground": "#010101", "background": "#020202", "cursor-color": "#030303",
                     "selection-background": "#040404", "palette": "1=#050505", "font-family": "Menlo", "font-size": "13"]
        for scope in [AppearanceScope.workspace(workspace.id), .session(tab), .pane(pane)] {
            for (key, value) in style { try store.setValue(value, for: key, scope: scope) }
        }
        for host in [nil, RemoteSessions.Host("build", "")] {
            var view: Object = ["id": pane.uuidString, "localSessionName": "s"]
            if host != nil {
                view["remoteSession"] = ["address": "build", "port": "", "name": "s", "pid": 1, "created": 2] as Object
            }
            let canvas: Object = ["version": 1, "tiled": [pane.uuidString], "panes": [
                ["surfaceId": pane.uuidString, "mode": "normal", "rect": [[0, 0], [9, 9]], "zOrder": 0] as Object]]
            let raw: Object = ["tabIdentifier": tab, "focusedSurface": pane.uuidString, "titleOverride": "Build",
                               "tabColor": "blue", "effectiveFullscreenMode": "native", "floatingCanvas": canvas,
                               "surfaceTree": ["version": 1, "root": ["view": view], "zoomed": ["view": view]] as Object]
            let journal = LayoutJournal.Journal(generation: 0, windows: [
                .init(frame: CGRect(x: 0, y: 0, width: 90, height: 90), isKey: true, selectedTab: 0, tabs: [raw])])
            var data = try #require(try SharedLayout.document(journal, host: host, titles: [pane.uuidString: "Logs"],
                                                              styles: SharedAppearance(store: store), workspaces: workspaces))
            if host == nil { data = try SharedLayoutSync.identifyLocalPanes(data, sessions: [sessionRow("s")]) }
            for part in ["Build", "Logs", "native", "blue", "010101", "Menlo"] {
                #expect(String(decoding: data, as: UTF8.self).contains(part))
            }
            #expect(SharedLayoutMembers(of: try object(data), remote: false).unknown.isEmpty)
        }
    }

    // MARK: The server

    @MainActor private final class Server {
        var revision = 0
        var layout: Data?
        var writes = 0

        func answer(_ arguments: [String], _ input: Data?) throws -> Data {
            if arguments.first == "set" {
                guard arguments == ["set", String(revision)], let input else { throw SharedLayoutSync.Failure.conflict }
                (layout, revision, writes) = (input, revision + 1, writes + 1)
            }
            let text = layout.map { String(decoding: $0, as: UTF8.self) } ?? "null"
            return Data(#"{"result":{"revision":\#(revision),"layout":\#(text)}}"#.utf8)
        }
    }

    @Test func aWriteKeepsWhatTheServerHas() async throws {
        let host = try #require(RemoteSessions.Host("members-" + UUID().uuidString.prefix(8), ""))
        let server = Server()
        func sync() -> SharedLayoutSync { SharedLayoutSync { try server.answer($1, $2) } }
        let first = sync()
        defer { first.forget(host) }
        first.queue(try bytes(layout(tabs: ["t1"])), for: host)
        await waitAsync { server.writes == 1 }
        #expect(server.layout == (try bytes(layout(tabs: ["t1"]))))

        // Tako starts again and finds its own document, with more in it.
        server.layout = try bytes(layout(tabs: ["t1"], more: "note"))
        let second = sync()
        second.queue(try bytes(layout()), for: host)
        await waitAsync { server.writes == 2 }
        let text = String(decoding: try #require(server.layout), as: UTF8.self)
        #expect(server.writes == 2 && text.contains(#""note":"p1 place""#) && text.contains(#""id":"t2""#))
        #expect(!text.contains(#""note":"t2""#))
        second.queue(try bytes(layout()), for: host)
        try await Task.sleep(for: .milliseconds(100))
        #expect(server.writes == 2, "nothing has changed")

        // A layout that was restored from the server.
        server.revision = 7
        let third = sync()
        third.accepted(host, revision: 7, layout: layout(more: "mark"))
        third.queue(try bytes(layout(tabs: ["t2"])), for: host)
        await waitAsync { server.writes == 3 }
        #expect(server.layout.map { String(decoding: $0, as: UTF8.self).contains(#""mark":"p3""#) } == true)

        // Its workspaces are not those of this computer.
        var own = layout(tabs: ["t1", "t2"])
        own["workspaces"] = nil
        #expect(server.layout.map { String(decoding: $0, as: UTF8.self).contains("Ops") } == true)
        for sync in [third, sync()] {
            let writes = server.writes
            own["count"] = writes
            sync.queue(try bytes(own), for: host)
            await waitAsync { server.writes == writes + 1 }
            #expect(server.layout.map { String(decoding: $0, as: UTF8.self).contains("Ops") } == true)
        }

        // A server that was removed and added again starts anew.
        third.forget(host)
        server.revision = 0
        server.layout = nil
        third.queue(try bytes(layout(tabs: ["t2"])), for: host)
        await waitAsync { server.writes == 6 }
        #expect(server.layout == (try bytes(layout(tabs: ["t2"]))))
    }
}
