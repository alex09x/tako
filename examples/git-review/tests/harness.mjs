// Tako — Git Review plugin tests
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { mkdtempSync, readFileSync, rmSync, writeFileSync, realpathSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createHash } from 'node:crypto'
import { expect } from 'bun:test'

const read = name => readFileSync(new URL('../' + name, import.meta.url), 'utf8')
const manifest = JSON.parse(read('manifest.json'))
const page = '<!doctype html><meta charset="utf-8"><script>' + read('main.js') + '</script>' + read('index.html')
const temp = () => realpathSync(mkdtempSync(join(tmpdir(), 'Tako Git ')))

export function fixture() {
  const dir = temp(), repo = join(dir, 'project'), remote = join(dir, 'origin.git')
  const peer = join(dir, 'peer'), linked = join(dir, 'other checkout')
  mkdirSync(repo)
  const env = {
    HOME: dir, PATH: '/usr/bin:/bin:/opt/homebrew/bin', LC_ALL: 'C',
    GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ALLOW_PROTOCOL: 'file',
    GIT_AUTHOR_NAME: 'Test Author', GIT_AUTHOR_EMAIL: 'author@example.test',
    GIT_COMMITTER_NAME: 'Test Author', GIT_COMMITTER_EMAIL: 'author@example.test',
    GIT_TERMINAL_PROMPT: '0', GIT_EDITOR: 'true', GIT_MERGE_AUTOEDIT: 'no'
  }
  function execute(args) {
    const p = Bun.spawnSync(['/usr/bin/git', ...args], { cwd: repo, env, stdin: 'ignore' })
    return { exitCode: p.exitCode, stdout: p.stdout.toString(), stderr: p.stderr.toString() }
  }
  function git(...args) {
    const r = execute(args)
    if (r.exitCode) throw Error(args.join(' ') + '\n' + r.stderr)
    return r.stdout.trimEnd()
  }
  function write(path, data, root = repo) { writeFileSync(join(root, path), data) }
  function commit(message, root = repo) {
    git('-C', root, 'add', '-A')
    git('-C', root, 'commit', '-qm', message)
    return git('-C', root, 'rev-parse', 'HEAD')
  }
  function init(seed = true) {
    git('init', '-qb', 'main')
    if (!seed) return
    write('file.txt', 'before\n')
    return commit('Root commit')
  }
  function pair() {
    init()
    git('init', '--bare', '-qb', 'main', remote)
    git('remote', 'add', 'origin', remote)
    git('push', '-qu', 'origin', 'main')
    git('clone', '-q', remote, peer)
  }
  const marks = new Set(), events = [], calls = []
  function bridge(op, args) {
    switch (op) {
      case 'exec': {
        const [name, argv] = args
        if (name !== 'git' || manifest.permissions.exec[name] !== '/usr/bin/git') throw Error('Undeclared program')
        const index = argv.indexOf('-C')
        if (index >= 0 && ![repo, linked].includes(resolve(argv[index + 1]))) throw Error('Outside fixture')
        calls.push(argv)
        return execute(argv)
      }
      case 'workspaces': return [{ id:'a', name:'First', active:true }, { id:'b', name:'Second' }]
      case 'switchWorkspace': events.push(args[0]); return args[0] === 'b'
      case 'openDirectory': events.push(['openDirectory',args[0]]); return true
      case 'digest': return createHash('sha256').update(args[0]).digest('base64')
      case 'mark': args[1] ? marks.add(args[0]) : marks.delete(args[0]); return [...marks]
      case 'marks': return [...marks]
      case 'expand': case 'restore': case 'dismiss': events.push(op); return true
      default: throw Error('Unknown bridge method ' + op)
    }
  }
  return { repo, remote, peer, linked, git, write, commit, init, pair, marks, events, calls, bridge,
    cleanup: () => rmSync(dir, { recursive:true, force:true }) }
}

// Drive a blank page over Chrome's debugging socket. No HTTP server accepts Git commands.
export async function browser() {
  const dir = temp()
  const chrome = process.env.CHROME_BIN || (process.platform === 'darwin'
    ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'chromium')
  const child = Bun.spawn([chrome, '--headless', '--no-first-run', '--disable-background-networking',
    '--disable-extensions', '--remote-debugging-port=0', '--user-data-dir=' + dir, 'about:blank'],
    { stdout:'ignore', stderr:'ignore' })
  let socket, sequence = 0, current
  const pending = new Map()
  async function close() {
    socket?.close()
    child.kill()
    await child.exited
    rmSync(dir, { recursive:true, force:true, maxRetries:3 })
  }
  function send(method, params = {}) {
    return new Promise((ok, fail) => {
      const id = ++sequence
      pending.set(id, { ok, fail })
      socket.send(JSON.stringify({ id, method, params }))
    })
  }
  async function evaluate(expression) {
    const r = await send('Runtime.evaluate', { expression, returnByValue:true, awaitPromise:true })
    if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text)
    return r.result.value
  }
  try {
    let port
    for (let i=0; i<150; i++) {
      const file = Bun.file(join(dir, 'DevToolsActivePort'))
      if (await file.exists()) port = (await file.text()).split('\n')[0]
      if (Number(port) > 0) break
      await Bun.sleep(60)
    }
    if (!Number(port)) throw Error('Chrome did not report its port')
    const pages = await (await fetch('http://127.0.0.1:' + port + '/json/list')).json()
    socket = new WebSocket(pages.find(p => p.type === 'page').webSocketDebuggerUrl)
    await new Promise((ok, fail) => { socket.onopen = ok; socket.onerror = fail })
    socket.onmessage = ({ data }) => {
      const { id, error, result, method, params } = JSON.parse(data)
      if (id) {
        const call = pending.get(id)
        pending.delete(id)
        if (error) call.fail(Error(error.message))
        else call.ok(result)
      } else if (method === 'Runtime.bindingCalled') {
        const [n, op, args] = JSON.parse(params.payload)
        let response
        try { response = [n, current.bridge(op,args)] }
        catch (e) { response = [n, null, String(e)] }
        send('Runtime.evaluate', { contextId:params.executionContextId,
          expression:'deliver(...' + JSON.stringify(response) + ')' }).catch(() => {})
      }
    }
    await send('Runtime.enable')
    await send('Runtime.addBinding', { name:'takoRequest' })
    await send('Emulation.setDeviceMetricsOverride', { width:1100,height:780,deviceScaleFactor:1,mobile:false })
  } catch (e) { await close(); throw e }

  async function open(f) {
    current = null
    await send('Page.navigate', { url:'about:blank#' + sequence })
    // A separate document per test prevents timers and marks leaking across repositories.
    await evaluate("document.open();document.write('<iframe></iframe>');document.close()")
    current = f
    const script = '<script>(' + setup + ')()</script>'
    await evaluate('document.querySelector("iframe").srcdoc=' + JSON.stringify(page.replace('<script>',script+'<script>')) + ';true')
    const js = code => evaluate('document.querySelector("iframe").contentWindow.eval(' + JSON.stringify(code) + ')')
    const wait = async code => {
      for (let i=0; i<180; i++) {
        if (await js('Boolean(' + code + ')')) return
        await Bun.sleep(25)
      }
      throw Error('Timed out: ' + code + '\n' + await js('document.body.innerText.slice(0,550)'))
    }
    await wait('window.q && q("#sync") && !q("#sync").disabled && (q("#rows").children.length || q("#notice").textContent)')
    const click = async label => {
      await wait('findButton(' + JSON.stringify(label) + ')')
      await js('findButton(' + JSON.stringify(label) + ').click()')
    }
    const input = (selector, value) => js('setField(' + JSON.stringify(selector) + ',' + JSON.stringify(value) + ')')
    async function settle() {
      await wait('!document.body.inert && !q("#sync").disabled && !q("dialog[open]")')
    }
    async function confirm(label) {
      await click('Confirm ' + label)
      await settle()
    }
    async function mutate(label) { await click(label); await settle() }
    return { js, wait, click, input, confirm, settle, mutate,
      text: (selector='body') => js('q(' + JSON.stringify(selector) + ').innerText'),
      filter: value => input('#filter',value),
      expectText: async (selector, text) => expect(await js('q(' + JSON.stringify(selector) + ').innerText')).toContain(text) }
  }
  return { open, close }
}

function setup() {
  const pending = new Map()
  let counter = 0
  window.deliver = (id, value, error) => {
    const job = pending.get(id)
    pending.delete(id)
    if (error) job.reject(Error(error))
    else job.resolve(value)
  }
  window.tako = new Proxy({}, { get: (_, op) => (...args) => new Promise((resolve, reject) => {
    pending.set(++counter, { resolve, reject })
    takoRequest(JSON.stringify([counter, op, args]))
  }) })
  window.frameElement.style.cssText = 'width:1060px;height:740px;border:0'
  window.q = selector => document.querySelector(selector)
  window.findButton = name => [...document.querySelectorAll('button')].find(b =>
    !b.disabled && (b.getAttribute('aria-label') === name || b.textContent === name || b.title === name))
  window.setField = (selector, value) => {
    const field = q(selector)
    field.value = value
    field.dispatchEvent(new Event(field.tagName === 'SELECT' ? 'change' : 'input', { bubbles:true }))
  }
}
