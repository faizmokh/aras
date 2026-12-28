const variant=document.body.className
const simple=['mac','outline','tour'].includes(variant)
const designs={
 index:['Alpine','Think in <em>layers.</em>','Aras is a Mac outliner for notes, tasks, and ideas. Zoom in on one thought or see how it all fits together.'],
 paper:['Notebook','Every idea<br> has <em>room.</em>','A quiet outliner for Mac. Start with a sentence, tuck notes underneath, and turn the next step into a task.'],
 keys:['Keyboard','Stay on the<br><em>keyboard.</em>','Outline a project, set a due date, and pull up today’s tasks in Aras. A native Mac outliner built for your fingertips.'],
 mac:['Mac','An outliner for Mac<span>.</span>','Keep notes, tasks, and ideas in one outline.'],
 outline:['Outline','Aras','A simple outliner for Mac. Try it right here.'],
 tour:['Tour','One outline. <br>Three views.','']
}
const shortcuts=[
 ['Nest a row','Tab'],['Add a note','⇧ Return'],['Complete a task','⌘ Return'],['Show Today','⌘ T'],['Search your outline','⌘ K'],['Move a branch','⇧ ⌘ M']
]
const faq=[
 ['What can I keep in Aras?', 'Notes, lists, and tasks can live side by side. Add a note beneath any row with Shift–Return, or type [] followed by a space to start a task.'],
 ['How do due dates work?', 'Type @fri, @tomorrow, or @+3d in a task and press Space. Open Today to see what’s due and what’s overdue.'],
 ['Can I bring in an existing list?', 'Paste a list and each line becomes a row. You can also import an outline with Shift–Command–I and export with Shift–Command–E.'],
 ['Can I recover earlier work?', 'Aras creates backups as you work. Open the File menu and choose a backup to restore.']
]
const [name,title,intro]=designs[variant]
const brand='<a class="brand" href="#top"><img src="icon.png" alt="">Aras</a>'
document.body.innerHTML=`
<main id="top">
<section class="hero">
${variant==='index'?'<canvas aria-hidden="true"></canvas>':''}
<header>${brand}
<nav><a href="#demo">Demo</a><a href="#shortcuts">Shortcuts</a><a href="#faq">FAQ</a></nav>
<label class="variants"><select aria-label="Marketing page variant">${Object.entries(designs).map(([slug,[label]],i)=>`<option value="${slug}" ${variant===slug?'selected':''}>${'ABCDEF'[i]} · ${label}</option>`).join('')}</select></label>
</header>
<div class="stage">
<div class="copy">
${variant==='paper'?'<small>01 &nbsp; / &nbsp; Aras for Mac</small>':''}
<h1>${title}</h1><p>${intro}</p>
<a class="cta" href="#demo">Try the outline <span>↓</span></a>
</div>
${variant==='keys'?`<div class="board" aria-label="Shortcut explorer"><div class="caps"></div><div class="controls"><button aria-label="Previous shortcut">←</button><span></span><button aria-label="Next shortcut">→</button></div></div>`:''}
<div id="demo" tabindex="-1" role="region" aria-label="Interactive sample outline">
<div class="window">
<div class="bar"><i></i><i></i><i></i><button class="calendar" aria-label="Show Today" title="Show Today"><svg width="19" height="19" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.45"><rect x="2" y="4" width="16" height="14" rx="3"/><path d="M2 8h16M6 2v4m8-4v4M6 11h2m1 0h2m1 0h2m-8 3h2m1 0h2"/></svg></button></div>
<div class="sheet"></div></div>
<div class="hint">Click a bullet to zoom, an arrow to fold, or a box to finish a task.</div>
</div></div></section>
<section class="info" id="shortcuts"><h2>At your fingertips</h2>
<div class="list">${shortcuts.map(([action,keys])=>`<div>${action}<span>${keys.split(' ').map(k=>'<kbd>'+k+'</kbd>').join('')}</span></div>`).join('')}</div></section>
<section class="info" id="faq"><h2>Questions</h2>
<div>${faq.map(([q,a])=>`<details><summary>${q}</summary><p>${a}</p></details>`).join('')}</div></section>
<footer>${brand}<a href="#top">Back to top ↑</a></footer></main>`
const find=s=>document.querySelector(s)
find('select').onchange=e=>location.href=e.target.value+'.html'
if(find('canvas')) landscape(find('canvas'))
if(variant==='keys'){
 let current=3
 function show(delta){
   current=(current+delta+shortcuts.length)%shortcuts.length
   const [action,keys]=shortcuts[current]
   find('.caps').innerHTML=keys.split(' ').map(key=>`<b>${key}</b>`).join('')
   find('.controls span').textContent=action
 }
 document.querySelectorAll('.controls button').forEach((b,i)=>b.onclick=()=>show(i?1:-1))
 show(0)
}
const travel=[
 {text:'Weekend in Kyoto',tag:'#travel',children:[
  {text:'Saturday · Higashiyama',children:[
   {text:'Walk the Philosopher’s Path',note:'Start early, before the cafés open.'},
   {text:'Book a table at Omen',due:'Today',task:true},
   {text:'Save the train route',task:true,done:true}]},
  {text:'Sunday · Arashiyama',folded:true,children:[{text:'Visit the bamboo grove'},{text:'Rent bikes by the river',task:true}]}
 ]},
 {text:'Field notes',tag:'#writing',children:[
  {text:'An essay on small gardens'},
  {text:'Sort photos from the trip',task:true,due:'Friday'}]},
 {text:'Reading list',folded:true,children:[{text:'In Praise of Shadows'},{text:'The Book of Tea'}]}
]
const work=[
 {text:'Studio website',tag:'#design',children:[
  {text:'Home page',children:[
   {text:'Lead with the new identity',note:'Use the blue wordmark on a white background.'},
   {text:'Select three case studies',task:true,done:true},
   {text:'Send draft to Maya',task:true,due:'Today'}]},
  {text:'About the studio',folded:true,children:[{text:'Team portraits'},{text:'Write a short introduction',task:true}]}
 ]},
 {text:'Client meeting',tag:'#notes',children:[
  {text:'Discuss the launch timeline'},
  {text:'Share the prototype',task:true,due:'Today'}]},
 {text:'Inspiration',folded:true,children:[{text:'Swiss posters'},{text:'Independent magazines'}]}
]
const study=[
 {text:'History of architecture',tag:'#class',children:[
  {text:'Modernism',children:[
   {text:'The Bauhaus',note:'Founded in Weimar in 1919.'},
   {text:'Read chapter four',task:true,done:true},
   {text:'Compare two floor plans',task:true,due:'Today'}]},
  {text:'Brutalism',folded:true,children:[{text:'Raw concrete'},{text:'The Barbican Centre'}]}
 ]},
 {text:'Final essay',tag:'#writing',children:[
  {text:'How public space shapes a city'},
  {text:'Choose a building',task:true,due:'Friday'}]},
 {text:'Bibliography',folded:true,children:[{text:'The Image of the City'},{text:'A Pattern Language'}]}
]
const guide=[
 {text:'Organize your thoughts',children:[
   {text:'Start with a single line.'},
   {text:'Nest ideas underneath it.',children:[
     {text:'Add a note for the details.',note:'In Aras, press Shift–Return to write a note.'},
     {text:'Fold this branch with the arrow.'}
   ]}
 ]},
 {text:'Turn ideas into tasks',children:[
   {text:'Check off your first task',task:true,due:'Today'},
   {text:'Make a plan for Friday',task:true,due:'Friday'}
 ]},
 {text:'Focus on one thing',children:[
   {text:'Click the bullet beside a heading to zoom in.'},
   {text:'Open the calendar to see what’s due today.'}
 ]},
 {text:'More keyboard shortcuts',folded:true,children:[
   ...shortcuts.map(([action,keys])=>({text:action+'  ·  '+keys}))
 ]}
]
let rows=simple?(variant==='outline'?guide:work):travel
let focus=null
const today={text:'Today',get children(){
 function due(items){return items.flatMap(item=>item.children?due(item.children):item.due==='Today'&&!item.done?[item]:[])}
 return due(rows)
}}
if(simple){
 find('.cta').remove()
 find('nav a').remove()
 find('.hint').remove()
 const controls=document.createElement('div')
 controls.className='choices'
 find('.copy').append(controls)
 if(variant==='mac'){
   const paths=['M3 6h18v14H3z M8 6V3h8v3 M3 11q9 4 18 0 M12 12v3','M3 11l9-8 9 8 M5 10v11h14V10 M10 21v-7h4v7','M12 6Q8 3 2 5v14q6-2 10 1 4-3 10-1V5q-6-2-10 1v14']
   ;['Work','Personal','Study'].forEach((label,i)=>{
     const icon=`<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"><path d="${paths[i]}"/></svg>`
     controls.append(button('',label,icon+label,()=>{rows=[work,travel,study][i];focus=null;render()}))
   })
 }
 if(variant==='tour'){
   const descriptions=['See the whole project.','Zoom into a single branch.','See only what’s due.']
   ;['Outline','Focus','Today'].forEach((label,i)=>{
     controls.append(button('',label,label+'<small>'+descriptions[i]+'</small>',()=>{
       focus=[null,work[0].children[0],today][i]
       render()
     }))
   })
 }
 if(variant==='outline'){
   find('h1').prepend(find('.brand img'))
   find('.brand').remove()
   find('.window').prepend(find('.copy'))
   find('#shortcuts').remove()
   find('nav a').remove()
 }
}
function button(cls,label,content,click){
 const b=document.createElement('button')
 b.className=cls
 b.title=label
 b.setAttribute('aria-label',label)
 b.innerHTML=content
 b.onclick=click
 return b
}
function render(){
 const sheet=find('.sheet')
 sheet.replaceChildren()
 const selected=variant==='mac'?[work,travel,study].indexOf(rows):focus===today?2:focus?1:0
 document.querySelectorAll('.choices button').forEach((b,i)=>b.setAttribute('aria-pressed',i===selected))
 if(focus){
   sheet.append(button('back','Back to outline','‹ &nbsp; All rows',()=>{focus=null;render()}))
   const heading=document.createElement('h3')
   heading.textContent=focus.text
   sheet.append(heading)
   if(focus===today&&!today.children.length)sheet.insertAdjacentHTML('beforeend','<p>All caught up for today.</p>')
 }
 function row(item,parent){
   const line=document.createElement('div')
   line.className='row'
   parent.append(line)
   if(item.children)line.append(button('fold',(item.folded?'Expand ':'Fold ')+item.text,item.folded?'›':'⌄',()=>{item.folded=!item.folded;render()}))
   if(item.task){
     line.append(button('check '+(item.done?'done':''),(item.done?'Reopen ':'Complete ')+item.text,item.done?'✓':'',()=>{item.done=!item.done;render()}))
   }else if(item.children){
     line.append(button('zoom','Zoom into '+item.text,'•',()=>{focus=item;render()}))
   }else line.insertAdjacentHTML('beforeend','<span class="dot">•</span>')
   line.insertAdjacentHTML('beforeend',`<span class="text">${item.text}${item.note?'<small>'+item.note+'</small>':''}</span>${item.tag?'<span class="tag">'+item.tag+'</span>':''}${item.due?'<span class="due">'+item.due+'</span>':''}`)
   if(item.children&&!item.folded){
     const group=document.createElement('div')
     group.className='group'
     parent.append(group)
     item.children.forEach(child=>row(child,group))
   }
 }
 ;(focus||{children:rows}).children.forEach(item=>row(item,sheet))
 find('.calendar').setAttribute('aria-pressed',focus===today)
}
find('.calendar').onclick=()=>{focus=focus===today?null:today;render()}
render()
// Keep keyboard focus on a control after the sample outline changes.
find('.sheet').addEventListener('click',event=>{
 const target=event.target.closest('button')
 if(!target)return
 const selector=target.matches('.zoom')?'.back':target.matches('.back')?'.zoom':'.'+target.classList[0]
 const index=[...document.querySelectorAll(selector)].indexOf(target)
 requestAnimationFrame(()=>document.querySelectorAll(selector)[Math.max(index,0)]?.focus({preventScroll:true}))
},true)
