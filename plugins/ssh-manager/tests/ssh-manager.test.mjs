// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

// Run with bun test plugins/ssh-manager/tests/ssh-manager.test.mjs
// Set CHROME_BIN to use a different Chromium installation.
import { test, expect, beforeAll, describe } from 'bun:test'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const chrome = process.env.CHROME_BIN || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'chromium')
const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8')
const manifest = JSON.parse(readFileSync(new URL('../manifest.json', import.meta.url)))

// Only the native bridge is replaced. All rendering, events, search and form
// validation are handled by the plugin and the browser.
function installBridge() {
  const marks = new Set()
  const records = new Map()
  const launches = []
  const saved = () => structuredClone([...records.values()])
  window.fixture = { marks, records, launches }
  window.tako = {
    async remoteSessions(host, port) { launches.push(['sessions',host,port]); return false },
    async exec(key) {
      if (key !== 'aliases') throw Error('Unexpected program: ' + key)
      return { stdout: 'alpha bravo charlie delta\nalpha\n', exitCode: 0 }
    },
    async terminal(key, args) { launches.push([key, ...args]); return true },
    async marks() { return [...marks] },
    async mark(id, value) {
      if (value) marks.add(id)
      else marks.delete(id)
      return [...marks]
    },
    async savedItems() { return saved() },
    async saveItem(item) {
      marks.delete(item.id)
      records.set(item.id, structuredClone(item))
      return saved()
    },
    async removeItem(id) {
      records.delete(id)
      marks.delete(id)
      return saved()
    }
  }
}

async function exercise(scenario) {
  const get = selector => document.querySelector(selector)
  const cards = () => [...document.querySelectorAll('#list article')]
  const titles = () => cards().map(card => card.querySelector('b').textContent)
  const card = name => {
    const matches = cards().filter(row => row.querySelector('b').textContent === name)
    if (matches.length !== 1) throw Error('Expected one card for ' + name + ', got ' + matches.length)
    return matches[0]
  }
  const equal = (actual, expected) => {
    if (JSON.stringify(actual) !== JSON.stringify(expected)) {
      throw Error('Expected ' + JSON.stringify(expected) + ', got ' + JSON.stringify(actual))
    }
  }
  const click = async (selector, root = document) => {
    const button = root.querySelector(selector)
    if (!button || button.disabled || !button.getClientRects().length) throw Error('Missing button ' + selector)
    button.click()
    await new Promise(resolve => setTimeout(resolve, 0))
    equal(get('pre').textContent, '')
  }
  const filter = text => {
    const search = get('input[type=search]')
    search.value = text
    search.dispatchEvent(new Event('input', { bubbles: true }))
  }
  const fill = (label, host, user = '', port = '') => {
    for (const [key, value] of Object.entries({ label, host, user, port })) get('#' + key).value = value
  }
  const star = name => click('.star', card(name))
  const marked = name => card(name).querySelector('.star').getAttribute('aria-pressed') === 'true'
  const edit = name => click('nav button:nth-child(2)', card(name))
  const save = () => click('#editor button[type=submit]')
  const create = () => click('header .primary')
  const refresh = () => click('header button:last-child')
  const { marks, records, launches } = window.fixture
  const aliases = ['alpha', 'bravo', 'charlie', 'delta']
  equal(titles(), aliases)

  if (scenario === 'stars') {
    await star('charlie')
    equal(titles(), aliases)
    equal([...marks], ['charlie'])
    await star('bravo')
    await star('bravo')
    await refresh()
    equal(titles(), aliases)
    equal(titles().filter(marked), ['charlie'])
    equal([...marks], ['charlie'])
    equal(launches, [])
  } else if (scenario === 'profile') {
    await create()
    fill('sandbox', 'demo.test', 'tester', '2222')
    await save()
    equal(records.size, 1)
    const id = [...records.keys()][0]
    for (const query of ['demo.test', 'tester@demo.test', '2222', 'SANDBOX']) {
      filter(query)
      equal(titles(), ['sandbox'])
    }
    await star('sandbox')
    await edit('sandbox')
    fill('renamed', 'stage.test', 'builder', '2022')
    await save()
    await refresh()
    equal([...records.keys()], [id])
    equal(records.get(id).marked, true)
    equal(records.get(id).title, 'renamed')
    equal(marked('renamed'), true)
    equal(records.get(id).args, ['-p', '2022', '--', 'builder@stage.test'])
    await click('nav button:first-child', card('renamed'))
    equal(launches, [['ssh', '-p', '2022', '--', 'builder@stage.test']])
    await edit('renamed')
    await click('#del')
    equal(records.size, 1)
    await click('#del')
    await refresh()
    equal(records.size, 0)
    equal(titles(), aliases)
  } else if (scenario === 'alias') {
    await star('alpha')
    await edit('alpha')
    fill('production', 'alpha', 'deploy')
    await save()
    equal([...marks], [])
    equal(marked('production'), true)
    equal(records.get('alpha').args, ['--', 'deploy@alpha'])
    await star('production')
    await refresh()
    equal(marked('production'), false)
    await edit('production')
    equal(get('#del').textContent, 'Reset to config')
    await click('#del')
    await click('#del')
    equal(titles(), aliases)
    equal(records.size, 0)
  } else if (scenario === 'validation') {
    await create()
    for (const args of [['alpha', 'example.test'], ['x', '-bad'], ['x', 'host', 'u', '65536']]) {
      fill(...args)
      await save()
      equal(records.size, 0)
      equal(get('#editor').hidden, false)
    }
    await click('#cancel')
    equal(titles(), aliases)
    filter('alex@new.test')
    equal(titles(), ['alex@new.test'])
    await star('alex@new.test')
    await refresh()
    equal(marked('alex@new.test'), true)
    equal(launches, [])
  } else if (scenario === 'remote') {
    await create()
    fill('builder', 'build.test', 'worker', '2222')
    await save()
    await click('nav button:nth-child(3)',card('builder'))
    equal(launches,[['sessions','worker@build.test','2222']])
  } else throw Error('Unknown test')
}

test('manifest binds saved favorites to the declared SSH command', () => {
  expect(manifest.permissions.terminal.ssh).toBe('/usr/bin/ssh')
  expect(manifest.palette).toEqual([
    { title: 'SSH {mark}', terminal: 'ssh', args: ['--', '{mark}'], savedItems: true }
  ])
})

describe('SSH Manager in Chromium', () => {
  const scenarios = ['stars', 'profile', 'alias', 'validation', 'remote']
  const results = new Map()

  // Each iframe owns its DOM and bridge. Only the browser process is shared.
  beforeAll(() => {
    const dir = mkdtempSync(join(tmpdir(), 'tako-ssh-test-'))
    try {
      const path = join(dir, 'test.html')
      const frames = scenarios.map(name => {
        const page = '<script>(' + installBridge + ')()</script>' + html +
          '<script>window.onload = async () => {let result = "PASS"; try { await (' +
          exercise + ')("' + name + '") } catch(e) { result = String(e.stack || e) + " " + e }' +
          'parent.document.getElementById("' + name + '").textContent = encodeURIComponent(result) }</script>'
        return '<output id="' + name + '"></output><iframe width="540" height="850" srcdoc="' +
          page.replaceAll('&', '&amp;').replaceAll('"', '&quot;') + '"></iframe>'
      })
      writeFileSync(path, '<meta charset="utf-8">' + frames.join(''))
      const start = performance.now()
      const result = execFileSync(chrome, [
        '--headless', '--disable-gpu', '--disable-background-networking', '--no-first-run', '--disable-extensions',
        '--user-data-dir=' + join(dir, 'profile'), '--virtual-time-budget=3000',
        '--dump-dom', pathToFileURL(path).href
      ], { encoding: 'utf8', timeout: 20000, stdio: ['ignore', 'pipe', 'pipe'] })
      console.log('Chrome including all UI scenarios', Math.round(performance.now() - start), 'ms')
      for (const [, name, value] of result.matchAll(/<output id="(\w+)">([^<]*)<\/output>/g)) {
        results.set(name, decodeURIComponent(value))
      }
    } finally {
      rmSync(dir, { recursive: true, force: true, maxRetries: 3 })
    }
  }, 25000)

  for (const scenario of scenarios) {
    test(scenario, () => expect(results.get(scenario)).toBe('PASS'))
  }
})
