// Tako — Git Review plugin tests
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { beforeAll, afterAll, beforeEach, afterEach, test, expect } from 'bun:test'
import { join } from 'node:path'
import { browser, fixture } from './harness.mjs'

let b, f
beforeAll(async () => { b = await browser() }, 20000)
afterAll(async () => { await b?.close() })
beforeEach(() => { f = fixture() })
afterEach(() => f.cleanup())

test('identical patches in two branches have independent checkboxes', async () => {
  f.init()
  f.git('branch','second')
  f.write('file.txt','review me\n')
  const u = await b.open(f)
  await u.wait('!q(".check").disabled')
  await u.js('q(".check").click()')
  await u.wait('q("meter").value === 1')
  for (const [name, checked] of [['second',false],['main',true]]) {
    await u.click('Branch')
    await u.click('Switch ' + name)
    await u.confirm('Switch')
    await u.click('Changes')
    await u.wait('q(".check") && !q(".check").disabled')
    expect(await u.js('q(".check").checked')).toBe(checked)
  }
})

test('filtered Full Changes shows only matches, with old and new lines on correct sides', async () => {
  f.init()
  f.write('file.txt','after\none more\n')
  f.write('hidden','x')
  const u = await b.open(f)
  await u.filter('file.txt')
  await u.click('Full Changes')
  await u.wait('q("#fullReview .plus")')
  expect(await u.js('document.querySelectorAll("#fullReview article").length')).toBe(1)
  await u.expectText('.minus','before')
  await u.expectText('.plus','after')
  expect(await u.js('q(".minus").nextElementSibling.classList.contains("plus")')).toBe(true)
  expect(await u.js('q(".blank").nextElementSibling.textContent')).toContain('one more')
  await u.click('‹ Back to Changes')
  expect(await u.js('q("#filter").value')).toBe('file.txt')
  expect(f.events).toEqual(['expand','restore'])
})

test('tracked unstage preserves edits and review state is separate by area', async () => {
  f.init()
  f.write('file.txt','index\n')
  f.git('add','file.txt')
  f.write('file.txt','local\n')
  const u = await b.open(f)
  await u.wait('!q(".check:disabled")')
  await u.js('q("[aria-label=\\"Reviewed Staged file.txt\\"]").click()')
  await u.wait('q("meter").value === 1')
  await u.click('Working')
  await u.wait('!q(".check").disabled')
  expect(await u.js('q(".check").checked')).toBe(false)
  await u.click('Staged')
  await u.mutate('Unstage file.txt')
  expect(f.git('diff','--cached')).toBe('')
  expect(f.git('diff')).toContain('+local')
})

test('a failed workspace switch surfaces an error and leaves Git untouched', async () => {
  const head = f.init()
  const u = await b.open(f)
  await u.input('[aria-label="Tako workspace"]','a')
  await u.wait('q("#notice").innerText.includes("Workspace unavailable")')
  expect(f.git('rev-parse','HEAD')).toBe(head)
  expect(f.events).toEqual(['a'])
})

test('first push to a selected second remote sets tracking only there', async () => {
  f.pair()
  const other = join(f.remote,'..','other.git')
  f.git('init','-q','--bare','-b','main',other)
  f.git('remote','add','backup',other)
  f.git('switch','-qc','new/topic')
  const u = await b.open(f)
  await u.input('[aria-label="Remote"]','backup')
  await u.click('Push')
  await u.expectText('#confirm','backup/new/topic')
  await u.confirm('Push')
  expect(f.git('rev-parse','--abbrev-ref','@{u}')).toBe('backup/new/topic')
  expect(f.git('-C',other,'rev-parse','refs/heads/new/topic')).toBe(f.git('rev-parse','HEAD'))
  expect(f.git('-C',f.remote,'branch','--list','new/topic')).toBe('')
})

test('mirror remote refuses push before invoking git push', async () => {
  f.pair()
  f.git('config','remote.origin.mirror','true')
  const u = await b.open(f)
  await u.click('Push')
  await u.confirm('Push')
  await u.expectText('#notice','Unsupported push')
  expect(f.calls.some(args=>args.includes('push'))).toBe(false)
})

test('explicit upstream destination is respected when local and remote branch names differ', async () => {
  f.pair()
  f.git('branch','-m','local')
  f.write('x','change')
  const tip = f.commit('new tip')
  const u = await b.open(f)
  await u.click('Push')
  await u.expectText('#confirm','local → origin/main')
  await u.confirm('Push')
  expect(f.git('-C',f.remote,'rev-parse','main')).toBe(tip)
  expect(f.git('-C',f.remote,'branch','--list','local')).toBe('')
})

test('commit failure retains draft, index and HEAD for retry', async () => {
  const head = f.init()
  f.write('x','change')
  f.git('add','x')
  const u = await b.open(f)
  await u.input('textarea','retry later')
  await u.click('Commit staged')
  f.write('.git/index.lock','temporary lock')
  await u.confirm('Commit')
  await u.expectText('#notice','index.lock')
  expect(f.git('rev-parse','HEAD')).toBe(head)
  expect(f.git('diff','--cached','--name-only')).toBe('x')
  expect(await u.js('q("textarea").value')).toBe('retry later')
})

test('root commit file paths with tabs, newlines and Unicode survive history and diff', async () => {
  f.init(false)
  const path = 'café\tword\nend'
  f.write(path,'odd path\n')
  f.commit('odd filename')
  const u = await b.open(f)
  await u.click('History')
  await u.click('odd filename')
  await u.wait('q("details pre")')
  expect(await u.js('q("summary b").textContent')).toBe(path)
  await u.expectText('details pre','+odd path')
})

test('selection cancellation leaves worktree unchanged', async () => {
  f.init()
  const u = await b.open(f)
  await u.click('Branch')
  await u.wait('findButton("Create")')
  await u.input('[aria-label="New branch"]','discard-this')
  await u.click('Create')
  await u.click('Cancel')
  expect(f.git('branch','--list','discard-this')).toBe('')
  expect(f.git('status','--porcelain')).toBe('')
})
