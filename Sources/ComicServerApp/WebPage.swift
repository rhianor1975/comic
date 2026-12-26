/// The whole browser side: folder pages and reader, no outside files.
let webPage = #"""
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="Comics"><meta name="apple-mobile-web-app-status-bar-style" content="black"><meta name="theme-color" content="#171a21"><title>Comics</title><style>
*{box-sizing:border-box;margin:0}
:root{--bg:#171a21;--side:#10131a;--panel:#262b36;--ink:#f2efe8;--dim:#a3abbb;--gold:#e9b44c;--on:#17130a;--green:#3fae6a}
html{background:var(--bg);color:var(--ink);font:19px/1.3 -apple-system,system-ui,sans-serif}
body{min-height:100vh}button,input{font:inherit;color:inherit;border:0}button{cursor:pointer;background:none}
:focus-visible{outline:3px solid #7cc4ff;outline-offset:3px}[hidden]{display:none!important}
#lib{display:flex}
#side{width:350px;flex:none;background:var(--side);height:100vh;position:sticky;top:0;overflow:auto;padding:18px 12px}
.row{display:flex;border-radius:8px}.row.on{background:var(--gold);color:var(--on)}.row:not(.on):hover{background:#1d222d}
.row .tw{width:30px;flex:none;color:var(--dim)}.row .go{flex:1;min-width:0;display:flex;gap:10px;padding:8px 10px 8px 0;text-align:left}
.row b{font-weight:500;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.row i{font-style:normal;color:var(--dim)}.row.on i,.row.on .tw{color:#4a3a10}
#main{flex:1;min-width:0;padding:22px 30px 70px}
#bar{display:flex;flex-wrap:wrap;gap:14px;align-items:center;margin-bottom:22px}
#path{flex:1 1 300px;font-size:27px;font-weight:700}#path button{color:var(--dim);font-weight:400;text-align:left}#path button:hover{color:var(--ink)}
.gold{background:var(--gold);color:var(--on);border-radius:10px;padding:10px 18px;font-weight:600}
#q{background:var(--panel);border-radius:10px;padding:10px 16px;width:290px}#q::placeholder{color:var(--dim)}
#grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(205px,1fr));gap:26px 24px}
.c{text-align:left;display:block;width:100%;position:relative;padding:0}.p{display:block;aspect-ratio:2/3;border-radius:8px;overflow:hidden;position:relative;background:var(--panel)}
.p img{width:100%;height:100%;object-fit:cover;display:block}.p .none{display:flex;height:100%;align-items:center;justify-content:center;text-align:center;padding:14px;color:var(--dim)}
.t{display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;margin-top:9px;overflow-wrap:anywhere}.c small{font-size:16px;color:var(--dim);display:block}
.f{padding-top:14px}.f .p{border:4px solid var(--gold);border-radius:4px 12px 12px 12px}.f:before{content:"";position:absolute;left:0;top:0;width:42%;height:15px;background:var(--gold);border-radius:7px 7px 0 0}.f .t{font-weight:600}
.done{position:absolute;right:8px;top:8px;background:var(--green);color:#fff;border-radius:20px;padding:3px 12px;font-size:16px;font-weight:600}
.pr{position:absolute;left:0;right:0;bottom:0;height:10px;background:#000b}.pr u{display:block;height:10px;background:var(--gold)}
.cell{position:relative}.dot{position:absolute;right:6px;bottom:6px;background:#000c;border-radius:8px;width:40px;height:36px;opacity:0;font-weight:700}
.cover{position:relative}.cell:hover .dot,.dot:focus-visible{opacity:1}@media(hover:none){.dot{opacity:1}}
#menu{position:fixed;z-index:9;background:var(--panel);border-radius:10px;padding:6px;box-shadow:0 8px 30px #000a}#menu button{display:block;padding:10px 16px;width:100%;text-align:left;border-radius:6px}#menu button:hover{background:#38404f}
#foot{position:fixed;right:18px;bottom:14px;background:var(--panel);border-radius:10px;padding:9px 16px;font-size:16px;color:var(--ink);max-width:80vw}
dialog{background:var(--bg);color:var(--ink);border:0;border-radius:14px;padding:28px;width:min(560px,94vw);max-height:92vh;overflow:auto;margin:auto}dialog::backdrop{background:#000b}
dialog h2{font-size:27px;margin-bottom:18px}dialog h3{font-size:21px;margin:22px 0 8px}dialog p{color:var(--dim);margin-bottom:10px}dialog form{display:grid;gap:10px}dialog label{display:grid;gap:5px}
dialog input{background:var(--panel);border-radius:10px;padding:11px 14px;width:100%}dialog .btns{display:flex;flex-wrap:wrap;gap:10px;margin-top:8px}dialog .plain{padding:10px 18px}dialog [role=alert]{color:#ffb4a8;margin:0}dialog ul{padding:0;margin-bottom:8px}dialog li{list-style:none;padding:3px 0}
#set{background:var(--panel);border-radius:10px;padding:10px 16px}
#empty{color:var(--dim);padding:40px 0}#tree-btn{background:var(--panel);border-radius:10px;padding:8px 12px;line-height:0}#tree-btn:hover{background:#38404f}#lib.wide #side{display:none}
@media(max-width:850px){#side{display:none;position:fixed;inset:0 auto 0 0;z-index:8;width:min(350px,88vw)}#lib #side.show{display:block}#main{padding:16px 14px 70px}#grid{grid-template-columns:repeat(auto-fill,minmax(145px,1fr));gap:20px 14px}#q{flex:1}}
#read{position:fixed;inset:0;background:#141414;overflow:hidden;transition:background-color .2s;user-select:none;-webkit-user-select:none;touch-action:none}
#spot{position:absolute;box-shadow:0 0 0 300vmax #000000eb;pointer-events:none}#spot.move{transition:left .28s ease,top .28s ease,width .28s ease,height .28s ease}
#stage{position:absolute;left:0;top:0;transform-origin:0 0;display:flex}#stage.move{transition:transform .28s ease}#stage img{display:block;flex:none}
#top{position:absolute;left:0;right:0;top:0;background:#0e1117f2;display:flex;flex-wrap:wrap;gap:6px;align-items:center;padding:8px 12px;transition:opacity .2s;font-size:17px;z-index:2}#top.off{opacity:0;pointer-events:none}
#top button{padding:8px 13px;border-radius:8px;background:var(--panel)}#top button.on{background:var(--gold);color:var(--on)}#name{flex:1 1 200px;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;padding:0 8px}
#end{position:absolute;inset:0;background:#000b;display:flex;align-items:center;justify-content:center;z-index:3}#end div{background:var(--bg);border-radius:14px;padding:30px;max-width:560px;text-align:center}#end p{margin:0 0 20px;font-size:22px}#end button{margin:5px}.plain{background:var(--panel);border-radius:10px;padding:10px 18px}
@media(prefers-reduced-motion:reduce){*{transition:none!important}}
</style></head><body>
<div id="lib"><nav id="side" aria-label="Folders"></nav><main id="main"><div id="bar"><button id="tree-btn"><svg viewBox="0 0 24 24" width="28" height="28" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><rect x="2.5" y="4.5" width="19" height="15" rx="3.5"/><path d="M7.5 8.5v7"/></svg></button><h1 id="path"></h1><button id="cont" class="gold" hidden></button><input id="q" type="search" placeholder="Search this folder" aria-label="Search this folder"><button id="set">Settings</button></div><div id="grid"></div><p id="empty" hidden></p></main></div>
<div id="read" hidden><div id="stage"></div><div id="spot" hidden></div><div id="top"><button id="back">‹ Library</button><span id="name"></span><span id="num"></span><button data-m="page">Page</button><button data-m="width">Width</button><button data-m="panel">Panels</button><button id="look">Original</button><button id="two">Two pages</button><button id="rtl">Manga</button><button id="full">Full screen</button></div><div id="end" hidden></div></div>
<div id="foot" role="status" hidden></div><div id="menu" hidden></div><dialog id="dlg"></dialog>
<script>
const $=id=>document.getElementById(id),enc=encodeURIComponent
function el(tag,cls,text){const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e}
async function get(u){const r=await fetch(u);const j=await r.json();if(r.status===401)signIn();if(!r.ok)throw Error(j.error||'Something went wrong');return j}
const post=(u,b)=>fetch(u,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(b),keepalive:true})
const up=p=>p.includes('/')?p.slice(0,p.lastIndexOf('/')):'',base=p=>p.slice(p.lastIndexOf('/')+1)
const goFolder=p=>location.hash='#/'+enc(p),goRead=p=>location.hash='#read/'+enc(p)
// Settings and signing in
const dlg=$('dlg');let locked=false
async function send(u,b){const r=await post(u,b),j=await r.json();if(!r.ok)throw Error(j.error||'Something went wrong')}
function field(label,auto){const l=el('label','',label),i=el('input');i.type='password';i.autocomplete=auto;l.append(i);return[l,i]}
function form(parts,go,act,...more){const f=el('form'),err=el('p');err.setAttribute('role','alert');const b=el('button','gold',go),row=el('div','btns');row.append(b,...more);f.append(...parts,err,row)
 f.onsubmit=async e=>{e.preventDefault();b.disabled=true;err.textContent='';try{await act()}catch(x){err.textContent=x.message}b.disabled=false};return f}
function signIn(){if(locked)return;locked=true;const[l,i]=field('Password','current-password')
 dlg.replaceChildren(el('h2','','Comics'),form([l],'Open',async()=>{await send('/api/login',{password:i.value});location.reload()}));if(!dlg.open)dlg.showModal();i.focus()}
dlg.addEventListener('cancel',e=>{if(locked)e.preventDefault()})
async function settings(note){const s=await get('/api/settings'),kids=[el('h2','','Settings')]
 kids.push(el('h3','','Password'));if(note)kids.push(el('p','',note))
 const[cl,cur]=field('Password now','current-password'),[nl,neu]=field('New password','new-password'),[al,again]=field('New password again','new-password')
 const change=async v=>{await send('/api/password',{current:cur.value,new:v});settings(v?'Password set. Every other device will be asked for it once.':'Password removed.')}
 const save=async()=>{if(!neu.value)throw Error('Type a new password first');if(neu.value!==again.value)throw Error("The two new passwords don't match");await change(neu.value)}
 if(s.password){const f=form([cl,nl,al],'Change password',save),rm=el('button','plain','Remove password');rm.type='button';rm.onclick=async()=>{const m=f.querySelector('[role=alert]');m.textContent='';try{if(!cur.value)throw Error('Type the password you have now');await change('')}catch(x){m.textContent=x.message}}
  const out=el('button','plain','Sign out here');out.type='button';out.onclick=async()=>{await send('/api/signout',{});location.reload()};f.lastChild.append(rm,out);kids.push(f)}
 else kids.push(el('p','','None. Anyone on your network can read here. You can add a password if you want one.'),form([nl,al],'Set password',save))
 const ul=el('ul');s.folders.forEach(f=>ul.append(el('li','',f)));kids.push(el('h3','','Folders'),ul,el('p','','Add or remove folders from the books icon in the menu bar of the Mac running Comics Server.'))
 const c=el('button','plain','Close');c.onclick=()=>dlg.close();kids.push(c);dlg.replaceChildren(...kids);if(!dlg.open)dlg.showModal();else dlg.scrollTop=0}
$('set').onclick=()=>settings().catch(()=>{})
let tree={},here='',open=new Set(),scrolls={},shownTotal=-1

// Library
async function loadTree(){tree=await get('/api/tree');drawTree()}
function drawTree(){const s=$('side'),keep=s.scrollTop;s.textContent=''
 const add=(p,d)=>{const n=tree[p];if(!n)return;const r=el('div','row'+(p===here?' on':''));r.style.paddingLeft=d*24+'px'
  const kids=p&&n.folders.length,tw=el('button','tw',kids?(open.has(p)?'▾':'▸'):'');if(kids){tw.setAttribute('aria-label',(open.has(p)?'Close ':'Open ')+base(p));tw.onclick=()=>{open.has(p)?open.delete(p):open.add(p);drawTree()}}else tw.tabIndex=-1
  const g=el('button','go');g.title=base(p)||'Library';g.append(el('b','',base(p)||'Library'),el('i','',n.count));g.onclick=()=>{s.classList.remove('show');column();goFolder(p)};r.append(tw,g);s.append(r)
  if(!p||open.has(p))n.folders.forEach(k=>add(k,p?d+1:0))}
 add('',0);s.scrollTop=keep;const on=s.querySelector('.on');if(on){const a=on.getBoundingClientRect();if(a.top<0||a.bottom>innerHeight)on.scrollIntoView({block:'center'})}}
function picture(path,v,alt){const p=el('span','p');const none=()=>{p.querySelector('img')?.remove();p.prepend(el('span','none',alt))}
 if(path){const i=new Image();i.loading='lazy';i.alt='';i.onerror=none;i.src=`/cover?path=${enc(path)}&v=${v}`;p.append(i)}else none();return p}
function folderTile(f){const b=el('button','c f');b.title=f.name;b.append(picture(f.cover,f.v,'No cover'),el('span','t',f.name),el('small','',f.count+(f.count===1?' comic':' comics')));b.onclick=()=>goFolder(f.path);return b}
function comicTile(c,where){const cell=el('div','cell'),b=el('button','c'),p=picture(c.unreadable?null:c.path,c.v,"This file can't be opened");b.title=c.name
 if(c.finished)p.append(el('span','done','Read'));else if(c.page>0){const r=el('span','pr'),u=el('u');u.style.width=100*(c.page+1)/c.pages+'%';r.append(u);p.append(r)}
 b.append(p,el('span','t',c.name));if(where)b.append(el('small','',base(up(c.path))||'Library'));b.onclick=()=>goRead(c.path)
 const d=el('button','dot','⋯');d.setAttribute('aria-label','More for '+c.name);const m=e=>{e.preventDefault();e.stopPropagation();menu(e,c)};d.onclick=m;cell.oncontextmenu=m;cell.append(b,d);d.style.bottom='auto';d.style.top='6px';d.style.right='auto';d.style.left='6px';return cell}
function menu(e,c){const m=$('menu');m.textContent='';const add=(t,f)=>{const b=el('button','',t);b.onclick=()=>{m.hidden=true;f()};m.append(b)}
 const mark=async r=>{await post('/api/mark',{path:c.path,read:r});refresh()}
 if(!c.finished)add('Mark as read',()=>mark(true));if(c.finished||c.page>0)add('Mark as unread',()=>mark(false))
 m.hidden=false;const r=e.target.getBoundingClientRect(),x=e.clientX||r.left,y=e.clientY||r.bottom;m.style.left=Math.min(x,innerWidth-m.offsetWidth-8)+'px';m.style.top=Math.min(y,innerHeight-m.offsetHeight-8)+'px';m.firstChild.focus()}
addEventListener('click',e=>{if(!$('menu').contains(e.target))$('menu').hidden=true})
let turn=0
async function refresh(){const t=++turn,q=$('q').value.trim(),p=here;let d
 try{d=await get(q?`/api/search?path=${enc(p)}&q=${enc(q)}`:`/api/folder?path=${enc(p)}`)}catch(e){if(t===turn){$('grid').textContent='';say(e.message)}return}
 if(t!==turn)return
 const h=$('path');h.textContent='';let acc='';const parts=p?p.split('/'):[];const crumb=(n,to,last)=>{if(last)h.append(n);else{const b=el('button','',n+' ›');b.onclick=()=>goFolder(to);h.append(b,' ')}}
 crumb('Library','',!parts.length);parts.forEach((n,i)=>{acc=acc?acc+'/'+n:n;crumb(n,acc,i===parts.length-1)});document.title=base(p)||'Library'
 $('grid').replaceChildren(...d.folders.map(folderTile),...d.comics.map(c=>comicTile(c,!!q)))
 const c=d.continue;$('cont').hidden=!c;if(c){$('cont').textContent=c.page>0&&!c.finished?'Continue reading':'Read next';$('cont').title=c.name;$('cont').onclick=()=>goRead(c.path)}
 if(!d.folders.length&&!d.comics.length)say(q?`Nothing called “${q}” in here.`:'No comics here yet.');else if(d.more)say(`${d.more} more not shown. Add a word to narrow it down.`);else $('empty').hidden=true}
function say(t){$('empty').textContent=t;$('empty').hidden=false}
let typing;$('q').oninput=()=>{clearTimeout(typing);typing=setTimeout(refresh,200)}
// The folder column: hidden or not is remembered on a wide screen; on a narrow one it only drops in when asked for.
const narrow=matchMedia('(max-width:850px)')
function column(){const on=narrow.matches?$('side').classList.contains('show'):!$('lib').classList.contains('wide'),b=$('tree-btn');b.title=on?'Hide folders':'Show folders';b.setAttribute('aria-label',b.title);b.setAttribute('aria-expanded',on)}
$('lib').classList.toggle('wide',localStorage.wide==='1');column();narrow.onchange=()=>{$('side').classList.remove('show');column()}
$('main').addEventListener('click',e=>{if(narrow.matches&&$('side').classList.contains('show')&&!$('tree-btn').contains(e.target)){e.stopPropagation();e.preventDefault();$('side').classList.remove('show');column()}},true)
$('tree-btn').onclick=()=>{if(narrow.matches)$('side').classList.toggle('show');else localStorage.wide=$('lib').classList.toggle('wide')?'1':'0';column();drawTree()}
async function poll(){try{const s=await get('/api/status'),f=$('foot');let m=''
 if(s.noFolder)m='Add a comics folder from the menu-bar icon.'
 else if(s.offline.length)m=`${s.offline.map(f=>'“'+f+'”').join(' and ')} ${s.offline.length>1?"aren't":"isn't"} connected. Connect the drive and this will catch up.`
 else if(s.scanning&&!s.total)m='Looking through your folders…'
 else if(s.total>s.covered+s.unreadable)m=`Preparing covers: ${(s.covered+s.unreadable).toLocaleString()} of ${s.total.toLocaleString()}`
 f.textContent=m;f.hidden=!m||!$('read').hidden
 if(s.total!=null&&s.total!==shownTotal){const first=shownTotal<0;shownTotal=s.total;if(!first&&$('read').hidden){await loadTree();refresh()}}}
 catch{$('foot').textContent=locked?'':'The comic server is not running.';$('foot').hidden=locked||!$('read').hidden}
 setTimeout(poll,4000)}

// Reader
let B=null,n=0,mode=localStorage.mode||'page',two=localStorage.two==='1',rtl=false,cam={s:1,x:0,y:0},size=[0,0],panels=null,pi=0,shown=[],load=0
const cache=new Map()
const src=i=>`/page?path=${enc(B.path)}&n=${i}&v=${B.v}`+(look?'&look='+look:'')
// Looks are kept for each folder, like the reading direction.
const looks=['Original','Clean','Vivid','Smooth'];let look=0
async function nextLook(){if(!B||!shown.length)return;look=(look+1)%4;localStorage['look:'+up(B.path)]=look;bar();const t=load,b=B,k=look
 try{const ims=await Promise.all(shown.map(fetchPage));if(t!==load||b!==B||k!==look)return;const on=[...$('stage').children];if(rtl)on.reverse();on.forEach((c,i)=>c.src=ims[i].src);paper(ims)}catch{}}
function fetchPage(i){const k=src(i);if(!cache.has(k)){const im=new Image();im.src=k;cache.set(k,im.decode().then(()=>im));cache.get(k).catch(()=>cache.delete(k));if(cache.size>10)cache.delete(cache.keys().next().value)}return cache.get(k)}
async function openComic(path){const t=++load;$('lib').hidden=true;$('foot').hidden=true;$('read').hidden=false;$('end').hidden=true;$('stage').textContent='';shown=[];$('spot').hidden=true;$('name').textContent=base(path);$('num').textContent='Opening…';bar()
 let b;try{b=await get('/api/comic?path='+enc(path))}catch(e){if(t===load)$('num').textContent="Can't open this comic: "+e.message;return}
 if(t!==load)return;B=b;cache.clear();rtl=localStorage['rtl:'+up(path)]==='1';look=+localStorage['look:'+up(path)]||0;n=B.finished&&B.page>=B.pages-1?0:Math.min(B.page||0,B.pages-1);document.title=B.name;bar();await show(false)}
const wide=im=>im.naturalWidth>im.naturalHeight
async function show(last){const t=++load,b=B;let ims
 $('num').textContent=`Page ${n+1} / ${B.pages}`
 try{ims=[await fetchPage(n)];if(two&&mode!=='panel'&&n>0&&!wide(ims[0])&&n+1<B.pages){const x=await fetchPage(n+1);if(!wide(x))ims.push(x)}}
 catch{if(t===load){$('stage').textContent='';$('spot').hidden=true;shown=[n];$('num').textContent=`Page ${n+1} / ${B.pages} is damaged`}return}
 if(t!==load||b!==B)return
 shown=ims.map((_,i)=>n+i);const H=Math.max(...ims.map(i=>i.naturalHeight));let W=0
 const copies=ims.map(i=>{const c=i.cloneNode();c.alt='';const w=i.naturalWidth*H/i.naturalHeight;c.style.width=w+'px';c.style.height=H+'px';W+=w;return c});if(rtl)copies.reverse()
 $('stage').className='';$('stage').replaceChildren(...copies);size=[W,H];paper(ims)
 $('num').textContent=`Page ${shown.map(i=>i+1).join('–')} / ${B.pages}`
 panels=null;pi=0;fit(false,last);post('/api/progress',{path:B.path,page:shown[shown.length-1],pages:B.pages})
 if(mode==='panel'){try{const p=await get(`/api/panels?path=${enc(B.path)}&n=${n}&rtl=${rtl?1:0}`);if(t!==load)return;panels=p;pi=last?Math.max(0,p.length-1):0;fit(true)}catch{}}
 for(const i of [n+shown.length,n+shown.length+1,n-1])if(i>=0&&i<b.pages&&b===B)fetchPage(i).catch(()=>{})}
// Carry the page's own border colour on around it; same rule as BackgroundSampler in the Comic app.
function paper(ims){try{const e=[],w=100;for(const im of ims){const h=Math.max(8,w*im.naturalHeight/im.naturalWidth|0),c=el('canvas');c.width=w;c.height=h;const x=c.getContext('2d',{willReadFrequently:true});x.drawImage(im,0,0,w,h);const d=x.getImageData(0,0,w,h).data
  for(let i=0;i<w*h;i++){const cx=i%w,cy=i/w|0;if(cx<2||cx>=w-2||cy<2||cy>=h-2)e.push([d[i*4],d[i*4+1],d[i*4+2]])}}
 const bins={};let top=0,most=0;for(const p of e){const k=(p[0]>>4)*256+(p[1]>>4)*16+(p[2]>>4);bins[k]=(bins[k]||0)+1;if(bins[k]>most){most=bins[k];top=k}}
 const t=[top>>8,top>>4&15,top&15].map(v=>v*16+8),near=e.filter(p=>p.every((v,i)=>Math.abs(v-t[i])<24)),m=[0,1,2].map(i=>near.reduce((a,p)=>a+p[i],0)/near.length)
 const share=near.length/e.length,light=(.299*m[0]+.587*m[1]+.114*m[2])/255,sum=p=>p[0]+p[1]+p[2]
 const c=share>=.8||(share>=.25&&(light<.12||light>.75))?m.map(Math.round):e.filter(p=>sum(p)>540).length>e.filter(p=>sum(p)<225).length?[255,255,255]:[0,0,0]
 $('read').style.backgroundColor=`rgb(${c})`}catch{}}
function put(anim){$('stage').classList.toggle('move',!!anim);$('stage').style.transform=`translate(${cam.x}px,${cam.y}px) scale(${cam.s})`
 // Darken everything but the panel being read. Same timing as the stage, so they move as one.
 const o=$('spot'),on=mode==='panel'&&panels&&panels.length>1;if(on){const[x,y,w,h]=panels[pi],W=size[0]*cam.s,H=size[1]*cam.s;o.classList.toggle('move',!!anim&&!o.hidden);o.style.cssText=`left:${cam.x+x*W-4}px;top:${cam.y+y*H-4}px;width:${w*W+8}px;height:${h*H+8}px`}o.hidden=!on}
function clamp(){const w=size[0]*cam.s,h=size[1]*cam.s;cam.x=w<=innerWidth?(innerWidth-w)/2:Math.min(0,Math.max(innerWidth-w,cam.x));cam.y=h<=innerHeight?(innerHeight-h)/2:Math.min(0,Math.max(innerHeight-h,cam.y))}
function fit(anim,last){const[W,H]=size;if(!W)return
 if(mode==='panel'&&panels&&panels.length>1){const[x,y,w,h]=panels[pi],s=Math.min(innerWidth*.96/(w*W),innerHeight*.94/(h*H));cam={s,x:innerWidth/2-(x+w/2)*W*s,y:innerHeight/2-(y+h/2)*H*s}}
 else if(mode==='width'){cam={s:innerWidth/W,x:0,y:last?-1e9:0};clamp()}else{cam={s:Math.min(innerWidth/W,innerHeight/H),x:0,y:0};clamp()}put(anim)}
function step(d){if(!$('end').hidden){if(d>0)$('end').querySelector('.gold')?.click();else $('end').hidden=true;return}
 if(!B||!shown.length)return
 if(mode==='panel'&&panels&&panels.length>1&&panels[pi+d]){pi+=d;return fit(true)}
 if(mode==='width'){const lo=Math.min(0,innerHeight-size[1]*cam.s);if(d>0&&cam.y>lo+2||d<0&&cam.y<-2){cam.y-=d*innerHeight*.85;clamp();return put(true)}}
 page(d,true)}
function page(d,last){const to=d>0?n+Math.max(1,shown.length):n-(two&&mode!=='panel'&&n>2?2:1);if(to<0)return;if(to>=B.pages)return finish();n=to;show(last&&d<0)}
function finish(){const e=$('end'),d=el('div');e.textContent='';d.append(el('p','',B.next?'Next: '+B.next.name:'That was the last comic in this folder.'))
 if(B.next){const g=el('button','gold','Read next');g.onclick=()=>{location.replace('#read/'+enc(B.next.path))};d.append(g)}
 const b=el('button',B.next?'plain':'gold','Back to library');b.onclick=leave;d.append(b);e.append(d);e.hidden=false}
function leave(){goFolder(B?up(B.path):here)}
let hide;function bar(){$('top').classList.remove('off');$('read').style.cursor='';clearTimeout(hide);hide=setTimeout(()=>{if(!$('top').matches(':hover,:focus-within')&&shown.length){$('top').classList.add('off');$('read').style.cursor='none'}},2500)
 document.querySelectorAll('[data-m]').forEach(b=>{b.classList.toggle('on',b.dataset.m===mode);b.setAttribute('aria-pressed',b.dataset.m===mode)});$('look').textContent=looks[look];$('look').classList.toggle('on',look>0);$('two').classList.toggle('on',two);$('rtl').classList.toggle('on',rtl)}
function setMode(m){mode=localStorage.mode=m;bar();if(B)show()}
const toggleTwo=()=>{two=!two;localStorage.two=two?'1':'0';bar();if(B)show()},toggleRtl=()=>{if(!B)return;rtl=!rtl;localStorage['rtl:'+up(B.path)]=rtl?'1':'0';bar();show()}
const full=()=>document.fullscreenElement?document.exitFullscreen():$('read').requestFullscreen?.()
document.querySelectorAll('[data-m]').forEach(b=>b.onclick=()=>{b.blur();setMode(b.dataset.m)})
$('look').onclick=e=>{e.target.blur();nextLook()};$('two').onclick=e=>{e.target.blur();toggleTwo()};$('rtl').onclick=e=>{e.target.blur();toggleRtl()};$('full').onclick=e=>{e.target.blur();full()};$('back').onclick=leave
$('read').addEventListener('pointermove',e=>{if(e.pointerType==='mouse')bar()})
let drag=null,moved=false,pinch=null;const fingers=new Map()
const least=()=>Math.min(innerWidth/size[0],innerHeight/size[1])
function zoom(s,x,y){s=Math.max(least(),Math.min(6,s));const k=s/cam.s;cam={s,x:x-(x-cam.x)*k,y:y-(y-cam.y)*k}}
const pair=()=>{const[a,b]=[...fingers.values()];return{d:Math.hypot(a[0]-b[0],a[1]-b[1]),x:(a[0]+b[0])/2,y:(a[1]+b[1])/2}}
if(!document.documentElement.requestFullscreen)$('full').hidden=true
$('read').onpointerdown=e=>{if(e.button||e.target.closest('#top,#end'))return;fingers.set(e.pointerId,[e.clientX,e.clientY]);try{$('read').setPointerCapture(e.pointerId)}catch{}
 if(fingers.size===2){pinch=pair();drag=null;moved=true;return}if(fingers.size>2)return;drag=[e.clientX,e.clientY,cam.x,cam.y];moved=false}
$('read').onpointermove=e=>{if(fingers.has(e.pointerId))fingers.set(e.pointerId,[e.clientX,e.clientY])
 if(pinch){if(fingers.size<2||!shown.length)return;const p=pair();zoom(cam.s*p.d/pinch.d,p.x,p.y);cam.x+=p.x-pinch.x;cam.y+=p.y-pinch.y;clamp();pinch=p;return put()}
 if(!drag)return;const x=e.clientX-drag[0],y=e.clientY-drag[1];if(Math.hypot(x,y)>8)moved=true;if(moved){cam.x=drag[2]+x;cam.y=drag[3]+y;clamp();put()}}
$('read').onpointerup=e=>{fingers.delete(e.pointerId);if(pinch){if(!fingers.size)pinch=null;return}if(!drag)return;const x=e.clientX-drag[0];const wideOpen=size[0]*cam.s>innerWidth+4;drag=null
 if(!moved){// By touch, the sides turn pages and the middle brings the buttons up or puts them away.
  if(e.pointerType!=='mouse'){const x=e.clientX/innerWidth;if($('end').hidden&&(e.clientY<70||x>.3&&x<.7))return $('top').classList.contains('off')?bar():$('top').classList.add('off');return step((x<.5)!==rtl?-1:1)}
  step((e.clientX<innerWidth*.25)!==rtl?-1:1)}else if(e.pointerType!=='mouse'&&!wideOpen&&Math.abs(x)>60)step((x<0)!==rtl?1:-1)}
$('read').onpointercancel=e=>{fingers.delete(e.pointerId);drag=null;if(!fingers.size)pinch=null}
let wheel=0;$('read').addEventListener('wheel',e=>{e.preventDefault();if(!shown.length)return
 if(e.ctrlKey||e.metaKey){zoom(cam.s*Math.exp(-e.deltaY*.008),e.clientX,e.clientY);clamp();return put()}
 const y=cam.y;cam.x-=e.deltaX;cam.y-=e.deltaY;clamp();put()
 if(cam.y===y&&Math.abs(e.deltaY)>4&&Date.now()-wheel>450){wheel=Date.now();page(Math.sign(e.deltaY),true)}else if(cam.y!==y)wheel=Date.now()},{passive:false})
addEventListener('resize',()=>{if(!$('read').hidden)fit()})
addEventListener('keydown',e=>{if(dlg.open)return;if(e.key==='Escape'&&!$('menu').hidden){$('menu').hidden=true;return}
 if($('read').hidden){if(e.key==='/'&&e.target!==$('q')){e.preventDefault();$('q').focus()}return}
 if(e.metaKey||e.ctrlKey||e.altKey)return;if(e.target.closest?.('button')&&(e.key==='Enter'||e.key===' '))return
 const k=e.key,f={ArrowRight:()=>step(rtl?-1:1),ArrowLeft:()=>step(rtl?1:-1),ArrowDown:()=>step(1),ArrowUp:()=>step(-1),PageDown:()=>step(1),PageUp:()=>step(-1),Enter:()=>step(1),' ':()=>step(e.shiftKey?-1:1),'.':()=>page(1),',':()=>page(-1),Home:()=>{n=0;show()},End:()=>{n=B.pages-1;show()},1:()=>setMode('page'),2:()=>setMode('width'),3:()=>setMode('panel'),c:nextLook,d:toggleTwo,m:toggleRtl,f:full,Escape:leave}[k.length===1?k.toLowerCase():k]
 if(f){e.preventDefault();if(B||k==='Escape')f()}})

function route(){const h=location.hash;if($('read').hidden)scrolls[here]=scrollY
 if(h.startsWith('#read/'))return openComic(decodeURIComponent(h.slice(6)))
 load++;B=null;$('read').hidden=true;$('lib').hidden=false;if(document.fullscreenElement)document.exitFullscreen()
 const p=h.startsWith('#/')?decodeURIComponent(h.slice(2)):'';if(p!==here)$('q').value='';here=p;for(let a=p;a;a=up(a))open.add(a)
 drawTree();refresh().then(()=>scrollTo(0,scrolls[p]||0))}
addEventListener('hashchange',route)
loadTree().catch(()=>{}).then(route).then(poll)
</script></body></html>
"""#
