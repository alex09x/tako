// Tako — terminal panel plugins
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

const reviewUI=(()=>{
 let session,full=false,savedY=0,root=null,queued=[],active=0;
 const id=f=>JSON.stringify([f.area,f.path]);
 const style=document.createElement('style');
 style.textContent=`
 .check{width:17px;height:17px;flex:none;accent-color:#8dddac;cursor:pointer}
 .reviewBar{display:flex;align-items:center;gap:10px;padding:10px 0;flex-wrap:wrap}
 .reviewBar meter{width:72px;accent-color:#8dddac}
 #fullReview{background:#14110f;position:fixed;inset:0;z-index:20;overflow-y:auto;overflow-x:hidden;overscroll-behavior:contain;scroll-padding-top:64px}
 #fullReview>.reviewBar{position:sticky;top:0;background:#201b18;z-index:4;padding:12px 16px;border-bottom:1px solid var(--line)}
 #fullReview article{margin:16px 14px 24px;border:1px solid var(--line);border-radius:9px;overflow:clip}
 .fileHead{display:flex;align-items:center;gap:10px;background:#26211d;padding:10px;position:sticky;top:54px;z-index:2;overflow-wrap:anywhere}
 .fileHead b{font:600 12px Menlo}.fileHead label{cursor:pointer}
 .reviewed .fileHead{background:#19291f}
 .pair{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));font:12px/1.65 Menlo,monospace}
 .pair>div{min-width:0;display:flex;white-space:pre-wrap;overflow-wrap:anywhere;tab-size:4}
 .pair>div+div{border-left:1px solid #39312a}
 .ln{min-width:5ch;text-align:right;margin-right:10px;user-select:none;color:#a79d93;font-size:11px;padding:1px 5px}
 .minus{background:#421f20;color:#ffc0bc}.plus{background:#173426;color:#b5f0cb}.blank{background:#1e1b19}
 .hunkLine{background:#1c2532;color:#a1bfe8;padding:5px 12px;font:11px Menlo;overflow-wrap:anywhere}
 .legend>div{padding:6px 12px;color:#b8aea7;background:#1a1715}
 .reviewNote{padding:16px;color:#c8b8a7}
 #fullReview section{content-visibility:auto;contain-intrinsic-size:auto 280px}
 @media(max-width:550px){.pair{font-size:10px}.ln{min-width:3ch;margin-right:3px}.fileHead{flex-wrap:wrap}.reviewBar meter{display:none}}
 `;
 document.head.append(style);
 function reset(){
  if(full)exit();
  session=null;queued=[];
 }
 function start(){
  if(session||!info||!tako.marks)return;
  const state=session={scope:[repoPath,info.current||info.head],marks:new Set(),known:new Map(),files:changes};
  state.ready=tako.marks().then(keys=>{state.marks=new Set(keys)});
  state.ready.then(async()=>{
   if(!state.marks.size)return;
   const prefixes=new Set([...state.marks].map(k=>k.split(':')[0]));
   for(const f of state.files){
    if(session!==state||full)return;
    if(!prefixes.has(await identity(state,f))||state.known.has(id(f)))continue;
    try{
     const {hash}=await read(state,f);
     if(session!==state)return;
     state.known.set(id(f),hash);update()
    }catch{}
   }
  })
 }
 function update(){
  if(!session)return;
  for(const box of document.querySelectorAll('.check')){
   if(!box.disabled&&session.known.has(box.key))box.dataset.hash=session.known.get(box.key);
   const checked=!!box.dataset.hash&&session.marks.has(box.dataset.hash);
   box.checked=checked;
   box.closest('article')?.classList.toggle('reviewed',checked)
  }
  for(const bar of document.querySelectorAll('.reviewBar')){
   const n=bar.files.filter(f=>session.marks.has(session.known.get(id(f)))).length;
   bar.querySelector('meter').value=n;
   bar.querySelector('small').textContent=n+' / '+bar.files.length+' reviewed'
  }
 }
 async function patch(f){
  const flags=['--no-ext-diff','--no-textconv','--no-color','--full-index','--no-renames','--no-relative','--no-indent-heuristic','--unified=3'];
  if(f.area==='New'){
   const r=await tako.exec('git',['--no-pager','--literal-pathspecs','-C',repoPath,'diff',...flags,'--no-index','--','/dev/null',f.path]);
   if(r.exitCode>1)throw Error(r.stderr||'Cannot read file');
   return r.stdout
  }
  return git(['diff',...flags,...(f.area==='Staged'?['--cached']:[]),'--',f.path])
 }
 function identity(state,f){return tako.digest(JSON.stringify([...state.scope,f.area,f.path]))}
 async function read(state,f){
  const text=await patch(f);
  if(!text||f.code==='U')throw Error(f.code==='U'?'Unresolved conflict':'File changed · refresh the list');
  const hash=(await identity(state,f))+':'+(await tako.digest(text));
  return {text,hash}
 }
 function queue(box,f,body){
  queued.push({box,f,body,state:session});
  pump()
 }
 function pump(){
  while(active<2&&queued.length){
   const job=queued.shift();
   if(!job.box.isConnected||session!==job.state||!job.state)continue;
   active++;
   fill(job).finally(()=>{active--;pump()})
  }
 }
 async function fill({box,f,body,state}){
  try{
   await state.ready;
   if(!box.isConnected||state!==session)return;
   const {text,hash}=await read(state,f);
   if(!box.isConnected||state!==session)return;
   state.known.set(id(f),hash);
   box.dataset.hash=hash;
   box.disabled=false;
   if(body)renderDiff(body,text);
   update()
  }catch(e){
   if(!box.isConnected)return;
   if(String(e).includes('Panel busy')){setTimeout(()=>{if(box.isConnected&&session===state)queue(box,f,body)},150);return}
   box.title=String(e);
   if(body)body.replaceChildren(el('div',String(e),'reviewNote'))
  }
 }
 function checkbox(f,body){
  const box=el('input','','check');box.key=id(f);box.type='checkbox';box.disabled=true;
  box.title='Reviewed · no staging';box.setAttribute('aria-label','Reviewed '+f.area+' '+f.path);
  const state=session;
  box.onchange=async()=>{
   const on=box.checked;box.disabled=true;
   try{
    if(on){
     const live=await read(state,f);
     if(live.hash!==box.dataset.hash){
      state.known.delete(id(f));delete box.dataset.hash;
      box.checked=false;box.title='Changed since opening. Review again.';
      if(body)body.replaceChildren(el('div',box.title,'reviewNote'));
      queue(box,f,body);return
     }
    }
    if(session!==state||!box.isConnected)return;
    state.marks=new Set(await tako.mark(box.dataset.hash,on))
   }catch(e){box.title=String(e)}
   finally{box.disabled=!box.dataset.hash;update()}
  };
  if(body||state.files.length<=12)queueMicrotask(()=>queue(box,f,body));
  else {
   const observer=new IntersectionObserver(entries=>{
    if(entries.some(e=>e.isIntersecting)){observer.disconnect();queue(box,f,body)}
   },{rootMargin:'200px'});
   observer.observe(box);
  }
  return box
 }
 function bar(files,isFull){
  const node=el('div','','reviewBar');node.files=files;
  const meter=el('meter');meter.max=Math.max(1,files.length);
  node.append(button(isFull?'‹ Back to Changes':'Full Changes',isFull?exit:()=>enter(files),'primary'),
              meter,el('small','0 / '+files.length+' reviewed'));
  if(isFull)node.append(el('b','Before  /  After','grow'),button('Next unchecked',()=>{
   const first=[...root.querySelectorAll('article:not(.reviewed)')];
   const next=first.find(a=>a.getBoundingClientRect().top>95)||first[0];
   next?.scrollIntoView({block:'start'})
  }),button('Esc',exit));
  queueMicrotask(update);
  return node
 }
 function renderDiff(target,text){
  const lines=text.split('\n');
  let before=0,after=0,removed=[],added=[],inHunk=false,fragment=document.createDocumentFragment();
  function cell(number,line,cls){
   const c=el('div','',line==null?'blank':cls);
   c.append(el('span',number??'','ln'),document.createTextNode(line??''));return c
  }
  function pair(l,r,changed){
   const row=el('div','','pair');
   row.append(cell(l==null?null:before++,l,changed?'minus':''),cell(r==null?null:after++,r,changed?'plus':''));
   fragment.append(row)
  }
  function flush(){
   for(let i=0;i<Math.max(removed.length,added.length);i++)pair(removed[i],added[i],true);
   removed=[];added=[]
  }
  const legend=el('div','','pair legend');legend.append(el('div','Before'),el('div','After'));fragment.append(legend);
  for(const l of lines){
   const h=l.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/);
   if(h){flush();before=+h[1];after=+h[2];inHunk=true;fragment.append(el('div',l,'hunkLine'));continue}
   if(!inHunk)continue;
   if(l[0]==='-')removed.push(l.slice(1));
   if(l[0]==='+')added.push(l.slice(1));
   if(l[0]===' '){flush();pair(l.slice(1),l.slice(1),false)}
  }
  flush();
  if(!inHunk)fragment.append(el('div',lines.slice(1).join(' · '),'reviewNote'));
  target.replaceChildren(fragment)
 }
 async function enter(files){
  if(full||!files.length)return;
  try{await tako.expand()}catch(e){notice.textContent=String(e);return}
  full=true;savedY=scrollY;
  document.body.style.overflow='hidden';
  root=el('div');root.id='fullReview';root.tabIndex=-1;
  root.append(bar(files,true));document.body.append(root);root.focus();
  queued=[];
  for(const f of files){
   const a=el('article'),head=el('div','','fileHead'),body=el('section','Loading…');
   const box=checkbox(f,body);
   const label=el('label','Reviewed');label.prepend(box);
   head.append(el('code',f.area),el('b',f.path,'grow'),label);
   a.append(head,body);root.append(a)
  }
 }
 function exit(){
  if(!full)return;
  full=false;root.remove();root=null;document.body.style.overflow='';draw();
  window.scrollTo(0,savedY);tako.restore().catch(e=>notice.textContent=String(e));update()
 }
 document.addEventListener('keydown',e=>{
  if(e.key!=='Escape'||document.querySelector('dialog[open]'))return;
  if(full){e.preventDefault();e.stopImmediatePropagation();exit();return}
  if(!selection&&!busy&&!e.target.matches('input,textarea,select')&&tako.dismiss)tako.dismiss()
 },true);
 return {start,reset,bar,checkbox}
})();

async function listTrees(original){
 const raw=await git(['worktree','list','--porcelain','-z'],false,original)
 return raw.split('\0\0').filter(Boolean).map((record,i)=>{
  const fields=record.split('\0')
  const value=key=>fields.find(s=>s.startsWith(key+' '))?.slice(key.length+1)
  const flag=key=>fields.some(s=>s===key||s.startsWith(key+' '))
  return {path:value('worktree'),name:value('branch')?.slice(11)||'Detached HEAD',
   head:value('HEAD'),main:i===0,locked:flag('locked'),missing:flag('prunable'),source:value('worktree')===original}
 })
}

function selectTree(path){
 if(busy||loading||path===repoPath)return
 repoPath=path;draft='';mode='Changes';feedback='';group='All';$('filter').value='';refresh()
}

async function validateName(name){
 if(!name||name.startsWith('-')||chomp(await git(['check-ref-format','--branch',name],true))!==name)
  throw Error('Invalid branch name')
}

async function manageRefs(op,f,s){
 const original=chomp(await git(['rev-parse','--show-toplevel'],false,''))
 const live=await listTrees(original)
 if(op==='removeTree'){
  const t=live.find(t=>t.path===f.path)
  if(!t||t.main||t.source||t.path===repoPath||t.locked||t.missing||
     t.name!==f.name||t.head!==f.head)throw Error('Worktree changed or in use. Refresh first.')
  const dirty=await git(['status','--porcelain','-z','--ignored','--untracked-files=all','--ignore-submodules=none'],false,t.path)
  if(dirty)throw Error('Worktree contains changed, untracked or ignored files. Nothing removed.')
  return git(['worktree','remove','--',t.path])
 }
 if(op==='addTree'){
  if(!f.path.startsWith('/')||/[\r\n\0]/.test(f.path))throw Error('Enter an absolute directory path.')
  if(f.create){
   await validateName(f.branch)
   if(!s.head)throw Error('Commit before creating a worktree.')
   return git(['worktree','add','-b',f.branch,'--',f.path,s.head])
  }
 }
 const ref='refs/heads/'+f.branch
 if(chomp(await git(['rev-parse','--verify',ref]))!==f.tip)throw Error('Branch changed. Refresh first.')
 if(live.some(t=>t.name===f.branch&&!(op==='rename'&&t.path===repoPath)))
  throw Error('Branch is checked out in a worktree.')
 if(op==='addTree')return git(['worktree','add','--',f.path,f.branch])
 if(op==='rename'){
  await validateName(f.next)
  return git(['branch','-m','--',f.branch,f.next])
 }
 if(op!=='delete'||!s.current||!s.head||s.current===f.branch)throw Error('Cannot delete the current branch.')
 const base=chomp(await git(['merge-base',f.tip,s.head],true))
 if(base!==f.tip)throw Error('Branch is not merged into '+s.current+'. Nothing deleted.')
 return git(['branch','-d','--',f.branch])
}

function actionButton(label,target,fn){
 const b=button(label,fn)
 b.setAttribute('aria-label',label+' '+target)
 return b
}

function field(label,value=''){
 const input=el('input')
 input.placeholder=label;input.value=value;input.setAttribute('aria-label',label)
 input.style.cssText='width:100%;margin:5px 0 10px'
 return input
}

function branchActions(row,branch,tip){
 const occupied=trees.find(t=>t.name===branch)
 if(occupied&&occupied.path!==repoPath){
  row.append(actionButton('View worktree',branch,()=>selectTree(occupied.path)))
  return
 }
 row.append(actionButton('Rename',branch,()=>{
  const dialog=$('confirm'),input=field('New name',branch)
  dialog.replaceChildren(el('h3','Rename local branch'),el('code',branch),input,
   line(button('Cancel',()=>dialog.close()),button('Confirm Rename',()=>{
    const next=input.value.trim()
    if(!next||next===branch)return
    dialog.close();mutate('rename',{branch,tip,next},'Renamed '+branch+' → '+next)
   },'primary')))
  dialog.showModal();input.select()
 }))
 if(branch!==info.current){
  row.append(actionButton('New worktree',branch,()=>newTree(branch,tip)))
  if(info.current)row.append(actionButton('Delete',branch,()=>confirmAction('Delete',
   'Local branch only · '+branch+'\n'+tip+'\nMust be merged into '+info.current,
   ()=>mutate('delete',{branch,tip},'Deleted '+branch))))
 }
}

function newTree(existing,tip){
 const dialog=$('confirm'),name=field('Worktree branch',existing)
 const path=field('Absolute directory')
 const suggestion=()=>repoPath+'-'+name.value.trim().replaceAll('/','-')
 let custom=false
 path.oninput=()=>custom=true
 name.oninput=()=>{if(!custom)path.value=suggestion()}
 if(existing){name.disabled=true;path.value=suggestion()}
 const error=el('div','','del')
 dialog.replaceChildren(el('h3',existing?'Use existing branch':'New worktree'),
  el('small',existing?'Local branch':'Create branch from '+info.head.slice(0,10)),name,
  el('small','Directory · absolute path'),path,error,
  line(button('Cancel',()=>dialog.close()),button('Confirm Add',()=>{
   const branch=name.value.trim(),dir=path.value.trim()
   if(!branch||!dir.startsWith('/')){error.textContent='Enter a branch and an absolute path.';return}
   dialog.close();mutate('addTree',{path:dir,branch,tip,create:!existing},'Created '+dir)
  },'primary')))
 dialog.showModal();(existing?path:name).focus()
}

function treePanel(query){
 const add=button('New worktree',()=>newTree('',null),'primary')
 add.disabled=!info.head||info.merging
 sum.append(line(el('b',trees.length+' worktrees','grow'),add))
 for(const t of trees){
  if(!(t.path+' '+t.name).toLowerCase().includes(query))continue
  const current=repoPath===t.path
  const card=el('section')
  card.style.cssText='padding:14px 0;border-top:1px solid var(--line);overflow-wrap:anywhere'
  const flags=[t.main&&'Main',current&&'Selected',t.source&&'Terminal',t.locked&&'Locked',t.missing&&'Missing'].filter(Boolean)
  const controls=line();controls.style.cssText='flex-wrap:wrap;margin-top:10px'
  if(!current&&!t.missing)controls.append(actionButton('Review',t.name,()=>selectTree(t.path)))
  if(!t.missing)controls.append(actionButton('Open tab',t.name,async()=>{
   try{
    if(typeof tako.openDirectory!=='function')throw Error('Update Tako to open a directory in a new tab.')
    await tako.openDirectory(t.path)
   }catch(e){notice.textContent=String(e)}
  }))
  if(!current&&!t.main&&!t.source&&!t.locked&&!t.missing)
   controls.append(actionButton('Remove',t.name,()=>confirmAction('Remove',
    t.path+'\n'+t.name+' · '+t.head.slice(0,10)+'\nRemove this clean directory only. Keep the branch.',
    ()=>mutate('removeTree',t,'Removed '+t.path))))
  card.append(line(el('b',t.name,'grow'),el('small',flags.join(' · '))),el('code',t.path),controls)
  rows.append(card)
 }
 if(!rows.childElementCount)rows.append(el('div','No matching worktrees','empty'))
}
