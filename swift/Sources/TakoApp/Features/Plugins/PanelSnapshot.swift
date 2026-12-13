// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Foundation
import JavaScriptCore

enum PanelSnapshot {
    struct Entry: Encodable, Sendable {
        let name: String
        let kind: String
        let status: String
        var url: URL?
        var base: URL?
        enum CodingKeys: CodingKey { case name, kind, status }
    }
    struct Row: Identifiable, Sendable {
        let id: Int
        let label: String
        let detail: String
        let entry: Entry
    }
    struct Input: Encodable { let branch: String; let entries: [Entry] }
    struct Output: Decodable { let index: Int; let label: String; let detail: String? }
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func load(_ plugin: PanelPlugin, root: URL, folder: URL) throws -> (String, [Row]) {
        let entries: [Entry]
        var branch = ""
        switch plugin.source {
        case .system, .native, .web, .terminal:
            throw Failure(message: "System metrics require a live panel")
        case .files:
            let canonical = folder.resolvingSymlinksInPath().standardizedFileURL
            let base = root.resolvingSymlinksInPath().standardizedFileURL
            guard canonical.path == base.path || canonical.path.hasPrefix(base.path == "/" ? "/" : base.path + "/")
            else { throw Failure(message: "Folder outside the project") }
            let children = try FileManager.default.contentsOfDirectory(
                at: canonical, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
            entries = children.compactMap { child -> Entry? in
                guard let flags = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]),
                      flags.isSymbolicLink != true, flags.isDirectory == true || flags.isRegularFile == true else { return nil }
                let dir = flags.isDirectory == true
                return Entry(name: child.lastPathComponent, kind: dir ? "folder" : "file",
                             status: dir ? "" : child.pathExtension.lowercased(), url: child, base: base)
            }.sorted { a, b in
                if a.kind != b.kind { return a.kind == "folder" }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        case .changes:
            let repo = try repository(root)
            let text = try git(repo, ["status", "--porcelain=v1", "--branch", "--no-renames", "-uall",
                                      "--ignore-submodules=all", "-z"])
            var records = text.split(separator: "\0")
            if let head = records.first, head.hasPrefix("## ") {
                branch = String(head.dropFirst(3))
                records.removeFirst()
            }
            entries = records.compactMap { field in
                guard field.count > 3 else { return nil }
                let name = String(field.dropFirst(3))
                return Entry(name: name, kind: "change", status: String(field.prefix(2)),
                             url: repo.appendingPathComponent(name), base: repo)
            }
        case .worktrees:
            let repo = try repository(root)
            let text = try git(repo, ["worktree", "list", "--porcelain", "-z"])
            entries = text.components(separatedBy: "\0\0").compactMap { block in
                let fields = block.components(separatedBy: "\0")
                guard let first = fields.first, first.hasPrefix("worktree ") else { return nil }
                let path = String(first.dropFirst(9))
                let ref = fields.first { $0.hasPrefix("branch refs/heads/") }
                let title = ref.map { String($0.dropFirst("branch refs/heads/".count)) } ?? "Detached HEAD"
                return Entry(name: title, kind: "worktree", status: path == repo.path ? "Current" : path,
                             url: URL(fileURLWithPath: path))
            }
        }
        guard let context = JSContext() else { throw Failure(message: "JavaScriptCore unavailable") }
        let input = try JSONEncoder().encode(Input(branch: branch, entries: entries))
        context.setObject(String(decoding: input, as: UTF8.self), forKeyedSubscript: "snapshotJSON" as NSString)
        context.evaluateScript(plugin.script)
        guard context.exception == nil,
              let json = context.evaluateScript("JSON.stringify(render(JSON.parse(snapshotJSON)))")?.toString(),
              context.exception == nil,
              let output = try? JSONDecoder().decode([Output].self, from: Data(json.utf8)) else {
            throw Failure(message: "Plugin failed. Check main.js and reload.")
        }
        var used = Set<Int>()
        let rows = output.compactMap { record -> Row? in
            guard entries.indices.contains(record.index), used.insert(record.index).inserted else { return nil }
            return Row(id: record.index, label: record.label, detail: record.detail ?? "", entry: entries[record.index])
        }
        return (branch, rows)
    }

    static func repository(_ cwd: URL) throws -> URL {
        let path = try git(cwd, ["rev-parse", "--show-toplevel"])
        guard path.hasPrefix("/") else { throw Failure(message: "No local Git repository") }
        return URL(fileURLWithPath: path.hasSuffix("\n") ? String(path.dropLast()) : path)
    }

    static func diff(_ item: Entry) throws -> String {
        guard let repo = item.base else { return "" }
        let path = ["--", item.name]
        let args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames"]
        let staged = try git(repo, args + ["--cached"] + path)
        let working = try git(repo, args + path)
        return [(staged, "Staged"), (working, "Working tree")].compactMap { text, title in
            text.isEmpty ? nil : title + "\n" + text
        }.joined(separator: "\n")
    }

    private static func git(_ cwd: URL, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false",
                             "-c", "core.hooksPath=/dev/null", "-C", cwd.path] + args
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0",
                               "GIT_NO_LAZY_FETCH": "1", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        var data = Data()
        while let chunk = try reader.read(upToCount: 65536), !chunk.isEmpty {
            data.append(chunk)
            if data.count > 4_194_304 {
                if process.isRunning { process.terminate() }
                throw Failure(message: "Git output exceeds 4 MB")
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(message: args.first == "rev-parse" ? "No local Git repository here" : "Unable to read Git data")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
