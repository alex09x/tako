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
        try layout.applyTitles(to: store)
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
}
