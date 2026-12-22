/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import XCTest

/// Regression for `inc-2026-08-16-takocore-macos-tabbar-coretext-crash`.
///
/// The crash needs two tabs (the custom strip is hidden for one) and a title
/// with glyphs missing from SF Mono. Several CLI spinners use braille glyphs,
/// so drive the real shell with the same OSC 0 stream that killed the app.
final class TakoCoreTabBarStressUITests: TakoCustomConfigCase {
    override func setUp() async throws {
        try await super.setUp()
        try updateConfig("macos-titlebar-style = tabs")
    }

    @MainActor
    func testRapidUnsupportedOscTitlesDoNotTerminateTheApp() throws {
        let app = try takoApplication()
        app.launch()

        let terminal = TakoScopedAppearanceHelpers.terminalPane(in: app)
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.typeKey("t", modifierFlags: .command)

        // ASCII source text keeps the UI keyboard driver out of the
        // equation; Python creates the actual braille scalars in the PTY.
        let command = "python3 -c 'import sys,time; s=[chr(x) for x in (0x280b,0x2819,0x2839,0x2838,0x283c,0x2834,0x2826,0x2827)]; [(sys.stdout.write(chr(27)+\"]0;\"+s[i%8]+\" myfit-\"+str(i)+chr(7)),sys.stdout.flush(),time.sleep(.001)) for i in range(10000)]'"
        terminal.typeText(command + "\r")

        let window = app.windows.firstMatch
        let titleChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "title CONTAINS 'myfit-'"),
            object: window
        )
        wait(for: [titleChanged], timeout: 5)

        // Let all 10,000 updates and the redraws they schedule complete.
        Thread.sleep(forTimeInterval: 12)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(window.exists)
        XCTAssertTrue(terminal.exists)
    }
}
