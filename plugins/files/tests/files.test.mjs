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

test('File Tree requests a native file snapshot with no executable permissions', () => {
  expect(manifest).toEqual({ id:'files', name:'File Tree', apiVersion:1, source:'files' })
})

test('empty directory', () => {
  expect(render({entries:[]})).toEqual([])
})

test('folder names, extensions and Unicode retain their exact snapshot indices', () => {
  const entries = Object.freeze([
    Object.freeze({kind:'folder', name:'docs.v2', status:'folder'}),
    Object.freeze({kind:'file', name:'Проект 你好.pdf', status:'pdf'}),
    Object.freeze({kind:'file', name:'.gitignore', status:''}),
    Object.freeze({kind:'file', name:'a\tb\n[1].md', status:'md'})
  ])
  expect(render({entries})).toEqual([
    {index:0, label:'docs.v2', detail:''},
    {index:1, label:'Проект 你好.pdf', detail:'pdf'},
    {index:2, label:'.gitignore', detail:''},
    {index:3, label:'a\tb\n[1].md', detail:'md'}
  ])
})

test('refresh resets indices and never returns filesystem paths as actions', () => {
  const entries = Array.from({length:256}, (_, i) => ({
    name:'item-' + i, kind:'file', status:'', url:'/test/' + i
  }))
  const rows = render({entries})
  expect(rows.map(r => r.index)).toEqual(entries.map((_, i) => i))
  expect(render({entries:[entries.at(-1)]})).toEqual([{index:0,label:'item-255',detail:''}])
})
