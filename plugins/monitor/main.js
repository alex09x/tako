// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

function render(sample) {
    const rate = n => {
        if (n == null) return "—";
        const u = Math.min(3, Math.floor(Math.log2(Math.max(n, 1)) / 10));
        return (n / (1024 ** u)).toFixed(u ? 1 : 0) + " " + ["B", "KiB", "MiB", "GiB"][u] + "/s";
    };
    const gib = n => (n / (1024 ** 3)).toFixed(1);
    const network = Math.max(1024, sample.rx || 0, sample.tx || 0);
    return [
        {id: "cpu", label: "CPU", tint: "orange", value: sample.cpu, scale: 100,
         text: sample.cpu == null ? "—" : sample.cpu.toFixed(1) + "%"},
        {id: "ram", label: "Memory", tint: "purple", value: sample.memory, scale: sample.total,
         text: gib(sample.memory) + " / " + gib(sample.total) + " GiB"},
        {id: "rx", label: "↓ Download", tint: "mint", value: sample.rx, scale: network, text: rate(sample.rx)},
        {id: "tx", label: "↑ Upload", tint: "blue", value: sample.tx, scale: network, text: rate(sample.tx)}
    ];
}
