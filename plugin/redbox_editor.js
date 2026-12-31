'use strict';
const $=s=>document.querySelector(s), clamp=(x,l,r)=>Math.max(l,Math.min(r,x));
const post=(type,data={})=>window.webkit.messageHandlers.annotation.postMessage({type,...data});
const stage=$('#stage'), tools=$('#tools'), styles=$('#style'), info=$('#measure'), hint=$('#hint');
const base=$('#image'), ink=base.getContext('2d'), guide=$('#guides'), g=guide.getContext('2d');
const photo=new Image(), writing=$('#writing');
const B={}, pal=['#ff302a','#f52b82','#ff9f0a','#ffcc00','#18ae61','#0085ff','#171a20','#ffffff'];
const paths={
  auto:'M3 9V5a2 2 0 0 1 2-2h4m6 0h4a2 2 0 0 1 2 2v4m0 6v4a2 2 0 0 1-2 2h-4m-6 0H5a2 2 0 0 1-2-2v-4M12 6q0 6-6 6 6 0 6 6 0-6 6-6-6 0-6-6Z',
  rect:'M3 4h18v16H3z',ellipse:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0Z',
  line:'M3 21 21 3',arrow:'M3 21 20 4m-9 0h9v9',
  pen:'m3 21 1-5 13-13q1-1 2 0l2 2q1 1 0 2L8 20zM14 6l4 4',
  mosaic:'M2 2h20v20H2Z M2 2h6.67v6.67H2zm13.33 0H22v6.67h-6.67zM8.67 8.67h6.66v6.66H8.67zM2 15.33h6.67V22H2zm13.33 0H22V22h-6.67z',
  mask:'M5 9h14v12H5zm3 0V7a4 4 0 0 1 8 0v2m-4 5v3',
  text:'M5 8V4h14v4M12 4v16m-4 0h8',
  badge:'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM10 9l2-2v10m-2 0h4',
  zoom:'M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 1 1 15 0ZM16 16l5 5M7.5 10.5h6m-3-3v6',
  crop:'M6 2v16h16M2 6h16v16',
  undo:'M9 5 3 10l6 5M4 10h10a6 6 0 0 1 4 10',
  redo:'M15 5l6 5-6 5m5-5H10a6 6 0 0 0-4 10',
  remove:'M3 6h18M6 6l1 15h10l1-15M9 6V3h6v3m-5 4v7m4-7v7',
  pin:'M13 2l9 9m-2-2-6 5-.5 4L6 10.5l4-.5 5-6M10 14l-7 7',
  copy:'M9 9h12v12H9zM15 6V3H3v12h3',save:'M12 3v12m-5-5 5 5 5-5M3 16v4h18v-4',
  cancel:'M5 5l14 14M5 19 19 5',choose:'M3.5 12.5 10 19 21 4'
};
const labels={
 auto:'自动识别 · 滚轮切换层级，⌥ 暂停',rect:'矩形  R',ellipse:'椭圆  E',line:'直线  L',arrow:'箭头  A',pen:'画笔  P',
 mosaic:'马赛克',mask:'隐私遮挡 · 纯黑  M',text:'文字  T',badge:'单独放置序号  B',zoom:'放大镜  2×',
 numbered:'多个框自动编号  N',style:'颜色、线宽与填充',crop:'拖出裁剪范围 · 再次点击清除  C',
 undo:'撤销  ⌘Z',redo:'重做  ⇧⌘Z',remove:'删除选中标注  ⌫',pin:'钉在桌面 · 拖动移动，双击关闭',
 ocr:'识别选框或裁剪范围内的文字并复制',save:'保存 PNG 到下载文件夹',copy:'复制图片  ⌘C',cancel:'退出标注  Esc',choose:'选择对话  ↩ / ⌃'
};
const drawing=['rect','ellipse','line','arrow','pen','mosaic','mask','text','badge','zoom','crop'];
const defaults={color:pal[0],width:3,opacity:1,round:false,fill:false};
let W,H,S,F,auto=true,tool='rect',style={...defaults},selected=-1,items=[],crop=null,opts={numbered:true,shade:0,shadow:false};
let historyBack=[],historyNext=[],drag=null,entry=null,locked=false,ocrBusy=false,dirty=true,raf=0;
let vision=[],ax=[],localBoxes=[],edges=()=>[],hover=null,hoverIndex=0,candidates=[],lastMouse=null,seq=0,hitTimer,previousScroll=0;
let toastTimer,tipTimer,activity=0,styleBefore=null,guideX,guideY;
const current=()=>selected===-2?crop:items[selected];
const copy=value=>JSON.parse(JSON.stringify(value));
const linear=a=>a.type==='line'||a.type==='arrow';
const blank=p=>({x:p.x,y:p.y,w:0,h:0});
const bounds=a=>({x:Math.min(a.x,a.x+a.w),y:Math.min(a.y,a.y+a.h),w:Math.abs(a.w),h:Math.abs(a.h)});
const contains=(r,p,pad=0)=>p.x>=r.x-pad&&p.x<=r.x+r.w+pad&&p.y>=r.y-pad&&p.y<=r.y+r.h+pad;
function place(el,x,y){
 el.style.left=Math.round(clamp(x,7,innerWidth-el.offsetWidth-7))+'px';
 el.style.top=Math.round(clamp(y,7,innerHeight-el.offsetHeight-7))+'px';
}
function notice(text){
 clearTimeout(toastTimer);$('#toast').textContent=text;$('#toast').hidden=false;
 toastTimer=setTimeout(()=>$('#toast').hidden=true,1650);
}
function tooltip(b){
 clearTimeout(tipTimer);$('#tip').hidden=true;
 if(!b)return;
 tipTimer=setTimeout(()=>{
   let t=$('#tip'),r=b.getBoundingClientRect();
   t.textContent=labels[b.dataset.id];t.hidden=false;
   place(t,r.left+(r.width-t.offsetWidth)/2,r.top>52?r.top-40:r.bottom+12);
 },420);
}
function setup(){
 for(const id of 'auto | rect ellipse line arrow pen mosaic mask text badge zoom | style numbered crop | undo redo remove | ocr pin copy save | cancel choose'.split(' ')){
   if(id==='|'){tools.insertAdjacentHTML('beforeend','<div class="sep"></div>');continue}
   const b=B[id]=document.createElement('button');b.dataset.id=id;
   b.tabIndex=-1;b.setAttribute('aria-label',labels[id]);
   b.innerHTML=id==='style'?'<span id="sample"></span><i>⌄</i>':id==='ocr'?'OCR':id==='numbered'?'<strong>1·2</strong>':
     '<svg viewBox="0 0 24 24"><path '+(id==='mosaic'?'fill-rule="evenodd" style="fill:currentColor;stroke-width:1" ':'')+'d="'+paths[id]+'"/></svg>';
   b.onmouseenter=()=>tooltip(b);b.onmouseleave=()=>tooltip();
   b.onclick=()=>{tooltip();command(id);b.blur()};tools.append(b);
 }
 for(const c of pal){
   const b=document.createElement('button');b.className='swatch';b.style.backgroundColor=c;b.dataset.color=c;
   b.setAttribute('aria-label',c);b.tabIndex=-1;b.onclick=()=>{patch({color:c});b.blur()};$('.colors').append(b);
 }
 for(const [id,property] of Object.entries({weight:'width',alpha:'opacity',round:'round',fill:'fill',shadow:'shadow',spot:'shade',darkness:'shade'})){
   const el=$('#'+id);
   const change=()=>{
     let value=el.type==='checkbox'?el.checked:+el.value;
     if(id==='spot')value=value ? .38 : 0;
     if(id==='alpha'||id==='darkness')value/=100;
     patch({[property]:value},property==='shade'||property==='shadow',el.type==='range');
   };
   el.oninput=change;el.onchange=()=>{endSlider();el.blur()};
 }
}
function layout(){
 const a=current(),r=a&&bounds(a);
 const w=tools.offsetWidth,h=tools.offsetHeight;
 const cx=r?F.x+(r.x+r.w/2)/F.r:innerWidth/2;
 const top=r?F.y+r.y/F.r:0, bottom=r?top+r.h/F.r:0;
 const panel=styles.hidden?0:styles.offsetHeight+8;
 const space=h+panel+19;
 let y=innerHeight-space;
 if(r){
   const below=innerHeight-bottom,above=top;
   if(below>=space+4)y=bottom+14;
   else if(above>=space+4)y=top-space+5;
   else y=innerHeight-space;
 }
 place(tools,cx-w/2,y);
 info.hidden=!r;
 if(r){
   $('#measure b').textContent=Math.round(r.w)+' × '+Math.round(r.h)+' px';
   const wt=tools.offsetTop;
   const iy=top-info.offsetHeight-11;
   const infoY=iy>=7&&!(iy+info.offsetHeight>=wt-4&&iy<wt+h+panel+4)?iy:
       bottom+info.offsetHeight+20<innerHeight&&bottom+12>wt+h+panel?bottom+12:Math.max(7,top+10);
   place(info,F.x+r.x/F.r,infoY);
 }
 if(!styles.hidden)place(styles,B.style.getBoundingClientRect().left-styles.offsetWidth/2+18,tools.offsetTop+h+8);
 hint.hidden=!!r||items.length>0||!styles.hidden||!!crop||!!entry||tool!=='rect';
 hint.style.top=(tools.offsetTop-42)+'px';
 if(drag){tools.style.visibility='hidden';styles.style.visibility='hidden'}
 else {tools.style.visibility='visible';styles.style.visibility='visible'}
}
function sync(){
 const v=selected>=0?current():style;
 for(const [id,b] of Object.entries(B)){
   const on=id===tool||id==='auto'&&auto||id==='style'&&!styles.hidden||id==='numbered'&&opts.numbered||id==='crop'&&!!crop;
   b.classList.toggle('on',on);
 }
 B.undo.disabled=!historyBack.length;B.redo.disabled=!historyNext.length;B.remove.disabled=!current();B.ocr.disabled=ocrBusy;
 $('#sample').style.backgroundColor=v.color;
 $('#weight').value=v.width;$('#weightVal').value=v.width;
 $('#alpha').value=Math.round(v.opacity*100);$('#alphaVal').value=$('#alpha').value+'%';
 $('#round').checked=v.round;$('#fill').checked=v.fill;$('#spot').checked=opts.shade>0;$('#shadow').checked=opts.shadow;
 $('#darkness').value=opts.shade*100;
 document.querySelectorAll('.swatch').forEach(b=>b.classList.toggle('picked',b.dataset.color===v.color));
 layout();
}
function snapshot(){return JSON.stringify({items,selected,opts,crop,style})}
function remember(s){
 if(s===snapshot())return;
 historyBack.push(s);if(historyBack.length>64)historyBack.shift();
 historyNext=[];sync();
}
function restore(s){
 ({items,selected,opts,crop,style}=JSON.parse(s));
 clearHover();guideX=guideY=null;sync();queue(true);
}
function undo(redo=false){
 if(drag){abortDrag();return}
 const from=redo?historyNext:historyBack,to=redo?historyBack:historyNext;
 if(from.length){to.push(snapshot());restore(from.pop())}
}
function endSlider(){
 if(styleBefore){const old=styleBefore;styleBefore=null;remember(old)}
}
function patch(values,global=false,slider=false){
 const old=snapshot();
 if(slider&&!styleBefore)styleBefore=old;
 if(global)Object.assign(opts,values);
 else{
   Object.assign(style,values);
   if(selected>=0)Object.assign(items[selected],values);
 }
 if(!slider)remember(old);
 sync();queue(true);
}
function command(id){
 if(locked||drag)return;
 endSlider();finishText();
 clearHover();
 if(id==='style'){styles.hidden=!styles.hidden;sync();queue();return}
 styles.hidden=true;
 if(drawing.includes(id)){
   if(id==='crop'&&crop){
     const old=snapshot();crop=null;selected=-1;tool='rect';remember(old);
   }else{tool=id;selected=-1}
   if(id==='crop'&&tool==='crop')notice('拖动裁剪，点裁剪图标可恢复整窗');
 }else if(id==='auto'){
   auto=!auto;if(auto){post('detect');prepareEdges()}
   notice(auto?'自动识别已开启':'自由绘制');
 }else if(id==='numbered'){patch({numbered:!opts.numbered},true);notice(opts.numbered?'两个及以上的框自动编号':'已关闭自动编号')}
 else if(id==='remove'&&current()){
   const old=snapshot();
   if(selected===-2)crop=null;else items.splice(selected,1);
   selected=-1;remember(old);
 }else if(id==='undo'||id==='redo')undo(id==='redo');
 else if(id==='cancel'){post('cancel');return}
 else if(['choose','save','copy','pin','ocr'].includes(id)){exportImage(id);return}
 sync();queue(true);
}
// Candidate coordinates come from three local sources, all normalized to
// pixels in the original frozen window before applying any hit testing.
function normalize(list){
 if(!Array.isArray(list))return [];
 return list.map(([x,y,w,h,kind])=>{
    const pad=kind==='text'?4*S:0;
    const X=clamp(Math.round(x*W-pad),0,W),Y=clamp(Math.round(y*H-pad),0,H);
    return {x:X,y:Y,w:Math.min(W,Math.round((x+w)*W+pad))-X,h:Math.min(H,Math.round((y+h)*H+pad))-Y,kind};
 }).filter(a=>a.w>5*S&&a.h>4*S&&a.w*a.h<W*H*.92);
}
function detected(list){
 vision=normalize(list);
 if(lastMouse&&!drag&&!hoverIndex)combine(lastMouse);
}
function axReply(token,list){
 if(token!==seq||!lastMouse||drag)return;
 ax=normalize(list);if(!hoverIndex)combine(lastMouse);
}
function clearHover(){
 seq++;clearTimeout(hitTimer);ax=[];localBoxes=[];hover=null;lastMouse=null;hoverIndex=0;candidates=[];
}
function prepareEdges(){
 if(edges.ready)return;
 try{edges=window.redboxEdges(photo,S);edges.ready=true}catch{}
}
function similar(a,b){
 return Math.abs(a.x-b.x)+Math.abs(a.y-b.y)+Math.abs(a.w-b.w)+Math.abs(a.h-b.h)<10*S;
}
function combine(p){
 if(!auto||drag||entry||!lastMouse)return;
 const list=[...ax,...localBoxes,...vision].filter(a=>contains(a,p,1)&&a.w*a.h<W*H*.92);
 list.sort((a,b)=>(a.w*a.h)-(b.w*b.h));
 candidates=[];
 for(const r of list)if(!candidates.some(b=>similar(b,r)))candidates.push(r);
 hover=candidates[hoverIndex=0]||null;queue();
}
function inspect(p){
 if(lastMouse&&Math.hypot(lastMouse.x-p.x,lastMouse.y-p.y)<2*F.r)return;
 clearHover();lastMouse=p;
 localBoxes=edges(p.x,p.y).map(([x,y,w,h,kind])=>({x,y,w,h,kind}));
 combine(p);
 const token=seq;
 hitTimer=setTimeout(()=>post('hit',{seq:token,x:p.x/W,y:p.y/H}),85);
}
function nearSnap(v,axis,lo,hi){
 let d=4*F.r,win=null;
 const horizontal=axis==='x',other=horizontal?'y':'x',len=horizontal?'w':'h',span=horizontal?'h':'w';
 for(const a of drag.snap){
   if(hi<a[other]-8*S||lo>a[other]+a[span]+8*S)continue;
   for(const u of [a[axis],a[axis]+a[len]]){
     if(Math.abs(u-v)<d){win=u;d=Math.abs(u-v)}
   }
 }
 if(win==null)return v;
 if(horizontal)guideX=win;else guideY=win;
 return win;
}
function anchors(a){
 if(linear(a))return [['start',a.x,a.y],['end',a.x+a.w,a.y+a.h]];
 const {x,y,w,h}=a;
 let points=[['nw',x,y],['ne',x+w,y],['sw',x,y+h],['se',x+w,y+h]];
 if(w>=24*F.r)points.push(['n',x+w/2,y],['s',x+w/2,y+h]);
 if(h>=24*F.r)points.push(['w',x,y+h/2],['e',x+w,y+h/2]);
 return points;
}
function hitTest(p,force=false){
 if(force)return;
 const order=[...items.keys()].reverse();
 if(crop)order.push(-2);
 if(current())order.unshift(selected);
 for(const i of order){
   const a=i===-2?crop:items[i];
   // After switching tools, begin a fresh annotation even right on a
   // different object's edge. Rectangle mode also acts as the selection tool.
   if(!a||(tool==='crop'&&a!==crop)||(i!==selected&&tool!=='rect'&&a.type!==tool))continue;
   const b=bounds(a),d=5*F.r;
   if(!contains(b,p,d+2*F.r))continue;
   if(i===selected){
     const handle=anchors(a).find(([,x,y])=>Math.abs(x-p.x)<=d+F.r&&Math.abs(y-p.y)<=d+F.r);
     if(handle)return {i,part:handle[0]};
   }
   if(linear(a)){
     const t=clamp(((p.x-a.x)*a.w+(p.y-a.y)*a.h)/(a.w*a.w+a.h*a.h||1),0,1);
     if(Math.hypot(a.x+t*a.w-p.x,a.y+t*a.h-p.y)<=d+S*a.width/2)return {i,part:'move'};
     continue;
   }
   const v=Math.abs(p.y-b.y)<=d?'n':Math.abs(p.y-b.y-b.h)<=d?'s':'';
   const u=Math.abs(p.x-b.x)<=d?'w':Math.abs(p.x-b.x-b.w)<=d?'e':'';
   if((v||u)&&a.type!=='pen'&&a.type!=='text'&&a.type!=='badge')return {i,part:v+u};
   if(contains(b,p)&&(i===selected||a.type===tool||tool==='rect'&&a.type!=='crop'))return {i,part:'move'};
 }
}
function point(e){
 return {x:clamp(Math.round((e.clientX-F.x)*F.r),0,W),y:clamp(Math.round((e.clientY-F.y)*F.r),0,H)};
}
function hovered(e){
 const p=point(e),hit=hitTest(p,e.shiftKey);
 if(hit||!auto||e.altKey||entry||!['rect','ellipse','crop','mask','mosaic','zoom'].includes(tool)){
   clearHover();queue();
 }else inspect(p);
 stage.style.cursor=hit?(hit.part==='move'?'move':linear(hit.i===-2?crop:items[hit.i])?'crosshair':hit.part+'-resize'):(tool==='text'?'text':'crosshair');
}
function translate(a,dx,dy){
 const b=bounds(a);
 dx=clamp(dx,-b.x,W-b.x-b.w);dy=clamp(dy,-b.y,H-b.y-b.h);
 a.x+=dx;a.y+=dy;
 if(a.points)a.points=a.points.map(([x,y])=>[x+dx,y+dy]);
 return a;
}
function fit(a,r){
 if(a.points)a.points=a.points.map(([x,y])=>[r.x+(x-a.x)*r.w/(a.w||1),r.y+(y-a.y)*r.h/(a.h||1)]);
 return Object.assign(a,r);
}
function resize(a,part,dx,dy,snap){
 if(linear(a)){
   if(part==='start'){
     const x=clamp(a.x+dx,0,W),y=clamp(a.y+dy,0,H);
     a.w+=a.x-x;a.h+=a.y-y;a.x=x;a.y=y;
   }else{a.w=clamp(a.x+a.w+dx,0,W)-a.x;a.h=clamp(a.y+a.h+dy,0,H)-a.y}
   return a;
 }
 const min=4*S;
 let {x,y,w,h}=a,right=x+w,bottom=y+h;
 if(part.includes('w'))x=clamp(snap?nearSnap(x+dx,'x',y,bottom):x+dx,0,right-min);
 if(part.includes('e'))right=clamp(snap?nearSnap(right+dx,'x',y,bottom):right+dx,x+min,W);
 if(part.includes('n'))y=clamp(snap?nearSnap(y+dy,'y',x,right):y+dy,0,bottom-min);
 if(part.includes('s'))bottom=clamp(snap?nearSnap(bottom+dy,'y',x,right):bottom+dy,y+min,H);
 return fit(a,{x,y,w:right-x,h:bottom-y});
}
function insert(a){
 if(a.type==='crop'){crop=a;selected=-2}
 else{items.push(a);selected=items.length-1}
}
function down(e){
 if(e.button!==0||locked||drag)return;
 e.preventDefault();endSlider();finishText();styles.hidden=true;tooltip();
 const p=point(e),hit=hitTest(p,e.shiftKey),before=snapshot();
 if(e.detail===2&&hit&&items[hit.i]?.type==='text'){beginText(p,hit.i);return}
 if(!hit&&tool==='text'){beginText(p,-1);return}
 const click=auto&&!e.altKey&&hover&&contains(hover,p,3*S)?hover:null;
 const snap=[...localBoxes,...ax,...vision,...items.filter((a,i)=>i!==hit?.i&&!linear(a))];
 clearHover();
 if(hit)selected=hit.i;
 else selected=-1;
 drag={before,p,part:hit?.part||'new',source:hit?copy(current()):null,moved:false,click,snap};
 try{stage.setPointerCapture(e.pointerId)}catch{}
 if(!hit&&tool==='pen'){insert({...style,type:tool,...blank(p),points:[[p.x,p.y]]});drag.moved=true}
 stage.style.cursor=hit?.part==='move'?'grabbing':'crosshair';
 sync();queue(true);
}
function move(e){
 if(!drag){if(!locked)hovered(e);return}
 const p=point(e),d=drag,s=d.p,dx=p.x-s.x,dy=p.y-s.y;
 if(!d.moved&&Math.hypot(dx,dy)<3*F.r)return;
 const snap=auto&&!e.altKey;
 guideX=guideY=null;
 if(d.part==='new'){
   if(tool==='badge')return;
   if(tool==='pen'){
     const a=current(),last=a.points[a.points.length-1];
     if(Math.hypot(p.x-last[0],p.y-last[1])<F.r)return;
     a.points.push([p.x,p.y]);
     const right=Math.max(a.x+a.w,p.x),bottom=Math.max(a.y+a.h,p.y);
     a.x=Math.min(a.x,p.x);a.y=Math.min(a.y,p.y);a.w=right-a.x;a.h=bottom-a.y;
   }else{
     let a={...style,type:tool,x:s.x,y:s.y,w:dx,h:dy};
     if(!linear(a)){
       if(snap){
         const x=nearSnap(s.x,'x',Math.min(s.y,p.y),Math.max(s.y,p.y));
         const y=nearSnap(s.y,'y',Math.min(s.x,p.x),Math.max(s.x,p.x));
         const right=nearSnap(p.x,'x',Math.min(s.y,p.y),Math.max(s.y,p.y));
         const bottom=nearSnap(p.y,'y',Math.min(s.x,p.x),Math.max(s.x,p.x));
         Object.assign(a,{x,y,w:right-x,h:bottom-y});
       }
       Object.assign(a,bounds(a));
     }
     if(!d.moved)insert(a);
     else if(selected===-2)crop=a;
     else items[selected]=a;
   }
 }else{
   const a=copy(d.source);
   if(d.part==='move')translate(a,dx,dy);
   else resize(a,d.part,dx,dy,snap);
   if(selected===-2)crop=a;else items[selected]=a;
 }
 d.moved=true;queue(true);
}
function up(e){
 if(!drag)return;
 if(e)move(e);
 const d=drag;drag=null;guideX=guideY=null;
 if(!d.moved&&d.part==='new'){
   if(tool==='badge'){
     const size=Math.min(26*S,W,H);
     insert({...style,type:tool,x:clamp(d.p.x-size/2,0,W-size),y:clamp(d.p.y-size/2,0,H-size),w:size,h:size});
   }else if(d.click){
     const {x,y,w,h}=d.click;
     insert({...style,type:tool,x,y,w,h});
   }
 }
 const a=current();
 if(a&&d.moved&&a.type!=='pen'&&(linear(a)?Math.hypot(a.w,a.h)<4*S:Math.min(a.w,a.h)<4*S)){
   restore(d.before);return;
 }
 if(selected===-2)tool='rect';
 if(d.moved||(d.part==='new'&&a))remember(d.before);
 sync();queue(true);
}
function abortDrag(){
 const old=drag.before;
 drag=null;guideX=guideY=null;restore(old);
}
function beginText(p,i){
 const a=items[i],h=a?a.h:Math.round((18+style.width*2)*S);
 entry={p,i,h,before:snapshot()};
 selected=i;clearHover();
 writing.hidden=false;writing.value=a?.text||'';
 const x=F.x+(a?a.x:p.x)/F.r;
 const y=F.y+(a?a.y:p.y)/F.r;
 const w=Math.min(F.w,Math.max(240,(a?.w||0)/F.r+60));
 Object.assign(writing.style,{left:clamp(x,F.x,F.x+F.w-w)+'px',top:clamp(y,F.y,F.y+F.h-h/F.r-4)+'px',
    width:w+'px',height:(h/F.r+6)+'px',fontSize:(h*.8/F.r)+'px',color:a?.color||style.color});
 writing.focus();writing.select();sync();queue(true);
}
function finishText(cancel=false){
 if(!entry)return;
 const {p,i,h,before}=entry;entry=null;
 const text=writing.value.trim();writing.value='';writing.hidden=true;writing.blur();
 if(!cancel&&text){
   const a=items[i]||{...style,x:p.x,y:p.y,type:'text'};
   ink.save();ink.font='600 '+h*.8+'px -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif';
   const w=Math.min(W,Math.max(5*S,Math.ceil(ink.measureText(text).width)+S));ink.restore();
   Object.assign(a,{text,w,h,x:clamp(a.x,0,W-w),y:clamp(a.y,0,H-h)});
   if(i<0)insert(a);
   remember(before);
 }
 sync();queue(true);
}
function render(){
 const numbered=opts.numbered&&items.filter(a=>a.type==='rect'||a.type==='ellipse').length>1;
 renderRedbox(ink,photo,items.filter((_,i)=>i!==entry?.i),{...opts,numbered,scale:S});
 dirty=false;
}
function draw(){
 if(dirty)render();
 const unit=F.r,blue='#087fff';
 g.clearRect(0,0,W,H);
 g.save();g.lineWidth=unit;
 if(crop){
   const r=crop;
   g.fillStyle='rgba(4,10,22,.5)';g.beginPath();g.rect(0,0,W,H);g.rect(r.x,r.y,r.w,r.h);g.fill('evenodd');
   g.strokeStyle='white';g.setLineDash([6*unit,4*unit]);g.strokeRect(r.x,r.y,r.w,r.h);g.setLineDash([]);
 }
 if(hover&&!drag){
   const {x,y,w,h}=hover;
   g.fillStyle='rgba(9,117,255,.07)';g.fillRect(x,y,w,h);g.strokeStyle=blue;
   g.lineWidth=1.6*unit;g.setLineDash([5*unit,3*unit]);g.strokeRect(x,y,w,h);g.setLineDash([]);
 }
 if(guideX!=null||guideY!=null){
   g.beginPath();g.strokeStyle='#ed37a1';g.lineWidth=.75*unit;
   if(guideX!=null){g.moveTo(guideX,0);g.lineTo(guideX,H)}
   if(guideY!=null){g.moveTo(0,guideY);g.lineTo(W,guideY)}
   g.stroke();
 }
 const a=current();
 if(a&&!entry){
   if(!linear(a)){
     g.lineWidth=unit;g.strokeStyle=blue;
     const d=(a.type==='rect'&&!a.fill?a.width*S/2:0)+unit;
     g.strokeRect(a.x-d,a.y-d,a.w+2*d,a.h+2*d);
   }
   if(!drag){
     g.lineWidth=1.5*unit;g.strokeStyle=blue;g.fillStyle='#fff';
     for(const [,x,y] of anchors(a)){
       g.beginPath();g.roundRect(x-3.5*unit,y-3.5*unit,7*unit,7*unit,1.45*unit);g.fill();g.stroke();
     }
   }
 }
 g.restore();
 if(drag)layout();
}
function queue(full=false){
 dirty=dirty||full;
 if(!raf)raf=requestAnimationFrame(()=>{raf=0;draw()});
}
function exportImage(action){
 if(drag||locked||ocrBusy)return;
 if(entry)finishText();
 if(action==='ocr'){ocrBusy=true;notice('正在本机识别文字…');sync()}
 else locked=true;
 try{
   render();
   let surface=base;
   let roi=crop;
   if(action==='ocr'&&current()&&['rect','ellipse','crop','zoom'].includes(current().type))roi=current();
   if(roi){
     const x=Math.max(0,Math.floor(roi.x)),y=Math.max(0,Math.floor(roi.y));
     const w=Math.min(W-x,Math.ceil(roi.x+roi.w)-x),h=Math.min(H-y,Math.ceil(roi.y+roi.h)-y);
     surface=document.createElement('canvas');surface.width=w;surface.height=h;
     surface.getContext('2d').drawImage(base,x,y,w,h,0,0,w,h);
   }
   const uri=surface.toDataURL('image/png');
   if(!uri.startsWith('data:image/png;base64,'))throw new Error('PNG');
   post('export',{action,uri});
   if(surface!==base){surface.width=0;surface.height=0}
 }catch{locked=ocrBusy=false;notice('导出失败，请缩小截图范围');sync()}
}
function ocrDone(msg){ocrBusy=false;sync();notice(msg)}
function resumeEditor(){document.body.classList.remove('bare');locked=false;clearHover();sync();queue(true)}
function controlReleased(){if(!entry&&!drag&&!locked&&!ocrBusy)command('choose')}
function key(e){
 if(e.isComposing||e.keyCode===229)return;
 if(entry){
   if(e.key==='Escape'||e.key==='Enter'){e.preventDefault();finishText(e.key==='Escape')}
   return;
 }
 if(e.key==='Escape'){
   e.preventDefault();
   if(drag)abortDrag();
   else if(!styles.hidden){styles.hidden=true;sync()}
   else post('cancel');
   return;
 }
 if(locked||drag)return;
 if(e.code==='Space'){
   if(!e.repeat)document.body.classList.toggle('bare');
   e.preventDefault();return;
 }
 if(e.key==='Alt'){clearHover();queue();return}
 const k=e.key.toLowerCase();
 if(e.metaKey){
   if(k==='z')command(e.shiftKey?'redo':'undo');
   else if(k==='c')command('copy');
   else if(k==='s')command('save');
   else return;
 }else if(e.key==='Enter'){
   if(!e.repeat)command('choose');
 }else if(e.key==='Delete'||e.key==='Backspace'){
   if(current())command('remove');else undo();
 }else if(e.key.startsWith('Arrow')&&current()){
   const n=e.shiftKey?10:1,old=snapshot();
   translate(current(),e.key==='ArrowLeft'?-n:e.key==='ArrowRight'?n:0,e.key==='ArrowUp'?-n:e.key==='ArrowDown'?n:0);
   remember(old);sync();queue(true);
 }else{
   const id={r:'rect',e:'ellipse',l:'line',a:'arrow',t:'text',p:'pen',m:'mask',n:'numbered',c:'crop',b:'badge'}[k];
   if(!id||e.repeat)return;
   command(id);
 }
 e.preventDefault();
}
function startEditor(config,source){
 auto=config.auto;opts.numbered=config.numbered;
 photo.onerror=()=>post('failure');
 photo.onload=()=>{
   try{
     W=photo.naturalWidth;H=photo.naturalHeight;S=W/config.w;
     const r=Math.max(S,H/config.h,W/innerWidth,H/innerHeight);
     F={r,w:W/r,h:H/r,x:clamp(config.x,0,innerWidth-W/r),y:clamp(config.y,0,innerHeight-H/r)};
     Object.assign(stage.style,{left:F.x+'px',top:F.y+'px',width:F.w+'px',height:F.h+'px'});
     for(const c of [base,guide]){c.width=W;c.height=H}
     document.body.style.display='block';setup();sync();draw();post('loaded');
     if(auto)setTimeout(prepareEdges,20);
   }catch{post('failure')}
 };
 photo.src=source;
}
function active(){
 if(Date.now()-activity>25000){activity=Date.now();post('active')}
}
document.addEventListener('keydown',key,true);
document.addEventListener('keyup',e=>{
 if(e.code==='Space')document.body.classList.remove('bare');
},true);
window.addEventListener('blur',()=>document.body.classList.remove('bare'));
document.addEventListener('keydown',active);
document.addEventListener('pointerdown',active);
stage.onpointerdown=down;
stage.onpointermove=move;
stage.onpointerup=e=>{if(e.button===0)up(e)};
stage.onpointercancel=()=>{if(drag)abortDrag()};
stage.onpointerleave=()=>{if(!drag){clearHover();queue()}};
stage.onwheel=e=>{
 e.preventDefault();
 if(!drag&&candidates.length>1&&Math.abs(e.deltaY)>.2&&Date.now()-previousScroll>155){
   previousScroll=Date.now();hoverIndex=(hoverIndex+Math.sign(e.deltaY)+candidates.length)%candidates.length;
   hover=candidates[hoverIndex];queue();
 }
};
document.addEventListener('contextmenu',e=>{e.preventDefault();if(!entry&&!locked)undo()});
document.addEventListener('pointerdown',e=>{
 if(e.target===document.body){
   finishText();styles.hidden=true;selected=-1;sync();queue();
 }
});
post('ready');
