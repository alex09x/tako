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
struct SharedLayoutTests {
    typealias Object = SharedLayout.Object

    @Test func failedImportReleasesHostAndRejectsOverlappingRestores() async throws {
        let sync = SharedLayoutSync()
        let host = try #require(RemoteSessions.Host.parse("fixture"))
        do {
            try await sync.duringImport(host) {
                try await sync.duringImport(host) { Issue.record("concurrent import") }
            }
            Issue.record("second import succeeded")
        } catch SharedLayoutSync.Failure.unavailable {}
        var retried = false
        try await sync.duringImport(host) { retried = true }
        #expect(retried)
    }

    @Test func splitRoundTripPreservesFocusShelfAndGeometryAndSeparatesHosts() throws {
        let host = try #require(RemoteSessions.Host.parse("dev@build:2222"))
        let ids = [UUID(),UUID(),UUID()].map(\.uuidString)
        let tab = UUID().uuidString
        func leaf(_ i: Int) -> Object {
            let identity: Object = ["address":"dev@build","port":"2222","name":"session-\(i)",
                                    "pid":100+i,"created":12345]
            return ["view":["id":ids[i],"remoteSession":identity, "pwd":"/not-shared"] as Object]
        }
        let split: Object = ["split":["left":leaf(0),"right":leaf(1),"ratio":0.35,
                                     "direction":["horizontal":Object()]] as Object]
        let mixed: Object = ["split":["left":split,"ratio":0.6,"direction":["vertical":Object()],
                                      "right":["view":["id":ids[2],"localSessionName":"private"]]] as Object]
        let panes: [Object] = [1,0,2].map { i in
            ["surfaceId":ids[i],"mode":i == 1 ? "minimized" : "normal","restoreMode":"normal",
             "rect":[[1,2],[350,420]],"zOrder":i]
        }
        let canvas: Object = ["version":1,"panes":panes,"tiled":ids]
        let raw: Object = ["tabIdentifier":tab,"focusedSurface":ids[0],"titleOverride":"Build",
                           "floatingCanvas":canvas,"surfaceTree":["version":1,"root":mixed] as Object]
        let journal = LayoutJournal.Journal(generation: 0, windows: [
            .init(frame: CGRect(x:10,y:30,width:1000,height:700),isKey:true,selectedTab:0,tabs:[raw])
        ])
        let data = try #require(try SharedLayout.document(journal, host: host, titles: [ids[0]: "Logs"]))
        let text = String(decoding:data,as:UTF8.self)
        for hidden in ["private",ids[2],"not-shared","dev@build"] { #expect(!text.contains(hidden)) }
        let object = try #require(JSONSerialization.jsonObject(with:data) as? Object)
        for invalid in ["-1", "true", "1.25"] {
            let broken = text.replacingOccurrences(of: "\"created\":12345", with: "\"created\":" + invalid)
            let bad = try #require(JSONSerialization.jsonObject(with: Data(broken.utf8)) as? Object)
            #expect(throws: SharedLayoutSync.Failure.invalid) { try SharedLayout.journal(from: bad, host: host) }
        }
        let layout = try SharedLayout.journal(from:object, host:host)
        let restored = layout.journal
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = PaneTitleStore(fileURL: file)
        let looks = ScopedAppearanceStore(fileURL: file.appendingPathExtension("json"))
        defer { try? FileManager.default.removeItem(at: looks.fileURL) }
        try layout.apply(to: store, SharedAppearance(store: looks))
        let id = try #require(UUID(uuidString: ids[0]))
        #expect(store.title(for: id) == "Logs")
        #expect(!layout.containsAllPanes([id]))
        let second = try #require(UUID(uuidString: ids[1]))
        #expect(layout.containsAllPanes([id, second]))
        let blocked = PaneTitleStore(fileURL: file.appendingPathComponent("invalid"))
        #expect(blocked.setTitles([id: "A", second: "B"]) != nil)
        #expect(blocked.titles.isEmpty)
        let after = try #require(try SharedLayout.document(restored, host:host, titles:[ids[0]: store.title(for: id) ?? ""]))
        #expect(data == after)
        #expect(text.contains("minimized"))
        let tabData = try #require(restored.windows.first?.tabs.first as? Object)
        let tree = try #require(tabData["surfaceTree"] as? Object)
        let node = try #require(tree["root"] as? Object)
        let splitData = try #require(node["split"] as? Object)
        let ratio = try #require(splitData["ratio"] as? Double)
        #expect(abs(ratio - 0.35) < 1e-9)
        #expect(text.contains("Build"))
        let local = try #require(try SharedLayout.document(journal, host:nil, titles:[:]))
        #expect(!String(decoding:local,as:UTF8.self).contains("session-0"))
        #expect(throws: SharedLayoutSync.Failure.unavailable) {
            try SharedLayoutSync.identifyLocalPanes(local, sessions: [])
        }
        let live = try JSONDecoder().decode(RemoteSession.self, from: Data(
            #"{"name":"private","clients":1,"pid":81,"created":200}"#.utf8))
        let export = try SharedLayoutSync.identifyLocalPanes(local, sessions: [live])
        let received = try #require(JSONSerialization.jsonObject(with: export) as? Object)
        let imported = try SharedLayout.journal(from: received, host: host)
        #expect(imported.journal.windows.count == 1)
        #expect(String(decoding: export, as: UTF8.self).contains("\"pid\":81"))
    }

    /// The place of a session is that of the client which has it.
    @Test func aPaneThatOnlyWatchesIsNotShared() throws {
        let ids = [UUID(), UUID()].map(\.uuidString)
        func document(watching: Bool) throws -> Data? {
            func leaf(_ i: Int) -> Object {
                var view: Object = ["id": ids[i], "localSessionName": "session-\(i)"]
                if i == 1 && watching { view["watching"] = true }
                return ["view": view]
            }
            let split: Object = ["split": ["left": leaf(0), "right": leaf(1), "ratio": 0.5,
                                           "direction": ["horizontal": Object()]] as Object]
            let panes: [Object] = ids.map {
                ["surfaceId": $0, "mode": "normal", "restoreMode": "normal", "rect": [[1, 2], [350, 420]], "zOrder": 0]
            }
            let tab: Object = ["tabIdentifier": UUID().uuidString, "focusedSurface": ids[1],
                               "floatingCanvas": ["version": 1, "panes": panes, "tiled": ids] as Object,
                               "surfaceTree": ["version": 1, "root": split] as Object]
            let journal = LayoutJournal.Journal(generation: 0, windows: [
                .init(frame: CGRect(x: 10, y: 30, width: 1000, height: 700), isKey: true, selectedTab: 0, tabs: [tab])
            ])
            return try SharedLayout.document(journal, host: nil, titles: [:])
        }
        let both = String(decoding: try #require(try document(watching: false)), as: UTF8.self)
        #expect(both.contains("session-0") && both.contains("session-1") && both.contains(ids[1]))
        let own = String(decoding: try #require(try document(watching: true)), as: UTF8.self)
        #expect(own.contains("session-0") && !own.contains("session-1") && !own.contains(ids[1]))
    }

    /// The tree is stored with the way to the pane that fills the tab. Without
    /// some panes the way is another one.
    @Test func theZoomedPaneIsTheSameOneInALayoutWithLessPanes() throws {
        let host = try #require(RemoteSessions.Host("build", ""))
        let views = (0..<4).map { _ in MockView() }
        typealias Tree = SplitTree<MockView>
        func split(_ left: Tree.Node, _ right: Tree.Node) -> Tree.Node {
            .split(.init(direction: .horizontal, ratio: 0.5, left: left, right: right))
        }
        let leaves = views.map { Tree.Node.leaf(view: $0) }
        // a | ((b | c) | d)
        let inner = split(leaves[1], leaves[2]), outer = split(inner, leaves[3])
        let root = split(leaves[0], outer)

        /// What fills the tab after a round trip, by the ids of its panes.
        func zoomed(_ node: Tree.Node?, watching: Set<Int>, way: [String]? = nil) throws -> [UUID]? {
            var tree = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Tree(root: root, zoomed: node))) as? Object)
            if let way { tree["zoomed"] = ["path": way.map { [$0: Object()] }] }
            func fill(_ node: Object) -> Object {
                if var view = node["view"] as? Object, let index = views.firstIndex(where: { $0.id.uuidString == view["id"] as? String }) {
                    view["remoteSession"] = ["address": "build", "port": "", "name": "s\(index)", "pid": 1, "created": 2] as Object
                    view["watching"] = watching.contains(index)
                    return ["view": view]
                }
                guard var split = node["split"] as? Object else { return node }
                for side in ["left", "right"] { split[side] = (split[side] as? Object).map(fill) }
                return ["split": split]
            }
            tree["root"] = (tree["root"] as? Object).map(fill)
            let tab: Object = ["tabIdentifier": UUID().uuidString, "surfaceTree": tree]
            let journal = LayoutJournal.Journal(generation: 0, windows: [
                .init(frame: CGRect(x: 0, y: 0, width: 90, height: 90), isKey: true, selectedTab: 0, tabs: [tab])])
            let document = try #require(try SharedLayout.document(journal, host: host, titles: [:]))
            let shared = try #require(JSONSerialization.jsonObject(with: document) as? Object)
            if way != nil { #expect(!String(decoding: document, as: UTF8.self).contains("zoomed")) }
            let back = try SharedLayout.journal(from: shared, host: host).journal
            let stored = try #require((back.windows.first?.tabs.first as? Object)?["surfaceTree"])
            let after = try JSONDecoder().decode(Tree.self, from: JSONSerialization.data(withJSONObject: stored))
            #expect(after.root?.leaves().count == views.count - watching.count)
            return after.zoomed?.leaves().map(\.id)
        }
        let ids = views.map(\.id)
        for (node, watching, expected) in [
            (leaves[2], [], [2]), (nil, [0], nil),
            // The first pane is not shared, and the way to the others shorter.
            (leaves[1], [0], [1]), (leaves[2], [0], [2]), (leaves[3], [0], [3]),
            // What filled the tab is not there any more.
            (leaves[0], [0], nil), (leaves[1], [1], nil), (leaves[3], [0, 3], nil),
            (leaves[2], [1], [2]), (leaves[2], [0, 1], [2]),
            // Of two panes that filled it one is left.
            (inner, [], [1, 2]), (inner, [1], [2]), (outer, [2], [1, 3]), (inner, [1, 2], nil),
            // The rest is the whole tab.
            (outer, [0], nil), (leaves[3], [0, 1, 2], nil),
        ] as [(Tree.Node?, Set<Int>, [Int]?)] {
            #expect(try zoomed(node, watching: watching) == expected.map { $0.map { ids[$0] } }, "without \(watching.sorted())")
        }
        // A way that leads out of the tree.
        for way in [["left", "left"], ["right", "right", "left"], ["up"]] {
            #expect(try zoomed(nil, watching: [], way: way) == nil)
        }
    }
}
