// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import Foundation
import Darwin

/// Cumulative host counters. Sampling twice avoids reporting a since-boot average.
struct SystemSample {
    struct Bytes {
        let received: UInt64
        let sent: UInt64
    }
    let ticks: [UInt32]
    let memory: Double
    let total: Double
    let links: [UInt16: Bytes]
    let time: TimeInterval

    struct Reading: Encodable {
        let cpu: Double?
        let memory: Double
        let total: Double
        let rx: Double?
        let tx: Double?
    }

    func since(_ previous: Self?) -> Reading {
        var cpu: Double?
        var rx: Double?
        var tx: Double?
        if let previous {
            let deltas = zip(ticks, previous.ticks).map { Double($0 &- $1) }
            let sum = deltas.reduce(0, +)
            if sum > 0 { cpu = 100 * (sum - deltas[Int(CPU_STATE_IDLE)]) / sum }
            let seconds = time - previous.time
            if seconds > 0 {
                for (index, now) in links {
                    guard let old = previous.links[index],
                          now.received >= old.received, now.sent >= old.sent else { continue }
                    rx = (rx ?? 0) + Double(now.received - old.received) / seconds
                    tx = (tx ?? 0) + Double(now.sent - old.sent) / seconds
                }
            }
        }
        return Reading(cpu: cpu, memory: memory, total: total, rx: rx, tx: tx)
    }

    static func read() throws -> Self {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpu = host_cpu_load_info_data_t()
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.stride)
        let cpuResult = withUnsafeMutablePointer(to: &cpu) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard cpuResult == KERN_SUCCESS, vmResult == KERN_SUCCESS else {
            throw PanelSnapshot.Failure(message: "System counters unavailable")
        }
        let t = cpu.cpu_ticks
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count)
            + Double(vm.wire_count) + Double(vm.compressor_page_count)
        return Self(ticks: [t.0, t.1, t.2, t.3], memory: min(total, max(0, pages * Double(getpagesize()))),
                    total: total, links: interfaces(), time: ProcessInfo.processInfo.systemUptime)
    }

    /// Read 64-bit link counters once per enN interface. Skip tunnels, bridges and loopback.
    private static func interfaces() -> [UInt16: Bytes] {
        var names = Set<UInt16>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return [:] }
        defer { freeifaddrs(head) }
        var next = list
        while let node = next {
            let iface = node.pointee
            next = iface.ifa_next
            guard iface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  iface.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: iface.ifa_name).range(of: "^en[0-9]+$", options: .regularExpression) != nil,
                  let index = UInt16(exactly: if_nametoindex(iface.ifa_name)) else { continue }
            names.insert(index)
        }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        guard sysctl(&mib, 6, buffer, &size, nil, 0) == 0 else { return [:] }
        var result: [UInt16: Bytes] = [:]
        var offset = 0
        while offset + 4 <= size {
            let header = buffer.advanced(by: offset)
            let length = Int(header.loadUnaligned(as: UInt16.self))
            guard length >= 4, offset + length <= size else { break }
            offset += length
            guard header.load(fromByteOffset: 3, as: UInt8.self) == UInt8(RTM_IFINFO2),
                  length >= MemoryLayout<if_msghdr2>.size else { continue }
            let msg = header.loadUnaligned(as: if_msghdr2.self)
            if names.contains(msg.ifm_index) {
                result[msg.ifm_index] = Bytes(received: msg.ifm_data.ifi_ibytes, sent: msg.ifm_data.ifi_obytes)
            }
        }
        return result
    }
}
