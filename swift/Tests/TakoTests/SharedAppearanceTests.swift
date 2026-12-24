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
import TakoCoreUI
import Testing
@testable import Tako

/// The style of tabs and panes in a shared layout: it leaves one computer and
/// comes to another, which may not have the theme.
@MainActor @Suite(.serialized)
struct SharedAppearanceTests {
    typealias Object = SharedLayout.Object

    /// A computer with its themes. "Ocean" has only colors, and "Big" is a
    /// full preset with a font.
    @MainActor private final class Computer {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: ScopedAppearanceStore

        init(themes: [String: String] = Computer.themes) throws {
            let folder = directory.appendingPathComponent("themes")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in themes {
                try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            store = ScopedAppearanceStore(fileURL: directory.appendingPathComponent("Appearance.json"),
                                          themeSearchPaths: [folder.path])
        }

        static let themes = [
            "Ocean": "background = #101010\nforeground = 160,160,160\npalette = 1=#cc0000\npalette = 4=#0000CC\n",
            "Big": "# tako-preset-version: 1\nbackground = #202020\nfont-family = Monaco\nfont-size = 14.5\npalette = 1=#dd0000\n",
        ]

        func set(_ fields: [String: String], _ scope: AppearanceScope) throws {
            for (key, value) in fields { try store.setValue(value, for: key, scope: scope) }
        }

        func look(_ scope: AppearanceScope) -> Object { SharedAppearance(store: store).look(of: scope) }

        /// Takes a style over as it arrives, after its way through JSON.
        func adopt(_ look: Object, _ scope: AppearanceScope) throws {
            let sent = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: look)) as? Object
            try SharedAppearance(store: store).adopt([scope: .init(own: try #require(sent))])
        }

        func theme(tab: String, pane: UUID? = nil) -> TerminalTheme {
            store.effectiveTheme(global: .takoDefault, workspaceID: nil, sessionID: tab, paneID: pane)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private let tab = UUID().uuidString, pane = UUID()

    // MARK: Out

    @Test func theColorsOfAThemeGoWithItsName() throws {
        let computer = try Computer()
        #expect(computer.look(.session(tab)).isEmpty)
        try computer.set(["theme": "Ocean", "cursor-color": "#ABCDEF", "palette": "4=#0000ee"], .session(tab))
        #expect(NSDictionary(dictionary: computer.look(.session(tab))) == [
            "theme": "Ocean", "background": "101010", "foreground": "a0a0a0", "cursor": "abcdef",
            "palette": ["1": "cc0000", "4": "0000ee"],
        ], "a theme with nothing but colors has no font, and the user's own colors win")

        try computer.set(["theme": "Big"], .pane(pane))
        let look = computer.look(.pane(pane))
        #expect(look["fontFamily"] as? String == "Monaco" && look["fontSize"] as? Double == 14.5)
        #expect(look["background"] as? String == "202020" && look["palette"] as? [String: String] == ["1": "dd0000"])
        #expect(look["foreground"] as? String == "ede6df", "what a full preset leaves out is Tako's own")
    }

    @Test func aTabTakesTheStyleOfItsWorkspaceAlong() throws {
        let computer = try Computer(), workspace = UUID()
        try computer.set(["theme": "Big", "foreground": "#112233"], .workspace(workspace))
        func look() -> Object { SharedAppearance(store: computer.store).look(of: .session(tab), in: workspace) }
        #expect(look()["theme"] as? String == "Big" && look()["foreground"] as? String == "112233")
        #expect(computer.look(.session(tab)).isEmpty, "a document with workspaces has it there")

        try computer.set(["theme": "Ocean"], .session(tab))
        #expect(look()["theme"] as? String == "Ocean" && look()["foreground"] as? String == "a0a0a0")
        #expect(look()["fontFamily"] as? String == "Monaco")
        #expect(look()["palette"] as? [String: String] == ["1": "cc0000", "4": "0000cc"])

        try computer.set(["palette": "2=#00aa00"], .workspace(workspace))
        #expect(look()["palette"] as? [String: String] == ["1": "cc0000", "2": "00aa00", "4": "0000cc"])
        try computer.store.applyPreset("Big", scope: .session(tab))
        #expect(look()["foreground"] as? String == "ede6df", "a full preset has nothing from its workspace")
        #expect(look()["palette"] as? [String: String] == ["1": "dd0000"])
    }

    @Test func aNameThatIsNoThemeStaysHere() throws {
        let computer = try Computer()
        try computer.set(["theme": "/Users/me/themes/Mine", "background": "#010203"], .session(tab))
        #expect(NSDictionary(dictionary: computer.look(.session(tab))) == ["background": "010203"])
    }

    // MARK: In

    @Test func aComputerWithoutTheThemeShowsItsColors() throws {
        let first = try Computer(), second = try Computer(themes: [:])
        try first.set(["theme": "Big", "selection-background": "#334455"], .session(tab))
        try first.set(["theme": "Ocean"], .pane(pane))
        for scope in [AppearanceScope.session(tab), .pane(pane)] { try second.adopt(first.look(scope), scope) }
        for shown in [nil, pane] {
            let a = first.theme(tab: tab, pane: shown), b = second.theme(tab: tab, pane: shown)
            #expect(a.background == b.background && a.foreground == b.foreground && a.cursorColor == b.cursorColor)
            #expect(a.selectionBackground == b.selectionBackground && a.palette == b.palette)
            #expect(b.fontFamily == "Monaco" && b.fontSize == 14.5)
        }
        #expect(second.theme(tab: tab, pane: pane).palette.count == 2)
        // The name is still known, for the computer that has the theme.
        #expect(NSDictionary(dictionary: second.look(.session(tab))) == NSDictionary(dictionary: first.look(.session(tab))))
    }

    @Test func aComputerWithTheThemeKeepsOnlyWhatDiffers() throws {
        let first = try Computer(), second = try Computer()
        for (theme, scope) in [("Ocean", AppearanceScope.session(tab)), ("Big", .pane(pane))] {
            try first.set(["theme": theme], scope)
            try second.adopt(first.look(scope), scope)
            #expect(second.store.document.overrides(for: scope) == ["theme": theme])
        }
        try first.set(["background": "#0A0B0C", "font-size": "17"], .pane(pane))
        try second.adopt(first.look(.pane(pane)), .pane(pane))
        #expect(second.store.document.overrides(for: .pane(pane))
            == ["theme": "Big", "background": "#0a0b0c", "font-size": "17"])
    }

    @Test func theDocumentReplacesAnOlderStyle() throws {
        let computer = try Computer()
        try computer.set(["background": "#010101", "font-size": "20"], .session(tab))
        try computer.set(["background": "#020202"], .pane(pane))
        try computer.adopt(["foreground": "030303"], .session(tab))
        #expect(computer.store.document.overrides(for: .session(tab)) == ["foreground": "#030303"])
        #expect(computer.store.document.overrides(for: .pane(pane)) == ["background": "#020202"], "not mentioned")
        for scope in [AppearanceScope.session(tab), .pane(pane)] { try computer.adopt([:], scope) }
        #expect(computer.store.document == AppearanceDocument())
    }

    @Test func membersThatMeanNothingHereAreLeftOut() throws {
        let computer = try Computer()
        for name in ["../themes/Ocean", "/etc/passwd", ".hidden", "a\u{1b}[31m", ""] {
            try computer.adopt(["theme": name, "cursor": "#0A0B0C"], .pane(pane))
            #expect(computer.store.document.overrides(for: .pane(pane)) == ["cursor-color": "#0a0b0c"], "\(name)")
        }
        try computer.adopt([
            "background": "red", "foreground": 7, "selection": "12345", "fontFamily": "\n", "fontSize": 500, "opacity": 0.5,
            "palette": ["256": "010101", "-1": "010101", "x": "010101", "3": "zzzzzz"],
        ], .pane(pane))
        #expect(computer.store.document.overrides(for: .pane(pane)) == nil)
        try computer.adopt(["fontSize": 13.5, "palette": ["255": "010101", "0": "020202"]], .pane(pane))
        #expect(computer.store.document.overrides(for: .pane(pane)) == ["font-size": "13.5", "palette": "0=#020202,255=#010101"])
    }

    @Test func aPaletteHasEachOfItsColorsOnce() throws {
        #expect(AppearanceValidator.palette("255=#cc0000,0=00cc00") == [255: "#cc0000", 0: "00cc00"])
        let store = try Computer().store
        for value in ["", "1", "x=#cc0000", "1=red", "1=#cc0000=3", "256=#cc0000", "-1=#cc0000",
                      "1=#cc0000,", "1=#cc0000,1=#dd0000"] {
            #expect(AppearanceValidator.palette(value) == nil, "\(value)")
            #expect(throws: AppearanceStoreError.self, "\(value)") {
                try store.setValue(value, for: "palette", scope: .pane(pane))
            }
        }
        #expect(store.document == AppearanceDocument())
    }

    @Test func nothingToSayNeedsNoFile() throws {
        let computer = try Computer()
        try "broken".write(to: computer.store.fileURL, atomically: true, encoding: .utf8)
        let store = ScopedAppearanceStore(fileURL: computer.store.fileURL)
        try SharedAppearance(store: store).adopt([.pane(pane): .init(own: [:])])
        #expect(throws: AppearanceStoreError.self) {
            try SharedAppearance(store: store).adopt([.pane(pane): .init(own: ["background": "010203"])])
        }
    }

    // MARK: The next choice

    @Test func theColorsOfAnAbsentThemeMakeRoomForTheNext() throws {
        let computer = try Computer()
        let look: Object = ["theme": "Elsewhere", "background": "010101", "palette": ["1": "020202"], "fontSize": 20]
        try computer.adopt(look, .session(tab))
        try computer.store.setValue("#777777", for: "cursor-color", scope: .session(tab))
        #expect(computer.theme(tab: tab).background == TerminalTheme.parseColor("#010101"))
        try computer.store.setValue("Ocean", for: "theme", scope: .session(tab))
        #expect(computer.store.document.overrides(for: .session(tab)) == ["theme": "Ocean", "font-size": "20"])

        // The user's own colors stay on a theme that is there.
        try computer.set(["background": "#040404"], .session(tab))
        try computer.store.setValue("Big", for: "theme", scope: .session(tab))
        #expect(computer.store.value(for: "background", scope: .session(tab)) == "#040404")

        try computer.adopt(look, .session(tab))
        try computer.store.setValue("Elsewhere", for: "theme", scope: .session(tab))
        #expect(computer.store.value(for: "background", scope: .session(tab)) == "#010101", "it is the same one")
        try computer.store.setValue(nil, for: "theme", scope: .session(tab))
        #expect(computer.store.document.overrides(for: .session(tab)) == ["font-size": "20"])
    }

    // MARK: The document

    @Test func aLayoutHasTheStyleOfWorkspacesTabsAndPanes() throws {
        let computer = try Computer(), other = UUID()
        let workspaces = WorkspaceStore(storeURL: computer.directory.appendingPathComponent("workspaces.json"))
        let workspace = workspaces.createWorkspace(name: "Ops")
        workspaces.assignTab(tabIdentifier: tab, to: workspace.id)
        try computer.set(["background": "#010101", "foreground": "#0f0f0f"], .workspace(workspace.id))
        try computer.set(["background": "#020202"], .session(tab))
        try computer.set(["background": "#030303"], .pane(pane))

        let host = try #require(RemoteSessions.Host("build", "22"))
        func document(for host: RemoteSessions.Host?) throws -> Object {
            func leaf(_ id: UUID, _ i: Int) -> Object {
                if host == nil { return ["view": ["id": id.uuidString, "localSessionName": "s\(i)"] as Object] }
                let identity: Object = ["address": "build", "port": "22", "name": "s\(i)", "pid": 10 + i, "created": 5]
                return ["view": ["id": id.uuidString, "remoteSession": identity] as Object]
            }
            let split: Object = ["split": ["left": leaf(pane, 0), "right": leaf(other, 1), "ratio": 0.5,
                                           "direction": ["horizontal": Object()]] as Object]
            let raw: Object = ["tabIdentifier": tab, "surfaceTree": ["version": 1, "root": split] as Object]
            let journal = LayoutJournal.Journal(generation: 0, windows: [
                .init(frame: CGRect(x: 0, y: 0, width: 900, height: 600), isKey: true, selectedTab: 0, tabs: [raw])])
            let data = try #require(try SharedLayout.document(journal, host: host, titles: [pane.uuidString: "Logs"],
                styles: SharedAppearance(store: computer.store), workspaces: workspaces))
            return try #require(JSONSerialization.jsonObject(with: data) as? Object)
        }
        func tabs(_ document: Object) throws -> [Object] {
            try #require((document["windows"] as? [Object])?.first?["tabs"] as? [Object])
        }

        // This computer's own document has the workspaces.
        var local = try document(for: nil)
        let group = try #require((local["workspaces"] as? [Object])?.first { $0["name"] as? String == "Ops" })
        #expect(group["appearance"] as? [String: String] == ["background": "010101", "foreground": "0f0f0f"])
        #expect(try tabs(local).first?["appearance"] as? [String: String] == ["background": "020202"])
        // That of a server has not, and its tabs say it all.
        let remote = try document(for: host)
        #expect(remote["workspaces"] == nil)
        #expect(try tabs(remote).first?["appearance"] as? [String: String] == ["background": "020202", "foreground": "0f0f0f"])

        // Another computer gets the same from either.
        local = try #require(JSONSerialization.jsonObject(with: SharedLayoutSync.identifyLocalPanes(
            JSONSerialization.data(withJSONObject: local), sessions: try [sessionRow("s0"), sessionRow("s1")])) as? Object)
        for document in [local, remote] {
            let second = try Computer(themes: [:])
            try second.set(["background": "#999999"], .pane(other))
            let layout = try SharedLayout.journal(from: document, host: host)
            #expect(Set(layout.styles.keys) == [.session(tab), .pane(pane), .pane(other)])
            let names = PaneTitleStore(fileURL: second.directory.appendingPathComponent("titles"))
            try layout.apply(to: names, SharedAppearance(store: second.store))
            #expect(second.store.document.overrides(for: .session(tab)) == ["background": "#020202", "foreground": "#0f0f0f"])
            #expect(second.store.document.overrides(for: .pane(pane)) == ["background": "#030303"])
            #expect(second.store.document.overrides(for: .pane(other)) == nil, "it has none there")

            // Without the names nothing is taken over.
            try second.set(["background": "#999999"], .pane(other))
            let own = second.store.document
            let blocked = second.directory.appendingPathComponent("blocked")
            try Data().write(to: blocked)
            let broken = PaneTitleStore(fileURL: blocked.appendingPathComponent("titles"))
            #expect(throws: (any Error).self) { try layout.apply(to: broken, SharedAppearance(store: second.store)) }
            #expect(second.store.document == own)
            #expect(ScopedAppearanceStore(fileURL: second.store.fileURL).document == own)
        }

        // An older Tako says nothing about styles.
        var older = remote
        var windows = try #require(older["windows"] as? [Object])
        var first = try tabs(remote)[0]
        first["appearance"] = nil
        first["root"] = ["view": ["id": pane.uuidString, "session": "s0", "pid": 10, "created": 5] as Object] as Object
        first["panes"] = [Object]()
        windows[0]["tabs"] = [first]
        older["windows"] = windows
        #expect(try SharedLayout.journal(from: older, host: host).styles.isEmpty)
    }
}
