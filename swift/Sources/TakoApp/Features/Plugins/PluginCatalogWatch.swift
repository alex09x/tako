// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Foundation
import Darwin

/// Watch directories for replacements and files for writes to an existing inode.
/// One serial queue owns the descriptors and coalesces editor save bursts.
final class PluginCatalogWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.tako.plugins.catalog", qos: .utility)
    private var watches: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private let publish: @MainActor @Sendable ([PanelPlugin]) -> Void

    init(publish: @escaping @MainActor @Sendable ([PanelPlugin]) -> Void) {
        self.publish = publish
        queue.async { [weak self] in self?.scan() }
    }

    deinit {
        pending?.cancel()
        watches.forEach { $0.cancel() }
    }

    func refresh() {
        queue.async { [weak self] in self?.scan() }
    }

    private func watch(_ url: URL) -> Bool {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .revoke, .attrib],
            queue: queue)
        source.setEventHandler { [weak self] in self?.schedule() }
        source.setCancelHandler { Darwin.close(fd) }
        watches.append(source)
        source.resume()
        return true
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.scan() }
        pending = item
        queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
    }

    private func scan() {
        pending?.cancel()
        pending = nil
        let old = watches
        watches = []
        defer { old.forEach { $0.cancel() } }

        let home = PanelPlugin.home
        // Watch the nearest existing ancestor even before the first installation.
        var root = home
        while !watch(root) && root.path != "/" { root.deleteLastPathComponent() }
        if root != home, FileManager.default.fileExists(atPath: home.path) {
            _ = watch(home)
        }
        if let folders = try? FileManager.default.contentsOfDirectory(
            at: home, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            for folder in folders {
                guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                      watch(folder) else { continue }
                for name in ["manifest.json", "index.html", "main.js"] {
                    _ = watch(folder.appendingPathComponent(name))
                }
            }
        }
        let next = PanelPlugin.discover()
        let layouts = SidebarPlugin.discover()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if SidebarPlugins.shared.layouts != layouts { SidebarPlugins.shared.layouts = layouts }
            self.publish(next)
        }
    }
}
