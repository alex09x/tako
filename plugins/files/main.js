// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

function render(snapshot) {
    return snapshot.entries.map((entry, index) => ({
        index,
        label: entry.name,
        detail: entry.kind === 'folder' ? '' : entry.status
    }));
}
