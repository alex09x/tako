// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { test, expect } from 'bun:test'
import manifest from '../manifest.json'

const layout = manifest.sidebar
test('Focus Queue is a declarative sidebar without scripts or permissions', () => {
  expect(manifest).toEqual({id:'sidebar-focus', name:'Focus Queue', source:'sidebar', apiVersion:2, sidebar:layout})
  expect(layout.accent).toMatch(/^#[a-fA-F0-9]{6}$/)
  for (const [value, max] of [[layout.radius,16],[layout.gap,10]]) {
    expect(Number.isInteger(value)).toBe(true)
    expect(value).toBeWithin(0,max+1)
  }
})

test('Focus Queue grouping and typography', () => {
  expect(layout.groupBy).toBe('status')
  expect(layout.style).toBe('compact')
  expect(layout.secondaryText).toBe('strong')
  expect(layout.order).toEqual(['waiting','running','quiet','done'])
  expect(Object.keys(layout.labels).sort()).toEqual([...layout.order].sort())
  expect(new Set(Object.values(layout.labels)).size).toBe(4)
  for (const label of Object.values(layout.labels)) expect(label.trim().length).toBeGreaterThan(0)
})
