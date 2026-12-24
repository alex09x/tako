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

/// Another terminal that takes a session over: `takoctl session attach` on a
/// terminal of its own, which is smaller than the pane.
private final class OtherTerminal {
    private let process = Process()
    private let keys = Pipe()
    private let printed: URL

    init(_ d: Driver, session: String, name: String) throws {
        printed = d.work.appendingPathComponent(name)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "-t", "0", printed.path, "/bin/sh", "-c",
                             "stty rows 12 cols 60; exec \"$0\" session attach \"$1\" --takeover",
                             d.appURL.appendingPathComponent("Contents/MacOS/takoctl").path, session]
        var environment = d.launchEnvironment()
        environment["PATH"] = "/usr/bin:/bin"
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        process.standardInput = keys
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    var isRunning: Bool { process.isRunning }
    var text: String { (try? String(decoding: Data(contentsOf: printed), as: UTF8.self)) ?? "" }

    func type(_ line: String) throws {
        try keys.fileHandleForWriting.write(contentsOf: Data((line + "\r").utf8))
    }

    func end() {
        if process.isRunning { process.terminate() }
    }
}

/// A pane loses its session to another terminal, watches it, still does so
/// after a relaunch, and takes it back: by its button and from a script.
func runSessionWatchScenario(_ d: Driver) throws {
    d.quit()
    guard let home = d.launchEnvironment()["TAKO_SESSIONS_HOME"], home.hasPrefix("/tmp/tkp.") else {
        throw Failure("persist-session-watch needs its own server directory")
    }
    d.environment["TAKO_SERVER_DIR"] = home + "/broker"
    let config = "session-persistence = true\nwindow-save-state = always\nremote-control = on\n"
    let ctl = "'\(d.appURL.path)/Contents/MacOS/takoctl' --bundle-id \(d.bundleID)"
    let takeOver = "SessionWatchTakeOver"
    func expect(_ what: @autoclosure () -> String, timeout: TimeInterval = 15, _ condition: () -> Bool) throws {
        guard d.wait(for: condition, timeout: timeout) else {
            throw Failure("\(what()). Texts: \(d.staticTexts().suffix(12)), screen: [\(d.screenText().suffix(400))]")
        }
    }

    /// The process of the shell that takes what is typed. The file gets its
    /// name when it is written: the shell makes it empty, and `sh` may be slow.
    func typedToShell(_ file: String) throws -> String {
        try d.run("sh -c 'echo $PPID' > \(d.path(file)).part; mv \(d.path(file)).part \(d.path(file))")
        return try d.file(file).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    try d.launch(config: config)
    guard let pane = try d.focusedPaneId() else { throw Failure("no pane") }
    let shell = try typedToShell("shell1")
    try d.run("printf %s \"$TAKO_REMOTE_SESSION\" > \(d.path("session"))")
    let session = try d.file("session")
    guard session.hasPrefix("pane-") else { throw Failure("the shell is in no session of the server: [\(session)]") }
    // The shell is a child of the server. The one of Tako is the client.
    var tree = ""
    func namesTheShell() -> Bool {
        do { tree = try d.exec("\(ctl) tree --json").filter { !$0.isWhitespace } } catch { tree = "\(error)" }
        return tree.contains("\"pid\":\(shell),") || tree.contains("\"pid\":\(shell)}")
    }
    try expect("takoctl tree does not name the shell \(shell): \(tree)") { namesTheShell() }

    // In `takoctl session attach` this key leaves. A pane has its own ways.
    let script = "trap 'echo QUIT > \"$2\"; exit 0' QUIT; echo ready > \"$1\"; /bin/sleep 30"
    try script.write(to: d.work.appendingPathComponent("quit.sh"), atomically: true, encoding: .utf8)
    try d.run("sh \(d.path("quit.sh")) \(d.path("quit-ready")) \(d.path("quit-key"))")
    _ = try d.file("quit-ready")
    d.key(Key.backslash, .maskControl)
    try d.expect("quit-key", "QUIT\n", "Ctrl+backslash in a session")

    let other = try OtherTerminal(d, session: session, name: "other")
    defer { other.end() }
    let taken = "Another client has this session"
    try expect("the pane does not say that its session is gone") { d.screenText().contains(taken) }
    d.key(Key.returnKey)
    try expect("nobody asks what to do about the other client") { d.hasText(containing: "Session in use") }
    try d.clickButton(titled: "Watch")
    try expect("the pane does not show that it only watches") { d.element(withIdentifier: takeOver) != nil }

    // The other client's work is seen here. What is typed here reaches nobody.
    try other.type("printf 'seen-%s\\n' here; echo done > \(d.path("other-done"))")
    _ = try d.file("other-done")
    try expect("the pane does not show what the other client does") { d.screenText().contains("seen-here") }
    try d.run("echo typed > \(d.path("typed"))")
    d.key(Key.backslash, .maskControl)
    let refusal = try d.exec("\(ctl) send --target \(pane) x 2>&1 || true")
    guard refusal.contains("takoctl pane takeover") else { throw Failure("a script is not told why its keys go nowhere: \(refusal)") }

    try d.quitNormally()
    guard other.isRunning else { throw Failure("the other client lost its session with the end of Tako: \(other.text.suffix(400))") }
    try d.launch(config: config, settleTerminal: false)
    try expect("the pane does not watch after a relaunch") { d.element(withIdentifier: takeOver) != nil }
    try expect("the session's screen did not come back") { d.screenText().contains("seen-here") }
    guard !FileManager.default.fileExists(atPath: d.path("typed")) else { throw Failure("a watching pane has written into the session") }

    try d.clickButton(titled: takeOver)
    try expect("the other client still has the session") { !other.isRunning }
    guard other.text.contains("another client took over the session") else {
        throw Failure("the other client is not told why it ended: \(other.text.suffix(400))")
    }
    try expect("the bar is still there") { d.element(withIdentifier: takeOver) == nil }
    guard try typedToShell("shell2") == shell else { throw Failure("another shell after the takeover") }

    guard !d.screenText().contains(taken) else { throw Failure("Tako's own words have stayed on the session's screen") }
    let second = try OtherTerminal(d, session: session, name: "second")
    defer { second.end() }
    try expect("the pane does not say that its session is gone again") { d.screenText().contains(taken) }
    _ = try d.exec("\(ctl) pane takeover --target \(pane)")
    try expect("the second client still has the session") { !second.isRunning }
    guard try typedToShell("shell3") == shell else { throw Failure("another shell after the takeover by a script") }
    try expect("takoctl tree does not name the shell \(shell) any more: \(tree)") { namesTheShell() }
    // Nothing is left running in the server.
    try d.run("exit")
}
