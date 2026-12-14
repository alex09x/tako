// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import AppKit

enum PanelLaunch {
    @MainActor static func notice(_ text: String, surface: Tako.SurfaceView) {
        guard let window = surface.window else { return }
        Task { await TerminalDialogView.alert(in: window, title: "Plugin", message: text, theme: nil) }
    }

    struct Result: Sendable, Encodable {
        let status: Int32
        let stdout: String
        let stderr: String
        let output: String
        init(status: Int32, stdout: String, stderr: String) {
            self.status = status
            self.stdout = stdout
            self.stderr = stderr
            output = stdout + stderr
        }
    }

    static func process(_ key: String, plugin: PanelPlugin, directory: String?,
                        arguments: String? = nil) throws -> Process {
        let argv: [String]
        if let arguments {
            guard plugin.source == .web, let path = plugin.permissions?.exec?[key],
                  arguments.utf8.count <= 131072,
                  let args = try? JSONDecoder().decode([String].self, from: Data(arguments.utf8)),
                  args.allSatisfy({ !$0.contains("\0") }) else {
                throw PanelSnapshot.Failure(message: "Undeclared executable or invalid arguments")
            }
            argv = [path] + args
        } else { argv = plugin.programs?[key] ?? [] }
        guard let path = argv.first, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
            throw PanelSnapshot.Failure(message: "Unknown or unavailable program: " + key)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = Array(argv.dropFirst())
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                           "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0",
                           "GIT_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no", "GIT_SSH_COMMAND": "/usr/bin/ssh -o BatchMode=yes"]
        if let socket = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] { environment["SSH_AUTH_SOCK"] = socket }
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: directory ?? NSHomeDirectory())
        p.standardInput = FileHandle.nullDevice
        return p
    }

    // Drain both pipes concurrently with respect to the child. No sleep per Git call.
    static func execute(_ key: String, plugin: PanelPlugin, directory: String?,
                        arguments: String? = nil) async throws -> Result {
        let process = try process(key, plugin: plugin, directory: directory, arguments: arguments)
        return try await collect(process, timeout: arguments == nil ? 12 : 120)
    }

    static func collect(_ process: Process, timeout: Int) async throws -> Result {
        let pipes = [Pipe(), Pipe()]
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        try Task.checkCancellation()
        try process.run()
        let worker = Task.detached(priority: .userInitiated) {
            defer {
                if process.isRunning { process.terminate() }
                for pipe in pipes { try? pipe.fileHandleForReading.close() }
            }
            var descriptors = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
            let deadline = ContinuousClock.now + .seconds(timeout)
            var results = [Data(), Data()]
            while descriptors.contains(where: { $0.fd >= 0 }) || process.isRunning {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw PanelSnapshot.Failure(message: "Program timed out") }
                if descriptors.allSatisfy({ $0.fd < 0 }) {
                    try await Task.sleep(for: .milliseconds(2))
                    continue
                }
                let ready = poll(&descriptors, 2, 100)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw PanelSnapshot.Failure(message: "Cannot read program output")
                }
                for i in descriptors.indices where descriptors[i].revents != 0 {
                    let chunk = pipes[i].fileHandleForReading.availableData
                    if chunk.isEmpty { descriptors[i].fd = -1; continue }
                    results[i].append(chunk)
                    guard results[i].count <= 8_388_608 else { throw PanelSnapshot.Failure(message: "Output exceeds 8 MiB") }
                }
            }
            return Result(status: process.terminationStatus, stdout: String(decoding: results[0], as: UTF8.self),
                          stderr: String(decoding: results[1], as: UTF8.self))
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }
}
