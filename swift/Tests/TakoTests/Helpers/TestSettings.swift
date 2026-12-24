/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

import Foundation

/// Names for the `UserDefaults` of tests. The file of a suite with a usual name is in ~/Library/Preferences, and macOS
/// keeps it, empty, after its keys are gone. A name that is a path has its file there: in a temporary directory, which
/// is removed when the test process ends.
enum TestSettings {
    private static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tako-test-settings-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            fatalError("no directory for the settings of the tests: \(error)")
        }
        atexit { try? FileManager.default.removeItem(at: TestSettings.folder) }
        return folder
    }()

    /// A name that no other call gets.
    static func name(_ test: String) -> String {
        folder.appending(path: "\(test)-\(UUID().uuidString)").path
    }
}
