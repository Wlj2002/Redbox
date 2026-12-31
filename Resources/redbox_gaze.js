// Optional, memory-only extension to the existing editor. There is no camera
// or face data in WebKit. Coordinates arrive only while this editor is visible.
(() => {
  'use strict';
  if (window.redboxGaze) window.redboxGaze.close();
  if (typeof stage === 'undefined' || typeof F === 'undefined' || !F ||
      typeof insert !== 'function' || typeof remember !== 'function' ||
      typeof renderRedbox !== 'function' || typeof selected === 'undefined') return false;
  const layer = document.createElement('div');
  layer.id = 'redbox-eye-layer';
  layer.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:1;overflow:hidden';
  const focus = document.createElement('div'), dotEye = document.createElement('div');
  const cue = document.createElement('div');
  focus.style.cssText = 'position:absolute;border:2px dashed #22d3ee;border-radius:6px;box-shadow:0 0 0 1px #003f6e99,0 0 0 4px #0edcff14;background:#00bcf415;transition:left 95ms,top 95ms,width 95ms,height 95ms';
  dotEye.style.cssText = 'position:absolute;width:15px;height:15px;box-shadow:0 0 0 5px #07c8e851,0 1px 6px #03295bb0;border:2px solid white;background:#00bcd8;border-radius:50%;transform:translate(-50%,-50%)';
  cue.style.cssText = 'position:absolute;left:50%;top:12px;transform:translateX(-50%);padding:7px 13px;border-radius:18px;background:#102733ed;border:1px solid #8ae9fc66;color:#edfcff;box-shadow:0 2px 10px #11304033;font:500 12px -apple-system,"PingFang SC";white-space:nowrap';
  layer.append(focus,dotEye,cue); document.body.append(layer);
  let options = [], index = 0, seed = null, last = -Infinity, hide, life, pause = 0, manualUntil = 0;
  function clear() {
    focus.hidden = dotEye.hidden = cue.hidden = true;
    options = []; index = 0; seed = null; last = -Infinity;
  }
  const eligible = () => !drag && !entry && !locked && !ocrBusy && !document.hidden &&
    styles.hidden && !document.body.classList.contains('bare') && performance.now() >= pause;
  function controlAt(x,y) {
    const node = document.elementFromPoint(x,y);
    return node && node !== stage && node !== base && node !== guide && node !== document.body && !node.closest('#stage');
  }
  function rank(p, radius) {
    // Prefer a coherent row/card over tiny glyphs. When there is no suitable
    // semantic region, show an editable region proportional to validation error.
    const rectangles = auto ? edges(p.x,p.y).map(([x,y,w,h]) => ({x,y,w,h,kind:'edge'})) : [];
    if (auto) rectangles.push(...vision);
    const scored = [], norm = F.r;
    for (const r of rectangles) {
      if (![r.x,r.y,r.w,r.h].every(Number.isFinite) || r.w<18*norm || r.h<8*norm || r.w*r.h>0.52*W*H) continue;
      const mx = r.x+r.w/2, my = r.y+r.h/2;
      const gapX = Math.max(0, Math.abs(p.x-mx)-r.w/2), gapY = Math.max(0,Math.abs(p.y-my)-r.h/2);
      const gap = Math.hypot(gapX,gapY);
      if (gap > 0.94*radius) continue;
      const scale = Math.max(1, radius);
      const score = gap/scale*2.2 + Math.hypot(p.x-mx,p.y-my)/scale*0.28 +
        Math.abs(Math.log((r.w*r.h)/(scale*scale*1.3)))*0.13 +
        (r.kind==='text'?0.09:0) + (contains(r,p)?-0.15:0);
      let x = Math.max(0,Math.round(r.x)), y = Math.max(0,Math.round(r.y));
      const box = {x,y,w:Math.min(W-x,Math.round(r.w)),h:Math.min(H-y,Math.round(r.h))};
      if (box.w > 4*norm && box.h > 4*norm) scored.push({box,score});
    }
    const rows = [];
    for (const r of scored.sort((a,b)=>a.score-b.score)) {
      if (!rows.some(o=>similar(o,r.box))) rows.push(r.box);
      if (rows.length>=5) break;
    }
    const w = Math.min(W,Math.round(radius*2.4)), h = Math.min(H,Math.round(radius*1.45));
    const fallback = {x:clamp(Math.round(p.x-w/2),0,W-w),y:clamp(Math.round(p.y-h/2),0,H-h),w,h,region:true};
    if (!rows.length || !contains(rows[0],p,radius*0.4)) rows.unshift(fallback);
    else rows.push(fallback);
    return rows;
  }
  function show() {
    const r = options[index];
    if (!r) { focus.hidden = cue.hidden = true;return }
    const left = F.x+r.x/F.r, top = F.y+r.y/F.r;
    Object.assign(focus.style,{left:left+'px',top:top+'px',width:r.w/F.r+'px',height:r.h/F.r+'px'});
    cue.textContent = '眼动  ·  G 确认画框' + (options.length>1 ? '     Tab 换选  '+(index+1)+'/'+options.length : '') + (r.region ? '  ·  区域' : '');
    cue.style.top = top < 65 ? Math.max(4,innerHeight-53)+'px':'12px';
    focus.hidden = cue.hidden = false;
  }
  function keepAlive() {
    clearTimeout(life); life=setTimeout(close,3500);
  }
  function update(u,v,error,steady) {
    keepAlive();
    clearTimeout(hide); hide=setTimeout(clear,290);
    if (!eligible() || ![u,v,error].every(Number.isFinite) || u<0 || u>1 || v<0 || v>1) { clear();return }
    const x = u*innerWidth, y = v*innerHeight;
    const p = {x:(x-F.x)*F.r,y:(y-F.y)*F.r};
    if (p.x<0 || p.x>W || p.y<0 || p.y>H || controlAt(x,y)) { clear();return }
    dotEye.style.left=x+'px'; dotEye.style.top=y+'px'; dotEye.hidden=false;
    const now=performance.now(), radius=clamp(error,38,148)*F.r;
    if (steady !== true) {
      last=-Infinity; focus.hidden=cue.hidden=true;seed=null;options=[];return
    }
    // A confirmed fixation remains stable through small saccades. Preserve a
    // keyboard-cycled candidate until the user looks well outside its vicinity.
    if (!seed || Math.hypot(p.x-seed.x,p.y-seed.y) > radius*(now<manualUntil ? 1.6:0.72)) {
      seed = p; options = rank(p,radius); index = 0;show();
    }
    last=now;
  }
  function keydown(e) {
    if (e.isComposing || e.metaKey || e.ctrlKey || e.altKey || e.keyCode===229 || !eligible() ||
        !options[index] || performance.now()-last>280) return;
    const cycle = e.key==='Tab', accept=e.code==='KeyG'||e.key.toLowerCase()==='g';
    if (!cycle && !accept) return;
    e.preventDefault();e.stopImmediatePropagation();
    if (e.repeat) return;
    if (cycle) {
      index=(index+(e.shiftKey?-1:1)+options.length)%options.length;
      manualUntil=performance.now()+1800; show();return
    }
    const r=options[index];
    const before=snapshot(),existing=items.findIndex(a=>a.type==='rect'&&similar(a,r));
    clearHover(); clear();pause=performance.now()+640;
    tool='rect';
    if (existing>=0) selected=existing;
    else {
      // Never turn a gaze confirmation into a mask, crop, copy or export.
      insert({type:'rect',x:r.x,y:r.y,w:r.w,h:r.h,width:style.width,
              round:style.round,fill:false,color:'#ff302a',opacity:1});
      remember(before);
    }
    sync();queue(true);active();
  }
  const manual = () => { pause=performance.now()+480;clear() };
  function close() {
    clearTimeout(hide);clearTimeout(life);clear();
    window.removeEventListener('keydown',keydown,true);
    window.removeEventListener('pointerdown',manual,true);
    window.removeEventListener('pointermove',manual,true);
    window.removeEventListener('blur',manual);
    layer.remove();
    if(window.redboxGaze?.close===close)delete window.redboxGaze;
  }
  window.addEventListener('keydown',keydown,true);
  window.addEventListener('pointerdown',manual,true);
  window.addEventListener('pointermove',manual,true);
  window.addEventListener('blur',manual);
  clear();
  life=setTimeout(close,3500);
  window.redboxGaze={update,clear,close,waiting:()=>{keepAlive();clear()}};
  return true;
})()
