'use strict'
const $=id=>document.getElementById(id),{invoke}=window.__TAURI__.core,{listen}=window.__TAURI__.event
const call=(what,given={})=>invoke('call',{what,with:given})
const el=(tag,text)=>{const e=document.createElement(tag);e.textContent=text;return e}
const views={page:'Whole page',width:'Full width',panel:'Panel by panel'},looks=['Original','Clean','Vivid','Smooth']

// What is remembered: the view and bar for everything, the look and reading direction for each folder.
let prefs={}
const pref=(key,value)=>{prefs[key]=value;call('pref',{key,value})}

// B: the open comic. n: its page. shown: pages on screen, two in the two-page view. load: counts requests, so late answers are dropped.
let B=null,beside=null,n=0,shown=[],load=0,mode='page',two=false,plain=false,rtl=false,look=0
let cam={s:1,x:0,y:0},base=1,size=[0,0],panels=null,pi=0
const barHeight=()=>$('bar').hidden?0:$('bar').offsetHeight
const vw=()=>innerWidth,vh=()=>innerHeight-barHeight()

let saying;function say(text){$('say').textContent=text;$('say').hidden=false;clearTimeout(saying);saying=setTimeout(()=>$('say').hidden=true,3500)}

// Pages
const cache=new Map()
function picture(i){const b=B,k=`${b.id}|${i}|${look}`
 let p=cache.get(k);cache.delete(k)
 if(!p){p=call('page',{id:b.id,n:i,look}).then(d=>{const im=new Image(),url=URL.createObjectURL(new Blob([d]));im.alt='';im.src=url;return im.decode().then(()=>im,e=>{URL.revokeObjectURL(url);throw e})});p.catch(()=>cache.get(k)===p&&cache.delete(k))}
 cache.set(k,p)
 while(cache.size>10){const[old,q]=cache.entries().next().value;cache.delete(old);q.then(im=>URL.revokeObjectURL(im.src),()=>{})}
 return p}
const wide=im=>im.naturalWidth>im.naturalHeight

async function open(path){const t=++load;closeMenu();$('end').hidden=true;$('say').hidden=true;if(B)$('where').textContent='Opening…'
 let b;try{b=await call('open',{path})}catch(e){if(t===load){say("Can't open this comic: "+e);if(B)where();else start()}return}
 if(t!==load)return
 B=b;beside=null;cache.clear();n=b.page;shown=[];rtl=prefs['rtl:'+b.folder]==='1';look=+prefs['look:'+b.folder]||0
 $('start').hidden=true;$('read').hidden=false;$('bar').hidden=prefs.bar==='0';$('stage').replaceChildren();$('spot').hidden=true;$('name').textContent=b.name
 call('beside',{path}).then(x=>{if(B===b)beside=x},()=>{})
 await show()}

async function show(last){const t=++load,b=B;let ims;$('end').hidden=true
 try{ims=[await picture(n)];if(two&&mode!=='panel'&&n>0&&!wide(ims[0])&&n+1<b.pages){const x=await picture(n+1).catch(()=>null);if(x&&!wide(x))ims.push(x)}}
 catch{if(t!==load)return;$('stage').replaceChildren();$('spot').hidden=true;shown=[n];size=[0,0];return where(true)}
 if(t!==load)return
 shown=ims.map((_,i)=>n+i);panels=null;pi=0;stage(ims);fit(false,last);where();save()
 if(mode==='panel'){try{const p=await call('panels',{id:b.id,n,rtl});if(t!==load)return;panels=p;pi=last?Math.max(0,p.length-1):0;fit(true);where()}catch{}}
 for(const i of[n+shown.length,n+shown.length+1,n-1])if(i>=0&&i<b.pages&&t===load)picture(i).catch(()=>{})}

let ratios=[]
function stage(ims){const H=Math.max(...ims.map(i=>i.naturalHeight));ratios=ims.map(i=>i.naturalWidth/i.naturalHeight);size=[ratios.reduce((a,r)=>a+r*H,0),H]
 if(rtl){ims=[...ims].reverse();ratios.reverse()}$('stage').replaceChildren(...ims);paper(ims)}

// One save at a time, and only the newest place matters.
let saving=false,unsaved=null
async function save(){unsaved={id:B.id,page:shown[shown.length-1]};if(saving)return;saving=true;while(unsaved){const p=unsaved;unsaved=null;await call('progress',p).catch(()=>{})}saving=false}

function where(damaged){if(!B)return;const p=[`Page ${shown.map(i=>i+1).join('–')} of ${B.pages}`]
 if(damaged)p.push('This page is damaged')
 else p.push(mode==='panel'&&panels&&panels.length>1?`Panel ${pi+1} of ${panels.length}`:views[mode])
 if(look)p.push(looks[look]);if(two&&mode!=='panel')p.push('Two pages');if(rtl)p.push('Manga')
 $('where').textContent=p.join(' · ');invoke('title',{text:`${B.name} — ${n+1}/${B.pages}`})}

// Carry the page's own border colour on around it; same rule as the Mac app and the server.
function paper(ims){if(plain)return $('read').style.backgroundColor=''
 const e=[],w=100;for(const im of ims){const h=Math.max(8,w*im.naturalHeight/im.naturalWidth|0),c=el('canvas','');c.width=w;c.height=h;const x=c.getContext('2d',{willReadFrequently:true});x.drawImage(im,0,0,w,h);const d=x.getImageData(0,0,w,h).data
  for(let i=0;i<w*h;i++){const cx=i%w,cy=i/w|0;if(cx<2||cx>=w-2||cy<2||cy>=h-2)e.push([d[i*4],d[i*4+1],d[i*4+2]])}}
 const bins={};let top=0,most=0;for(const p of e){const k=(p[0]>>4)*256+(p[1]>>4)*16+(p[2]>>4);bins[k]=(bins[k]||0)+1;if(bins[k]>most){most=bins[k];top=k}}
 const t=[top>>8,top>>4&15,top&15].map(v=>v*16+8),near=e.filter(p=>p.every((v,i)=>Math.abs(v-t[i])<24)),m=[0,1,2].map(i=>near.reduce((a,p)=>a+p[i],0)/near.length)
 const share=near.length/e.length,light=(.299*m[0]+.587*m[1]+.114*m[2])/255,sum=p=>p[0]+p[1]+p[2]
 const c=share>=.8||(share>=.25&&(light<.12||light>.75))?m.map(Math.round):e.filter(p=>sum(p)>540).length>e.filter(p=>sum(p)<225).length?[255,255,255]:[0,0,0]
 $('read').style.backgroundColor=`rgb(${c})`}

// Where the page sits. It moves by scaling, then is laid out at its real size once it rests, which draws it sharper.
let resting;function lay(){base=cam.s;const h=size[1]*base;[...$('stage').children].forEach((im,i)=>{im.style.height=h+'px';im.style.width=ratios[i]*h+'px'})}
function put(anim){const s=$('stage');clearTimeout(resting);if(!anim)lay();else resting=setTimeout(()=>{s.classList.remove('move');lay();place()},320)
 s.classList.toggle('move',!!anim);place()
 const o=$('spot'),on=mode==='panel'&&panels&&panels.length>1
 if(on){const[x,y,w,h]=panels[pi],W=size[0]*cam.s,H=size[1]*cam.s;o.classList.toggle('move',!!anim&&!o.hidden);Object.assign(o.style,{left:cam.x+x*W-4+'px',top:cam.y+y*H-4+'px',width:w*W+8+'px',height:h*H+8+'px'})}
 o.hidden=!on}
function place(){$('stage').style.transform=`translate(${Math.round(cam.x)}px,${Math.round(cam.y)}px) scale(${cam.s/base})`}
function clamp(){const w=size[0]*cam.s,h=size[1]*cam.s;cam.x=w<=vw()?(vw()-w)/2:Math.min(0,Math.max(vw()-w,cam.x));cam.y=h<=vh()?(vh()-h)/2:Math.min(0,Math.max(vh()-h,cam.y))}
function fit(anim,last){const[W,H]=size;if(!W)return
 if(mode==='panel'&&panels&&panels.length>1){const[x,y,w,h]=panels[pi],s=Math.min(vw()*.96/(w*W),vh()*.94/(h*H));cam={s,x:vw()/2-(x+w/2)*W*s,y:vh()/2-(y+h/2)*H*s}}
 else if(mode==='width'){cam={s:vw()/W,x:0,y:last?-1e9:0};clamp()}else{cam={s:Math.min(vw()/W,vh()/H),x:0,y:0};clamp()}put(anim)}
const least=()=>Math.min(vw()/size[0],vh()/size[1])
function zoom(s,x,y,anim){if(!size[0])return;s=Math.max(least(),Math.min(6,s));const k=s/cam.s;cam={s,x:x-(x-cam.x)*k,y:y-(y-cam.y)*k};clamp();put(anim)}

// Turning pages
function step(d){if(!$('end').hidden){if(d>0&&beside?.next)open(beside.next.path);else $('end').hidden=true;return}
 if(!B||!shown.length)return
 if(mode==='panel'&&panels&&panels.length>1&&panels[pi+d]){pi+=d;fit(true);return where()}
 if(mode==='width'){const lo=Math.min(0,vh()-size[1]*cam.s);if(d>0&&cam.y>lo+2||d<0&&cam.y<-2){cam.y-=d*vh()*.85;clamp();return put(true)}}
 page(d,true)}
function page(d,last){if(!B||!shown.length)return;const to=d>0?n+Math.max(1,shown.length):n-(two&&mode!=='panel'&&n>2?2:1);if(to<0)return;if(to>=B.pages)return finish();n=to;show(last&&d<0)}
function finish(){const e=$('end'),next=beside?.next;e.querySelector('p').textContent=next?'Next: '+next.name:'That was the last comic in this folder.';e.querySelector('.gold').hidden=!next;e.hidden=false}
function other(which){if(!B)return;const o=beside?.[which];if(o)return open(o.path);say(!beside?'Still looking in the folder…':which==='next'?'This is the last comic in its folder':'This is the first comic in its folder')}

// Commands
async function pick(folder=false){closeMenu();const p=await invoke('pick',{folder,from:B?.folder||prefs.folder||null});if(p)open(p)}
function setMode(m){mode=m;pref('mode',m);if(B)show()}
async function nextLook(){if(!B)return;look=(look+1)%4;pref('look:'+B.folder,String(look));where()
 const t=load,k=look;try{const ims=await Promise.all(shown.map(picture));if(t===load&&k===look){stage(ims);lay();place()}}catch{}}
function toggleTwo(){two=!two;pref('two',two?'1':'0');if(B)show()}
function toggleRtl(){if(!B)return;rtl=!rtl;pref('rtl:'+B.folder,rtl?'1':'0');show()}
function togglePaper(){plain=!plain;pref('plain',plain?'1':'0');if(B)paper([...$('stage').children])}
function toggleBar(){$('bar').hidden=!$('bar').hidden;pref('bar',$('bar').hidden?'0':'1');fit();if($('bar').hidden)say('Press S to bring the bar back, or right-click for the menu')}
function goTo(){if(!B)return;const i=$('page');i.max=B.pages;i.value=n+1;$('goto').returnValue='';$('goto').showModal();i.select()}
$('goto').onclose=()=>{const v=parseInt($('page').value);if($('goto').returnValue==='go'&&B&&v){n=Math.min(B.pages,Math.max(1,v))-1;show()}}
const keys=()=>$('keys').showModal(),full=()=>invoke('full',{leave:false})
async function escape(){if(!$('end').hidden)return $('end').hidden=true;if(await invoke('full',{leave:true}))return;start()}

async function start(){load++;B=null;shown=[];cache.clear();closeMenu();for(const i of['read','bar','end'])$(i).hidden=true;$('stage').replaceChildren();$('start').hidden=false;invoke('title',{text:'Comic'})
 const all=await call('recent').catch(()=>[]);$('recent').hidden=!all.length
 $('list').replaceChildren(...all.map(c=>{const b=el('button','');b.append(el('span',c.name),el('em',c.finished?'Read':`Page ${c.page+1} of ${c.pages}`));b.onclick=()=>open(c.path);return b}))}

// Menu
function closeMenu(){$('menu').hidden=true;$('menu-btn').setAttribute('aria-expanded',false)}
const entries=()=>[['Open comic…','O',()=>pick()],['Open folder of pictures…','',()=>pick(true)],['Next comic','N',()=>other('next'),{off:!beside?.next}],['Previous comic','P',()=>other('prev'),{off:!beside?.prev}],0,
 ...Object.entries(views).map(([m,name],i)=>[name,String(i+1),()=>setMode(m),{on:mode===m}]),0,
 ['Look: '+looks[look],'C',nextLook,{stay:true}],['Two pages'+(two?' ✓':''),'D',toggleTwo,{stay:true}],['Manga, right to left'+(rtl?' ✓':''),'M',toggleRtl,{stay:true}],['Go to page…','G',goTo],0,
 ['Full screen','F',full],[$('bar').hidden?'Show the bar':'Hide this bar','S',toggleBar]]
function openMenu(at){const m=$('menu');m.replaceChildren(...entries().map(x=>{if(!x)return document.createElement('hr');const[name,key,run,o={}]=x,b=el('button','');b.setAttribute('role','menuitem');b.append(el('span',name),el('kbd',key));b.disabled=!!o.off;b.classList.toggle('on',!!o.on)
  b.onclick=()=>{if(!o.stay)closeMenu();run();if(o.stay){const i=[...m.children].indexOf(b);openMenu(at);m.children[i].focus()}};return b}))
 m.hidden=false;$('menu-btn').setAttribute('aria-expanded',true)
 Object.assign(m.style,at?{left:Math.max(0,Math.min(at[0],innerWidth-m.offsetWidth-8))+'px',top:Math.max(8,Math.min(at[1],innerHeight-m.offsetHeight-8))+'px',bottom:'auto'}:{left:'',top:'',bottom:''})}
$('menu-btn').onclick=()=>$('menu').hidden?openMenu():closeMenu()
$('keys-btn').onclick=keys
addEventListener('pointerdown',e=>{if(!$('menu').hidden&&!e.target.closest('#menu,#menu-btn')){closeMenu();e.stopPropagation();e.preventDefault()}},true)
addEventListener('contextmenu',e=>{e.preventDefault();if(B&&!e.target.closest('dialog,#end'))openMenu([e.clientX,e.clientY])})
$('open').onclick=()=>pick()
$('end').querySelector('.gold').onclick=()=>step(1);$('end').querySelector('.plain').onclick=()=>$('end').hidden=true

// Mouse
let drag=null,moved=false
$('read').onpointerdown=e=>{if(e.button)return;drag=[e.clientX,e.clientY,cam.x,cam.y];moved=false;$('read').setPointerCapture(e.pointerId)}
$('read').onpointermove=e=>{if(!drag||!size[0])return;const x=e.clientX-drag[0],y=e.clientY-drag[1];if(Math.hypot(x,y)>8)moved=true;if(moved){cam.x=drag[2]+x;cam.y=drag[3]+y;clamp();put()}}
$('read').onpointerup=e=>{if(!drag)return;drag=null;if(!moved)step((e.clientX<vw()*.25)!==rtl?-1:1)}
$('read').onpointercancel=()=>drag=null
let wheel=0;$('read').addEventListener('wheel',e=>{e.preventDefault();if(!shown.length)return
 if(e.ctrlKey||e.metaKey)return zoom(cam.s*Math.exp(-Math.max(-60,Math.min(60,e.deltaY))*.004),e.clientX,e.clientY)
 const y=cam.y;cam.x-=e.deltaX;cam.y-=e.deltaY;clamp();put()
 // At the edge the wheel turns the page, but never runs on into the next comic.
 if(cam.y===y&&Math.abs(e.deltaY)>4&&Date.now()-wheel>450){wheel=Date.now();const d=Math.sign(e.deltaY);if(d<0||n+shown.length<B.pages)page(d,true)}else if(cam.y!==y)wheel=Date.now()},{passive:false})
let sized;addEventListener('resize',()=>{if(B){fit();clearTimeout(sized);sized=setTimeout(()=>B&&fit(),150)}})

// Keys
const help=[['→ ↓ Space','Next page or panel'],['← ↑','Back'],['. and ,','Next and previous page'],['1  2  3','Whole page, full width, panel by panel'],['C','Look: Original, Clean, Vivid, Smooth'],['D','Two pages'],['M','Manga, right to left'],['G','Go to page'],['N  P','Next and previous comic'],['+  −  0','Bigger, smaller, back to normal'],['F','Full screen'],['S','Hide or show the bar'],['B','Page colour around the page, or plain'],['O','Open a comic'],['Esc','Leave full screen, then the comic']]
document.querySelector('#keys dl').append(...help.flatMap(([k,t])=>[el('dt',k),el('dd',t)]))
addEventListener('keydown',e=>{if(document.querySelector('dialog[open]')||e.ctrlKey||e.metaKey||e.altKey)return
 const k=e.key.length===1?e.key.toLowerCase():e.key,button=e.target.closest?.('button')
 if(!$('menu').hidden){if(k==='Escape'){e.preventDefault();return closeMenu()}
  if(k==='ArrowDown'||k==='ArrowUp'){e.preventDefault();const all=[...$('menu').querySelectorAll('button:not(:disabled)')],i=all.indexOf(document.activeElement);return all[i<0?(k==='ArrowDown'?0:all.length-1):(i+(k==='ArrowDown'?1:-1)+all.length)%all.length].focus()}}
 if(button&&(k==='Enter'||k===' '))return
 const always={o:pick.bind(null,false),f:full,'?':keys,'/':keys}
 const reading={ArrowRight:()=>step(rtl?-1:1),ArrowLeft:()=>step(rtl?1:-1),ArrowDown:()=>step(1),ArrowUp:()=>step(-1),PageDown:()=>step(1),PageUp:()=>step(-1),Enter:()=>step(1),' ':()=>step(e.shiftKey?-1:1),'.':()=>page(1),',':()=>page(-1),
  Home:()=>{n=0;show()},End:()=>{n=B.pages-1;show()},1:()=>setMode('page'),2:()=>setMode('width'),3:()=>setMode('panel'),c:nextLook,d:toggleTwo,m:toggleRtl,g:goTo,n:()=>other('next'),p:()=>other('prev'),s:toggleBar,b:togglePaper,
  '+':()=>zoom(cam.s*1.25,vw()/2,vh()/2,true),'=':()=>zoom(cam.s*1.25,vw()/2,vh()/2,true),'-':()=>zoom(cam.s/1.25,vw()/2,vh()/2,true),0:()=>fit(true),Escape:escape}
 const f=always[k]||B&&reading[k]||(k==='Escape'?()=>invoke('full',{leave:true}):null);if(!f)return
 e.preventDefault();closeMenu();if(button)button.blur();f()})

// Files dropped on the window
listen('tauri://drag-enter',()=>$('drop').hidden=false);listen('tauri://drag-leave',()=>$('drop').hidden=true)
listen('tauri://drag-drop',e=>{$('drop').hidden=true;const p=e.payload?.paths?.[0];if(p)open(p)})

call('start').then(s=>{prefs=s.prefs;mode=views[prefs.mode]?prefs.mode:'page';two=prefs.two==='1';plain=prefs.plain==='1';return s.open?open(s.open):start()})
