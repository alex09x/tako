// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { test, expect } from 'bun:test'
import manifest from '../manifest.json'

const layout = manifest.sidebar
test('Folders is a declarative sidebar without scripts or permissions', () => {
  expect(manifest).toEqual({id:'sidebar-folders', name:'Folders', source:'sidebar', apiVersion:2, sidebar:layout})
  expect(layout.accent).toMatch(/^#[a-fA-F0-9]{6}$/)
  for (const [value, max] of [[layout.radius,16],[layout.gap,10]]) {
    expect(Number.isInteger(value)).toBe(true)
    expect(value).toBeWithin(0,max+1)
  }
})

test('Folders grouping and typography', () => {
  expect(layout.groupBy).toBe('directory')
  expect(layout.style).toBe('minimal')
  expect(layout.textSize).toBe('large')
  expect(layout.order).toBeUndefined()
  expect(layout.labels).toBeUndefined()
})
