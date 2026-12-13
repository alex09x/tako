// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { test, expect } from 'bun:test'
import { readFileSync } from 'node:fs'

const read = file => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const manifest = JSON.parse(read('manifest.json'))
// Load the same global function that JavaScriptCore uses in the native host.
const render = new Function('"use strict";\n' + read('main.js') + '\nreturn render')()

const GiB = 1024 ** 3
const sample = overrides => render({memory:5.5*GiB, total:16*GiB, ...overrides})

test('host source and chart identities stay stable across samples', () => {
  expect(manifest).toEqual({id:'monitor',name:'System Monitor',apiVersion:1,source:'system'})
  for (const data of [{}, {cpu:100, rx:45, tx:128}]) {
    const cards = sample(data)
    expect(cards.map(c=>c.id)).toEqual(['cpu','ram','rx','tx'])
    expect(cards.every(c=>c.scale>0 && Number.isFinite(c.scale))).toBe(true)
  }
})

test('missing first sample is distinct from idle', () => {
  expect(sample({}).map(c=>c.text)).toEqual(['—','5.5 / 16.0 GiB','—','—'])
  expect(sample({cpu:0,rx:0,tx:0}).map(c=>c.text)).toEqual(['0.0%','5.5 / 16.0 GiB','0 B/s','0 B/s'])
})

test('display rounding preserves raw chart values', () => {
  const [cpu, ram] = sample({cpu:23.567})
  expect(cpu).toMatchObject({value:23.567, scale:100, text:'23.6%'})
  expect(ram).toMatchObject({value:5.5*GiB, scale:16*GiB})
})

test('network units, directions and shared scale', () => {
  for (const [n, text] of [[1023,'1023 B/s'],[1024,'1.0 KiB/s'],[1536,'1.5 KiB/s'],
    [1024**2,'1.0 MiB/s'],[GiB,'1.0 GiB/s'],[2*GiB,'2.0 GiB/s']]) {
    const [,,rx,tx] = sample({rx:n, tx:2})
    expect(rx).toMatchObject({text, value:n, scale:Math.max(1024,n)})
    expect(tx).toMatchObject({text:'2 B/s', value:2, scale:rx.scale})
  }
  expect(sample({tx:GiB})[2].scale).toBe(GiB)
})
