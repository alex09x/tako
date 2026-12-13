// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

import { beforeAll, expect, test } from 'bun:test'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { pathToFileURL } from 'node:url'
import manifest from '../manifest.json'

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8')
const cases = ['list','filter','empty','missing','fallback','offline','malformed','logs','unsafe',
  'start','stop','restart','cancel','failure','refresh']

function install(name) {
  const rows = [
    {ID:'a'.repeat(64), Names:'api', Image:'backend:dev', State:'running', Status:'Up 1 hour', Ports:'8080'},
    {ID:'b'.repeat(64), Names:'cache', Image:'redis:7', State:'exited', Status:'Exited', Ports:''}
  ]
  if (name === 'empty') rows.length = 0
  if (name === 'unsafe') rows.push({...rows[0],ID:'bad-id', Names:'<img src=x onerror=alert(1)>'})
  const state = window.fixture = { calls:[], rows, fault:name }
  const ok = (stdout='') => ({exitCode:0, stdout, stderr:'', output:stdout})
  const fail = stderr => ({exitCode:1, stdout:'', stderr, output:stderr})
  window.tako = { async exec(key, args) {
    state.calls.push([key,...args])
    const [op,id] = args
    if (op === '--version') {
      if (state.fault === 'missing' || state.fault === 'fallback' && key === 'docker') throw Error('missing')
      if (state.fault === 'fallback' && key === 'brew') return fail('missing')
      return ok('Docker')
    }
    if (op === 'ps') {
      if (state.fault === 'offline') return fail('daemon offline')
      if (state.fault === 'malformed') return ok('{')
      return ok(rows.map(r=>JSON.stringify(r)).join('\n')+'\n')
    }
    if (op === 'logs') return ok('line 1\n<script>bad()<\/script>')
    if (state.fault === 'failure') return fail('permission denied')
    const row = rows.find(r=>r.ID===id)
    if (!row) throw Error('Unknown container')
    row.State = op === 'stop' ? 'exited' : 'running'
    row.Status = 'Up 1 second'
    return ok()
  }}
}

async function exercise(name) {
  const {calls,rows} = window.fixture
  const q = s => document.querySelector(s)
  const names = () => [...document.querySelectorAll('article b')].map(b=>b.textContent)
  const card = title => [...document.querySelectorAll('article')].find(n=>n.querySelector('b').textContent===title)
  const equal = (a,b) => {
    if (JSON.stringify(a)!==JSON.stringify(b)) throw Error(JSON.stringify(a)+' expected '+JSON.stringify(b))
  }
  const buttonNamed = (scope,label) => [...scope.querySelectorAll('button')].find(n=>n.textContent===label)
  const click = async (label,scope=document) => {
    const button = buttonNamed(scope,label)
    if (!button || button.disabled) throw Error('Missing action '+label)
    button.click()
    await new Promise(resolve=>setTimeout(resolve,0))
  }
  const query = value => {
    q('input').value=value
    q('input').dispatchEvent(new Event('input'))
  }
  const writes = () => calls.filter(([,op])=>['start','stop','restart'].includes(op))
  if (['missing','offline','malformed'].includes(name)) {
    equal(names(),[])
    equal(q('#summary').textContent,'Docker unavailable')
    if (name==='offline') equal(q('pre').textContent.includes('daemon offline'),true)
    if (name==='missing') equal(calls.map(c=>c[0]),['docker','brew','desktop'])
    window.fixture.fault=null
    await click('Refresh')
    equal(names(),['api','cache'])
  } else if (name==='fallback') {
    equal(calls.map(c=>c[0]),['docker','brew','desktop','desktop'])
    equal(names(),['api','cache'])
  } else if (name==='list') {
    equal(calls[1],['docker','ps','--all','--no-trunc','--format','{{json .}}'])
    equal(q('#summary').textContent,'1 running · 2 containers')
    equal(!!buttonNamed(card('api'),'Start'),false)
    equal(!!buttonNamed(card('cache'),'Stop'),false)
    equal(!!buttonNamed(card('cache'),'Start'),true)
  } else if (name==='filter') {
    for (const [value,expected] of [['API',['api']],['redis',['cache']],['exited',['cache']],
      ['8080',['api']],['none',[]],['',['api','cache']]]) {
      query(value)
      equal(names(),expected)
    }
    equal(calls.length,2)
  } else if (name==='empty') {
    equal(q('#list').textContent,'No matching containers')
  } else if (name==='logs') {
    await click('Logs',card('cache'))
    equal(calls.at(-1),['docker','logs','--tail','80',rows[1].ID])
    equal(q('pre').textContent,'cache\nline 1\n<script>bad()<\/script>')
    equal(q('pre script'),null)
    await click('Close logs')
    equal(q('pre').textContent,'')
  } else if (name==='unsafe') {
    equal(q('article img'),null)
    equal(card(rows[2].Names).querySelector('button'),null)
  } else if (name==='refresh') {
    rows.shift()
    await click('Refresh')
    equal(names(),['cache'])
    equal(q('#summary').textContent,'0 running · 1 containers')
  } else {
    const op = ['failure','cancel'].includes(name)?'stop':name
    const title = op==='start'?'cache':'api'
    await click(op[0].toUpperCase()+op.slice(1),card(title))
    equal(writes(),[])
    if (name==='cancel') {
      await click('Cancel',card(title))
      equal(writes(),[])
      equal(!!buttonNamed(card(title),'Stop'),true)
      return
    }
    await click('Confirm '+op,card(title))
    equal(writes(),[['docker',op,rows[op==='start'?1:0].ID]])
    if (name==='failure') {
      equal(q('pre').textContent.includes('permission denied'),true)
      equal(calls.at(-1)[1],'stop')
    } else {
      equal(calls.at(-1)[1],'ps')
      equal(!!buttonNamed(card(title),op==='stop'?'Start':'Stop'),true)
    }
    return
  }
  equal(writes(),[])
}

const results = new Map()
beforeAll(() => {
  const dir = mkdtempSync(join(tmpdir(),'tako-docker-'))
  try {
    const frames = cases.map(name=>{
      const embed = fn => String(fn).replaceAll('</script', '<\\/script')
      const page='<script>window.onerror=(msg,url,line)=>parent.document.getElementById("'+name+
        '").textContent=encodeURIComponent(msg+" line "+line)</script><script>('+embed(install)+')("'+name+'")</script>'+html+
        '<script>window.onload=async()=>{let msg="PASS";try{await ('+embed(exercise)+')("'+name+
        '")}catch(e){msg=String(e)+" "+e.stack}parent.document.getElementById("'+name+
        '").textContent=encodeURIComponent(msg)}</script>'
      return '<output id="'+name+'"></output><iframe width="540" height="750" srcdoc="'+
        page.replaceAll('&','&amp;').replaceAll('"','&quot;')+'"></iframe>'
    })
    const file=join(dir,'index.html')
    writeFileSync(file,'<meta charset="utf-8">'+frames.join(''))
    const chrome=process.env.CHROME_BIN || (process.platform==='darwin'
      ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'chromium')
    const result=execFileSync(chrome,['--headless','--disable-background-networking','--no-first-run',
      '--disable-extensions','--user-data-dir='+join(dir,'profile'),'--virtual-time-budget=3000',
      '--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:20000,stdio:['ignore','pipe','pipe']})
    for (const [,key,value] of result.matchAll(/<output id="(\w+)">([^<]*)<\/output>/g)) {
      results.set(key,decodeURIComponent(value))
    }
  } finally {
    rmSync(dir,{recursive:true,force:true,maxRetries:3})
  }
},25000)

test('Docker CLI permissions match the three supported locations',()=>{
  expect(manifest.permissions.exec).toEqual({
    docker:'/usr/local/bin/docker',brew:'/opt/homebrew/bin/docker',
    desktop:'/Applications/Docker.app/Contents/Resources/bin/docker'
  })
})
for (const name of cases) test('Docker Manager · '+name,()=>expect(results.get(name)).toBe('PASS'))
