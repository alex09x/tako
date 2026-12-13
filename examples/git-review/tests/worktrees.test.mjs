// Tako — Git Review plugin tests
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { beforeAll, afterAll, beforeEach, afterEach, test, expect } from 'bun:test'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { browser, fixture } from './harness.mjs'

let b, f
beforeAll(async () => { b = await browser() }, 20000)
afterAll(async () => { await b?.close() })
beforeEach(() => { f = fixture(); f.init() })
afterEach(() => f.cleanup())

async function screen(tab = 'Worktrees') {
  const u = await b.open(f)
  await u.click(tab)
  if (tab === 'Branch') await u.wait('findButton("Compare branches")')
  return u
}
const field = (u,name,value) => u.input('[aria-label="'+name+'"]',value)
const branch = name => f.git('branch','--list',name)
const visible = (u,button) => u.js('!!findButton('+JSON.stringify(button)+')')
async function rename(u, name, next) {
  await u.click('Rename '+name)
  await field(u,'New name',next)
  await u.confirm('Rename')
}
async function remove(u,name) {
  await u.click('Remove '+name)
  await u.confirm('Remove')
}

test('rename current and inactive branches, cancel and delete a merged branch', async()=>{
  f.git('branch','topic')
  const u = await screen('Branch')
  expect(await visible(u,'Delete main')).toBe(false)
  await rename(u,'main','trunk')
  expect(f.git('branch','--show-current')).toBe('trunk')
  await rename(u,'topic','review/test')
  expect(branch('topic')).toBe('')
  await u.click('Delete review/test')
  await u.click('Cancel')
  expect(branch('review/test')).toContain('review/test')
  await u.click('Delete review/test')
  await u.confirm('Delete')
  expect(branch('review/test')).toBe('')
})

test('reject invalid and duplicate names and keep an unmerged branch', async()=>{
  f.git('switch','-qc','topic')
  f.write('new','data')
  const tip=f.commit('unmerged')
  f.git('switch','-q','main')
  const u=await screen('Branch')
  await rename(u,'topic','bad..name')
  await u.expectText('#notice','Invalid branch')
  expect(f.git('rev-parse','topic')).toBe(tip)
  await rename(u,'topic','main')
  await u.expectText('#notice','already exists')
  await u.click('Delete topic')
  await u.confirm('Delete')
  await u.expectText('#notice','not merged')
  expect(f.git('rev-parse','topic')).toBe(tip)
})

test('worktree on a new branch, open tab, review, remove and preserve its branch', async()=>{
  const u=await screen()
  expect(await visible(u,'Remove main')).toBe(false)
  await u.click('New worktree')
  await field(u,'Worktree branch','agent/one')
  await field(u,'Absolute directory',f.linked)
  await u.confirm('Add')
  expect(f.git('-C',f.linked,'branch','--show-current')).toBe('agent/one')
  await u.click('Open tab agent/one')
  expect(f.events).toEqual([['openDirectory',f.linked]])
  await u.click('Review agent/one')
  await u.wait('q("#ref").innerText.includes("agent/one")')
  await u.click('Worktrees')
  expect(await visible(u,'Remove agent/one')).toBe(false)
  await u.click('Review main')
  await u.wait('q("#ref").innerText.includes("main")')
  await u.click('Worktrees')
  await remove(u,'agent/one')
  expect(existsSync(f.linked)).toBe(false)
  expect(branch('agent/one')).toContain('agent/one')
})

test('existing branch can be checked out only once and locked trees stay protected', async()=>{
  f.git('branch','topic')
  const u=await screen('Branch')
  await u.click('New worktree topic')
  await field(u,'Absolute directory',f.linked)
  await u.confirm('Add')
  expect(f.git('-C',f.linked,'branch','--show-current')).toBe('topic')
  await u.click('Branch')
  await u.wait('findButton("View worktree topic")')
  for(const op of ['Delete','Rename','New worktree']) expect(await visible(u,op+' topic')).toBe(false)
  f.git('worktree','lock',f.linked)
  await u.mutate('Refresh')
  await u.click('Worktrees')
  await u.expectText('#rows','Locked')
  expect(await visible(u,'Remove topic')).toBe(false)
})

for (const kind of ['tracked','ignored','untracked']) {
  test('refuse removal with '+kind+' edits made during confirmation', async()=>{
    f.git('worktree','add','-qb','topic',f.linked)
    const u=await screen()
    await u.click('Remove topic')
    const name=kind==='tracked'?'file.txt':'notes.tmp'
    if(kind==='ignored') f.write('.git/info/exclude','*.tmp\n')
    f.write(name,'keep this',f.linked)
    await u.confirm('Remove')
    await u.expectText('#notice','Nothing removed')
    expect(readFileSync(join(f.linked,name),'utf8')).toBe('keep this')
  })
}

test('changing the tip while confirming removal invalidates the action', async()=>{
  f.git('worktree','add','-qb','topic',f.linked)
  const u=await screen()
  await u.click('Remove topic')
  f.write('new','data',f.linked)
  const tip=f.commit('new tip',f.linked)
  await u.confirm('Remove')
  await u.expectText('#notice','Worktree changed')
  expect(f.git('-C',f.linked,'rev-parse','HEAD')).toBe(tip)
})
